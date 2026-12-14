import Foundation

var failures = 0
func check(_ success: Bool, _ message: String) {
    if !success { failures += 1; print("FAIL \(message)") }
}

let config = try JSONDecoder().decode(Config.self, from: Data(#"""
{"wakeWords":["音声入力"],"command":"true","macOS":{"actions":[{"name":"short","wakeWords":["音声"],"command":"true"}]}}
"""#.utf8))
let sets = wakeSets(config)
func playbackCommands() {
    let sound = [Float](repeating: 0.1, count: frameLen)
    let quiet = [Float](repeating: 0, count: frameLen)
    var segmenter = Segmenter(cfg: config)
    func phrase(_ windows: Set<Int>, playing: Bool, allowed: Bool) {
        var probed = false, closed = false
        for frame in 0..<40 {
            let event = segmenter.push(frame < 30 ? sound : quiet, playback: playing && frame < 30,
                                       detectedVoice: windows.contains(frame))
            if segmenter.probe() != nil { probed = true }
            if case .utterance? = event {
                closed = true
                check(segmenter.commandAllowed == allowed, "whole playback phrase has the same guard as a probe")
            }
        }
        check(closed && probed == allowed, "playback probe with voice scores at \(windows.sorted())")
    }
    phrase([1, 2, 25], playing: true, allowed: false)
    phrase([1, 3, 5], playing: true, allowed: true)
    phrase([], playing: true, allowed: false)
    phrase([], playing: false, allowed: true)
    segmenter.reset()
    _ = segmenter.push(sound, playback: true)
    check(!segmenter.commandAllowed, "a new trigger cannot borrow a previous voice")
}
playbackCommands()

// Detection trails the recording by one filter block. Switching tracks after an inline wake lost 256 samples.
func checkInlineAudio(_ playing: Bool) {
    var cfg = config
    cfg.earlyWakeMs = 30
    let seam = 30 * frameLen
    let markers = [seam - 600, seam - 350, seam + 300]
    var seg = Segmenter(cfg: cfg), echo = PlaybackEchoCanceller()
    var recorded = [Float](), delivered = [Float]()
    var seed: UInt32 = 9876543
    for start in stride(from: 0, to: 39 * frameLen, by: frameLen) {
        let range = start..<(start + frameLen)
        let reference: [Float] = range.map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return playing ? Float(Int(seed >> 16) - 32768) / 327680 : 0
        }
        let voice: [Float] = range.map { i in
            markers.contains(i) ? 0.8 : Float(0.045 * sin(2 * Double.pi * 227 * Double(i) / rate))
        }
        let result = echo.process(mic: voice, ref: reference)
        let audio = result.speechInput
        recorded += audio.recording
        if start < seam {
            _ = seg.push(audio.detection, recording: audio.recording, playback: result.playbackActive, detectedVoice: true)
            if let probe = seg.probe(), start + frameLen == seam { delivered = probe }
        } else {
            delivered += audio.recording
        }
    }
    check(delivered == recorded, "an inline wake must keep the recording timeline on both sides of the boundary")
    check(delivered.filter { $0 > 0.38 }.count == markers.count, "keep every marker across the boundary")
}
checkInlineAudio(false)
checkInlineAudio(true)

var probeConfig = config
probeConfig.earlyWakeMs = 300
probeConfig.prerollMs = 300
var continuous = Segmenter(cfg: probeConfig)
for _ in 0..<12 { _ = continuous.push([Float](repeating: 0, count: frameLen)) }
var probes: [Int] = []
for n in 1...20 {
    _ = continuous.push([Float](repeating: 0.1, count: frameLen))
    if continuous.probe() != nil { probes.append(n) }
}
check(probes == [10, 20], "preroll is not elapsed speech: \(probes)")
check(continuous.audioForNextProbe(continuing: false)?.count == 29 * frameLen, "prime with the buffered speech")
check(continuous.audioForNextProbe(continuing: true)?.count == frameLen, "only feed new audio to a running probe")
continuous.reset()
check(continuous.audioForNextProbe(continuing: true) == nil, "reset discards any active recognition")
for _ in 0..<4 { _ = continuous.push([Float](repeating: 0.1, count: frameLen)) }
check(continuous.audioForNextProbe(continuing: false) == nil, "a short noise does not prepare the recognizer")
for _ in 0..<8 { _ = continuous.push([Float](repeating: 0.1, count: frameLen), playback: true) }
check(continuous.audioForNextProbe(continuing: false) == nil, "do not prepare recognition on unverified playback")
func hasIndependentVoice(_ fresh: Set<Int>) -> Bool {
    var segment = Segmenter(cfg: config)
    for n in 0..<12 {
        _ = segment.push([Float](repeating: 0.1, count: frameLen), playback: true, detectedVoice: true, independent: fresh.contains(n))
    }
    check(segment.commandAllowed, "explicit stop words still use the voice gate")
    check(segment.wakeAllowed == segment.heardIndependent, "a known video voice cannot start or replace a recording")
    return segment.heardIndependent
}
check(!hasIndependentVoice([]), "an echo tail can keep the speech detector active")
check(!hasIndependentVoice([1, 7]), "isolated reflections cannot confirm a local voice")
check(hasIndependentVoice([1, 6]), "two independent frames in 180 ms can confirm the source")

func checkUnverifiedPlayback() {
    var session = MacDictationSession(), segment = Segmenter(cfg: config)
    let old = [Float](repeating: 0.07, count: frameLen), fresh = [Float](repeating: 0.17, count: frameLen)
    for _ in 0..<30 {
        _ = segment.push(old, playback: true, detectedVoice: true)
        session.noteSpeech(energy: true, hal: false, voice: true, rms: 0.07)
        session.appendRecent(old, prerollMs: nil, sourceReady: segment.sourceReady)
        check(!segment.wakeAllowed && !segment.sourceReady, "a 900 ms echo cannot supply an independent voice")
    }
    check(session.recent.count <= 11 * frameLen, "only preroll may be retained before verifying playback")
    session.holdPhraseForVoice()
    session.finishIdlePhrase(sourceReady: segment.sourceReady)
    for _ in 0..<15 { _ = segment.push([Float](repeating: 0, count: frameLen)) }
    for _ in 0..<3 {
        _ = segment.push(fresh, playback: true, detectedVoice: true, independent: true)
        session.noteSpeech(energy: true, hal: false, voice: true, rms: 0.17)
        session.appendRecent(fresh, prerollMs: nil, sourceReady: segment.sourceReady)
    }
    check(segment.wakeAllowed && segment.sourceReady, "the next voice remains available during playback")
    check(session.takeHeldPhrase().isEmpty && session.recent == fresh + fresh + fresh, "the new voice cannot approve the old video")
}
checkUnverifiedPlayback()

func checkTargetPlayback() {
    var seg = Segmenter(cfg: config)
    let sound = [Float](repeating: 0.09, count: frameLen)
    let silence = [Float](repeating: 0, count: frameLen)
    for _ in 0..<9 { _ = seg.push(sound, playback: true, independent: true, referenceAudible: true) }
    _ = seg.push(silence, playback: true)
    var recording = seg.targetPlayback
    seg.reset()
    check(recording == .playing && seg.targetPlayback == .clear, "the address carries playback into this recording only")
    recording.observe(playing: false, audible: false, speaking: false, onset: false)
    check(recording == .playing, "silence at the end of playback permits an already completed command")
    var resumed = recording
    resumed.observe(playing: false, audible: false, speaking: true, onset: false)
    check(resumed == .unverified, "ongoing speech after a reference dropout is unverified")
    recording.observe(playing: true, audible: false, speaking: true, onset: true)
    recording.observe(playing: true, audible: true, speaking: true, onset: true)
    check(recording == .unverified, "restoring playback after a video appended 送信 cannot make the command trustworthy")
    _ = seg.push(sound)
    check(seg.targetPlayback == .clear, "speech without playback remains usable")
    _ = seg.push(sound, playback: true, referenceAudible: true)
    _ = seg.push(silence, playback: true)
    _ = seg.push(sound, playback: true)
    check(seg.targetPlayback == .unverified, "the same check protects a one-breath command")
}
checkTargetPlayback()

// A muted gap in the first syllable can precede the two independent frames. Keep only a short lead for recognition.
for (onset, gap, minimum, keep) in [(7, 1, 300, true), (2, 5, 300, true), (6, 1, 180, false), (10, 1, 900, false)] {
    var cfg = config
    cfg.minSpeechMs = minimum
    var session = MacDictationSession(), segment = Segmenter(cfg: cfg)
    let lead = [Float](repeating: 0.07, count: frameLen), fresh = [Float](repeating: 0.17, count: frameLen)
    for _ in 0..<onset {
        _ = segment.push(lead, playback: true, detectedVoice: true)
        session.appendRecent(lead, prerollMs: nil, sourceReady: false)
    }
    for _ in 0..<gap {
        session.discardUnverifiedPlayback(&segment)
        _ = segment.push([Float](repeating: 0, count: frameLen), playback: true)
    }
    check(session.recent.isEmpty, "no unverified onset in the automatic recording")
    for i in 0..<6 {
        _ = segment.push(fresh, playback: true, detectedVoice: true, independent: true)
        if i == 0 { check(!segment.wakeAllowed, "the lead cannot approve the first independent frame") }
    }
    let probe = segment.audioForNextProbe(continuing: false) ?? []
    check(segment.wakeAllowed && probe.contains(0.07) == keep, "bounded onset of \(onset) frames before \(gap) muted frames")
}

// One muted frame separates a rejected video phrase from the next word, even before the usual hangover.
for gap in [1, 3, 7, 9] {
    var session = MacDictationSession(), segment = Segmenter(cfg: config)
    let old = [Float](repeating: 0.07, count: frameLen), fresh = [Float](repeating: 0.17, count: frameLen)
    for _ in 0..<30 {
        _ = segment.push(old, playback: true, detectedVoice: true)
        session.noteSpeech(energy: true, hal: false, voice: true, rms: 0.07)
        session.appendRecent(old, prerollMs: nil, sourceReady: segment.sourceReady)
    }
    for _ in 0..<gap {
        session.discardUnverifiedPlayback(&segment)
        _ = segment.push([Float](repeating: 0, count: frameLen), playback: true)
    }
    for _ in 0..<8 {
        _ = segment.push(fresh, playback: true, detectedVoice: true, independent: true)
        session.noteSpeech(energy: true, hal: false, voice: true, rms: 0.17)
        session.appendRecent(fresh, prerollMs: nil, sourceReady: segment.sourceReady)
    }
    session.discardUnverifiedPlayback(&segment)
    let probe = segment.audioForNextProbe(continuing: false) ?? []
    check(!probe.contains(0.07) && probe.filter { $0 == 0.17 }.count == 8 * frameLen,
          "muted playback before a new wake must be absent from the probe")
    check(session.recent == [Float](repeating: 0.17, count: 8 * frameLen),
          "a pause after independent speech cannot erase a verified phrase")
}

@MainActor func addressBuffers(_ partial: String, prerollMs: Int = 300) async throws -> [Int] {
    var cfg = try JSONDecoder().decode(Config.self, from: Data(#"""
    {"wakeWords":["開発記録"],"command":"true","earlyWakeMs":300,"dictation":{},
     "macOS":{"actions":[{"name":"chat","wakeWords":["開発用のチャットに"],
      "target":{"bundleID":"org.example.Chat","windowTitle":"開発","fieldIdentifier":"message"}}]}}
    """#.utf8))
    cfg.prerollMs = prerollMs
    var seg = Segmenter(cfg: cfg)
    for _ in 0..<10 { _ = seg.push([Float](repeating: 0.0001, count: frameLen)) }
    var lengths = [Int]()
    for frame in 1...30 {
        _ = seg.push([Float](repeating: 0.1, count: frameLen))
        if let next = await seg.recognizeProbe({ _ in Transcript(runs: [(partial, 0, 0.3)]) }) {
            check(frame == (lengths.count + 1) * 10, "a restored frame must not advance the next probe")
            lengths.append(next.samples.count / frameLen)
        }
    }
    return lengths
}
check(try await addressBuffers("開発用") == [19, 30, 40], "keep the full 300 ms before a field address exactly once")
check(try await addressBuffers("開発") == [19, 29, 39], "a partial shared with a non-target keeps its ordinary cut")
check(try await addressBuffers("開発記録") == [19, 29, 39], "a different wake must not shift")
check(try await addressBuffers("開発用", prerollMs: 0) == [10, 20, 30], "no prefix when preroll is off")
for text in ["「音声入力」", "「音声入力」と書いて", "  「音声入力」の記述"] {
    let phrase = Transcript(runs: [(text, 0, 0.6)])
    check(wakeVerdict(phrase, sets: sets, tailSilentFrames: 6, closed: true) == nil, "quoted wake: \(text)")
}
let quoted = Transcript(runs: [("「", 0, 0), ("音声入力", 0, 0.6), ("」", 0.6, 0.6), ("と書いて", 0.6, 0.9)])
check(wakeVerdict(quoted, sets: sets, tailSilentFrames: 6, closed: true) == nil, "quotation split across runs")
let short = Transcript(runs: [("音声", 0, 0.3)])
let long = Transcript(runs: [("音声入力", 0, 0.6)])
func match(_ tr: Transcript, gap: Int) -> WakeVerdict? {
    wakeVerdict(tr, sets: sets, tailSilentFrames: gap, closed: false)
}
check(match(short, gap: 2) == nil, "a gap inside the longer word must not open the action")
check(match(short, gap: 5)?.action?.name == "short", "a complete prefix word opens its own action")
check(match(long, gap: 1) != nil && match(long, gap: 1)?.action == nil, "the complete long word has its own destination")
let body = Transcript(runs: long.runs + [("本文", 0.6, 0.8)])
check(match(body, gap: 0)?.start?.cutAt == 0.6, "a one-breath body starts at its first syllable")
for phrase in ["の設定を開く", "の使い方", "の精度", "という言葉", "について調べて"] {
    let mention = Transcript(runs: long.runs + [(phrase, 0.6, 1.5)])
    check(match(mention, gap: 5) == nil, "a topic is not a wake: \(phrase)")
    let explicit = Transcript(runs: long.runs + [(phrase, 0.8, 1.5)])
    check(match(explicit, gap: 0)?.start?.cutAt == 0.8, "a pause allows the same words as a body")
}
check(match(Transcript(runs: long.runs + [("のどが痛い", 0.6, 1.2)]), gap: 0)?.start?.rest == "のどが痛い",
      "a word that begins with の is still a body")
check(match(Transcript(runs: long.runs + [("、の設定", 0.6, 1.2)]), gap: 0)?.start?.rest == "の設定",
      "punctuation separates a topic from the wake")
let pause = Transcript(runs: short.runs + [("、", 0.3, 0.35), ("本文", 0.35, 0.6)])
check(match(pause, gap: 0)?.start?.rest == "本文", "a separate comma after a short word marks a body")
let joined = Transcript(runs: [("音声、", 0, 0.3), ("本文", 0.3, 0.6)])
check(match(joined, gap: 0)?.start?.rest == "本文", "a comma attached to the wake word also marks a body")
let missingStart = Transcript(runs: long.runs + [("本文", nil, 0.8)])
check(match(missingStart, gap: 0)?.start?.cutAt == 0.6, "a missing body timestamp must not skip a fixed prefix")
let compound = Transcript(runs: short.runs + [("認識。", 0.3, 0.5)])
check(match(compound, gap: 5) == nil, "punctuation at the end of a compound is not a boundary after the wake word")

var session = MacDictationSession()
for n in 0..<6 { session.noteSpeech(energy: true, hal: n < 3, voice: n >= 3, rms: 0.1) }
check(!session.heardVoice(halRequired: true), "disjoint HAL and Silero detections must not open automatic recording")
for _ in 0..<3 { session.noteSpeech(energy: true, hal: true, voice: true, rms: 0.1) }
check(session.heardVoice(halRequired: true), "90 ms of joint detection is enough")

func startsBody(_ energy: Bool, _ hal: Bool, _ silero: Bool?, chime: Bool) -> Bool {
    MacDictationSession.startsBody(energy: energy, hal: hal, voice: silero, chime: chime)
}
check(!startsBody(false, true, false, chime: false), "the HAL hangover after a bare word is not the body")
check(!startsBody(true, true, false, chime: true), "the confirmation tone alone must not start a body")
check(startsBody(true, false, true, chime: true), "brief speech over the confirmation tone must be retained")
check(startsBody(false, true, nil, chime: false), "without Silero keep the existing HAL fallback")

@MainActor func probeTrace(resume: Bool, heard: Transcript) async -> (calls: Int, verdict: WakeVerdict?) {
    var seg = Segmenter(cfg: config)
    let voiced = [Float](repeating: 0.1, count: frameLen)
    let quiet = [Float](repeating: 0, count: frameLen)
    let gap = Array(repeating: quiet, count: 5)
    let input = Array(repeating: voiced, count: 10) + (resume ? [quiet, quiet, voiced] : []) + gap
    var calls = 0
    for (index, frame) in input.enumerated() {
        _ = seg.push(frame)
        guard let probe = await seg.recognizeProbe({ _ in
            calls += 1
            return calls == 1 ? heard : resume ? long : short
        }) else { continue }
        if let result = match(probe.transcript, gap: seg.probeSilentFrames) {
            check(index == 14, "a partial or interrupted word must not fire early")
            return (calls, result)
        }
    }
    return (calls, nil)
}
let bare = await probeTrace(resume: false, heard: short)
check(bare.calls == 1 && bare.verdict?.action?.name == "short", "continuous silence reuses one recognition of the bare prefix")
let resumed = await probeTrace(resume: true, heard: short)
check(resumed.calls == 2 && resumed.verdict != nil && resumed.verdict?.action == nil, "new sound discards the pending prefix")
let retry = await probeTrace(resume: false, heard: Transcript(runs: []))
check(retry.calls == 2 && retry.verdict?.action?.name == "short", "an empty first probe must be retried")
// A synthetic 音声入力 has a 90 ms energy gap before its final syllable. Silero still hears voice.
@MainActor func longWordTrace(release: Int) async {
    var seg = Segmenter(cfg: config)
    var calls = 0
    for index in 0..<22 {
        let gap = (10...12).contains(index) || index >= 17
        _ = seg.push([Float](repeating: gap ? 0 : 0.1, count: frameLen))
        seg.noteVoice(index < release ? 0.95 : 0.05)
        guard let probe = await seg.recognizeProbe({ _ in calls += 1; return long }),
              match(probe.transcript, gap: seg.probeSilentFrames) != nil else { continue }
        check(index == min(21, release), "the wake word's last syllable must not be passed to dictation")
        check(calls == 2, "speech discards the first candidate and continuous silence reuses the second")
        return
    }
    check(false, "a complete word must eventually open dictation")
}
await longWordTrace(release: 19)
await longWordTrace(release: 30)
// Silero catches a quiet syllable that never crossed the energy threshold.
var rebound = Segmenter(cfg: config)
var firedAt: Int?
for index in 0..<18 {
    _ = rebound.push([Float](repeating: index < 10 ? 0.1 : 0, count: frameLen))
    rebound.noteVoice(index < 10 || index == 12 ? 0.9 : 0.1)
    if let probe = await rebound.recognizeProbe({ _ in short }),
       match(probe.transcript, gap: rebound.probeSilentFrames) != nil {
        firedAt = index
        break
    }
}
check(firedAt == 17, "a soft syllable must restart the silence required by the short word")
if failures > 0 { exit(1) }
print("PASS wake word, one-breath body, automatic start")
