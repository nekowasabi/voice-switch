import Foundation

let session = UUID()
let quiet = [Float](repeating: 0, count: frameLen)
let end = 200 * frameLen
var initial = Segmenter(cfg: Config(wakeWords: ["音声"], command: "", whisperMode: true))
for _ in 0..<60 { _ = initial.push([Float](repeating: 0.0002, count: frameLen)) }
initial.adaptFloor = false
// Why: Silero keeps speech open a little past the word (Segmenter.sileroSustained). Without it, only the volume decides.
let spoken = [false, true].map { silero in
    var seg = initial
    for _ in 0..<200 { _ = seg.push([Float](repeating: 0.02, count: frameLen), detectedVoice: silero) }
    precondition(seg.isSkipping && (0.00029...0.00031).contains(seg.threshold))
    return (silero: silero, seg: seg)
}

// Why: rolling windows move but each successful recognition names the same absolute word end.
func result(_ word: String, _ frame: Int) -> StopWordMatch {
    let t = 3 - Double(frame * frameLen) / rate
    let tr = Transcript(runs: [("本文", 0, t - 0.6), (word, t - 0.6, t)])
    return StopWordMatch(tr, words: [word], sampleCount: Int(rate) * 3, window: true, clipped: true)!
}

/// nil when the sound came before the stop candidate was shown: outside the property.
func stops(_ word: String, _ sound: [Float], _ at: Int, _ delay: Int, _ start: (silero: Bool, seg: Segmenter)) -> Bool? {
    var seg = start.seg, stop = StopWordCheck(), detected = start.silero, shown = false
    var previous = quiet
    var request: Int?
    stop.noteSilero(0.9, threshold: 0.5, energy: true)
    for i in 1...(at + 9) {
        if i == at, !shown { return nil }
        let f = i == at ? sound : quiet
        let sileroRan = i * frameLen / 512 > (i - 1) * frameLen / 512
        if sileroRan { detected = false }
        let gap = seg.energySilent
        let wasQuiet = stop.sileroQuiet
        let n = end + i * frameLen
        _ = seg.push(f, detectedVoice: detected)
        let onset = seg.lastWasEnergy && gap > 0
        let transient = onset && stop.possibleTransient(f, threshold: seg.threshold, rms: seg.lastRms,
                                                        quietFrames: gap, detectedVoice: detected)
        stop.observeFrame(onset: onset, speaking: seg.lastWasSpeech, possibleEcho: false, at: n - frameLen,
                          possibleTransient: transient, previewShown: stop.shouldPreview(quietFrames: gap),
                          backgroundRMS: seg.lastRms)
        if sileroRan {
            stop.noteSilero(0.02, threshold: 0.5, energy: seg.lastWasEnergy, at: n - frameLen)
        }
        func finished() -> Bool {
            stop.cut(sampleCount: n, energySilentFrames: seg.energySilent) != nil &&
                !StopWordCheck.mayBeResuming(previous + f, threshold: seg.threshold)
        }
        if finished() { return true }
        if stop.shouldProbe(sampleCount: n, energySilentFrames: seg.energySilent,
                            sileroWasQuiet: wasQuiet, skipping: seg.isSkipping) {
            stop.start(at: n)
            request = i
        }
        if let start = request, i == start + (start == 1 ? 1 : delay) {
            stop.receive((session, 1, result(word, start)), session: session, generation: 1)
            request = nil
            if finished() { return true }
        }
        shown = shown || stop.shouldPreview(quietFrames: seg.energySilent)
        previous = f
    }
    return false
}

var failed = false
var checked: [Bool: Int] = [:]
for word in ["ストップ", "ed"] {
    for peak in 0...46 {
        let sound = (0..<frameLen).map { i in
            Float((Double(peak) * sin(2 * Double.pi * Double(i) / 40)).rounded()) / 32768
        }
        var first: String?
        for start in spoken {
            for at in 3...9 {
                for delay in 1...3 {
                    guard let stopped = stops(word, sound, at, delay, start) else { continue }
                    checked[start.silero, default: 0] += 1
                    if !stopped, first == nil {
                        first = "音の開始=\((at - 1) * 30)ms 再認識待ち=\(delay * 30)ms Sileroの維持=\(start.silero)"
                    }
                }
            }
        }
        if let first {
            print("FAIL \(word) peak=\(peak) \(first) → 物音後270msでも停止未確定")
            failed = true
        }
    }
}
if failed { exit(1) }
precondition(checked.count == 2)
print("PASS 全入力で停止確定（Sileroの維持なし \(checked[false]!)、あり \(checked[true]!) 通り）")
