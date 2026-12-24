import Foundation
import os

package struct RecordingKeys {
    package enum Command: Sendable { case finish, cancel }
    private var wake: (@Sendable () -> Void)?
    private var pending: Command?
    package var active: Bool { wake != nil }
    package var requested: Bool { pending != nil }

    package init(wake: (@Sendable () -> Void)? = nil) { self.wake = wake }

    // Why: the first key wakes the listener. A later cancellation can still win until end() disarms the tap.
    package mutating func request(_ command: Command) -> (@Sendable () -> Void)? {
        guard let wake else { return nil }
        let first = pending == nil
        if pending != .cancel { pending = command }
        return first ? wake : nil
    }

    package mutating func end() -> Command? {
        defer { self = RecordingKeys() }
        return pending
    }
}

/// Only one probe or completed recording may take the recognition.
package final class SpeechPrefix {
    private let locale: Locale
    private let input: AsyncStream<[Float]>.Continuation
    private let sealed: Bool
    private var worker: Task<Transcript, Error>?
    private var prefix: [Float] = []

    package init(locale: Locale, complete: [Float]? = nil,
                 recognize: @escaping @Sendable (AsyncStream<[Float]>, Locale) async throws -> Transcript) {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        self.locale = locale
        input = continuation
        sealed = complete != nil
        if let complete {
            prefix = complete
            input.yield(complete)
            input.finish()
        }
        worker = Task { try await recognize(stream, locale) }
    }

    deinit {
        worker?.cancel()
        input.finish()
    }

    package func feed(_ samples: [Float]) {
        guard !sealed else { return }
        prefix.append(contentsOf: samples)
        input.yield(samples)
    }

    package func take(_ samples: [Float], locale: Locale) -> Task<Transcript, Error>? {
        // Why: an address, an output change or a rolling window can replace samples without changing their count.
        guard let worker, self.locale == locale,
              sealed ? samples == prefix : samples.starts(with: prefix) else { return nil }
        if samples.count > prefix.count { input.yield(Array(samples.dropFirst(prefix.count))) }
        input.finish()
        self.worker = nil
        return worker
    }
}

/// Evidence for one automatic recording. A failed live check is retried on the completed audio.
package struct AutomaticChecks {
    package init() {}

    package var agreement: Bool? = false
    package private(set) var canSkipFailedCheck = true
    private var localVoice = false
    package var sourceReady: Bool { canSkipFailedCheck || localVoice }
    package var confirmedWords: Bool { agreement == true }
    package var needsProbe: Bool { agreement == false }

    package mutating func observe(playback: Bool, independent: Bool = false) {
        if independent { localVoice = true }
        // Why: the video can pause before handoff. A recognizer failure must not release earlier playback.
        if playback { canSkipFailedCheck = false }
    }
}

package struct MacDictationSession {
    private var clock = 0
    private var followupUntil = 0
    private var otherSpeakerCooldownUntil = 0
    private var samplesSinceStopCheck = 0
    package private(set) var recent: [Float] = []
    // Voiced frames are joined across gaps up to the hangover, which the VAD alone splits into short runs.
    private var speechFrames = 0
    private var gapFrames = 0
    private var phraseEnergy = 0
    private var phraseHAL = 0
    private var recentVoice = RecentVoice()
    private var recentJointVoice = RecentVoice()
    private var phrasePeak: Float = 0
    // The last reason this phrase did not open a session, or empty once logged.
    package var phraseOutcome = ""
    // A phrase started while another app held the mic still belongs to that app if it releases the mic mid-phrase.
    package var phraseForOtherApp = false
    // The voice activity gate can need more than one sentence to reach minVoiceSeconds.
    private var phraseHeldByVoice = false
    private var heldPhrase: (samples: [Float], until: Int)?

    package init() {}

    package var inFollowupWindow: Bool { clock < followupUntil }
    package var inOtherSpeakerCooldown: Bool { clock < otherSpeakerCooldownUntil }

    package mutating func advance(sampleCount: Int) {
        clock += sampleCount
    }

    package mutating func armOtherSpeakerCooldown(ms: Int = 1500) {
        otherSpeakerCooldownUntil = clock + Int(rate) * ms / 1000
    }

    package mutating func clearOtherSpeakerCooldown() {
        otherSpeakerCooldownUntil = 0
    }

    package mutating func armFollowup(isAutomatic: Bool, hasAction: Bool, options: NoWakeWordConfig?) {
        if !isAutomatic && !hasAction, let options, options.followup == true, options.valid {
            followupUntil = clock + Int(rate) * (options.followupMs ?? 8000) / 1000
        }
    }

    package mutating func clearFollowup() {
        followupUntil = 0
    }

    package mutating func advanceStopCheck(sampleCount: Int) {
        samplesSinceStopCheck += sampleCount
    }

    package mutating func resetStopCheck() {
        samplesSinceStopCheck = 0
    }

    package func stopCutCount(_ cut: Int, sampleCount: Int) -> Int {
        min(cut + samplesSinceStopCheck, sampleCount)
    }

    package func stopCutCount(_ cut: Int, from samples: [Float], target: Bool) -> Int {
        let count = stopCutCount(cut, sampleCount: samples.count)
        let end = samples.count - count
        // Why: a cut at the last syllable changed 送信して to 送信した. Keep one recorded quiet frame, never the next sound.
        guard target, end >= frameLen, count >= frameLen,
              samples[(end - frameLen)..<end].contains(where: { abs($0) > 0.005 }),
              samples[end..<(end + frameLen)].allSatisfy({ abs($0) < 0.005 }) else { return count }
        return count - frameLen
    }

    package static func trimSilence(_ samples: inout [Float], frames count: Int, minSpeechMs: Int?) {
        let quiet = count * frameLen
        // Why: cutting exactly at the energy threshold lost the final す in です. Only pad an eligible utterance.
        let keep = samples.count - quiet >= frames(ms: minSpeechMs ?? 300) * frameLen ? frames(ms: 60) * frameLen : 0
        samples.removeLast(max(0, quiet - keep))
    }

    package static func trimPreroll(_ samples: inout [Float], targetPrefix: inout [Float]?, prerollMs: Int?) {
        let keep = frames(ms: prerollMs ?? 300) * frameLen + frameLen
        guard samples.count > keep else { return }
        // Why: shortening the pause after the address changed 修正 to 忠誠 in the full recognition.
        targetPrefix?.append(contentsOf: samples.dropLast(keep))
        samples = Array(samples.suffix(keep))
    }

    package var hasSpeech: Bool { speechFrames > 0 }

    package mutating func noteSpeech(energy: Bool, hal: Bool, voice: Bool, rms: Float) {
        if !hasSpeech {
            phraseEnergy = 0
            phraseHAL = 0
            recentVoice = RecentVoice()
            recentJointVoice = RecentVoice()
            phrasePeak = 0
            phraseForOtherApp = false
        }
        speechFrames += 1
        gapFrames = 0
        if energy { phraseEnergy += 1 }
        if hal { phraseHAL += 1 }
        recentVoice.note(voice)
        recentJointVoice.note(voice && hal)
        phrasePeak = max(phrasePeak, rms)
    }

    package mutating func noteGap(rms: Float) {
        recentVoice.note(false)
        recentJointVoice.note(false)
        gapFrames += 1
        phrasePeak = max(phrasePeak, rms)
    }

    package func phraseGapExpired(hangoverMs: Int?) -> Bool {
        gapFrames > frames(ms: hangoverMs ?? 300)
    }

    /// Require 90 ms of agreement on the same frames. Separate bursts of HAL and Silero are not joint evidence.
    package func heardVoice(halRequired: Bool) -> Bool {
        hasSpeech && (halRequired ? recentJointVoice : recentVoice).heard
    }

    /// Gate for opening an automatic dictation: 90 ms of Silero(+HAL) voice when Silero is available,
    /// falling back to `minSpeechMs` of energy/HAL speech otherwise.
    package func readyForAutomaticStart(halRequired: Bool, sileroAvailable: Bool, minSpeechMs: Int?) -> Bool {
        if sileroAvailable { return heardVoice(halRequired: halRequired) }
        return hasReachedMinimumSpeech(minSpeechMs)
    }

    /// A bare word can leave HAL on. During the chime, require voice and energy together so a
    /// short reply is not lost to the entire 600 ms mute window.
    package static func startsBody(energy: Bool, hal: Bool, voice: Bool?, chime: Bool) -> Bool {
        if chime { return energy && voice == true }
        return energy || (hal && voice != false)
    }

    package func hasReachedMinimumSpeech(_ minSpeechMs: Int?) -> Bool {
        speechFrames >= frames(ms: minSpeechMs ?? 300)
    }

    package mutating func clearSpeech() {
        speechFrames = 0
    }

    package mutating func clearRecentSpeech() {
        recent.removeAll()
        heldPhrase = nil
        phraseHeldByVoice = false
        clearSpeech()
    }

    package mutating func discardUnverifiedPlayback(_ segmenter: inout Segmenter) {
        // Why: waiting for the full hangover can join a video-only wake to a new voice after a short gap.
        guard !segmenter.sourceReady else { return }
        clearRecentSpeech()
        segmenter.discardUnverifiedPlayback()
    }

    package mutating func appendRecent(_ samples: [Float], prerollMs: Int?, sourceReady: Bool = true) {
        recent += samples
        // A live phrase is kept so an automatic session that starts late still records it from the beginning.
        // ponytail: capped at 10 s of audio; a longer phrase keeps only its tail.
        let keep = hasSpeech && sourceReady ? Int(rate) * 10 : frames(ms: prerollMs ?? 300) * frameLen + frameLen
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
    }

    package func phraseLog(outcome: String, threshold: Float) -> String {
        let ms = { (n: Int) in n * frameLen * 1000 / Int(rate) }
        let level = String(format: "peakRms=%.4f threshold=%.4f", locale: Locale(identifier: "en_US_POSIX"), phrasePeak, threshold)
        return "voice: phrase voicedMs=\(ms(speechFrames)) energyMs=\(ms(phraseEnergy)) halMs=\(ms(phraseHAL)) \(level) -> \(outcome)"
    }

    package mutating func holdPhraseForVoice() {
        phraseHeldByVoice = true
    }

    package mutating func finishIdlePhrase(sourceReady: Bool = true) {
        // Why: the next speaker must not approve a previous phrase that only came from playback.
        guard sourceReady else { clearRecentSpeech(); return }
        // ponytail: one held phrase for 5 s; a third sentence before the gate opens drops the first.
        if phraseHeldByVoice { heldPhrase = (recent, clock + Int(rate) * 5) }
        clearSpeech()
        phraseHeldByVoice = false
    }

    package mutating func takeHeldPhrase() -> [Float] {
        let samples = heldPhrase.flatMap { clock < $0.until ? $0.samples : nil } ?? []
        heldPhrase = nil
        phraseHeldByVoice = false
        return samples
    }
}

/// The trim is relative to the buffer submitted to recognition. A closed utterance already waited for its hangover.
package struct StopWordMatch: Sendable {
    package let cut: Int
    package let before: String
    fileprivate let tail: Int?
    fileprivate let window: Bool
    fileprivate let standalone: Bool
    fileprivate let clipped: Bool

    package init?(detection: StopDetection, sampleCount: Int, window: Bool, clipped: Bool, before: String? = nil) {
        guard detection.startSample >= 0, detection.startSample < sampleCount else { return nil }
        let cut = sampleCount - detection.startSample
        guard cut > 0 else { return nil }
        if let endSample = detection.endSample {
            guard endSample > detection.startSample, endSample <= sampleCount else { return nil }
            tail = sampleCount - endSample
        } else {
            guard !window else { return nil }
            tail = nil
        }
        self.cut = cut
        self.before = before ?? detection.before
        self.window = window
        self.standalone = detection.standalone
        self.clipped = clipped
    }

    package init?(_ t: Transcript, words: [String], sampleCount: Int, window: Bool, clipped: Bool) {
        guard let detection = TranscriptStopWordDetector.detect(
            transcript: t,
            words: words,
            sampleCount: sampleCount,
            window: window,
            clipped: clipped
        ) else { return nil }
        self.init(detection: detection, sampleCount: sampleCount, window: window, clipped: clipped)
    }
}

/// One stop's permission to paste, and the only owner of "is this stop final". The first of paste and revoke wins.
package final class PasteTicket: Sendable {
    package enum Verdict: Equatable, Sendable { case paste, discard }
    private let state = OSAllocatedUnfairLock(initialState: (unheard: false, verdict: Verdict?.none))

    package init() {}

    package var verdict: Verdict? { state.withLock { $0.verdict } }

    /// Whether voice after the stop still waits for a finished listening.
    package func note(unheard: Bool) { state.withLock { $0.unheard = unheard } }

    /// False when the paste was decided first.
    package func revoke() -> Bool { settle(.discard) == .discard }

    /// Call once, when the transcription arrives. It waits only while voice after the stop is unheard, and at most `limit`.
    package func decide(limit: Duration = .milliseconds(300)) async -> Verdict {
        let deadline = ContinuousClock.now + limit
        while state.withLock({ $0.unheard && $0.verdict == nil }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return settle(.paste)
    }

    private func settle(_ wanted: Verdict) -> Verdict {
        state.withLock {
            let verdict = $0.verdict ?? wanted
            $0.verdict = verdict
            return verdict
        }
    }
}

/// What the last `count` samples of a recording say, and the stop word they end with.
package struct StopWindow: Sendable {
    package let count: Int
    package let text: String
    package let stop: StopDetection?
    /// A pause parts this window from the words before it.
    package let phrase: Bool

    package init(count: Int, text: String, stop: StopDetection?, phrase: Bool = false) {
        self.count = count
        self.text = text
        self.stop = stop
        self.phrase = phrase
    }
}

/// A stop word in a recording: where its sound certainly is, where it ends (samples), and the text in front of it.
package struct HeardStop: Sendable, Equatable {
    package let sound: Range<Int>
    package let end: Int
    package let before: String

    package init(sound: Range<Int>, end: Int, before: String) {
        self.sound = sound
        self.end = end
        self.before = before
    }
}

/// The undoable stop of one recording (plan/2026-12-24-stop-hold). A stop closes the recording at once, and words
/// confirmed after it bring the recording back until its text is pasted. Volume only says when to listen: it never
/// cancels a listening or a stop.
package struct StopHold: Sendable {
    /// The stop word is listened for in the last 1.5, 3 and 6 s. Which one fails differs from recording to recording.
    /// A replay may try another set, to show that the numbers do not matter (replay_recordings.py --setting).
    package static let windows = (tried ?? [1.5, 3, 6]).map { Int($0 * rate) }
    private static let tried = CommandLine.arguments.dropFirst().first == "--simulate"
        ? ProcessInfo.processInfo.environment["VOICE_SWITCH_STOP_HOLD_WINDOWS"]?.split(separator: ",").compactMap { Double($0) } : nil

    /// The permission of the current stop, and the stop word it came from. Nil while recording.
    package private(set) var stop: (ticket: PasteTicket, heard: HeardStop)?
    private var voiceEnd = 0
    /// The frames in which the user spoke.
    private var own: [Int] = []
    private var phraseStart: Int?
    private var covered = 0
    private var listening: Int?

    package init() {}

    /// The stop the windows of one listening add up to: any may hear it, unless the longest one that spells the word
    /// joins it to the word before. Why: a short window cuts that word off, so "ノンストップ" and "音楽をストップ" ended a
    /// recording. A phrase of its own is never joined: "音楽を", a pause, "ストップ". Nor is a stop word said again. An open quote
    /// in a longer window decides nothing: Apple Speech drops かぎかっこ閉じ, and words after a quoted stop word take the
    /// stop back.
    package static func heardStop(_ windows: [StopWindow], sampleCount: Int, stopWords: [String]) -> HeardStop? {
        let hits = windows.compactMap { window in
            window.stop.map { stop in
                let from = sampleCount - window.count, end = from + (stop.endSample ?? window.count)
                return (window: window, stop: stop, sound: min(from + stop.secondLetter, end)..<end)
            }
        }
        guard let sound = hits.map(\.sound).max(by: { $0.lowerBound < $1.lowerBound }), let end = hits.map(\.sound.upperBound).min(),
              let clearest = hits.max(by: { $0.window.count < $1.window.count }) else { return nil }
        let spelled = windows.compactMap { window in textBeforeStop(window.text, words: stopWords).map { (window: window, before: $0) } }
        guard let longest = spelled.max(by: { $0.window.count < $1.window.count }) else {
            return HeardStop(sound: sound, end: end, before: clearest.stop.before)
        }
        let text = longest.window.text
        guard hits.contains(where: { $0.window.phrase && $0.stop.before.isEmpty })
            || textBeforeStop(longest.before, words: stopWords) != nil
            || withoutSpokenStop(text, words: stopWords) != text else { return nil }
        return HeardStop(sound: sound, end: end, before: longest.before)
    }

    /// Whether the user went on talking after a stop. `after` is what the audio behind the stop word says by itself, and
    /// `windows` what the end of the whole recording says, shortest first. The words must be heard twice: alone and in
    /// place behind the stop word, or in place by two windows. Why: Apple Speech alone hears "はい" in 1.5 s of room noise
    /// (42 of 141 recorded noises), but hardly ever in place (1 of 141). A wake word opens a recording of its own, so the
    /// stop before it was meant.
    package static func wentOn(after: String, windows: [String], stop: HeardStop, stopWords: [String], wakeWords: [String]) -> Bool {
        let inPlace = windows.compactMap { textBehindStop($0, words: stopWords, after: stop.before) }
        let words = ([after] + inPlace).filter { !onlyStopWord($0, words: stopWords) }
        if words.contains(where: { startsWake($0, wakeWords: wakeWords) }) { return false }
        if words.first == after, let shortest = windows.first, withoutSpokenStop(shortest, words: stopWords) == shortest,
           NoWakePolicy.agreedCharacters(after, shortest) >= NoWakePolicy.minAgreedCharacters { return true }
        return words.indices.contains { i in words[..<i].contains { NoWakePolicy.sharesLetter($0, words[i]) } }
    }

    /// False while the newest voice waits for a finished listening. Silence must not end the recording before that.
    package var settled: Bool { listening == nil && covered >= voiceEnd }

    /// `own` says that the voice is not the playback's.
    package mutating func observe(voice: Bool, own: Bool, sampleCount: Int) {
        if voice { voiceEnd = sampleCount }
        if own { self.own.append(sampleCount) }
        stop?.ticket.note(unheard: unheard)
    }

    private var unheard: Bool { covered < own.last ?? 0 }

    /// A pause closed a phrase of `count` samples.
    package mutating func closePhrase(count: Int, sampleCount: Int) { phraseStart = max(0, sampleCount - count) }

    /// The length of the last phrase, when it is short enough to be a stop word alone.
    package func phrase(sampleCount: Int) -> Int? {
        phraseStart.map { sampleCount - $0 }.flatMap { $0 < min(sampleCount, Self.windows[0]) ? $0 : nil }
    }

    /// True when a listening to everything up to `sampleCount` must start now. While recording it repeats through a
    /// pause until the shortest window holds no voice; after a stop it runs only for voice nobody listened to yet.
    package mutating func startListening(sampleCount: Int, quiet: Bool) -> Bool {
        guard listening == nil, stop == nil ? quiet && sampleCount - voiceEnd < Self.windows[0] : unheard else { return false }
        listening = sampleCount
        return true
    }

    /// The stop word listening ended. Returns the ticket of a new stop. Only the user's own voice can say the stop word:
    /// a video or a knock that sounds like it is not a stop.
    package mutating func finishListening(heard: HeardStop?) -> PasteTicket? {
        guard stop == nil, endListening(), let heard,
              own.contains(where: { $0 > heard.sound.lowerBound && $0 <= heard.sound.upperBound }) else { return nil }
        let ticket = PasteTicket()
        // Why: a window can drop the "です" it already holds behind the stop word. Whatever follows the word is unheard.
        covered = heard.end
        ticket.note(unheard: unheard)
        stop = (ticket, heard)
        return ticket
    }

    /// The listening after a stop ended. True when the user went on talking and the recording is open again.
    package mutating func finishListening(wentOn: Bool) -> Bool {
        guard let ticket = stop?.ticket, endListening() else { return false }
        ticket.note(unheard: unheard)
        guard wentOn, ticket.revoke() else { return false }
        stop = nil
        return true
    }

    private mutating func endListening() -> Bool {
        guard let end = listening else { return false }
        listening = nil
        covered = end
        return true
    }
}

/// Owned by one recording. A resumed voice invalidates both an in-flight recognition and a provisional match.
package struct StopWordCheck {
    package typealias Result = (session: UUID, generation: Int, match: StopWordMatch?)
    private var checkedSamples = 0
    private var resumedAt = 0
    private enum Continuation { case none, resumed, align }
    private var continuation = Continuation.none
    package var alignPreroll: Bool { continuation == .align }

    private var unverifiedOnset: Int?
    private var recheckingPreview = false
    private var quietBeforeTransient = false
    private var match: StopWordMatch?
    package private(set) var lastRejectedEnd: (end: Int, resumedAt: Int)?
    private var sileroSawVoice = false
    private var sileroSilentMs = 0
    private var background: (rms: Float, since: Int, quietMs: Int)?
    package private(set) var pending = false
    package var heard: Bool { match != nil }
    package var proposedCut: Int? { match?.cut }
    package var textBefore: String { match?.before ?? "" }
    package var sileroQuiet: Bool { sileroSilentMs >= 96 }
    package var sileroTail: Bool { sileroSawVoice && sileroSilentMs == 0 && !quietBeforeTransient }

    package init() {}

    package mutating func start(at sampleCount: Int) {
        checkedSamples = sampleCount
        pending = true
        match = nil
    }

    package mutating func receive(_ result: Result, session: UUID, generation: Int) {
        lastRejectedEnd = nil
        guard pending, result.session == session, result.generation == generation else { return }
        pending = false
        defer { if !heard { recheckingPreview = false } }
        // Why: even a new recognition can repeat a stop word from before speech resumed.
        if let tail = result.match?.tail, checkedSamples - tail <= resumedAt {
            lastRejectedEnd = (checkedSamples - tail, resumedAt)
            return
        }
        match = result.match
    }

    package mutating func closeUtterance(_ count: Int, in samples: [Float]) {
        // Why: one extra silent frame changed the quoted stop in Apple Speech's final transcript.
        guard continuation == .resumed, samples.count == count + frameLen,
              samples.prefix(frameLen).allSatisfy({ abs($0) < 0.0002 }) else { return }
        continuation = .align
    }

    package mutating func resumeSpeech(at sample: Int? = nil) {
        if continuation == .align { continuation = .none }
        if heard, sample != nil { continuation = .resumed }
        if let sample {
            resumedAt = sample
            quietBeforeTransient = false
        }
        if unverifiedOnset == nil { recheckingPreview = false }
        pending = false
        match = nil
        sileroSilentMs = 0
        background = nil
    }

    package func possibleTransient(_ frame: [Float], threshold: Float, rms: Float, quietFrames: Int, detectedVoice: Bool) -> Bool {
        // Why: Silero can still be releasing the last syllable. A renewed voice after silence must win.
        guard frame.count == frameLen, quietFrames > 0, !detectedVoice || sileroTail else { return false }
        if detectedVoice, sileroTail, rms <= threshold { return true }
        // Why: A slight crossing (<= 1.15x) on a high-floor mic (threshold > 0.005) without detectedVoice is treated as a transient candidate; ordinary speech at the default floor (0.005) still revokes immediately.
        if (rms < 0.0025 || (!detectedVoice && threshold > 0.005)), rms > threshold, rms <= threshold * 1.15 { return true }
        guard quietFrames >= 2 else { return false }
        // Why: one frame below the quiet-room noise floor can still exceed the whisper threshold severalfold.
        if !detectedVoice, rms > threshold, rms <= 0.001 { return true }
        guard let first = frame.firstIndex(where: { abs($0) > threshold }), first > 0,
              let last = frame.lastIndex(where: { abs($0) > threshold }), last < frameLen - 1 else { return false }
        return last - first < Int(rate) * 5 / 1000
    }

    package mutating func observeFrame(onset: Bool, speaking: Bool, possibleEcho: Bool, at sample: Int,
                                       possibleTransient: Bool = false, previewShown: Bool = false, backgroundRMS: Float? = nil) {
        if let start = unverifiedOnset {
            unverifiedOnset = nil
            if speaking { resumeSpeech(at: start) }
        }
        // Why: a whisper threshold crossing inside the same quiet background is not a new syllable.
        let weakBackground = background.map { $0.rms <= 0.001 && $0.quietMs > 0 } ?? false
        let roomNoise = (sileroTail || weakBackground) && backgroundRMS.map { $0 <= 0.001 } == true
        if onset && !roomNoise {
            // Why: a transient invalidates the cut, but need not flash the recording glyph during revalidation.
            recheckingPreview = possibleTransient && previewShown && (heard || (pending && recheckingPreview))
            let requiresFreshRecognition = (possibleEcho && heard) || (possibleTransient && (pending || heard))
            if possibleTransient && requiresFreshRecognition && sileroSilentMs > 0 { quietBeforeTransient = true }
            unverifiedOnset = requiresFreshRecognition ? sample : nil
            resumeSpeech(at: unverifiedOnset == nil ? sample : nil)
        }
        if let rms = backgroundRMS, rms > 0, rms <= 0.01 {
            // Why: below half the default speech floor, room noise can triple while Silero stays quiet.
            if let floor = background,
               max(floor.rms, rms) < 0.0025 || abs(floor.rms - rms) <= floor.rms * 0.15 { return }
            background = (rms, sample, 0)
        } else {
            background = nil
        }
    }

    package mutating func noteSilero(_ p: Float, threshold: Float, energy: Bool, at sample: Int? = nil) {
        if p < 0.1, sileroSawVoice { background?.quietMs += 32 } else { background = nil }
        if p >= threshold {
            // Silero often stays high after the last syllable. Only new speech invalidates a quiet candidate.
            if !sileroSawVoice || energy || sileroSilentMs > 0 || quietBeforeTransient {
                // Why: steady noise can mask the energy onset of a correction.
                resumeSpeech(at: sileroQuiet || quietBeforeTransient ? sample : nil)
                quietBeforeTransient = false
            }
            sileroSawVoice = true
        } else if p < 0.35, sileroSawVoice {
            // Why: a pause before "という" also scored below 0.35 for 96 ms. Require two firmer windows to confirm.
            sileroSilentMs = p < 0.1 ? sileroSilentMs + 32 : 32
            if sileroSilentMs >= 96 { unverifiedOnset = nil }
        }
    }

    package static let maxPendingLimitSamples = Int(rate) * 3

    package func shouldEnd(silent: Bool, atLimit: Bool, sampleCount: Int? = nil) -> Bool {
        if atLimit, pending, let sampleCount, sampleCount - checkedSamples >= Self.maxPendingLimitSamples {
            return true
        }
        return !pending && (atLimit || (silent && match == nil))
    }

    package func shouldPreview(quietFrames: Int) -> Bool {
        (heard && (quietFrames >= 2 || sileroQuiet)) || (recheckingPreview && (unverifiedOnset != nil || pending || heard))
    }

    package func shouldRecheckClosed(_ count: Int, at sampleCount: Int, energySilentFrames: Int) -> Bool {
        // Why: a second pass over the same quiet ending can lose a stop while we wait for a correction.
        !heard || count > Segmenter.stopWindowLimit || sampleCount - checkedSamples > energySilentFrames * frameLen
    }

    package func shouldProbe(sampleCount: Int, energySilentFrames: Int, sileroWasQuiet: Bool,
                             skipping: Bool, fading: Bool = false) -> Bool {
        let quiet = energySilentFrames > 0 || sileroQuiet
        guard !pending, match == nil || !quiet else { return false }
        // HAL can stay high for hundreds of milliseconds. Begin recognition on the first quiet energy frame.
        return energySilentFrames == 1 || (sileroQuiet && !sileroWasQuiet)
            || (sampleCount <= Segmenter.stopWindowLimit && energySilentFrames == 3 && sampleCount - checkedSamples >= 2 * frameLen)
            || ((skipping || quiet || fading) && sampleCount - checkedSamples >= Int(rate) / 10)
    }

    // Why: start recognition one frame earlier only if energy falls across two 10 ms spans
    // and the final 5 ms are quiet at less than a third of the initial RMS.
    package static func mayBeEnding(_ frame: [Float], threshold: Float) -> Bool {
        guard frame.count == frameLen else { return false }
        let n = frameLen / 6
        func power(_ part: ArraySlice<Float>) -> Float {
            part.reduce(0) { $0 + $1 * $1 } / Float(part.count)
        }
        let tail = power(frame.suffix(n))
        guard tail <= threshold * threshold else { return false }
        let first = power(frame.prefix(2 * n))
        let middle = power(frame[(2 * n)..<(4 * n)])
        return first > middle && middle > tail && first > 9 * tail
    }

    // Why: a new syllable in the last milliseconds can be below threshold over the whole frame.
    // Wait just one frame for the usual speech detector to confirm or dismiss it.
    package static func mayBeResuming(_ samples: [Float], threshold: Float) -> Bool {
        samples.count >= 2 * frameLen && samples.suffix(frameLen).contains { abs($0) > threshold }
            && !samples.dropLast(frameLen).suffix(frameLen).contains { abs($0) > threshold }
    }

    package mutating func cut(sampleCount: Int, energySilentFrames: Int, canSend: Bool = false) -> Int? {
        guard unverifiedOnset == nil, let match else { return nil }
        // Why: a partial or missing timestamp may hide a correction after a pause inside the reported stop.
        if canSend, checkedSamples - match.cut < resumedAt {
            let lastVoice = sampleCount - energySilentFrames * frameLen
            guard let tail = match.tail, checkedSamples - tail + frames(ms: 60) * frameLen >= lastVoice else {
                self.match = nil
                return nil
            }
        }
        // Why: a settled word timestamp and Silero silence preceded a correction by 210 ms, including after a long body.
        let pause = Int(rate) / 4
        if canSend || sampleCount > Segmenter.stopWindowLimit, energySilentFrames * frameLen < pause {
            // Why: a steady fan can keep energy above the speech threshold indefinitely.
            guard !canSend, let tail = match.tail, let background, background.quietMs >= 250,
                  sampleCount - max(checkedSamples - tail, background.since) >= pause else { return nil }
        }
        guard match.window, let tail = match.tail else { return match.cut }
        // Why: continue counting observed silence during recognition rather than recognizing the same word again.
        // Why: a release probe may precede the first full quiet frame. A clipped window never probes early.
        let complete = max(0, energySilentFrames - (match.clipped ? 0 : 1))
        let quiet = max(complete * frameLen, sileroSilentMs * Int(rate) / 1000)
        let elapsed = min(max(0, sampleCount - checkedSamples), quiet)
        if match.standalone, energySilentFrames >= 3, sileroQuiet { return match.cut }
        // Why: a word stretched to the edge of a clipped window also matched before a 210 ms continuation.
        let requiredMs = sileroQuiet && !(match.clipped && tail == 0) ? 120 : 250
        return tail + elapsed >= requiredMs * Int(rate) / 1000 ? match.cut : nil
    }
}
