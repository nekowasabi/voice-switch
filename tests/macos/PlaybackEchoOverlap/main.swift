import Foundation

let size = 480, warmup = 90, frames = 180
var seed: UInt32 = 9834
let reference: [Float] = (0..<(size * frames)).map { i in
    seed = seed &* 1664525 &+ 1013904223
    let phase = 2 * Double.pi * Double(i) / 16000
    let noise = Double(Int(seed >> 16) - 32768) / 32768
    let signal = 0.12 * noise + 0.08 * sin(310 * phase) + 0.07 * sin(950 * phase)
    return Float(signal * (0.7 + 0.3 * sin(3 * phase)))
}
let voice: [Float] = reference.indices.map { i in
    let phase = 2 * Double.pi * Double(i) / 16000
    return Float(0.048 * sin(239 * phase) + 0.032 * sin(677 * phase))
}

func echo(_ i: Int) -> Float {
    guard i >= 43 else { return 0 }
    return reference[i] + 0.35 * reference[i - 3] - 0.18 * reference[i - 7] + 0.11 * reference[i - 43]
}

var primed = PlaybackEchoCanceller()
for frame in 0..<warmup {
    let range = frame * size..<(frame + 1) * size
    let result = primed.process(mic: range.map { 0.08 * echo($0 - 1379) }, ref: Array(reference[range]))
    precondition(result.playbackSuppressed)
}

// A local vowel can resemble a different part of the reference for one frame.
var mixed = primed
for frame in warmup..<(warmup + 3) {
    let range = frame * size..<(frame + 1) * size
    let local = range.map { frame < warmup + 2 ? voice[$0] : 0 }
    let other = range.map { frame > warmup ? 0.5 * reference[$0 - 3500] : 0 }
    let mic = range.enumerated().map { n, i in 0.08 * echo(i - 1379) + local[n] + other[n] }
    _ = mixed.process(mic: mic, ref: Array(reference[range]))
    precondition(mixed.independent == (frame < warmup + 2), "preserve local voice, not the new echo path alone")
}

// A device switch may leave the old output in flight. A full reset must forget it.
let silent = [Float](repeating: 0, count: size)
let tail = (0..<size).map { 0.2 * echo(warmup * size + $0 - 3011) }

// A missing tap must not turn an uninterrupted echo into a fresh voice after the filter's 300 ms tail.
var gap = primed
var leaked = 0
for k in 0..<25 {
    let start = (warmup + k) * size
    let far = (start..<start+size).map { 0.08 * echo($0 - 1379) }
    let frame = gap.process(mic: far, ref: silent)
    if frame.speechInput.recording != silent || frame.speechInput.detection != silent { leaked += 1 }
}
print("reference gap: \(leaked) frames escaped")
precondition(leaked == 0, "same echo after losing the reference")
var louder = gap
let foreground = Array(voice.prefix(size))
precondition(louder.process(mic: foreground, ref: silent).speechInput.recording == foreground)
for _ in 0..<10 { _ = gap.process(mic: silent, ref: silent) }
let soft = foreground.map { $0 * 0.12 }
precondition(gap.process(mic: soft, ref: silent).speechInput.recording == soft)

let continuing = [Float](repeating: 0.006, count: size)
// A tap first pads a missing callback with zeros. A new double-talk estimate
// during that interval must not forget the matching level of the previous echo.
var padded = primed
for _ in 0..<24 {
    precondition(padded.process(mic: continuing, ref: silent).playbackSuppressed, "an inaudible reference lost its echo guard")
}
precondition(!padded.process(mic: continuing, ref: [], voice: true).playbackSuppressed)

// A quiet, varying near voice arrives during the last 86 ms of real delayed playback.
var quietStart = primed
for frame in warmup..<(warmup + 24) {
    let range = frame * size..<(frame + 1) * size
    let mic = range.map { 0.08 * echo($0 - 1379) + 0.22 * voice[$0] }
    precondition(!quietStart.process(mic: mic, ref: silent).playbackSuppressed,
                 "a stalled reference must not erase the first word")
    precondition(!quietStart.independent, "audio without a live reference is not proof of a new local speaker")
}

// Playback resumes after the level guard expires. Only the learned acoustic paths still distinguish it.
for delay in [280, 451, 738, 1019, 1296] {
    func room(_ i: Int) -> Float { 0.13 * echo(i - 1629) + 0.071 * echo(i - 1629 - delay) }
    var echoOnly = PlaybackEchoCanceller()
    for frame in 0..<warmup {
        let range = frame * size..<(frame + 1) * size
        _ = echoOnly.process(mic: range.map(room), ref: Array(reference[range]))
    }
    for _ in 0..<14 { _ = echoOnly.process(mic: silent, ref: silent) }
    var local = echoOnly, hardware = echoOnly, changed = echoOnly, expired = echoOnly
    changed.resetForOutputChange()
    for _ in 0..<50 { _ = expired.process(mic: silent, ref: silent) }
    var muted = 0
    for frame in (warmup + 14)..<(warmup + 34) {
        let range = frame * size..<(frame + 1) * size
        let returned = range.map(room)
        if echoOnly.process(mic: returned, ref: silent).playbackSuppressed { muted += 1 }
        precondition(!local.process(mic: Array(voice[range]), ref: silent).playbackSuppressed, "a periodic voice is not an echo")
        precondition(!hardware.process(mic: returned, ref: silent, voice: true).playbackSuppressed)
        precondition(!changed.process(mic: returned, ref: silent).playbackSuppressed)
        precondition(!expired.process(mic: returned, ref: silent).playbackSuppressed)
    }
    precondition(muted >= 14, "two 90 ms windows must suffice to identify the returning reflection")
}

for burst in 1...2 {
    var restarting = primed
    restarting.resetForOutputChange()
    for frame in 0..<20 {
        let start = (warmup + frame) * size
        let ref = Array(reference[start..<(start + size)])
        let source = frame < burst ? continuing : ref.map { $0 * 0.08 }
        let result = restarting.process(mic: source, ref: ref)
        let release = burst == 1 ? 3 : 8
        if frame >= release { precondition(result.playbackSuppressed, "a new device prolonged the old echo") }
    }
}
var missing = primed
missing.resetForMissingReference()
var hardwareVoice = missing
let sequence = (0...50).map { _ -> String in
    let output = missing.process(mic: continuing, ref: [])
    return output.speechInput.detection == silent && output.speechInput.recording == silent ? "1" : "0"
}.joined()
precondition(sequence == String(repeating: "1", count: 50) + "0", "lost reference is bounded to 1.5 seconds")
print("A2", sequence)
precondition(hardwareVoice.process(mic: continuing, ref: [], voice: true).speechInput.recording == continuing)
precondition(hardwareVoice.process(mic: continuing, ref: []).speechInput.recording == continuing)
missing = primed
missing.reset()
precondition(missing.process(mic: continuing, ref: []).speechInput.recording == continuing)

var switched = primed
switched.resetForOutputChange()
var independent = switched
let near = Array(voice.prefix(size))
let local = independent.process(mic: near, ref: silent)
let kept = local.speechInput
precondition(kept.recording == near && kept.detection == near)
let remote = switched.process(mic: tail, ref: silent)
let muted = remote.speechInput
precondition(muted.recording == silent && muted.detection == silent)
for (source, frame) in [("owner", local), ("video", remote)] {
    let signal = !frame.playbackActive ? "quiet" : frame.doubleTalk ? "double" : "echo"
    print("A1", source, signal, frame.playbackSuppressed, frame.speechInput.detection == silent ? "silence" : "raw",
          frame.speechInput.recording == silent ? "silence" : "raw")
}
switched.reset()
precondition(switched.process(mic: tail, ref: silent).speechInput.recording == tail)

// A click has just one nonzero reference sample. It must not mute a whole frame of speech.
var clicks = primed
var pulse = silent, reflected = silent
pulse[0] = 0.18
reflected[1379 % size] = 0.08 * pulse[0]
for _ in 0..<10 { _ = clicks.process(mic: reflected, ref: pulse) }
precondition(!clicks.process(mic: zip(near, reflected).map(+), ref: pulse).playbackSuppressed)

// Measure both voices separately when speech starts during a volume change.
for gain: Float in [0.2, 0.4] {
    var canceller = primed
    var recorded = [Float](), target = [Float](), playback = [Float]()
    var heard = 0
    for frame in warmup..<frames {
        let range = frame * size..<(frame + 1) * size
        let far = range.map { gain * echo($0 - 1379) }
        let speech = range.map { voice[$0] * gain }
        let mic = zip(speech, far).map(+)
        let input = canceller.process(mic: mic, ref: Array(reference[range])).speechInput
        if PlaybackEchoCanceller.rms(input.detection) >= 0.005 { heard += 1 }
        recorded += input.recording
        target += speech
        playback += far
    }
    // The 480-sample frame and 256-sample block leave 224 samples queued.
    var echoDot = 0.0, echoPower = 0.0, voiceDot = 0.0, voicePower = 0.0
    for i in 0..<(target.count - 224) {
        let y = Double(recorded[i + 224]), x = Double(target[i]), r = Double(playback[i])
        echoDot += (y - x) * r
        echoPower += r * r
        voiceDot += y * x
        voicePower += x * x
    }
    print("gain=\(gain) heard=\(heard) near=\(voiceDot / voicePower) playback=\(echoDot / echoPower)")
    precondition(heard >= 60 && voiceDot / voicePower > 0.80)
    precondition(abs(echoDot / echoPower) < 0.10)
}
