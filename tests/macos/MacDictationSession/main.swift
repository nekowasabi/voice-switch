import Foundation

func checkFollowup() throws {
    var session = MacDictationSession()
    let options = try JSONDecoder().decode(NoWakeWordConfig.self, from: Data(#"{"followup":true,"followupMs":1000}"#.utf8))
    session.armFollowup(isAutomatic: true, hasAction: false, options: options)
    precondition(!session.inFollowupWindow, "automatic dictation must not arm follow-up")
    session.armFollowup(isAutomatic: false, hasAction: true, options: options)
    precondition(!session.inFollowupWindow, "action dictation must not arm follow-up")
    session.armFollowup(isAutomatic: false, hasAction: false, options: options)
    session.advance(sampleCount: Int(rate) - 1)
    precondition(session.inFollowupWindow, "manual dictation must arm follow-up")
    session.advance(sampleCount: 1)
    precondition(!session.inFollowupWindow, "follow-up ends at the configured sample boundary")
}

func checkHeldPhrase() {
    var session = MacDictationSession()
    let preroll = [Float](repeating: 0, count: frameLen)
    let speech = [Float](repeating: 0.25, count: frameLen)
    session.appendRecent(preroll, prerollMs: nil)
    session.noteSpeech(energy: true, hal: true, voice: true, rms: 0.25)
    session.appendRecent(speech, prerollMs: nil)
    let line = session.phraseLog(outcome: "allowed", threshold: 0.125)
    precondition(line == "voice: phrase voicedMs=30 energyMs=30 halMs=30 peakRms=0.2500 threshold=0.1250 -> allowed",
                 "phrase diagnostics keep the original text and units")
    session.holdPhraseForVoice()
    session.noteGap(rms: 0)
    precondition(!session.phraseGapExpired(hangoverMs: 30), "phrase survives the configured gap")
    session.appendRecent(preroll, prerollMs: nil)
    session.noteGap(rms: 0)
    precondition(session.phraseGapExpired(hangoverMs: 30), "phrase closes after the configured gap")
    session.finishIdlePhrase()
    session.appendRecent(preroll, prerollMs: nil)
    var expired = session
    expired.advance(sampleCount: Int(rate) * 5)
    precondition(expired.takeHeldPhrase().isEmpty, "the held phrase expires at five seconds")
    var switched = session
    switched.clearRecentSpeech()
    switched.appendRecent(speech, prerollMs: nil)
    precondition(switched.takeHeldPhrase().isEmpty && switched.recent == speech, "a new microphone cannot inherit held audio")
    switched.holdPhraseForVoice()
    switched.clearRecentSpeech()
    switched.appendRecent(preroll, prerollMs: nil)
    switched.finishIdlePhrase()
    precondition(switched.takeHeldPhrase().isEmpty, "a reset also cancels the request to hold an open phrase")
    precondition(session.takeHeldPhrase() == preroll + speech + preroll, "the held phrase excludes the frame that closed it")
    precondition(session.takeHeldPhrase().isEmpty, "the held phrase can only be used once")
}

// The capture gate needs 90 ms (3 frames) of recent Silero evidence, plus HAL when it runs.
func checkHeardVoice() {
    func phrase(_ n: Int, hal: Bool, voice: Bool) -> MacDictationSession {
        var s = MacDictationSession()
        for _ in 0..<n { s.noteSpeech(energy: true, hal: hal, voice: voice, rms: 0.1) }
        return s
    }
    precondition(!phrase(2, hal: true, voice: true).heardVoice(halRequired: true), "the preview cannot open recording")
    precondition(phrase(3, hal: true, voice: true).heardVoice(halRequired: true), "90 ms of voice passes the recording gate")
    precondition(!phrase(30, hal: true, voice: false).heardVoice(halRequired: true), "HAL alone (speaker blip, cough Silero rejects) shows nothing")
    precondition(!phrase(30, hal: false, voice: true).heardVoice(halRequired: true), "Silero alone (speaker playback) shows nothing while HAL runs")
    precondition(phrase(3, hal: false, voice: true).heardVoice(halRequired: false), "without a HAL detector Silero alone decides")
    var ended = phrase(3, hal: true, voice: true)
    ended.clearSpeech()
    precondition(!ended.heardVoice(halRequired: true), "a closed phrase shows nothing")
    var spaced = phrase(2, hal: true, voice: true)
    // A short gap in the energy detector must not keep old video fragments eligible indefinitely.
    for _ in 0..<6 { spaced.noteGap(rms: 0) }
    spaced.noteSpeech(energy: true, hal: true, voice: true, rms: 0.1)
    precondition(!spaced.heardVoice(halRequired: false) && !spaced.heardVoice(halRequired: true))
    for _ in 0..<2 { spaced.noteSpeech(energy: true, hal: true, voice: true, rms: 0.1) }
    precondition(spaced.heardVoice(halRequired: true), "a new voice can start immediately")
    for _ in 0..<6 { spaced.noteSpeech(energy: true, hal: true, voice: false, rms: 0.1) }
    precondition(!spaced.heardVoice(halRequired: false), "energy without voice also expires old evidence")
    for i in 0..<6 { spaced.noteSpeech(energy: true, hal: true, voice: i % 2 == 0, rms: 0.1) }
    precondition(spaced.heardVoice(halRequired: true), "tolerate a score falling between 30 ms frames")
}

func checkAutomaticStartGate() {
    func phrase(_ n: Int, hal: Bool, voice: Bool) -> MacDictationSession {
        var s = MacDictationSession()
        for _ in 0..<n { s.noteSpeech(energy: true, hal: hal, voice: voice, rms: 0.1) }
        return s
    }
    precondition(!phrase(2, hal: true, voice: true).readyForAutomaticStart(halRequired: true, sileroAvailable: true, minSpeechMs: 300),
                 "under 90 ms does not open automatic dictation")
    precondition(phrase(3, hal: true, voice: true).readyForAutomaticStart(halRequired: true, sileroAvailable: true, minSpeechMs: 300),
                 "90 ms of Silero+HAL voice opens automatic dictation")
    precondition(!phrase(30, hal: true, voice: false).readyForAutomaticStart(halRequired: true, sileroAvailable: true, minSpeechMs: 300),
                 "non-voice noise never opens automatic dictation while Silero is available")
    precondition(!phrase(30, hal: false, voice: true).readyForAutomaticStart(halRequired: true, sileroAvailable: true, minSpeechMs: 300),
                 "speaker playback without HAL never opens automatic dictation")
    precondition(phrase(3, hal: false, voice: true).readyForAutomaticStart(halRequired: false, sileroAvailable: true, minSpeechMs: 300),
                 "90 ms of Silero voice opens automatic dictation when HAL is not required")
    precondition(!phrase(30, hal: false, voice: false).readyForAutomaticStart(halRequired: false, sileroAvailable: true, minSpeechMs: 300),
                 "energy-only noise does not open automatic dictation without HAL")
    precondition(!phrase(9, hal: false, voice: false).readyForAutomaticStart(halRequired: false, sileroAvailable: false, minSpeechMs: 300),
                 "fallback uses minSpeechMs when Silero is unavailable (under 300 ms)")
    precondition(phrase(10, hal: false, voice: false).readyForAutomaticStart(halRequired: false, sileroAvailable: false, minSpeechMs: 300),
                 "fallback opens at minSpeechMs when Silero is unavailable")

    var session = MacDictationSession()
    session.armOtherSpeakerCooldown(ms: 1500)
    precondition(session.inOtherSpeakerCooldown, "cooldown activates immediately")
    session.advance(sampleCount: Int(rate * 1.5) - 1)
    precondition(session.inOtherSpeakerCooldown, "cooldown remains active before 1500 ms")
    session.advance(sampleCount: 1)
    precondition(!session.inOtherSpeakerCooldown, "cooldown expires at 1500 ms")
    session.armOtherSpeakerCooldown(ms: 1500)
    session.clearOtherSpeakerCooldown()
    precondition(!session.inOtherSpeakerCooldown, "cooldown clears explicitly")
}

func checkStopWordKanaNormalization() {
    let stops = ["入力ストップ"]
    let katakana = Transcript(runs: [("今日は", 0.0, 0.3), ("入力", 0.4, 0.6), ("ストップ", 0.6, 0.9)])
    let hiragana = Transcript(runs: [("今日は", 0.0, 0.3), ("入力", 0.4, 0.6), ("すとっぷ", 0.6, 0.9)])
    let midSentence = Transcript(runs: [("入力", 0.0, 0.2), ("ストップ", 0.2, 0.5), ("です", 0.5, 0.7)])
    precondition(stopWordStart(katakana, stopWords: stops) == 0.4, "katakana stop word matches")
    precondition(stopWordStart(hiragana, stopWords: stops) == 0.4, "hiragana stop word matches katakana config")
    precondition(stopWordStart(midSentence, stopWords: stops) == nil, "stop word followed by text does not match")
}

func checkStopCut() {
    var session = MacDictationSession()
    session.advanceStopCheck(sampleCount: frameLen)
    session.resetStopCheck()
    session.advanceStopCheck(sampleCount: frameLen)
    precondition(session.stopCutCount(100, sampleCount: 1000) == 580, "cut includes audio that arrived while recognizing the stop word")
    precondition(session.stopCutCount(100, sampleCount: 400) == 400, "cut cannot exceed the recording")
    let word = [Float](repeating: 0.08, count: frameLen)
    let gap = [Float](repeating: 0.0001, count: frameLen)
    let samples = word + gap + word
    precondition(session.stopCutCount(frameLen, from: samples, target: true) == frameLen, "keep one observed quiet frame after the last syllable")
    precondition(session.stopCutCount(frameLen, from: samples, target: false) == 2 * frameLen, "plain dictation keeps its original cut")
    precondition(session.stopCutCount(frameLen, from: word + word + gap, target: true) == 2 * frameLen, "the next sound belongs to the stop")
    precondition(session.stopCutCount(frameLen, from: samples + word, target: true) == 2 * frameLen, "do not extend an existing pause")
    precondition(session.stopCutCount(frameLen, from: gap, target: true) == frameLen, "a standalone stop leaves no body")
}

func checkTmuxHang() {
    // Finding 8: a hanging `tmux` must not block dictation routing forever.
    // run.sh puts a fake `sleep 60` tmux first on PATH; tmuxTimeoutSeconds shortens the wait.
    let fakebin = ProcessInfo.processInfo.environment["TMUX_FAKEBIN"] ?? ""
    precondition(!fakebin.isEmpty && tmuxExecutable == fakebin + "/tmux",
                 "tmux hang check needs the fake tmux first on PATH (tmuxExecutable=\(tmuxExecutable))")
    tmuxTimeoutSeconds = 0.5
    final class HangBox: @unchecked Sendable {
        let lock = NSLock()
        var done = false
        var routed = true
    }
    let box = HangBox()
    let t0 = Date()
    Thread.detachNewThread {
        let r = dictationMayRouteToPane("send hello to pane coded")
        box.lock.lock()
        box.routed = r
        box.done = true
        box.lock.unlock()
    }
    while true {
        box.lock.lock()
        let finished = box.done
        let value = box.routed
        box.lock.unlock()
        if finished {
            let elapsed = Date().timeIntervalSince(t0)
            precondition(!value, "hanging tmux must route nothing")
            precondition(elapsed < 3, "hanging tmux must fail fast (took \(elapsed) s)")
            print("PASS tmux hang fails fast (\(String(format: "%.2f", elapsed)) s)")
            return
        }
        if Date().timeIntervalSince(t0) >= 3 {
            print("FAIL tmux hang: dictationMayRouteToPane blocked past 3 s (tmuxExecutable=\(tmuxExecutable))")
            exit(1)
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
}

func checkQuietEnding() {
    let speech = [Float](repeating: 0.1, count: 12 * frameLen)
    let ending = [Float](repeating: 0.003, count: 2 * frameLen)
    var sentence = speech + ending + [Float](repeating: 0, count: 8 * frameLen)
    MacDictationSession.trimSilence(&sentence, frames: 10, minSpeechMs: 300)
    precondition(sentence == speech + ending)
    var fragment = Array(speech.prefix(9 * frameLen)) + ending
    MacDictationSession.trimSilence(&fragment, frames: 2, minSpeechMs: 300)
    precondition(fragment.count == 9 * frameLen, "quiet padding must not promote short noise")
    var brief = speech + [0.001]
    MacDictationSession.trimSilence(&brief, frames: 0, minSpeechMs: nil)
    precondition(brief.count == speech.count + 1)
}

func checkPlaybackVerification() {
    for timeline in [[false], [false, true], [true, false], [true, true, false]] {
        for live: Bool? in [nil, false, true] {
            var checks = AutomaticChecks()
            checks.observe(playback: timeline[0])
            checks.agreement = live
            for active in timeline.dropFirst() { checks.observe(playback: active) }
            precondition(checks.confirmedWords == (live == true), "recognizer failures cannot confirm the HUD")
            precondition(checks.needsProbe == (live == false), "retry only a valid but inconclusive live transcript")
            precondition(checks.canSkipFailedCheck == !timeline.contains(true), "playback requires positive evidence throughout the capture")
            precondition(checks.sourceReady == !timeline.contains(true), "matching words from a video are not proof of local speech")
            checks.observe(playback: true, independent: true)
            checks.observe(playback: false)
            precondition(checks.sourceReady && !checks.canSkipFailedCheck, "a local voice can continue through playback changes")
        }
    }
}

checkPlaybackVerification()

func checkRecordingKeys() {
    var off = RecordingKeys()
    precondition(!off.active && off.request(.finish) == nil && off.end() == nil)
    var keys = RecordingKeys(wake: {})
    precondition(keys.active && keys.request(.finish) != nil, "notify without waiting for a microphone frame")
    precondition(keys.request(.finish) == nil, "do not post a second finish")
    precondition(keys.request(.cancel) == nil && keys.request(.finish) == nil)
    precondition(keys.end() == .cancel, "a cancellation after the notification still wins")
    precondition(!keys.active && keys.end() == nil)
    keys = RecordingKeys(wake: {})
    precondition(keys.request(.finish) != nil && keys.end() == .finish, "a new recording starts without stale keys")
}
checkRecordingKeys()

func checkAddressAndBody() {
    let address: [Float] = [0.25, 0.125]
    let pause = [Float](repeating: 0, count: 16 * frameLen)
    let speech = [Float](repeating: 0.5, count: frameLen)
    var body = pause + speech
    var prefix: [Float]? = address
    MacDictationSession.trimPreroll(&body, targetPrefix: &prefix, prerollMs: 300)
    precondition(body == Array(pause.suffix(10 * frameLen)) + speech)
    precondition((prefix ?? []) + body == address + pause + speech, "verify the address against the complete original recording")
    var ordinary = pause + speech
    var none: [Float]?
    MacDictationSession.trimPreroll(&ordinary, targetPrefix: &none, prerollMs: 300)
    precondition(none == nil && ordinary == body, "a shortcut or ordinary dictation must not acquire a spoken address")
}
checkAddressAndBody()

func checkSpeechPrefix() async throws {
    let locale = Locale(identifier: "ja_JP")
    let pending = SpeechPrefix(locale: locale) { chunks, _ in
        var heard: [Float] = []
        for await chunk in chunks { heard += chunk }
        precondition(heard == [1, 2, 3, 4], "consume the prefix once and append only unseen audio")
        return Transcript(runs: [("確認", 0, 1)])
    }
    pending.feed([1, 2])
    pending.feed([3])
    precondition(pending.take([1, 2], locale: locale) == nil)
    precondition(pending.take([1, 9, 3, 4], locale: locale) == nil)
    precondition(pending.take([1, 2, 3, 4], locale: Locale(identifier: "en_US")) == nil)
    guard let job = pending.take([1, 2, 3, 4], locale: locale) else { fatalError("missing prepared job") }
    precondition(pending.take([1, 2, 3, 4], locale: locale) == nil, "a recognition can be consumed only once")
    let transcript = try await job.value
    precondition(transcript.text == "確認")

    let completed = SpeechPrefix(locale: locale, complete: [1, 2]) { chunks, _ in
        var heard: [Float] = []
        for await chunk in chunks { heard += chunk }
        precondition(heard == [1, 2])
        return Transcript(runs: [("送信", 0, 1)])
    }
    completed.feed([3])
    precondition(completed.take([1, 2, 3], locale: locale) == nil, "a correction after silence must be recognized too")
    precondition(completed.take([1, 3], locale: locale) == nil, "a revised ending invalidates the result")
    precondition(completed.take([1], locale: locale) == nil, "a stop word can shorten the recording")
    precondition(completed.take([1, 2], locale: Locale(identifier: "en_US")) == nil)
    guard let exact = completed.take([1, 2], locale: locale) else { fatalError("missing exact read") }
    precondition(completed.take([1, 2], locale: locale) == nil)
    let original = try await exact.value
    precondition(original.text == "送信")
}
try await checkSpeechPrefix()
checkQuietEnding()
try checkFollowup()
checkHeldPhrase()
checkHeardVoice()
checkAutomaticStartGate()
checkStopWordKanaNormalization()
checkStopCut()
checkTmuxHang()
print("PASS macOS dictation follow-up, held phrase, and stop-word cut")
