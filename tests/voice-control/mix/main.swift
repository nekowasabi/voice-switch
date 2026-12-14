import AVFoundation
import Foundation

func load(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = file.processingFormat
    precondition(format.sampleRate == rate && format.channelCount == 1 && file.length > 0)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

enum Scene: String, CaseIterable {
    case video, videoVolume, videoSwitch, videoGap, videoMissing
    case near, nearQuiet, overlap, quiet, headphones, volume, deviceSwitch, gap, missing
}

let args = CommandLine.arguments
let playback = try load(args[1] + "/playback.wav")
let voice = try load(args[1] + "/near.wav")
let trial = Int(args[2])! - 1
let delay = [1600, 2800, 800, 3250, 400][trial % 5]
let start = 40 + (trial * 7) % 31
let frames = (max(playback.count + 4800, start * frameLen + voice.count) + frameLen - 1) / frameLen + 12
let config = Config(wakeWords: [], command: "")

// Why: a partial block delays cleaned audio. Measure it independently so a new block size cannot bias the score.
var probe = PlaybackEchoCanceller()
let pulse = [Float](repeating: 0.1, count: frameLen)
guard let lag = probe.process(mic: pulse, ref: pulse).cleaned.firstIndex(where: { $0 != 0 }) else {
    fatalError("Cannot align cleaned audio: empty initial response")
}

func sample(_ signal: [Float], _ index: Int) -> Float {
    signal.indices.contains(index) ? signal[index] : 0
}

for scene in Scene.allCases {
    let videoOnly = scene.rawValue.hasPrefix("video")
    let nearOnly = scene == .near || scene == .nearQuiet
    let unavailable = scene == .missing || scene == .videoMissing
    let switched = scene == .deviceSwitch || scene == .videoSwitch
    let nearScale: Float = scene == .quiet || scene == .nearQuiet ? 0.12 : 0.7
    var canceller = PlaybackEchoCanceller()
    var cleanSpeech = Segmenter(cfg: config), farSpeech = Segmenter(cfg: config), detector = Segmenter(cfg: config)
    var active = 0, suppressed = 0, passed = 0, missing = 0, overlap = 0, doubleTalk = 0
    var expected: [Int] = [], hits: [Int] = []
    var target = [Float](), output = [Float](repeating: 0, count: frames * frameLen)
    var echoPath = [Float]()
    var previousActive = false

    for frame in 0..<frames {
        let offset = frame * frameLen
        let afterSwitch = switched && frame >= frames / 2
        if switched && frame == frames / 2 {
            #if LEGACY_CAPTURE
            canceller.reset()
            #else
            canceller.resetForOutputChange()
            #endif
            previousActive = false
        }
        let pathDelay = afterSwitch ? (delay == 1600 ? 3250 : 1600) : delay
        var gain: Float = nearOnly || scene == .headphones ? 0 : 0.2
        if scene == .volume || scene == .videoVolume {
            gain = (frames / 3 ..< frames * 2 / 3).contains(frame) ? 0.4 : 0.08
        }
        let gap = (scene == .gap || scene == .videoGap) && (frames / 2 ..< frames / 2 + 25).contains(frame)
        if gap || unavailable { missing += 1 }
        let indices = offset ..< offset + frameLen
        let ref = indices.map { nearOnly || gap ? 0 : sample(playback, $0) }
        let near = indices.map { videoOnly ? 0 : sample(voice, $0 - start * frameLen) }
        let echo = indices.map { index -> Float in
            let i = index - pathDelay
            let early = sample(playback, i) + 0.4 * sample(playback, i - 2)
            let late = -0.22 * sample(playback, i - 5) + 0.13 * sample(playback, i - 63)
            return gain * (early + late)
        }
        let speech = near.map { $0 * nearScale }
        let mic = zip(speech, echo).map(+)
        precondition(mic.allSatisfy { abs($0) <= 1 })
        let result = unavailable ? nil : canceller.process(mic: mic, ref: ref)
        let playing = result?.playbackActive == true
        let blocked = result?.playbackSuppressed == true
        #if LEGACY_CAPTURE
        let vad = playing ? result!.vadAudio : mic
        let cleaned = playing ? result!.cleaned : mic
        #else
        let input = result?.speechInput
        let vad = input?.detection ?? mic
        let cleaned = input?.recording ?? mic
        #endif
        precondition(cleaned.count == frameLen && vad.count == frameLen)
        precondition(cleaned.allSatisfy(\.isFinite) && vad.allSatisfy(\.isFinite))
        if nearOnly { precondition(!playing && !blocked && result?.cleaned == mic && result?.vadAudio == mic) }

        // Match MacApp's idle speech gate. HAL, Silero and recognition are outside this measurement.
        _ = detector.push(vad)
        _ = cleanSpeech.push(near)
        _ = farSpeech.push(echo)
        let heard = detector.lastWasSpeech && !blocked
        if playing { active += 1 }
        if blocked { suppressed += 1 }
        if heard { passed += 1 }
        if cleanSpeech.lastWasSpeech {
            expected.append(frame)
            if heard { hits.append(frame) }
            if farSpeech.lastWasSpeech {
                overlap += 1
                if result?.doubleTalk == true { doubleTalk += 1 }
            }
        }

        // Leave lost samples at tap changes as zeros; never trim them out of the denominator.
        let pad = playing ? lag : 0
        for i in (previousActive ? 0 : pad)..<frameLen {
            output[offset + i - pad] = cleaned[i]
        }
        previousActive = playing
        echoPath += echo
        target += speech
    }

    var row: [String: Any] = [
        "variant": args[3], "trial": trial + 1, "scene": scene.rawValue, "delaySamples": delay,
        "startFrame": start, "frames": frames, "cleanLagSamples": lag, "missingRef": missing,
        "playbackActive": active, "suppressed": suppressed, "gateOpen": passed,
        "nearFrames": expected.count, "nearMiss": expected.count - hits.count,
        "overlapFrames": overlap, "doubleTalkHits": doubleTalk
    ]
    var error = 0.0, echoPower = 0.0, videoDot = 0.0
    for i in target.indices {
        let delta = Double(output[i]) - Double(target[i])
        let echo = Double(echoPath[i])
        error += delta * delta
        echoPower += echo * echo
        videoDot += delta * echo
    }
    row["echoEnergy"] = echoPower
    row["errorEnergy"] = error
    if echoPower > 0 {
        row["videoGain"] = videoDot / echoPower
        if error > 0 { row["errorReductionDb"] = 10 * log10(echoPower / error) }
    }
    if videoOnly {
        precondition(echoPower > 0 && expected.isEmpty)
    } else {
        precondition(!expected.isEmpty)
        let first = expected.first!, last = expected.last!
        func projection(_ range: Range<Int>) -> Double {
            var dot = 0.0, power = 0.0
            for i in range {
                dot += Double(output[i]) * Double(target[i])
                power += Double(target[i]) * Double(target[i])
            }
            precondition(power > 0)
            return dot / power
        }
        row["nearGain"] = projection(target.indices)
        row["headGain"] = projection(first * frameLen ..< min(first + 3, frames) * frameLen)
        row["tailGain"] = projection(max(0, last - 2) * frameLen ..< (last + 1) * frameLen)
        row["headMissMs"] = hits.first.map { ($0 - first) * 30 } ?? -1
        row["tailMissMs"] = hits.last.map { (last - $0) * 30 } ?? -1
    }
    let data = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
    print(String(decoding: data, as: UTF8.self))
}
