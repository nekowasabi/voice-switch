// Energy VAD / utterance segmentation — pure Swift, shared by macOS and Windows.
import Foundation

public let rate = 16000.0
public let frameLen = 480 // 30 ms

public func frames(ms: Int) -> Int { max(1, ms * Int(rate) / 1000 / frameLen) }

/// Second-order Butterworth high-pass biquad (Direct Form II Transposed, Double state) for the detection path.
public struct HighPassFilter: Sendable {
    private let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0
    private var z2 = 0.0

    public init(cutoffHz: Double = 80, sampleRate: Double = rate) {
        let omega = 2.0 * .pi * cutoffHz / sampleRate
        let cosW = cos(omega)
        let alpha = sin(omega) / (2.0 * 0.7071067811865476)
        let a0 = 1.0 + alpha
        b0 = ((1.0 + cosW) * 0.5) / a0
        b1 = (-(1.0 + cosW)) / a0
        b2 = ((1.0 + cosW) * 0.5) / a0
        a1 = (-2.0 * cosW) / a0
        a2 = (1.0 - alpha) / a0
    }

    public mutating func reset() {
        z1 = 0.0
        z2 = 0.0
    }

    public mutating func process(_ frame: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: frame.count)
        for i in frame.indices {
            let raw = frame[i]
            guard raw.isFinite else {
                reset()
                out[i] = 0
                continue
            }
            let x = Double(raw)
            let y = b0 * x + z1
            let nextZ1 = b1 * x - a1 * y + z2
            let nextZ2 = b2 * x - a2 * y
            if !y.isFinite || !nextZ1.isFinite || !nextZ2.isFinite {
                reset()
                out[i] = 0
            } else {
                z1 = nextZ1
                z2 = nextZ2
                out[i] = Float(y)
            }
        }
        return out
    }
}

struct RecentVoice {
    private var bits = 0
    var heard: Bool { bits.nonzeroBitCount >= frames(ms: 90) }
    var repeated: Bool { bits.nonzeroBitCount >= 2 }

    mutating func note(_ voice: Bool) {
        // Why: video reflections 690 ms apart counted as one voice. Keep three observations within 180 ms.
        bits = ((bits << 1) | (voice ? 1 : 0)) & ((1 << frames(ms: 180)) - 1)
    }
}

public enum TargetPlayback: Sendable {
    case clear, playing, unverified

    public mutating func observe(playing: Bool, audible: Bool, speaking: Bool, onset: Bool) {
        // Why: both recognitions accepted a video's 送信 during a reference gap. Later audio cannot validate that word.
        guard self != .unverified else { return }
        if playing { self = .playing }
        if self == .playing && !audible && (onset || (!playing && speaking)) { self = .unverified }
    }
}

/// Same state machine as the Python prototype, with an adaptive-floor energy VAD in place of webrtcvad.
public struct Segmenter {
    public var cfg: Config
    private var floor: Float = 0.001 // typical quiet-room mic level; adapts within a second
    private var ring: [[Float]] = []
    private var addressLead: [Float]?
    private var utt: [[Float]] = []
    private var silent = 0
    private var recentVoice = RecentVoice()
    private var recentIndependent = RecentVoice()
    public private(set) var heardIndependent = false
    private var heardVoice = false
    public private(set) var mixedWithPlayback = false
    public private(set) var targetPlayback = TargetPlayback.clear
    public var commandAllowed: Bool { !mixedWithPlayback || heardVoice }
    public var sourceReady: Bool { !mixedWithPlayback || heardIndependent }
    // Why: a video can satisfy both word recognizers. A new wake also needs speech independent of the playback.
    public var wakeAllowed: Bool { commandAllowed && sourceReady }
    /// Frames since the energy VAD last heard the open utterance; `silent` also waits for the HAL voice detector.
    public private(set) var energySilent = 0
    private var skipping = false
    private var sileroHold = 0
    private var tailFrames: [[Float]] = []
    public private(set) var lastRms: Float = 0
    private var levelSum: Double = 0
    private var levelCount = 0
    public private(set) var lastWasEnergy = false
    public private(set) var lastWasSpeech = false
    /// Off while dictating: quiet syllables classed as non-speech would otherwise pull the floor up toward
    /// the voice itself, so after ~2-3 s of talking the threshold passes the speech and it reads as silence.
    public var adaptFloor = true

    public enum Event {
        case utterance([Float])
        /// The start of an utterance too long to be a wake word; may be a one-breath dictation.
        case head([Float])
        /// The last maxSeconds of an over-cap utterance, when it ends. A stop word said without a pause lands here.
        case tail([Float])
    }

    public init(cfg: Config) { self.cfg = cfg }

    public var noiseFloor: Float { floor }
    // Why: Cap whisperRMS at minimum (vadMinRMS) so high-floor mics never raise whisper mode above the normal speech floor.
    public var whisperRMS: Float? { cfg.whisperMode == true ? min(minimum, max(0.0002, 1.5 * floor)) : nil }
    private var relative: Float { floor * (cfg.vadRatio ?? 3) }
    private var minimum: Float { cfg.vadMinRMS ?? 0.005 }
    private var quietRoom: Bool { cfg.whisperMode == true && relative < minimum / 2 }

    public var threshold: Float {
        guard quietRoom else { return max(relative, minimum) }
        // Why: A lower release threshold keeps weak consonants together without making noise open an utterance.
        let onset = max(relative, 0.0002)
        return min(minimum, utt.isEmpty ? onset : max(1.5 * floor, onset / 2))
    }
    public var isSkipping: Bool { skipping }

    static let stopWindowLimit = 3 * Int(rate)
    /// Below this a frame is a muted or starting device, not a room: one 16-bit step (-90 dBFS).
    /// Why not higher: whisper mode must still learn a very quiet room (tests/parity fixture whisper, 0.00005).
    static let liveRoomRMS: Float = 0.00003

    public func stopWindow(for sampleCount: Int, closed: Int? = nil) -> (count: Int, rolling: Bool) {
        guard sampleCount > Self.stopWindowLimit else { return (closed ?? sampleCount, false) }
        // Why: extending a closed phrase by another three seconds merged two stops across a correction.
        if let closed { return (max(closed, Self.stopWindowLimit), false) }
        // Why: keep the previous context at a fixed offset. A quote may open just before the pause.
        let length = skipping ? 0 : utt.count * frameLen
        if length > 0, length < Self.stopWindowLimit {
            return (min(sampleCount, length + Self.stopWindowLimit), false)
        }
        return (Self.stopWindowLimit, true)
    }

    // The floor only adapts while quiet, so steady sound above the threshold reads as speech forever. Once the
    // recognizer heard no wake word in the over-cap head, that sound is the room, and its mean level becomes the floor.
    // Mirrors VoiceSwitch.Windows.Core.Segmenter.RebaseFloor.
    public mutating func rebaseFloor() {
        if skipping && levelCount > 0 {
            floor = max(floor, Float(levelSum / Double(levelCount)))
        }
    }

    private mutating func isSpeech(_ f: [Float], voice: Bool) -> Bool {
        let rms = (f.reduce(0) { $0 + $1 * $1 } / Float(f.count)).squareRoot()
        lastRms = rms
        lastWasEnergy = rms > threshold
        let speech = lastWasEnergy || voice
        // Track the noise floor only while quiet, so speech does not raise it.
        // Why: after some starts the mic delivers near-digital silence for a moment. The floor followed it down to
        // 0.00007, and room noise then read as one voice for 50-105 s (2026-12-20 01:27, 02:10, 02:16).
        if !speech && adaptFloor && rms >= Self.liveRoomRMS {
            let weight: Float = quietRoom && rms < floor ? 0.2 : 0.05
            floor = floor * (1 - weight) + rms * weight
        }
        return speech
    }

    /// Early wake probe (experimental, cfg.earlyWakeMs). While an utterance is open and under the cap, returns the
    /// buffered audio when a short internal gap (2 silent frames, 60 ms) just closed or `earlyWakeMs` of audio
    /// accumulated since the last probe, so the caller can run STT before the hangover. nil when off or not due.
    private var lastProbe = 0
    private var partialWake = false
    private var onlyDefaultWake = false
    private var pendingBare: Transcript?
    private var prediction: (word: String, end: Double, expires: Double)?
    // HAL can hold voice across a gap. Use that gap for recognition only, never as a verdict.
    private var heldGap: Bool {
        silent == 0 && energySilent == 2 && voiceSilentMs == 0
            && levelCount - energySilent >= frames(ms: cfg.minSpeechMs ?? 300)
    }
    private var lastEnergyEnd: Double { Double((utt.count - energySilent) * frameLen) / rate }
    // A dropout can leave a stable transcript too. Require the last voiced frame to fade
    // over three 10 ms windows, with at least a halving of RMS before the gap.
    private var predictionFaded: Bool? {
        guard let prediction, !skipping, (1..<Self.prefixGapFrames).contains(energySilent),
              lastEnergyEnd <= prediction.expires, utt.count > energySilent else { return nil }
        let frame = utt[utt.count - energySilent - 1]
        let n = frame.count / 3
        let gap = utt[utt.count - energySilent]
        guard n >= 2, !gap.isEmpty else { return false }
        func power(_ part: ArraySlice<Float>) -> Float {
            part.reduce(0) { $0 + $1 * $1 } / Float(part.count)
        }
        let start = power(frame.prefix(n)), middle = power(frame[n..<(2 * n)]), end = power(frame.suffix(n))
        // A gap starting inside the frame also looks like a fade. Its last 5 ms must still rise above the gap.
        return start > middle && middle > end && start >= 4 * end && power(frame.suffix(n / 2)) > 2 * power(gap[...])
    }
    private var rechecking: Bool { energySilent == 1 && voiceSilentMs == 0 && predictionFaded == true }
    private var quietVoiceResumed = false
    /// Silence that closes a wake word which is also the start of a longer one ("音声" / "音声入力"). 150 ms is longer
    /// than the ~90 ms gaps inside 音声入力, so "音声" followed by this much silence is the whole word.
    // ponytail: fixed 150 ms from synthetic speech; make it a config knob if real voices pause longer inside the word.
    static let prefixGapFrames = 5

    /// Silero's silence at the tail of the open utterance: ms since it last scored voice, nil until it has.
    /// The HAL detector holds "voice" 300-700 ms past the word and the energy threshold can sit above the voice,
    /// so this is the only signal near the true word end (Silero fell within 32-64 ms on real recordings).
    public private(set) var voiceSilentMs: Int?
    private var voiceEdge = false
    /// One Silero window score (32 ms), with Silero's own hysteresis: voice at 0.5, silence below 0.35.
    public mutating func noteVoice(_ p: Float) {
        guard !utt.isEmpty else { return }
        if p >= 0.5 {
            if voiceSilentMs != 0 {
                pendingBare = nil
                prediction = nil
                quietVoiceResumed = energySilent > 0
            }
            voiceSilentMs = 0
            return
        }
        guard p < 0.35, let ms = voiceSilentMs else { return }
        voiceSilentMs = ms + 32
        let prefixMs = Segmenter.prefixGapFrames * 30
        voiceEdge = voiceEdge || ms == 0 || (ms < prefixMs && ms + 32 >= prefixMs)
    }

    /// Why: Apple Speech can predict 音声入力 during the 90 ms gap before く. Wait for Silero release
    /// or the full gap or that last syllable becomes the first word of the dictation.
    public var probeSilentFrames: Int {
        // A quiet syllable heard only by Silero interrupts the gap that energy alone still counts.
        if quietVoiceResumed { return (voiceSilentMs ?? 0) / 30 }
        if predictionFaded == false { return 0 }
        if rechecking, let prediction, let end = pendingBare?.runs.last?.end,
           end >= prediction.end, end < lastEnergyEnd { return 1 }
        // A Silero release older than the last energy cannot confirm the gap before the last syllable.
        if let ms = voiceSilentMs, ms == 0 || ms / 30 > energySilent, silent < Self.prefixGapFrames { return 0 }
        return max(silent, (voiceSilentMs ?? 0) / 30)
    }

    private var canProbe: Bool {
        // An action wake word gets the silence-gap probes without earlyWakeMs; speech-interval probes stay opt-in.
        (cfg.earlyWakeMs != nil || cfg.macOS?.wakeMerge == true || !(cfg.macOS?.actions ?? []).isEmpty)
            && !utt.isEmpty && !skipping && commandAllowed
    }

    public func audioForNextProbe(continuing: Bool) -> [Float]? {
        guard canProbe, levelCount >= frames(ms: 150), pendingBare == nil, energySilent < Self.prefixGapFrames else { return nil }
        return continuing ? utt.last : Array(utt.joined())
    }

    public mutating func probe() -> [Float]? {
        defer { voiceEdge = false }
        guard canProbe else { return nil }
        let minFrames = frames(ms: cfg.minSpeechMs ?? 300)
        guard utt.count >= minFrames else { return nil }
        let gap = heldGap || rechecking || silent == 2 || silent == Segmenter.prefixGapFrames || voiceEdge
        let interval = cfg.earlyWakeMs ?? (cfg.macOS?.wakeMerge == true ? (partialWake ? 60 : 300) : nil)
        guard gap || interval.map({ utt.count - lastProbe >= frames(ms: $0) }) == true else { return nil }
        onlyDefaultWake = !gap && cfg.earlyWakeMs == nil
        lastProbe = utt.count
        return Array(utt.joined())
    }

    /// Only silence may be added to an already recognized bare word. A miss gets a fresh second probe.
    public mutating func recognizeProbe(automatic: Bool = false, _ recognize: ([Float]) async throws -> Transcript) async rethrows
        -> (samples: [Float], transcript: Transcript, reused: Bool)? {
        guard let samples = probe() else { return nil }
        if let pendingBare { return (samples, pendingBare, true) }
        let tr = try await recognize(samples)
        if cfg.macOS?.wakeMerge == true {
            let text = tr.text
            partialWake = !text.isEmpty && cfg.wakeWords.contains { normalize($0).hasPrefix(text) }
        }
        if rechecking, tr.text != prediction?.word { return nil }
        if let addressLead, !tr.beginsWithQuote, isPartialTarget(tr.text) {
            // Why: counting the first speech frame as preroll merged に and 15番 into 25番. Other wakes lose matches if shifted.
            utt.insert(addressLead, at: 0)
            self.addressLead = nil
            lastProbe += 1
        }
        if energySilent > 0, heldGap || rechecking || silent > 0 || (voiceSilentMs ?? 0) > 0 {
            let text = tr.text
            let wakes = wakeSets(cfg).flatMap(\.words).map(normalize)
            if wakes.contains(text) {
                pendingBare = tr
            } else if automatic, silent > 0, (voiceSilentMs ?? 0) > 0,
                      let stops = cfg.stopWords, stops.map(normalize).contains(text),
                      !wakes.contains(where: { $0.hasPrefix(text) || text.hasPrefix($0) }),
                      stopWordStart(tr, stopWords: stops) == 0 {
                // Why: synchronous wake retries can delay the separate stop decision throughout this gap.
                pendingBare = tr
            }
        }
        if heldGap { return nil }
        return (samples, tr, false)
    }

    public func confirmedProbe(_ hit: WakeVerdict?) -> WakeVerdict? {
        guard let hit else { return nil }
        if hit.action != nil || hit.sticky { return onlyDefaultWake ? nil : hit }
        // Why: 音声入力について and 音声入出力 can first appear as 音声入力に and 音声入力力.
        if cfg.macOS?.wakeMerge == true, let rest = hit.start?.rest,
           rest.count == 1 || "について".hasPrefix(rest) || "という".hasPrefix(rest) { return nil }
        return hit
    }

    private func isPartialTarget(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var matched = false
        for set in wakeSets(cfg) {
            for word in set.words.map(normalize) where word.hasPrefix(text) {
                guard set.action?.target != nil, word != text else { return false }
                matched = true
            }
        }
        return matched
    }

    /// Frames of silence at the tail of the open utterance (0 while speech continues).
    public var tailSilentFrames: Int { silent }

    mutating func discardUnverifiedPlayback() {
        // Why: a muted frame can bisect the first syllable. A complete utterance must never become the next wake's preroll.
        let limit = frames(ms: min(300, cfg.minSpeechMs ?? 300))
        let lead = levelCount < limit ? Array(utt.suffix(min(limit, frames(ms: cfg.prerollMs ?? 300)))) : []
        reset()
        ring = lead
    }

    /// Drop the open utterance after an early wake fired, so the hangover does not report it a second time.
    public mutating func reset() {
        addressLead = nil
        targetPlayback = .clear
        heardIndependent = false
        mixedWithPlayback = false
        utt = []; ring = []; tailFrames = []; skipping = false; sileroHold = 0; silent = 0; energySilent = 0; lastProbe = 0
        levelSum = 0; levelCount = 0; voiceSilentMs = nil; voiceEdge = false; pendingBare = nil; quietVoiceResumed = false; prediction = nil
    }

    public mutating func push(_ detection: [Float], recording: [Float]? = nil, voice: Bool = false,
                              playback: Bool = false, detectedVoice: Bool = false, independent: Bool = false,
                              referenceAudible: Bool = false) -> Event? {
        let preroll = frames(ms: cfg.prerollMs ?? 300)
        let hangover = frames(ms: cfg.hangoverMs ?? 300)
        let minFrames = frames(ms: cfg.minSpeechMs ?? 300)
        let maxFrames = Int((cfg.maxSeconds ?? 2.5) * rate) / frameLen
        // Why: the detector has an extra block of delay. A wake cut must use the same audio as the rest of the recording.
        // Why: Outside playback, let Silero VAD sustain speech on low-SNR / high-floor mics whose energy stays below threshold.
        let sileroVoice = !playback && detectedVoice
        let sileroSustained: Bool
        if sileroVoice {
            sileroHold = !adaptFloor ? 1 : 0
            sileroSustained = true
        } else if !playback && !adaptFloor && !utt.isEmpty && sileroHold > 0 {
            sileroHold -= 1
            sileroSustained = true
        } else {
            sileroHold = 0
            sileroSustained = false
        }
        let voiceSignal = voice || sileroSustained
        let speech = isSpeech(detection, voice: voiceSignal)
        let f = recording ?? detection
        precondition(f.count == detection.count)
        lastWasSpeech = speech
        // Why: playback can stop before a closed transcript arrives. Keep the gate with its utterance.
        if utt.isEmpty && speech {
            targetPlayback = .clear
            recentVoice = RecentVoice()
            recentIndependent = RecentVoice()
            heardIndependent = false
            heardVoice = false
            mixedWithPlayback = false
        }
        targetPlayback.observe(playing: playback, audible: referenceAudible, speaking: speech,
                               onset: lastWasEnergy && energySilent > 0)
        recentVoice.note(speech && detectedVoice)
        // Why: a retained echo tail can keep Silero active, even though the mic has no new independent signal.
        recentIndependent.note(playback ? independent : speech && detectedVoice)
        if recentIndependent.repeated { heardIndependent = true }
        if recentVoice.heard { heardVoice = true }
        if speech && playback { mixedWithPlayback = true }
        if lastWasEnergy && energySilent > 0 {
            prediction = nil
            // Why: a run ending at the buffer edge may predict a missing final syllable. Recheck
            // the next gap only within one such run and require a fresh match with a settled end.
            if voiceSilentMs == 0, let bare = pendingBare, let last = bare.runs.last,
               let start = last.start, let end = last.end, start > 0, start < end,
               !normalize(last.text).isEmpty, (end * rate).rounded() == Double(lastProbe * frameLen),
               wakeVerdict(bare, sets: wakeSets(cfg), tailSilentFrames: 1, closed: false) != nil {
                prediction = (bare.text, end, end + (end - start))
            }
        }
        if lastWasEnergy || (voiceSignal && silent > 0) {
            pendingBare = nil
            quietVoiceResumed = false
        }
        if utt.isEmpty {
            ring.append(f)
            if ring.count > preroll {
                let preceding = ring.removeFirst()
                if speech, (cfg.prerollMs ?? 300) >= 30, cfg.macOS?.actions?.contains(where: { $0.target != nil }) == true {
                    addressLead = preceding
                }
            }
            if speech {
                utt = ring
                partialWake = false
                lastProbe = ring.count - 1
                silent = 0
                energySilent = (lastWasEnergy || sileroSustained) ? 0 : 1
                levelSum = Double(lastRms)
                levelCount = 1
            }
            return nil
        }
        silent = speech ? 0 : silent + 1
        energySilent = (lastWasEnergy || sileroSustained) ? 0 : energySilent + 1
        levelSum += Double(lastRms)
        levelCount += 1
        // Too long to be a wake word (dictation or steady noise): stop buffering and
        // wait for silence so a tail fragment of the dictation is never judged alone.
        var head: Event?
        // Why: If the cap and silence coincide, a tail without a preceding head would discard the wake word.
        let closing = silent >= hangover
        if utt.count <= maxFrames + hangover || (!skipping && closing) {
            utt.append(f)
        } else if !skipping {
            skipping = true
            // Everything buffered so far, not just maxSeconds, so a dictation continuing from here has no gap.
            head = .head(Array((utt + [f]).joined()))
            // Seeded from the head so a stop word straddling the cap is whole in the tail.
            tailFrames = Array((utt + [f]).suffix(maxFrames + hangover))
        } else {
            tailFrames.append(f)
            if tailFrames.count > maxFrames + hangover { tailFrames.removeFirst() }
        }
        guard closing else { return head }
        // Why: During active dictation (adaptFloor == false), a short isolated stop word after a pause can fall below the 300 ms idle wake minimum.
        let closeMinFrames = adaptFloor ? minFrames : min(minFrames, frames(ms: 150))
        let done = !skipping && utt.count - hangover >= closeMinFrames ? Event.utterance(Array(utt.joined()))
            : skipping && !tailFrames.isEmpty ? Event.tail(Array(tailFrames.joined())) : nil
        addressLead = nil
        utt = []; ring = []; tailFrames = []; skipping = false; sileroHold = 0; lastProbe = 0
        levelSum = 0; levelCount = 0; voiceSilentMs = nil; voiceEdge = false; pendingBare = nil; quietVoiceResumed = false; prediction = nil
        return done
    }
}

/// The words one owner answers to: the default wake words (action nil) or one macOS.actions entry.
public struct WakeSet {
    var action: WakeAction?
    var words: [String]
    /// macOS.stickyWakeWords: a default dictation that remembers its target.
    var sticky = false
}

/// The default set first, then each action in config order.
public func wakeSets(_ cfg: Config) -> [WakeSet] {
    let sticky = cfg.macOS?.stickyWakeWords ?? []
    return [WakeSet(action: nil, words: cfg.wakeWords)]
        + (sticky.isEmpty ? [] : [WakeSet(action: nil, words: sticky, sticky: true)])
        + (cfg.macOS?.actions ?? []).map { WakeSet(action: $0, words: $0.wakeWords) }
}

/// The set an utterance wakes; start nil is a bare wake word that waits for the body.
public struct WakeVerdict {
    public var action: WakeAction?
    public var start: (cutAt: Double, rest: String)?
    public var sticky = false
}

/// The one wake judgment for probes (closed false, tail silence so far) and whole utterances (closed true).
/// An over-cap head is a probe with no tail silence. Mirrors DictationBoundaries.Verdict in VoiceSwitch.Windows.Core.
public func wakeVerdict(_ tr: Transcript, sets: [WakeSet], tailSilentFrames: Int, closed: Bool) -> WakeVerdict? {
    guard !tr.beginsWithQuote else { return nil }
    let all = sets.flatMap(\.words)
    let text = tr.text
    let bare = sets.first { $0.words.map(normalize).contains(text) }.map { WakeVerdict(action: $0.action, sticky: $0.sticky) }
    // "音声入" or "音声" beside "音声入力" may be mid-word: only a bare wake word, after the prefix gap.
    if all.map(normalize).contains(where: { $0.count > text.count && $0.hasPrefix(text) }) {
        return closed || tailSilentFrames >= Segmenter.prefixGapFrames ? bare : nil
    }
    // Checked before any leading match, so "音声メモ" is the 音声メモ action and never 音声 with body メモ.
    if let bare { return closed || tailSilentFrames > 0 ? bare : nil }
    for set in sets {
        if let start = dictationStart(tr, wakeWords: set.words, longerWords: all) { return WakeVerdict(action: set.action, start: start, sticky: set.sticky) }
    }
    return nil
}

/// Superwhisper drops the first sentence of quiet speech when the file opens with the session's 300 ms preroll of
/// room noise (voice-switch.log 2026-10-12; reproduced 4/5 with the real app, 0/20 once the head was cut), so the file
/// it reads starts at most 120 ms before the first sample that is clearly speech. The session range is untouched.
public func trimQuietHead(_ samples: [Float], rate: Double) -> ArraySlice<Float> {
    let speech: Float = 300 / 32768
    let keep = Int(rate * 120 / 1000)
    var first = 0
    while first < samples.count && abs(samples[first]) < speech { first += 1 }
    // ponytail: a fixed amplitude gate; a click in the preroll keeps the whole head. Use frame RMS if that shows up in the log.
    if first == samples.count { return samples.dropFirst(0) }
    return samples.dropFirst(max(0, first - keep))
}

/// Drops trailing silence and faint room breath beyond 150 ms after the last speech-level sample.
public func trimQuietTail(_ samples: ArraySlice<Float>, rate: Double) -> ArraySlice<Float> {
    let speech: Float = 300 / 32768
    let keep = Int(rate * 150 / 1000)
    guard let last = samples.lastIndex(where: { abs($0) >= speech }) else { return samples }
    let end = min(samples.endIndex, last + 1 + keep)
    return samples[samples.startIndex..<end]
}

/// Synthetic tones through the Segmenter — no Speech/AVFoundation required.
public func vadSelftest() {
    // RESEARCH hyp 2: deadline helper matches Windows TranscribeDeadline (no Apple Speech needed).
    guard transcribeDeadlineSeconds(audioSeconds: 0) == 20,
          transcribeDeadlineSeconds(audioSeconds: 5) == 25,
          transcribeDeadlineSeconds(audioSeconds: -15) == 10,
          abs(transcribeDeadlineSeconds(audioSeconds: 0.5) - 20.5) < 0.001,
          transcribeDeadlineSeconds(audioSeconds: Double(16000) / rate) == 21 else {
        print("vad-selftest: FAILED (transcribe deadline formula)")
        exit(1)
    }
    var stickyCfg = Config(wakeWords: ["音声入力"], command: "true")
    stickyCfg.macOS = MacOSActions(stickyWakeWords: ["固定入力"])
    let said = { (s: String) in Transcript(runs: s.map { (text: String($0), start: nil, end: nil) }) }
    guard wakeVerdict(said("固定入力"), sets: wakeSets(stickyCfg), tailSilentFrames: 1, closed: true)?.sticky == true,
          wakeVerdict(said("音声入力"), sets: wakeSets(stickyCfg), tailSilentFrames: 1, closed: true)?.sticky == false else {
        print("vad-selftest: FAILED (sticky wake word)")
        exit(1)
    }
    let cfg = Config(wakeWords: ["test"], command: "true",
                     maxSeconds: 2.5, hangoverMs: 300, prerollMs: 300, minSpeechMs: 300,
                     vadRatio: 3.0, vadMinRMS: 0.005)
    var seg = Segmenter(cfg: cfg)
    var sawUtterance = false
    // 200 ms silence, 500 ms loud tone, 500 ms silence → one utterance.
    let quiet = [Float](repeating: 0.0001, count: frameLen)
    let loud = (0..<frameLen).map { i in Float(0.2 * sin(Float(i) * 0.5)) }
    for _ in 0..<7 { _ = seg.push(quiet) }
    for _ in 0..<17 { _ = seg.push(loud) }
    for _ in 0..<20 {
        if case .utterance(let u)? = seg.push(quiet) {
            sawUtterance = u.count > frameLen
            break
        }
    }
    guard sawUtterance else {
        print("vad-selftest: FAILED (no utterance)")
        exit(1)
    }

    // Windows DictationSegmenterRebasesFloorAfterSteadyNoiseFromFirstFrame: steady above-threshold
    // noise traps skipping until RebaseFloor lifts the floor to the mean level.
    seg = Segmenter(cfg: cfg)
    let noise = [Float](repeating: 0.01, count: frameLen)
    let voice = [Float](repeating: 0.1, count: frameLen)
    var head: Segmenter.Event?
    var headAt = -1
    for i in 0..<120 where head == nil {
        head = seg.push(noise)
        headAt = i
    }
    var stillLocked = true
    for _ in 0..<30 {
        stillLocked = stillLocked && seg.push(noise) == nil && seg.lastWasSpeech
    }
    guard case .head? = head, (90...100).contains(headAt), stillLocked else {
        print("vad-selftest: FAILED (steady noise did not trap skipping; headAt=\(headAt) locked=\(stillLocked))")
        exit(1)
    }
    let floorBefore = seg.noiseFloor
    seg.rebaseFloor()
    guard seg.noiseFloor >= floorBefore, seg.noiseFloor >= 0.01 * 0.9 else {
        print("vad-selftest: FAILED (rebase did not raise floor; \(floorBefore)->\(seg.noiseFloor))")
        exit(1)
    }
    var quietAfter = 0
    for _ in 0..<12 {
        _ = seg.push(noise)
        if !seg.lastWasSpeech { quietAfter += 1 }
    }
    for _ in 0..<12 { _ = seg.push(voice) }
    var wake: Segmenter.Event?
    for _ in 0..<11 where wake == nil {
        wake = seg.push(noise)
    }
    guard quietAfter == 12, case .utterance(let u)? = wake, u.count >= frameLen * 12 else {
        print("vad-selftest: FAILED (after rebase: quietAfter=\(quietAfter) wake=\(String(describing: wake)))")
        exit(1)
    }
    print("vad-selftest: ok")
}
