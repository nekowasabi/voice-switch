import Foundation

func assert(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func rms(_ xs: [Float]) -> Float {
    guard !xs.isEmpty else { return 0 }
    let s = xs.reduce(0.0) { $0 + Double($1) * Double($1) }
    return Float(sqrt(s / Double(xs.count)))
}

// 1. Silent reference bypass: exact bit-for-bit passthrough
do {
    var aec = PlaybackEchoCanceller()
    let mic = (0..<480).map { Float(sin(Double($0) * 0.1)) * 0.05 }
    let ref = [Float](repeating: 0, count: 480)
    let res = aec.process(mic: mic, ref: ref)
    assert(!res.playbackActive, "silent ref must keep playbackActive=false")
    assert(!res.playbackSuppressed, "silent ref must keep playbackSuppressed=false")
    assert(res.cleaned == mic, "silent ref must pass mic samples unchanged")
    assert(res.vadAudio == mic, "silent ref must pass vadAudio unchanged")
    assert(res.speechInput.detection == mic && res.speechInput.recording == mic, "no playback must preserve speech")
}

// 2. Delayed linear echo (delay ~ 2800 samples, broadband speech-like signal):
//    must converge and achieve >= 12 dB ERLE with playbackSuppressed=true
do {
    var aec = PlaybackEchoCanceller()
    let totalSamples = 16000 * 6
    var ref = [Float](repeating: 0, count: totalSamples)
    var state: UInt32 = 12345
    for i in 0..<totalSamples {
        state = state &* 1664525 &+ 1013904223
        let noise = Float(Int(state >> 16) - 32768) / 32768.0 * 0.15
        let t = Double(i) / 16000.0
        let mod = 0.5 + 0.5 * sin(2.0 * .pi * 2.5 * t)
        ref[i] = Float((Double(noise) + 0.15 * sin(2.0 * .pi * 350.0 * t) + 0.1 * sin(2.0 * .pi * 920.0 * t)) * mod)
    }
    let trueDelay = 2800
    var mic = [Float](repeating: 0, count: totalSamples)
    for i in (trueDelay + 5)..<totalSamples {
        mic[i] = 0.12 * ref[i - trueDelay] + 0.05 * ref[i - trueDelay - 2] - 0.03 * ref[i - trueDelay - 5]
    }

    var micPowSum = 0.0
    var resPowSum = 0.0
    var suppressedFrames = 0
    var measuredFrames = 0
    for idx in 0..<(totalSamples / 480) {
        let s = idx * 480
        let res = aec.process(mic: Array(mic[s..<s+480]), ref: Array(ref[s..<s+480]))
        if res.playbackSuppressed {
            let silence = [Float](repeating: 0, count: 480)
            assert(res.speechInput.detection == silence && res.speechInput.recording == silence,
                   "rejected playback must keep time without reaching any keyword or recording")
        }
        if idx >= 40 { // after initial delay lock & convergence (~1.2s)
            micPowSum += Double(res.micRms) * Double(res.micRms)
            resPowSum += Double(res.residualRms) * Double(res.residualRms)
            if res.playbackSuppressed { suppressedFrames += 1 }
            measuredFrames += 1
        }
    }
    let erle = 10.0 * log10(micPowSum / max(1e-12, resPowSum))
    assert(erle >= 12.0, "expected linear echo ERLE >= 12 dB, got \(erle) dB")
    assert(suppressedFrames >= measuredFrames * 9 / 10, "expected echo-only frames to stay suppressed (\(suppressedFrames)/\(measuredFrames))")
}

// 3. Nonlinear clipped echo: RES vadAudio must be strongly attenuated below mic
do {
    var aec = PlaybackEchoCanceller()
    let totalSamples = 16000 * 4
    var ref = [Float](repeating: 0, count: totalSamples)
    var state: UInt32 = 99991
    for i in 0..<totalSamples {
        state = state &* 1664525 &+ 1013904223
        let noise = Float(Int(state >> 16) - 32768) / 32768.0 * 0.25
        ref[i] = noise + 0.2 * Float(sin(2.0 * .pi * 440.0 * Double(i) / 16000.0))
    }
    let trueDelay = 1600
    var mic = [Float](repeating: 0, count: totalSamples)
    for i in trueDelay..<totalSamples {
        let lin = 0.15 * ref[i - trueDelay]
        // Soft clipping nonlinearity
        mic[i] = tanh(lin * 4.0) * 0.25
    }
    var micPow = 0.0
    var vadPow = 0.0
    for idx in 0..<(totalSamples / 480) {
        let s = idx * 480
        let res = aec.process(mic: Array(mic[s..<s+480]), ref: Array(ref[s..<s+480]))
        if idx >= 35 {
            micPow += Double(res.micRms) * Double(res.micRms)
            let vr = rms(res.vadAudio)
            vadPow += Double(vr) * Double(vr)
        }
    }
    let vadAtten = 10.0 * log10(micPow / max(1e-12, vadPow))
    assert(vadAtten >= 10.0, "expected nonlinear echo vadAudio attenuation >= 10 dB, got \(vadAtten) dB")
}

// 4. Double-talk: near-end speech added over echo must trigger doubleTalk=true and preserve near-end energy
do {
    var aec = PlaybackEchoCanceller()
    let totalSamples = 16000 * 5
    var ref = [Float](repeating: 0, count: totalSamples)
    var state: UInt32 = 424242
    for i in 0..<totalSamples {
        state = state &* 1664525 &+ 1013904223
        ref[i] = Float(Int(state >> 16) - 32768) / 32768.0 * 0.2
    }
    let trueDelay = 1600
    var mic = [Float](repeating: 0, count: totalSamples)
    for i in trueDelay..<totalSamples {
        mic[i] = 0.08 * ref[i - trueDelay]
    }
    // Add strong near-end speech from 2.5s to 4.0s
    let dtStart = Int(2.5 * 16000)
    let dtEnd = Int(4.0 * 16000)
    for i in dtStart..<dtEnd {
        let t = Float(i) / 16000.0
        mic[i] += 0.12 * sin(2.0 * .pi * 220 * t) + 0.08 * sin(2.0 * .pi * 680 * t)
    }
    var dtHits = 0
    var cleanedRmsSum = 0.0
    var dtFrames = 0
    for idx in 0..<(totalSamples / 480) {
        let s = idx * 480
        let res = aec.process(mic: Array(mic[s..<s+480]), ref: Array(ref[s..<s+480]))
        if s >= dtStart && s + 480 <= dtEnd {
            if res.doubleTalk && !res.playbackSuppressed {
                assert(res.speechInput.detection == res.vadAudio && res.speechInput.recording == res.cleaned,
                       "double-talk must keep both processed signals")
                dtHits += 1
            }
            cleanedRmsSum += Double(res.residualRms)
            dtFrames += 1
        }
    }
    let meanCleanedRms = cleanedRmsSum / Double(max(1, dtFrames))
    assert(dtHits >= dtFrames / 2, "expected doubleTalk during near-end speech (\(dtHits)/\(dtFrames))")
    assert(meanCleanedRms >= 0.04, "expected near-end speech preserved in cleaned output, got \(meanCleanedRms)")
}

// 5. Reset clears state cleanly
do {
    var aec = PlaybackEchoCanceller()
    let sig = [Float](repeating: 0.1, count: 480)
    _ = aec.process(mic: sig, ref: sig)
    aec.reset()
    let after = aec.process(mic: sig, ref: [Float](repeating: 0, count: 480))
    assert(!after.playbackActive, "reset must clear playbackActive hangover")
}

print("PlaybackEchoCanceller tests: ok")
