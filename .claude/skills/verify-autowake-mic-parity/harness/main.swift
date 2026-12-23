import Foundation

// Exercises real Segmenter, StopWordCheck, NoWakePolicy, TranscriptStopWordDetector,
// LatestRecognition, and WakeMerge code under a clean high-SNR mic (--baseline)
// and the measured low-SNR noisy mic (--noisy-mic).

private func makeTone(rms: Float, durationMs: Int, freq: Float = 220) -> [Float] {
    let count = Int(rate) * durationMs / 1000
    let amp = rms * Float(2.0).squareRoot()
    return (0 ..< count).map { i in
        amp * sin(2 * .pi * freq * Float(i) / Float(rate))
    }
}

private func makeNoise(rms: Float, durationMs: Int) -> [Float] {
    let count = Int(rate) * durationMs / 1000
    return (0 ..< count).map { i in (i & 1) == 0 ? rms : -rms }
}

private func pushFrames(_ seg: inout Segmenter, _ samples: [Float], voice: Bool = false, detectedVoice: Bool = false) -> (sawSpeech: Bool, maxSilentFrames: Int, sawUtterance: Bool) {
    var sawSpeech = false
    var maxSilent = 0
    var curSilent = 0
    var sawUtterance = false
    for start in stride(from: 0, to: samples.count - frameLen + 1, by: frameLen) {
        let frame = Array(samples[start ..< (start + frameLen)])
        if let event = seg.push(frame, voice: voice, detectedVoice: detectedVoice) {
            if case .utterance = event { sawUtterance = true }
        }
        if seg.lastWasSpeech {
            sawSpeech = true
            curSilent = 0
        } else {
            curSilent += 1
            maxSilent = max(maxSilent, curSilent)
        }
    }
    return (sawSpeech, maxSilent, sawUtterance)
}

private func makeConfig() -> Config {
    Config(
        wakeWords: ["音声入力"],
        locale: "ja_JP",
        command: "open -g superwhisper://record",
        maxSeconds: 2.5,
        hangoverMs: 300,
        prerollMs: 300,
        minSpeechMs: 300,
        vadRatio: 3.0,
        vadMinRMS: 0.005,
        whisperMode: true,
        stopWords: ["ed", "入力ストップ", "ストップ"]
    )
}

private struct Profile {
    let name: String
    let roomNoiseRMS: Float
    let bodyRMS: Float
    let stopRMS: Float
    let floorSampleRMS: Float
    let transientRMS: Float
    let lowLevelSpeechRMS: Float
    let mergeTranscript: String
}

private let baselineProfile = Profile(
    name: "baseline",
    roomNoiseRMS: 0.001,
    bodyRMS: 0.012,
    stopRMS: 0.012,
    floorSampleRMS: 0.001,
    transientRMS: 0.0008,
    lowLevelSpeechRMS: 0.020,
    mergeTranscript: "今日はどちらへお伺いですか。"
)

private let noisyProfile = Profile(
    name: "noisy-mic",
    roomNoiseRMS: 0.0067,
    bodyRMS: 0.009,
    stopRMS: 0.007,
    floorSampleRMS: 0.0067,
    transientRMS: 0.0065,
    lowLevelSpeechRMS: 0.006,
    mergeTranscript: "今日は。ちらへお伺いですか。"
)

private func runProfile(_ p: Profile) -> Bool {
    var failed = false
    func report(_ id: String, _ ok: Bool, _ detail: String) {
        print("\(ok ? "PASS" : "FAIL") [\(p.name)] \(id): \(detail)")
        if !ok { failed = true }
    }

    let cfg = makeConfig()

    // V1: No early silence cutoff during continuous speech after floor settles.
    do {
        var seg = Segmenter(cfg: cfg)
        seg.adaptFloor = true
        _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
        if p.floorSampleRMS > 0.005 { seg.rebaseFloor() }
        seg.adaptFloor = false
        let res = pushFrames(&seg, makeTone(rms: p.bodyRMS, durationMs: 3000), detectedVoice: true)
        let maxSilentMs = res.maxSilentFrames * frameLen * 1000 / Int(rate)
        report("V1", maxSilentMs < 2500, "threshold=\(String(format: "%.4f", seg.threshold)) maxSilentMs=\(maxSilentMs)")
    }

    // V2: Trailing stop word after a pause is detected as speech and closes an utterance.
    do {
        var seg = Segmenter(cfg: cfg)
        seg.adaptFloor = true
        _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
        if p.floorSampleRMS > 0.005 { seg.rebaseFloor() }
        seg.adaptFloor = false
        _ = pushFrames(&seg, makeTone(rms: p.bodyRMS, durationMs: 1200), detectedVoice: true)
        _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 800), detectedVoice: false)
        let stopRes = pushFrames(&seg, makeTone(rms: p.stopRMS, durationMs: 500), detectedVoice: true)
        let tailRes = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 600), detectedVoice: false)
        let ok = stopRes.sawSpeech && tailRes.sawUtterance
        report("V2", ok, "threshold=\(String(format: "%.4f", seg.threshold)) sawStopSpeech=\(stopRes.sawSpeech) sawUtterance=\(tailRes.sawUtterance)")
    }

    // V3: Background noise blip after a stop match must not discard the re-recognized stop via resumedAt.
    do {
        let session = UUID()
        let generation = 1
        let sampleBase = Int(rate) * 4
        let windowLen = Int(rate) * 3
        var check = StopWordCheck()
        check.noteSilero(0.9, threshold: 0.5, energy: true, at: sampleBase - 4800)
        for _ in 0 ..< 4 { check.noteSilero(0.02, threshold: 0.5, energy: false, at: nil) }
        let transcript = Transcript(runs: [
            ("あ", 1.0, 1.4), ("ス", 2.0, 2.3), ("ト", 2.3, 2.6), ("ッ", 2.6, 2.8), ("プ", 2.8, 2.91),
        ])
        let match = StopWordMatch(transcript, words: ["ストップ"], sampleCount: windowLen, window: true, clipped: true)
        check.start(at: sampleBase)
        check.receive((session, generation, match), session: session, generation: generation)

        let noiseFrame = makeNoise(rms: p.transientRMS, durationMs: 30)
        let threshold: Float = p.transientRMS * 0.9
        let transient = check.possibleTransient(noiseFrame, threshold: threshold, rms: p.transientRMS, quietFrames: 3, detectedVoice: false)
        check.observeFrame(onset: true, speaking: true, possibleEcho: false, at: sampleBase + frameLen,
                           possibleTransient: transient, previewShown: true, backgroundRMS: p.transientRMS)
        check.observeFrame(onset: false, speaking: false, possibleEcho: false, at: sampleBase + 2 * frameLen,
                           possibleTransient: false, previewShown: true, backgroundRMS: nil)

        let recheckAt = sampleBase + 3 * frameLen
        check.start(at: recheckAt)
        check.receive((session, generation, match), session: session, generation: generation)
        let cut = check.cut(sampleCount: recheckAt + Int(rate) * 300 / 1000, energySilentFrames: 10, canSend: false)
        report("V3", cut != nil, "transient=\(transient) transientRMS=\(String(format: "%.4f", p.transientRMS)) cut=\(cut.map(String.init) ?? "nil")")
    }

    // V4: Low-level real speech is not falsely dropped by minHandoffMs or whisperSamples trim.
    do {
        var seg = Segmenter(cfg: cfg)
        seg.adaptFloor = true
        _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
        if p.floorSampleRMS > 0.005 { seg.rebaseFloor() }
        let speech = makeTone(rms: p.lowLevelSpeechRMS, durationMs: 1500)
        let active = NoWakePolicy.activeSampleCount(speech, noiseFloor: seg.noiseFloor)
        let belowMin = NoWakePolicy.belowMinHandoff(sampleCount: active, rate: rate, options: NoWakeWordConfig(autoIdle: true))
        let whisperRms = seg.whisperRMS ?? 0.0002
        let kept = NoWakePolicy.whisperSamples(speech, rms: whisperRms, padded: true)
        report("V4", !belowMin && !kept.isEmpty, "activeSamples=\(active) belowMinHandoff=\(belowMin) whisperKept=\(kept.count) whisperRms=\(String(format: "%.4f", whisperRms))")
    }

    // V5: WakeMerge exact full-string equality (1-char drop overlap, numeric guard, intentional repetition).
    do {
        let prefix = "こんにちは。今日はどちらへお伺い。"
        let full = "こんにちは。今日はどちらへお伺いですか。"
        let merged = WakeMerge.merge(prefix: prefix, transcript: p.mergeTranscript)
        let retried = WakeMerge.retry(prefix: prefix, transcript: p.mergeTranscript, full: full)
        let numPrefix = "会議は10時から"
        let numTranscript = "は20時からです"
        let numMerged = WakeMerge.merge(prefix: numPrefix, transcript: numTranscript)
        let numOk = numMerged.contains("10") && numMerged.contains("20")
        let repPrefix = "はい、はい。"
        let repTranscript = "はい、はい、承知しました。"
        let repMerged = WakeMerge.merge(prefix: repPrefix, transcript: repTranscript)
        let repOk = repMerged == repTranscript
        let ok = merged == full && retried == full && numOk && repOk
        report("V5", ok, "mergeOk=\(merged == full) retryOk=\(retried == full) numOk=\(numOk) repOk=\(repOk) merged=\(merged)")
    }

    // V6: Safety guards (210 ms correction pause, quote & 90 ms zero-duration tail, steady fan, stale result discard).
    do {
        let session = UUID()
        let n = Int(rate) * 4
        let body = Transcript(runs: [("本文", 0.0, 0.5), ("入力ストップ", 0.5, 1.0)])
        // V6a: 210 ms spoken correction pause guard on long (>3 s) recording.
        var corr = StopWordCheck()
        corr.noteSilero(0.9, threshold: 0.5, energy: true)
        for _ in 0 ..< 6 { corr.noteSilero(0.02, threshold: 0.5, energy: false) }
        corr.start(at: n)
        corr.receive((session, 1, StopWordMatch(body, words: ["入力ストップ"], sampleCount: n, window: true, clipped: true)),
                     session: session, generation: 1)
        let wait7 = corr.cut(sampleCount: n + 7 * frameLen, energySilentFrames: 7)
        let wait9 = corr.cut(sampleCount: n + 9 * frameLen, energySilentFrames: 9)
        corr.resumeSpeech(at: n + 7 * frameLen)
        let afterCorr = corr.cut(sampleCount: n + 9 * frameLen, energySilentFrames: 9)
        let ok6a = wait7 == nil && wait9 != nil && afterCorr == nil

        // V6b: Quote protection & 90 ms zero-duration final syllable guard.
        let quoted1 = Transcript(runs: [("「", 0.0, 0.2), ("ストップ", 0.2, 0.7)])
        let quoted2 = Transcript(runs: [("例は「", 0.0, 0.4), ("ストップ", 0.4, 0.9)])
        let zeroDur = Transcript(runs: [("はい", 0.0, 0.4), ("ストッ", 0.4, 0.8), ("プ", 0.8, 0.8)])
        let q1 = TranscriptStopWordDetector.detect(transcript: quoted1, words: ["ストップ"], sampleCount: 16000, window: true, clipped: false)
        let q2 = TranscriptStopWordDetector.detect(transcript: quoted2, words: ["ストップ"], sampleCount: 16000, window: true, clipped: false)
        let zd60 = TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 13760, window: true, clipped: false, allowZeroDurationTail: false)
        let zd90 = TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 14720, window: true, clipped: false, allowZeroDurationTail: false)
        let ok6b = q1 == nil && q2 == nil && zd60 == nil && zd90?.word == "ストップ"

        // V6c: Steady fan (energySilentFrames = 0) allows Silero-quiet stop, but rejects a new Silero voice over the fan.
        var fan = StopWordCheck()
        fan.noteSilero(0.9, threshold: 0.5, energy: true)
        for i in 0 ..< 15 {
            let sample = n + i * frameLen
            fan.observeFrame(onset: false, speaking: true, possibleEcho: false, at: sample, backgroundRMS: 0.006)
            if i != 0 && i != 12 {
                fan.noteSilero(i == 4 || i == 5 ? 0.9 : 0.02, threshold: 0.5, energy: true, at: sample)
            }
        }
        let fanEnd = n + 15 * frameLen
        let fanStop = Transcript(runs: [("本文", 0.0, 0.5), ("ストップ", 0.5, 0.8)])
        fan.start(at: fanEnd)
        fan.receive((session, 1, StopWordMatch(fanStop, words: ["ストップ"], sampleCount: 16000, window: true, clipped: true)),
                    session: session, generation: 1)
        // tail = 200 ms ends before the fan Silero voice at sample n + 4 * frameLen.
        let fanCutReject = fan.cut(sampleCount: fanEnd, energySilentFrames: 0)
        // Later stop covers the correction voice and finishes after >= 250 ms quiet.
        let fanStopLate = Transcript(runs: [("本文", 0.0, 0.5), ("ストップ", 0.5, 2.73)])
        let fanWindow = Int(rate) * 3
        fan.start(at: fanEnd)
        fan.receive((session, 1, StopWordMatch(fanStopLate, words: ["ストップ"], sampleCount: fanWindow, window: true, clipped: true)),
                    session: session, generation: 1)
        let fanCutAccept = fan.cut(sampleCount: fanEnd, energySilentFrames: 0)
        let ok6c = fanCutReject == nil && fanCutAccept != nil

        // V6d: Stale session/generation and superseded LatestRecognition results are discarded.
        var stale = StopWordCheck()
        stale.start(at: n)
        let m = StopWordMatch(body, words: ["入力ストップ"], sampleCount: n, window: true, clipped: false)
        stale.receive((UUID(), 1, m), session: session, generation: 1)
        stale.receive((session, 2, m), session: session, generation: 1)
        let slot = LatestRecognition<Int>()
        slot.submit { try? await Task.sleep(nanoseconds: 50_000_000); return 1 }
        slot.submit { return 2 }
        Thread.sleep(forTimeInterval: 0.1)
        let staleSeq = slot.take(sequence: 1)
        let freshSeq = slot.take(sequence: 2)
        let ok6d = stale.pending && !stale.heard && staleSeq == nil && freshSeq == 2

        report("V6", ok6a && ok6b && ok6c && ok6d, "corr=\(ok6a) quoteZeroDur=\(ok6b) fan=\(ok6c) staleDiscard=\(ok6d)")
    }

    if p.name == "noisy-mic" {
        // V7: Unemphasized 210 ms stop word right after a closed utterance (ring has only 1 frame) must emit Event.utterance.
        do {
            var seg = Segmenter(cfg: cfg)
            seg.adaptFloor = true
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
            seg.rebaseFloor()
            seg.adaptFloor = false
            // Close the skipping noise cleanly so seg.isSkipping == false.
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 600), detectedVoice: false)
            // Close a prior utterance (10 hangover frames) + 1 gap frame (330 ms total), matching 47bd6ad8 before "ストップ".
            _ = pushFrames(&seg, makeTone(rms: p.bodyRMS, durationMs: 900), detectedVoice: true)
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 330), detectedVoice: false)
            // Feed a 210 ms (7-frame) low-level stop word followed by 600 ms silence.
            let stopRes = pushFrames(&seg, makeTone(rms: p.stopRMS, durationMs: 210), detectedVoice: true)
            let tailRes = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 600), detectedVoice: false)
            report("V7", stopRes.sawSpeech && tailRes.sawUtterance,
                   "threshold=\(String(format: "%.4f", seg.threshold)) sawStopSpeech=\(stopRes.sawSpeech) sawShortUtterance=\(tailRes.sawUtterance)")
        }

        // V8: Continuous speech below high threshold must not trigger mid-speech StopWordCheck.shouldProbe.
        do {
            var seg = Segmenter(cfg: cfg)
            seg.adaptFloor = true
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
            seg.rebaseFloor()
            seg.adaptFloor = false
            // Close the skipping noise cleanly so seg.isSkipping == false.
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 600), detectedVoice: false)
            let check = StopWordCheck()
            let speech = makeTone(rms: p.bodyRMS, durationMs: 900)
            var midSpeechProbes = 0
            var sampleCount = 0
            for start in stride(from: 0, to: speech.count - frameLen + 1, by: frameLen) {
                let frame = Array(speech[start ..< (start + frameLen)])
                _ = seg.push(frame, detectedVoice: true)
                sampleCount += frameLen
                if seg.lastWasSpeech && !seg.isSkipping &&
                    check.shouldProbe(sampleCount: sampleCount, energySilentFrames: seg.energySilent, sileroWasQuiet: false, skipping: seg.isSkipping) {
                    midSpeechProbes += 1
                }
            }
            report("V8", midSpeechProbes == 0,
                   "threshold=\(String(format: "%.4f", seg.threshold)) energySilentMs=\(seg.energySilent * 30) midSpeechProbes=\(midSpeechProbes)")
        }

        // V9: Silero tail flutter must not bypass sileroTail protection and reject the stop via resumedAt.
        do {
            var seg = Segmenter(cfg: cfg)
            seg.adaptFloor = true
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
            seg.rebaseFloor()
            seg.adaptFloor = false

            let session = UUID()
            let windowLen = Int(rate) * 3
            let endSample = Int(rate) * 4 + Int(rate) * 50 / 1000 // 4050 ms
            var check = StopWordCheck()
            check.noteSilero(0.9, threshold: 0.5, energy: true, at: endSample - 3200)
            let stopTr = Transcript(runs: [("あ", 0.5, 1.0), ("ス", 2.0, 2.3), ("ト", 2.3, 2.6), ("ッ", 2.6, 2.8), ("プ", 2.8, 3.0)])
            let match = StopWordMatch(stopTr, words: ["ストップ"], sampleCount: windowLen, window: true, clipped: true)
            check.start(at: endSample)
            check.receive((session, 1, match), session: session, generation: 1)

            // Frame 1: quiet dip (Silero 0.42, low RMS) -> seg.lastWasSpeech false, silentFrames = 1.
            let dipFrame = makeNoise(rms: 0.0015, durationMs: 30)
            var energyWasQuiet = seg.energySilent > 0
            _ = seg.push(dipFrame, detectedVoice: false)
            var silentFrames = seg.lastWasSpeech ? 0 : 1
            check.noteSilero(0.42, threshold: 0.5, energy: seg.lastWasEnergy, at: endSample + frameLen)

            // Frame 2: Silero tail flutter (0.53, low RMS) -> MacApp onset fires on (speaking && silentFrames > 0).
            let flutterFrame = makeNoise(rms: 0.0016, durationMs: 30)
            energyWasQuiet = seg.energySilent > 0
            _ = seg.push(flutterFrame, detectedVoice: true)
            let speaking = seg.lastWasSpeech
            let onset = (seg.lastWasEnergy && energyWasQuiet) || (speaking && silentFrames > 0)
            let transient = onset && check.possibleTransient(flutterFrame, threshold: seg.threshold, rms: seg.lastRms, quietFrames: silentFrames, detectedVoice: true)
            let newVoice = true && !check.sileroTail
            let effectiveSpeaking = seg.lastWasEnergy || newVoice
            check.observeFrame(onset: onset, speaking: effectiveSpeaking, possibleEcho: false, at: endSample,
                               possibleTransient: transient, previewShown: true, backgroundRMS: seg.lastRms)
            check.noteSilero(0.53, threshold: 0.5, energy: seg.lastWasEnergy, at: endSample)
            silentFrames = speaking ? 0 : silentFrames + 1

            // Frame 3: quiet frame so unverifiedOnset transitions are exercised.
            check.observeFrame(onset: false, speaking: false, possibleEcho: false, at: endSample + frameLen,
                               possibleTransient: false, previewShown: true, backgroundRMS: nil)

            // Settle quietly and re-receive the same stop ending at 4050 ms.
            for _ in 0 ..< 5 { check.noteSilero(0.02, threshold: 0.5, energy: false, at: nil) }
            let recheckAt = endSample + 6 * frameLen
            let recheckMatch = StopWordMatch(
                Transcript(runs: [("あ", 0.5, 1.0), ("ストップ", 2.0, 2.8125)]),
                words: ["ストップ"], sampleCount: windowLen, window: true, clipped: true
            )
            check.start(at: recheckAt)
            check.receive((session, 1, recheckMatch), session: session, generation: 1)
            let cut = check.cut(sampleCount: recheckAt + Int(rate) * 300 / 1000, energySilentFrames: 10, canSend: false)
            report("V9", check.lastRejectedEnd == nil && cut != nil,
                   "onset=\(onset) sileroTail=\(check.sileroTail) rejected=\(String(describing: check.lastRejectedEnd)) cut=\(cut.map(String.init) ?? "nil")")
        }

        // V10: WakeMerge must protect decimal points between digits (1.2 vs 12).
        do {
            let d1 = WakeMerge.merge(prefix: "金額は1.2円", transcript: "金額は12円です")
            let d2 = WakeMerge.merge(prefix: "金額は12円", transcript: "金額は1.2円です")
            let ok = d1 != "金額は1.2円です" && d1 != "金額は12円です"
                && d2 != "金額は12円です" && d2 != "金額は1.2円です"
            report("V10", ok, "d1=\(d1) d2=\(d2)")
        }

        // V11: Real 480-sample input vs 512-sample Silero window gap must not trigger mid-speech shouldProbe.
        do {
            var seg = Segmenter(cfg: cfg)
            seg.adaptFloor = true
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
            seg.rebaseFloor()
            seg.adaptFloor = false
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 600), detectedVoice: false)
            let check = StopWordCheck()
            let speech = makeTone(rms: p.bodyRMS, durationMs: 900)
            var sileroAcc = 0
            var windowGapProbes = 0
            var sampleCount = 0
            for start in stride(from: 0, to: speech.count - frameLen + 1, by: frameLen) {
                let frame = Array(speech[start ..< (start + frameLen)])
                sileroAcc += frameLen
                var produced = false
                while sileroAcc >= 512 {
                    sileroAcc -= 512
                    produced = true
                }
                _ = seg.push(frame, detectedVoice: produced)
                sampleCount += frameLen
                if !seg.isSkipping &&
                    check.shouldProbe(sampleCount: sampleCount, energySilentFrames: seg.energySilent, sileroWasQuiet: false, skipping: seg.isSkipping) {
                    windowGapProbes += 1
                }
            }
            report("V11", windowGapProbes == 0,
                   "threshold=\(String(format: "%.4f", seg.threshold)) windowGapProbes=\(windowGapProbes)")
        }

        // V12: StopWordCheck.shouldEnd holds a fresh probe at maxSeconds, then ends once overdue (3 s).
        do {
            var check = StopWordCheck()
            check.start(at: Int(rate) * 60)
            let holdFresh = !check.shouldEnd(silent: false, atLimit: true, sampleCount: Int(rate) * 60)
            let endOverdue = check.shouldEnd(silent: false, atLimit: true, sampleCount: Int(rate) * 63)
            report("V12", holdFresh && endOverdue, "pending=\(check.pending) holdFresh=\(holdFresh) endOverdue=\(endOverdue)")
        }

        // V13: HighPassFilter must recover from a NaN sample instead of poisoning z1/z2 indefinitely.
        do {
            var hpf = HighPassFilter(cutoffHz: 80, sampleRate: rate)
            var bad = makeTone(rms: p.bodyRMS, durationMs: 30)
            bad[10] = .nan
            _ = hpf.process(bad)
            let clean = makeTone(rms: p.bodyRMS, durationMs: 30)
            let cleanOut = hpf.process(clean)
            let finite = cleanOut.allSatisfy(\.isFinite)
            report("V13", finite, "cleanOutAllFinite=\(finite)")
        }

        // V14: Pure noisy-mic room noise must be rejected by NoWakePolicy.belowMinHandoff.
        do {
            var seg = Segmenter(cfg: cfg)
            seg.adaptFloor = true
            _ = pushFrames(&seg, makeNoise(rms: p.roomNoiseRMS, durationMs: 3000), detectedVoice: false)
            seg.rebaseFloor()
            let noise = makeNoise(rms: p.roomNoiseRMS, durationMs: 1500)
            let active = NoWakePolicy.activeSampleCount(noise, noiseFloor: seg.noiseFloor)
            let belowMin = NoWakePolicy.belowMinHandoff(sampleCount: active, rate: rate, options: NoWakeWordConfig(autoIdle: true))
            report("V14", belowMin, "roomNoiseRMS=\(String(format: "%.4f", p.roomNoiseRMS)) floor=\(String(format: "%.4f", seg.noiseFloor)) activeSamples=\(active) belowMinHandoff=\(belowMin)")
        }

        // V15: WakeMerge.withoutStop must strip consecutive trailing stop words (e.g. "ED ED", "ストップ。ストップ。") while keeping quoted stop words.
        do {
            let words = ["ed", "入力ストップ", "ストップ"]
            let ed2 = WakeMerge.withoutStop("全然わからないので、戸惑っています。ED ED", words: words)
            let stop2 = WakeMerge.withoutStop("おばあさんが住んでいました。ストップ。ストップ。", words: words)
            let quoted = WakeMerge.withoutStop("例は「ストップ」", words: words)
            let ok = ed2 == "全然わからないので、戸惑っています。"
                && stop2 == "おばあさんが住んでいました。"
                && quoted == "例は「ストップ」"
            report("V15", ok, "ed2=\(ed2) stop2=\(stop2) quoted=\(quoted)")
        }

        // V16: When local prefix covers the full trimmed body (complete: true), a hallucinated echo tail after the stop cut must not remain.
        do {
            let a = WakeMerge.merge(
                prefix: "長く回っていると自己満足しがちなんだ。人間は。",
                transcript: "自己満足しがちなんだ。人間は。んだ。人間は。",
                complete: true
            )
            let b = WakeMerge.merge(
                prefix: "どちらの話も全然分かりません。",
                transcript: "全然分かりません。かりません。",
                complete: true
            )
            let keepRep = WakeMerge.merge(
                prefix: "はい、はい。",
                transcript: "はい、はい、承知しました。",
                complete: false
            )
            func trimmed(_ body: String, _ tail: String, duration: Double, start: Double) -> String {
                let segments = superwhisperSegments(in: ["segments": [
                    ["start": 0.0, "end": duration, "text": body],
                    ["start": start, "end": start + 0.6, "text": tail]
                ]])
                return WakeMerge.trimStopTail(body + tail, segments: segments, bodyDuration: duration)
            }
            let first = trimmed("自己満足しがちなんだ。人間は。", "んだ。人間は。", duration: 3.30, start: 3.60)
            let second = trimmed("本文です。", "トップップ。", duration: 2.2, start: 5.0)
            let ok = first == "自己満足しがちなんだ。人間は。" && second == "本文です。"
                && trimmed("本文。", "余分。", duration: 2, start: 2) == "本文。"
                && WakeMerge.merge(prefix: "分かりません。", transcript: "分かりません。かりません。", complete: true) == "分かりません。"
                && a == "長く回っていると自己満足しがちなんだ。人間は。"
                && b == "どちらの話も全然分かりません。"
                && keepRep == "はい、はい、承知しました。"
            report("V16", ok, "1797995992=\(first) 1797995926=\(second) a=\(a) b=\(b) keepRep=\(keepRep)")
        }
    }

    return !failed
}

let mode = CommandLine.arguments.dropFirst().first ?? "both"
var ok = true
switch mode {
case "--baseline":
    ok = runProfile(baselineProfile)
case "--noisy-mic":
    ok = runProfile(noisyProfile)
default:
    let a = runProfile(baselineProfile)
    let b = runProfile(noisyProfile)
    ok = a && b
}
exit(ok ? 0 : 1)
