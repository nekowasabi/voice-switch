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
    precondition(session.takeHeldPhrase() == preroll + speech + preroll, "the held phrase excludes the frame that closed it")
    precondition(session.takeHeldPhrase().isEmpty, "the held phrase can only be used once")
}

// The gray mic shows once a phrase has sounded like a voice for 300 ms (10 frames): Silero, plus HAL when it runs.
func checkHeardVoice() {
    func phrase(_ n: Int, hal: Bool, voice: Bool) -> MacDictationSession {
        var s = MacDictationSession()
        for _ in 0..<n { s.noteSpeech(energy: true, hal: hal, voice: voice, rms: 0.1) }
        return s
    }
    precondition(!phrase(9, hal: true, voice: true).heardVoice(halRequired: true), "under 300 ms of voice shows nothing")
    precondition(phrase(10, hal: true, voice: true).heardVoice(halRequired: true), "300 ms of voice shows the gray mic")
    precondition(!phrase(30, hal: true, voice: false).heardVoice(halRequired: true), "HAL alone (speaker blip, cough Silero rejects) shows nothing")
    precondition(!phrase(30, hal: false, voice: true).heardVoice(halRequired: true), "Silero alone (speaker playback) shows nothing while HAL runs")
    precondition(phrase(10, hal: false, voice: true).heardVoice(halRequired: false), "without a HAL detector Silero alone decides")
    var ended = phrase(10, hal: true, voice: true)
    ended.clearSpeech()
    precondition(!ended.heardVoice(halRequired: true), "a closed phrase shows nothing")
}

func checkStopCut() {
    var session = MacDictationSession()
    session.advanceStopCheck(sampleCount: frameLen)
    session.resetStopCheck()
    session.advanceStopCheck(sampleCount: frameLen)
    precondition(session.stopCutCount(100, sampleCount: 1000) == 580, "cut includes audio that arrived while recognizing the stop word")
    precondition(session.stopCutCount(100, sampleCount: 400) == 400, "cut cannot exceed the recording")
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

try checkFollowup()
checkHeldPhrase()
checkHeardVoice()
checkStopCut()
checkTmuxHang()
print("PASS macOS dictation follow-up, held phrase, and stop-word cut")
