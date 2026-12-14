import Foundation

let frameSize = 480, frames = 280
let overlap = 100..<180
let samples = 0..<(frameSize * frames)
var seed: UInt32 = 12345
let reference: [Float] = samples.map { i in
    seed = seed &* 1664525 &+ 1013904223
    let noise = Double(Int(seed >> 16) - 32768) / 32768
    let phase = 2 * Double.pi * Double(i) / 16000
    let signal = noise * 0.2 + 0.12 * sin(350 * phase) + 0.08 * sin(920 * phase)
    return Float(signal * (0.7 + 0.3 * sin(2.5 * phase)))
}
let voice: [Float] = samples.map { i in
    let phase = 2 * Double.pi * Double(i) / 16000
    return Float(0.05 * sin(223 * phase) + 0.035 * sin(713 * phase))
}

var failures = 0
func check(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL \(message)"); failures += 1 }
}

func exercise(_ name: String, gain: Float, changedGain: Float? = nil, changedDelay: Int = 1600,
              gap: Range<Int> = 0..<0, speak: Bool = false) {
    var canceller = PlaybackEchoCanceller()
    var passed = [Int](), cleaned = [Float](), vad = [Float]()
    for frame in 0..<frames {
        let middle = overlap.contains(frame)
        let scale = middle ? changedGain ?? gain : gain
        let delay = middle ? changedDelay : 1600
        let start = frame * frameSize
        let range = start..<(start + frameSize)
        let mic: [Float] = range.map { i in
            let j = i - delay
            var echo = j >= 0 ? reference[j] : 0
            if j >= 63 { echo += 0.4 * reference[j - 2] - 0.22 * reference[j - 5] + 0.13 * reference[j - 63] }
            return scale * echo + (speak && middle ? voice[i] : 0)
        }
        let ref = gap.contains(frame) ? [Float](repeating: 0, count: frameSize) : Array(reference[range])
        let result = canceller.process(mic: mic, ref: ref)
        check(result.playbackActive && result.playbackSuppressed != result.doubleTalk, "\(name) inconsistent gate")
        check(result.cleaned.count == frameSize && result.vadAudio.count == frameSize, "\(name) frame length")
        if !result.playbackSuppressed { passed.append(frame) }
        cleaned += result.cleaned
        vad += result.vadAudio
    }
    // The default detector holds for ten 16 ms blocks after speech.
    let allowed = overlap.lowerBound..<(overlap.upperBound + 6)
    let falseOpens = passed.filter { !speak || !allowed.contains($0) }.count
    let hits = passed.filter { overlap.contains($0) }.count
    print("\(name) falseOpens=\(falseOpens) hits=\(speak ? hits : 0)")
    check(falseOpens == 0, "\(name) playback alone opened the gate")
    guard speak else { return }
    check(hits == overlap.count, "\(name) missed near speech")
    // The first 480-sample call returns 256 samples after 224 zeros. VAD adds one 256-sample overlap.
    for frame in [overlap.lowerBound, overlap.upperBound - 1] {
        let start = frame * frameSize
        let range = start..<(start + frameSize)
        let power = range.reduce(0.0) { $0 + Double(voice[$1] * voice[$1]) }
        let retained = range.reduce(0.0) { $0 + Double(voice[$1] * cleaned[$1 + 224]) } / power
        let audible = range.reduce(0.0) { $0 + Double(voice[$1] * vad[$1 + 480]) } / power
        check(retained > 0.8 && audible > 0.6, "\(name) voice at \(frame) cleaned=\(retained) vad=\(audible)")
    }
}

exercise("playback", gain: 0.2)
exercise("gain", gain: 0.08, changedGain: 0.4)
exercise("delay", gain: 0.2, changedDelay: 3250)
exercise("reference gap", gain: 0.2, gap: 100..<103)
exercise("headphones", gain: 0, speak: true)
exercise("overlap", gain: 0.2, speak: true)
exercise("overlap+gain", gain: 0.08, changedGain: 0.4, speak: true)
exercise("overlap+delay", gain: 0.2, changedDelay: 3250, speak: true)
exercise("overlap+gap", gain: 0.2, gap: 100..<103, speak: true)

var canceller = PlaybackEchoCanceller()
let mic = Array(voice.prefix(frameSize))
for ref in [[], [Float](repeating: 0, count: frameSize)] {
    let result = canceller.process(mic: mic, ref: ref)
    check(!result.playbackActive && !result.playbackSuppressed, "no playback")
    check(result.cleaned == mic && result.vadAudio == mic, "near-only passthrough")
}
if failures > 0 { exit(1) }
