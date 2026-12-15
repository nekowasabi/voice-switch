import Foundation

let config = try JSONDecoder().decode(Config.self, from:Data(#"""
{"wakeWords":["音声入力"],"command":"true","macOS":{"actions":[{"name":"short","wakeWords":["音声"],"command":"true"}]}}
"""#.utf8))

// Apple predicts the whole word before its final syllable. Only the second gap can be a boundary.
@MainActor func trace(_ previous: Transcript, _ final: Transcript, voiced: Int = 4, staleSilence: Bool = false, held: Bool = false, fades: Bool = true, dropout: Bool = false) async -> Int? {
    var seg = Segmenter(cfg: config)
    let words = wakeSets(config)
    for i in 0..<(38 + voiced) {
        let gap = (30...32).contains(i) || i >= 33 + voiced
        var frame = [Float](repeating: gap ? 0 : 0.1, count: frameLen)
        if fades && i == 32 + voiced {
            for n in (frameLen / 2)..<frameLen { frame[n] *= 0.25 }
            if dropout { for n in (frameLen * 5 / 6)..<frameLen { frame[n] = 0 } }
        }
        _ = seg.push(frame, voice: held)
        let released = (staleSilence && i > 10) || (!fades && i >= 34 + voiced)
        seg.noteVoice(released ? 0.02 : 0.98)
        guard let p = await seg.recognizeProbe({ _ in i < 30 ? Transcript(runs: []) : i < 33 ? previous : final }) else { continue }
        if wakeVerdict(p.transcript, sets: words, tailSilentFrames: seg.probeSilentFrames, closed: false) != nil {
            return (i + 1) * 30
        }
    }
    return nil
}

func input(_ end: Double?) -> Transcript {
    Transcript(runs: [("音声入", 0, 0.78), ("力", 0.78, end)])
}
let first = input(0.96)
let short = Transcript(runs: [("音", 0, 0.6), ("声", 0.6, 0.96)])
var failures = 0
func check(_ value: Int?, _ expected: Int?, _ label: String) {
    if value != expected { print("FAIL \(label) got \(String(describing: value)), expected \(String(describing: expected))"); failures += 1 }
}
check(await trace(first, input(1.02)), 1140, "confirmed final syllable")
check(await trace(first, input(1.02), held: true), 1140, "HAL still sees voice after the word")
check(await trace(first, input(1.14), held: true), nil, "a held gap alone must not fire")
check(await trace(first, input(1.02), fades: false), 1260, "a sudden interruption is not the end of the syllable")
check(await trace(first, input(1.02), dropout: true), 1260, "a gap cutting into the last frame is not a natural release")
check(await trace(first, input(1.14)), 1260, "recognizer still follows the buffer end")
check(await trace(first, input(nil)), 1260, "missing word end")
check(await trace(first, input(0.96), voiced: 12), 1500, "the next phrase outlived the prediction")
check(await trace(short, short), 1260, "an ambiguous bare word keeps its guard")
check(await trace(first, Transcript(runs: [("音声認識", 0, 1.02)])), nil, "a revised transcript cannot reuse an old match")
check(await trace(first, input(1.02), staleSilence: true), 1260, "old Silero silence cannot close a new word")
// Silero releases a frame late, just as a clipped syllable resumes.
var resumed = Segmenter(cfg: config)
var firedAt: Int?
for i in 0..<45 {
    let gap = (30...32).contains(i) || (35...36).contains(i) || i >= 40
    _ = resumed.push([Float](repeating: gap ? 0 : 0.1, count: frameLen))
    resumed.noteVoice(i == 37 ? 0.02 : 0.98)
    if let p = await resumed.recognizeProbe({ _ in first }),
       wakeVerdict(p.transcript, sets: wakeSets(config), tailSilentFrames: resumed.probeSilentFrames, closed: false) != nil {
        firedAt = i
        break
    }
}
check(firedAt, 44, "a late Silero release must not close a syllable that resumed")
@MainActor func stopProbes(_ word: String, automatic: Bool = true, resume: Bool = false) async -> Int {
    var cfg = config
    cfg.stopWords = [word]
    var seg = Segmenter(cfg: cfg)
    var calls = 0
    for i in 0..<15 {
        _ = seg.push([Float](repeating: i < 10 ? 0.1 : 0, count: frameLen))
        seg.noteVoice(i < 10 || (resume && i == 12) ? 0.9 : 0.02)
        _ = await seg.recognizeProbe(automatic: automatic) { _ in
            calls += 1
            return Transcript(runs: [(word, 0, 0.3)])
        }
    }
    return calls
}
check(await stopProbes("入力ストップ"), 1, "silence after a stop need not block the automatic recording on a wake probe")
check(await stopProbes("入力ストップ", resume: true), 2, "quiet speech invalidates the bare stop")
check(await stopProbes("入力ストップ", automatic: false), 3, "idle wake checks remain independent")
check(await stopProbes("音声入"), 3, "retry a possible longer wake")
if failures > 0 { exit(1) }
print("PASS fresh, stale, changed, missing and ambiguous wake predictions")
