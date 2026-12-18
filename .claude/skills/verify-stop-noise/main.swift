import Foundation

let session = UUID()
let quiet = [Float](repeating: 0, count: frameLen)
let end = 200 * frameLen
var initial = Segmenter(cfg: Config(wakeWords: ["音声"], command: "", whisperMode: true))
for _ in 0..<60 { _ = initial.push([Float](repeating: 0.0002, count: frameLen)) }
initial.adaptFloor = false
for _ in 0..<200 { _ = initial.push([Float](repeating: 0.02, count: frameLen)) }
precondition(initial.isSkipping && (0.00029...0.00031).contains(initial.threshold))

// Why: rolling windows move but each successful recognition names the same absolute word end.
func result(_ word: String, _ frame: Int) -> StopWordMatch {
    let t = 3 - Double(frame * frameLen) / rate
    let tr = Transcript(runs: [("本文", 0, t - 0.6), (word, t - 0.6, t)])
    return StopWordMatch(tr, words: [word], sampleCount: Int(rate) * 3, window: true, clipped: true)!
}

func stops(_ word: String, _ sound: [Float], _ at: Int, _ delay: Int) -> Bool {
    var seg = initial, stop = StopWordCheck()
    var previous = quiet
    var request: Int?
    stop.noteSilero(0.9, threshold: 0.5, energy: true)
    for i in 1...(at + 9) {
        let f = i == at ? sound : quiet
        let gap = seg.energySilent
        let wasQuiet = stop.sileroQuiet
        let n = end + i * frameLen
        _ = seg.push(f)
        let onset = seg.lastWasEnergy && gap > 0
        let transient = onset && stop.possibleTransient(f, threshold: seg.threshold, rms: seg.lastRms,
                                                        quietFrames: gap, detectedVoice: false)
        stop.observeFrame(onset: onset, speaking: seg.lastWasSpeech, possibleEcho: false, at: n - frameLen,
                          possibleTransient: transient, previewShown: stop.shouldPreview(quietFrames: gap),
                          backgroundRMS: seg.lastRms)
        if i * frameLen / 512 > (i - 1) * frameLen / 512 {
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
            if start == 1 { precondition(stop.shouldPreview(quietFrames: seg.energySilent)) }
            if finished() { return true }
        }
        previous = f
    }
    return false
}

var failed = false
for word in ["ストップ", "ed"] {
    for peak in 0...46 {
        let sound = (0..<frameLen).map { i in
            Float((Double(peak) * sin(2 * Double.pi * Double(i) / 40)).rounded()) / 32768
        }
        var first: String?
        for at in 3...9 {
            for delay in 1...3 {
                if !stops(word, sound, at, delay), first == nil {
                    first = "音の開始=\((at - 1) * 30)ms 再認識待ち=\(delay * 30)ms"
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
print("PASS 全入力で停止確定")
