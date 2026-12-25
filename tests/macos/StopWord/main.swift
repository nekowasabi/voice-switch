import Foundation

let words = ["ed", "ストップ", "入力ストップ"]
var checks = 0
var failures = 0
func check(_ condition: Bool, _ name: String) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL \(name)")
    }
}

func runs(_ parts: [String]) -> Transcript {
    Transcript(runs: parts.enumerated().map { (i, part) in
        (part, Double(i) / 4, Double(i + 1) / 4)
    })
}

for (parts, expected) in [
    (["入力", "ストップ"], 0.0),
    (["本文", "入力", "すとっぷ。"], 0.25),
    (["本文", "ストップ", "。"], 0.25),
    (["本文", "入力。", "ストップ"], 0.5),
    (["本文", "入力", "。", "ストップ"], 0.75),
    (["本文", "ED"], 0.25),
    (["test", " ed"], 0.25),
    (["E", "D"], 0.0),
    (["「本文」", "入力", "ストップ"], 0.25)
] {
    check(stopWordStart(runs(parts), stopWords: words) == expected, "cut \(parts)")
}
for parts in [
    ["入力", "ストップ", "という言葉を消して"], ["ストップ", "しないで"],
    ["「", "入力", "ストップ", "」"], ["例は「", "ストップ"], ["「入力ストップ」。"],
    ["例は『", "入力", "ストップ"], ["「例は『停止』", "入力", "ストップ"], ["say \"", "ed"], ["“", "ストップ"],
    ["入力", "ストップ」"], ["work", "ed"], ["R", "E", "D"], ["ノン", "ストップ"],
    ["自動送信を", "ストップ。"]
] {
    check(stopWordStart(runs(parts), stopWords: words) == nil, "keep \(parts)")
}
let separate = Transcript(runs: [("ここに", 0, 0.3), ("入力", 0.3, 0.6), ("ストップ", 1.0, 1.5)])
check(stopWordStart(separate, stopWords: words) == 1, "a paused command must not erase the preceding verb")
let overlap = Transcript(runs: [("本文", 0, 0.54), ("入力", 0.5, 0.6), ("ストップ", 0.6, 1)])
check(stopWordStart(overlap, stopWords: words) == 0.54, "keep previous run through its end")
let missing = Transcript(runs: [("本文", 0, 0.4), ("入力", nil, 0.6), ("ストップ", 0.6, 1)])
check(stopWordStart(missing, stopWords: words) == nil, "missing start cannot select the shorter suffix")

check(stopWordStart(runs(["入力", "ストップ"]), stopWords: []) == nil, "disabled stop words")
check(stopWordStart(runs(["input", " stop", " dictation"]), stopWords: ["stop dictation"]) == 0.25, "multiword command after a space")
check(stopWordStart(runs(["入力", "ストップ"]), stopWords: ["入力ストップ", "ストップ"]) == 0, "order cannot change the longest match")

let body = Transcript(runs: [("本文", 0, 0.5), ("入力", 0.5, 0.7), ("ストップ", 0.7, 1)])
func match(_ transcript: Transcript, tailMs: Int = 30, window: Bool = true, clipped: Bool = false) -> StopWordMatch? {
    StopWordMatch(transcript, words: words, sampleCount: 16000 + tailMs * 16, window: window, clipped: clipped)
}

let standalone = Transcript(runs: [("ス", 0, 0.30), ("ト", 0.3, 0.42), ("ッ", 0.42, 0.54), ("プ", 0.54, 0.565)])
check(StopWordMatch(standalone, words: words, sampleCount: 9040, window: true, clipped: false)?.cut == 9040, "no trim estimate for an unclipped command")
let unknown = Transcript(runs: [("ED", 0, 1)])
check(match(unknown, clipped: true) == nil, "do not trim a clipped window with no known command onset")
let actualStart = Transcript(runs: [("ED", 0.75, 1)])
check(match(actualStart, clipped: true)?.cut == 4480, "keep the body before a reliably timed command")
let invalid = Transcript(runs: [("本文", 0, 0.5), ("ストップ", .nan, 1)])
check(match(invalid) == nil, "an invalid onset must not trap when converted to samples")
let noEnd = Transcript(runs: [("本文", 0, 0.5), ("ストップ", 0.5, nil)])
check(match(noEnd) == nil, "a missing end is not silence in a window")
check(match(noEnd, window: false)?.cut == 8480, "a closed utterance still works")
let predicted = Transcript(runs: [("本文", 0, 0.5), ("ストッ", 0.5, 1), ("プ", 1, 1), ("。", 1, 1)])
check(match(predicted, tailMs: 0) == nil, "the recognizer predicted a final syllable while still inside the word")
check(match(predicted, window: false) != nil, "a closed utterance already waited for the continuation")
let punctuated = Transcript(runs: [("ストップ", 0, 1), ("。", 1, 1)])
check(match(punctuated)?.cut == 16480, "punctuation cannot move the cut")
let stretched = Transcript(runs: [("入", 0, 0.7), ("力", 0.7, 0.8), ("ストップ", 0.8, 1)])
check(match(stretched, clipped: true)?.cut == 16480 - 9600, "keep the body hidden by the first stretched run")

func checkSilence() {
    var stop = StopWordCheck()
    stop.noteSilero(0.9, threshold: 0.5, energy: true)
    // The short gap in "入力ストップ ... という" had four low scores before speech resumed.
    for p: Float in [0.331, 0.218, 0.164, 0.086] { stop.noteSilero(p, threshold: 0.5, energy: false) }
    check(!stop.sileroQuiet, "weak voice in the gap cannot confirm a stop")
    stop.noteSilero(0.03, threshold: 0.5, energy: false)
    check(stop.sileroQuiet, "sustained silence")
    stop.start(at: 16000)
    stop.noteSilero(0.7, threshold: 0.5, energy: false)
    check(!stop.sileroQuiet && !stop.pending, "a fresh voice overrides the old result even at low energy")
}
checkSilence()

func checkRelease() {
    let voiced = [Float](repeating: 0.05, count: frameLen / 3)
    let fading = voiced + voiced.map { $0 / 2 } + voiced.map { $0 / 20 }
    check(StopWordCheck.mayBeEnding(fading, threshold: 0.005), "the end of a frame can already be quiet")
    check(!StopWordCheck.mayBeEnding([], threshold: 0.005), "no empty probe")
    check(!StopWordCheck.mayBeEnding(voiced, threshold: 0.005), "a partial callback is not a quiet end")
    check(!StopWordCheck.mayBeEnding(voiced + voiced + voiced, threshold: 0.005), "a steady voice cannot be a release")
    check(!StopWordCheck.mayBeEnding(Array(fading.reversed()), threshold: 0.005), "a new onset is not a release")
    let id = UUID()
    var stop = StopWordCheck()
    func due(_ n: Int) -> Bool {
        stop.shouldProbe(sampleCount: n, energySilentFrames: 0, sileroWasQuiet: false, skipping: false, fading: true)
    }
    check(due(16000), "begin checking before a whole frame of silence")
    stop.start(at: 16000)
    check(!due(19000), "never start a second recognizer while the first is active")
    stop.receive((id, 1, match(body, tailMs: 0)), session: id, generation: 1)
    check(!stop.shouldPreview(quietFrames: 1) && stop.shouldPreview(quietFrames: 2), "a single quiet frame cannot flash the HUD")
    check(stop.cut(sampleCount: 16000 + 9 * frameLen, energySilentFrames: 9) == nil, "an early probe cannot shorten the confirmation guard")
    stop.resumeSpeech(at: 16000 + 9 * frameLen)
    check(!stop.shouldPreview(quietFrames: 9), "resuming speech removes the provisional display")
    stop.start(at: 22000)
    stop.receive((id, 1, nil), session: id, generation: 1)
    check(!due(22480), "do not start an extra check on every fading frame")
    let speech = [Float](repeating: 0.1, count: 67 * frameLen)
    let quiet = [Float](repeating: 0, count: frameLen)
    var earlier = stop, withVoice = stop, ordinary = StopWordCheck()
    earlier.closeUtterance(speech.count, in: quiet + quiet + speech)
    withVoice.closeUtterance(speech.count, in: Array(quiet.dropLast()) + [0.1] + speech)
    ordinary.closeUtterance(speech.count, in: quiet + speech)
    check(!earlier.alignPreroll && !withVoice.alignPreroll && !ordinary.alignPreroll, "preserve previous words and ordinary preroll")
    stop.closeUtterance(speech.count, in: quiet + speech)
    check(stop.alignPreroll, "align a revoked stop with the single closed utterance")
    stop.resumeSpeech(at: speech.count + frameLen)
    check(!stop.alignPreroll, "a second utterance retains the full recording")
}
checkRelease()

func checkTiming() {
    var stop = StopWordCheck()
    stop.noteSilero(0.9, threshold: 0.5, energy: true)
    let n = 16480
    let current = UUID()
    func receive(_ match: StopWordMatch?, session: UUID? = nil, generation: Int = 17) {
        stop.receive((session ?? current, generation, match), session: current, generation: 17)
    }
    stop.start(at: n)
    receive(match(body, window: false), session: UUID())
    receive(match(body, window: false), generation: 16)
    check(stop.pending && stop.cut(sampleCount: n, energySilentFrames: 10) == nil, "another recording or generation cannot finish this one")
    check(!stop.shouldProbe(sampleCount: n + 3000, energySilentFrames: 1, sileroWasQuiet: false, skipping: true), "no overlapping probes")
    check(stop.pending && !stop.shouldEnd(silent: true, atLimit: true), "pending recognition holds the end")
    receive(match(body))
    check(stop.heard, "matching speech can be acknowledged while the cut is still provisional")
    check(!stop.pending && !stop.shouldEnd(silent: true, atLimit: false), "the candidate holds an early silence timeout after recognition")
    check(!stop.shouldProbe(sampleCount: n + 3000, energySilentFrames: 4, sileroWasQuiet: false, skipping: false), "do not recognize the same quiet candidate again")
    func cut(_ frames: Int, _ voiceSilentMs: Int) -> Int? {
        var measured = stop
        for _ in 0..<(voiceSilentMs / 32) { measured.noteSilero(0.03, threshold: 0.5, energy: false) }
        return measured.cut(sampleCount: n + frames * frameLen, energySilentFrames: frames + 1)
    }
    check(cut(0, 32) == nil, "provisional")
    check(stop.shouldEnd(silent: false, atLimit: true), "a provisional match cannot hold an over-cap recording forever")
    check(cut(2, 96) == nil, "a 90 ms pause in the body is too short")
    check(cut(3, 96) == 8480, "silence during recognition completes the 120 ms guard")
    check(cut(7, 0) == nil && cut(8, 0) == 8480, "250 ms without Silero")
    var target = stop
    for _ in 0..<6 { target.noteSilero(0.03, threshold: 0.5, energy: false) }
    check(target.proposedCut == 8480, "recognition may start before a send is authorized")
    for gap in 3...8 {
        check(target.cut(sampleCount: n + gap * frameLen, energySilentFrames: gap, canSend: true) == nil,
              "a possible send must wait through the 210 ms correction despite a settled word timestamp")
    }
    check(target.cut(sampleCount: n + 9 * frameLen, energySilentFrames: 9, canSend: true) == 8480,
          "a true stop uses the same sample after a complete pause")
    check(target.cut(sampleCount: 64000, energySilentFrames: 7) == nil,
          "a short last phrase in a long recording can continue after 210 ms")
    check(target.cut(sampleCount: 64000, energySilentFrames: 9) == 8480,
          "the extra guard never changes which samples are removed")
    target.resumeSpeech(at: n + 7 * frameLen)
    check(target.proposedCut == nil && target.cut(sampleCount: n + 9 * frameLen, energySilentFrames: 9, canSend: true) == nil,
          "a correction revokes both the proposed and the final cut")
    stop.resumeSpeech()
    check(!stop.heard, "speech resumes without a stop signal")
    check(stop.shouldEnd(silent: true, atLimit: false) && cut(8, 96) == nil, "resuming speech cancels the candidate")
    stop.start(at: n)
    stop.resumeSpeech()
    receive(match(body, window: false))
    check(cut(8, 96) == nil, "discard a late result after resumption")
    stop.start(at: n)
    receive(match(punctuated))
    check(cut(2, 64) == nil && cut(2, 96) == n, "only a standalone command with both end signals can finish at 90 ms")
    stop.start(at: n)
    receive(match(predicted, tailMs: 0))
    check(!stop.shouldProbe(sampleCount: n + frameLen, energySilentFrames: 2, sileroWasQuiet: false, skipping: false),
          "one extra quiet frame is not enough for a new probe")
    check(stop.shouldProbe(sampleCount: n + 2 * frameLen, energySilentFrames: 3, sileroWasQuiet: false, skipping: false),
          "retry an unconfirmed final syllable on the third quiet frame")
    check(cut(8, 96) == nil, "a new miss supersedes the candidate")
    check(stop.shouldProbe(sampleCount: n + 480, energySilentFrames: 1, sileroWasQuiet: false, skipping: true), "start on the first quiet frame after a miss")
    check(!stop.shouldProbe(sampleCount: n + 1440, energySilentFrames: 0, sileroWasQuiet: false, skipping: true), "throttle steady noise")
    check(stop.shouldProbe(sampleCount: n + 1920, energySilentFrames: 0, sileroWasQuiet: false, skipping: true), "allow the next 30 ms tick after 100 ms")
    stop.start(at: 4 * 16000)
    receive(nil)
    check(!stop.shouldProbe(sampleCount: 4 * 16000 + 2 * frameLen, energySilentFrames: 3, sileroWasQuiet: false, skipping: false),
          "long recordings already have time to retry during the correction interval")
    stop.start(at: n)
    receive(match(Transcript(runs: [("入力ストップ", 0.0, 1.03)])))
    check(cut(2, 96) == n, "dual silence can locate an end stretched to the window edge")
}
checkTiming()

func checkRepeatedStop() {
    let session = UUID()
    func probe(_ stop: inout StopWordCheck, at ms: Int, end: Double) {
        let t = Transcript(runs: [("入力ストップ", 0, end)])
        let n = ms * 16
        stop.start(at: n)
        stop.receive((session, 1, StopWordMatch(t, words: words, sampleCount: n, window: true, clipped: false)),
                     session: session, generation: 1)
    }
    var stop = StopWordCheck()
    probe(&stop, at: 1110, end: 1.08)
    stop.resumeSpeech(at: 1230 * 16)
    // The new transcript still ends at 1140 ms, before "という" resumed at 1230 ms.
    probe(&stop, at: 1410, end: 1.14)
    check(stop.cut(sampleCount: 1470 * 16, energySilentFrames: 3) == nil, "a new recognition must not revive the previous stop")
    check(stop.shouldEnd(silent: true, atLimit: false), "stale speech cannot hold an ordinary silence timeout")
    probe(&stop, at: 1410, end: 1.38)
    check(stop.cut(sampleCount: 1650 * 16, energySilentFrames: 9) == 1410 * 16, "a later final syllable can complete the stop")
}
checkRepeatedStop()

// A lone residual echo after a stop interrupted ordinary dictation even after a fresh, identical recognition.
func checkPlaybackOnset(possibleEcho: Bool, continues: Bool) {
    var stop = StopWordCheck()
    let id = UUID(), time = 48 * frameLen
    let word = Transcript(runs: [("入力ストップ", 0, 1.2)])
    func confirm(_ n: Int) {
        stop.start(at: n)
        let m = StopWordMatch(word, words: words, sampleCount: n, window: false, clipped: false)
        stop.receive((id, 1, m), session: id, generation: 1)
    }
    confirm(time)
    stop.observeFrame(onset: true, speaking: true, possibleEcho: possibleEcho, at: time)
    check(!stop.heard, "cancel the candidate immediately even if the new sound could be an echo")
    stop.observeFrame(onset: false, speaking: continues, possibleEcho: possibleEcho, at: time + frameLen)
    check(!stop.heard, "discarded candidates cannot reactivate without a new recognition")
    confirm(time + 10 * frameLen)
    check(stop.heard == (possibleEcho && !continues), "only a single unverified playback frame can be ignored")
}
checkPlaybackOnset(possibleEcho: false, continues: false)
checkPlaybackOnset(possibleEcho: true, continues: false)
checkPlaybackOnset(possibleEcho: true, continues: true)

func checkStopAfterClick() {
    let id = UUID(), onset = 205 * frameLen, end = onset + 10 * frameLen
    let tr = Transcript(runs: [("本文", 0, 5.25), ("入力ストップ", 5.25, 6.06)])
    let word = StopWordMatch(tr, words: words, sampleCount: end, window: true, clipped: false)
    var click = [Float](repeating: 0, count: frameLen)
    for i in 80..<144 { click[i] = 800.0 / 32768 }
    func accepted(_ frame: [Float], threshold: Float = 0.005, continues: Bool = false, voice: Float = 0.02,
                  gap: Int = 2, trailingVoice: Bool = false) -> Bool {
        var stop = StopWordCheck()
        stop.noteSilero(0.7987, threshold: 0.5, energy: true)
        for _ in 1..<gap { stop.noteSilero(trailingVoice ? 0.94 : 0.02, threshold: 0.5, energy: false) }
        stop.start(at: onset - frameLen)
        let rms = (frame.reduce(0) { $0 + $1 * $1 } / Float(frameLen)).squareRoot()
        let transient = stop.possibleTransient(frame, threshold: threshold, rms: rms, quietFrames: gap, detectedVoice: voice >= 0.5)
        stop.observeFrame(onset: true, speaking: true, possibleEcho: false, at: onset,
                          possibleTransient: transient)
        stop.noteSilero(voice, threshold: 0.5, energy: true, at: onset)
        check(!stop.pending && !stop.heard, "an impulse must invalidate the in-flight result")
        stop.observeFrame(onset: false, speaking: continues, possibleEcho: false, at: onset + frameLen)
        stop.start(at: end)
        stop.receive((id, 1, word), session: id, generation: 1)
        return stop.cut(sampleCount: end, energySilentFrames: 9) == end - Int(5.25 * rate)
    }
    check(accepted(click), "a fresh stop recognition survives an isolated four-ms click")
    check(!accepted(click, continues: true), "a click followed by speech cancels the earlier word")
    check(accepted(click, voice: 0.642, trailingVoice: true), "a click during the Silero tail permits fresh recognition")
    check(!accepted(click, voice: 0.642, gap: 4), "a new voice after silence overrides a click")
    check(!accepted(click, continues: true, voice: 0.642, trailingVoice: true), "speech after a click overrides the Silero tail")
    click[180] = -0.006
    check(!accepted(click), "a quiet continuation extends the onset beyond five ms")
    let room = [Float](repeating: 0.000692, count: frameLen)
    check(accepted(room, threshold: 0.0003), "recover a stop after one quiet non-speech frame above the whisper threshold")
    check(!accepted(room, threshold: 0.0003, continues: true), "continued sound invalidates the earlier stop")
    check(!accepted(room, threshold: 0.0003, voice: 0.6), "a quiet spoken correction invalidates the earlier stop")
    let threshold: Float = 0.001048
    let noise = [Float](repeating: 0.00118, count: frameLen)
    check(accepted(noise, threshold: threshold), "a fresh stop survives one weak crossing of the whisper threshold")
    check(accepted(noise, threshold: threshold, voice: 0.5535, gap: 1), "a fading Silero tail does not confirm an isolated onset")
    check(!accepted(noise, threshold: threshold, voice: 0.5535, gap: 4), "a new Silero onset after silence revokes the stop")
    check(!accepted(noise, threshold: threshold, continues: true), "a second voiced frame confirms the weak onset")
    check(!accepted(noise, threshold: 0.0006), "a rise well above the whisper threshold still revokes the stop")
    check(!accepted([Float](repeating: 0.0051, count: frameLen)), "ordinary speech levels still revoke the stop")
}
checkStopAfterClick()

func checkTransientPreview() {
    let id = UUID(), n = 6 * 16000
    var stop = StopWordCheck()
    stop.start(at: n)
    stop.receive((id, 1, match(body)), session: id, generation: 1)
    check(stop.shouldPreview(quietFrames: 2), "show the first stop")
    var hidden = stop
    hidden.observeFrame(onset: true, speaking: true, possibleEcho: false, at: n, possibleTransient: true)
    check(!hidden.shouldPreview(quietFrames: 0), "an unshown candidate cannot light the HUD")
    stop.observeFrame(onset: true, speaking: true, possibleEcho: false, at: n, possibleTransient: true, previewShown: true)
    check(stop.shouldPreview(quietFrames: 0), "a weak transient must not flash the recording glyph")
    check(stop.cut(sampleCount: n + frameLen, energySilentFrames: 9) == nil, "the old stop cannot finish")
    var resumed = stop
    resumed.observeFrame(onset: false, speaking: true, possibleEcho: false, at: n + frameLen)
    check(!resumed.shouldPreview(quietFrames: 0), "a second voiced frame restores recording")
    stop.observeFrame(onset: false, speaking: false, possibleEcho: false, at: n + frameLen)
    stop.start(at: n + 2 * frameLen)
    check(stop.shouldPreview(quietFrames: 1), "keep the stop visible while rechecking")
    stop.observeFrame(onset: true, speaking: true, possibleEcho: false, at: n + 2 * frameLen,
                      possibleTransient: true, previewShown: true)
    check(stop.shouldPreview(quietFrames: 0), "a second transient during recheck keeps the same preview")
    stop.receive((id, 1, match(body)), session: id, generation: 1)
    check(!stop.heard, "the superseded recheck cannot finish")
    resumed = stop
    resumed.observeFrame(onset: false, speaking: true, possibleEcho: false, at: n + 3 * frameLen)
    check(!resumed.shouldPreview(quietFrames: 0), "speech after the repeated transient restores recording")
    stop.observeFrame(onset: false, speaking: false, possibleEcho: false, at: n + 3 * frameLen)
    stop.start(at: n + 4 * frameLen)
    check(stop.shouldPreview(quietFrames: 1), "keep the second recheck visible")
    stop.receive((id, 1, nil), session: id, generation: 1)
    check(!stop.shouldPreview(quietFrames: 2), "a failed recheck restores recording")
    stop.start(at: n + 6 * frameLen)
    check(!stop.shouldPreview(quietFrames: 6), "the next probe cannot revive a failed preview")

    for quietWindows in 1...3 {
        var delayed = StopWordCheck()
        delayed.noteSilero(0.9, threshold: 0.5, energy: true)
        for _ in 0..<quietWindows { delayed.noteSilero(0.02, threshold: 0.5, energy: false) }
        delayed.start(at: n)
        delayed.receive((id, 1, match(body)), session: id, generation: 1)
        delayed.observeFrame(onset: true, speaking: true, possibleEcho: false, at: n, possibleTransient: true, previewShown: true)
        delayed.noteSilero(0.02, threshold: 0.5, energy: true)
        delayed.observeFrame(onset: false, speaking: false, possibleEcho: false, at: n + frameLen)
        delayed.noteSilero(0.2, threshold: 0.5, energy: false)
        delayed.start(at: n + 2 * frameLen)
        delayed.noteSilero(0.9, threshold: 0.5, energy: false, at: n + 2 * frameLen)
        delayed.start(at: n + 10 * frameLen)
        delayed.receive((id, 1, match(body, tailMs: 330)), session: id, generation: 1)
        check(delayed.cut(sampleCount: n + 10 * frameLen, energySilentFrames: 9) == nil,
              "late voice after an isolated transient must revoke a stale stop")
    }
}
checkTransientPreview()

func checkCorrectionAfterStop() {
    let id = UUID(), count = 72 * frameLen
    // 1.2 s speech, 210 ms gap, 450 ms correction, 300 ms silence.
    for end: Double? in [nil, 1.2, 1.35, 1.5, 1.86] {
        for window in [true, false] {
            let tr = Transcript(runs: [("確認しましたと入れて送信", 0, 0.6), ("入力ストップ", 0.6, end)])
            let heard = StopWordMatch(tr, words: words, sampleCount: count, window: window, clipped: false)
            var stop = StopWordCheck()
            stop.resumeSpeech(at: 47 * frameLen)
            stop.start(at: count)
            stop.receive((id, 1, heard), session: id, generation: 1)
            let cut = stop.cut(sampleCount: count, energySilentFrames: 10, canSend: true)
            if end == 1.86 {
                check(cut == 52 * frameLen, "a stop extending to the actual last voiced frame remains valid")
            } else {
                check(cut == nil && stop.proposedCut == nil, "never remove an unexplained correction before sending")
                check(stop.shouldEnd(silent: true, atLimit: false), "discarding a stale match cannot block silence")
            }
        }
    }
}
checkCorrectionAfterStop()

// A final recognition can omit the correction after the stop word. Its clock still predates the new voice.
for length in [41760, 128160] {
    for clipped in [false, true] {
        let session = UUID()
        let utterance = Transcript(runs: [("確認しましたと入れて送信", 0, 0.6), ("入力ストップ", 0.6, 1.2)])
        let match = StopWordMatch(utterance, words: words, sampleCount: 34560, window: false, clipped: clipped)
        var checkStop = StopWordCheck()
        checkStop.start(at: length)
        checkStop.receive((session, 1, match), session: session, generation: 1)
        check(checkStop.cut(sampleCount: length, energySilentFrames: 10, canSend: true) == 24960,
              "an uninterrupted closed phrase still ends at the stop")
        checkStop.resumeSpeech(at: length - 12000)
        checkStop.start(at: length)
        checkStop.receive((session, 1, match), session: session, generation: 1)
        check(checkStop.proposedCut == nil && checkStop.cut(sampleCount: length, energySilentFrames: 10, canSend: true) == nil,
              "never strip the correction along with a stale stop from a whole or trailing utterance")
    }
}

func checkClippedEnd() {
    let t = Transcript(runs: [("散歩に行こうと思っています。", 0.0, 1.98), ("入力ストップ", 1.98, 3.0)])
    let session = UUID(), offset = 5880 * 16
    let result = StopWordMatch(t, words: words, sampleCount: 3 * 16000, window: true, clipped: true)
    var stop = StopWordCheck()
    stop.noteSilero(0.99, threshold: 0.5, energy: true)
    stop.start(at: offset)
    stop.receive((session, 7, result), session: session, generation: 7)
    for p: Float in [0.96, 0.30, 0.065, 0.02] { stop.noteSilero(p, threshold: 0.5, energy: false) }
    check(stop.heard && stop.sileroQuiet, "recognize and acknowledge the clipped candidate")
    check(stop.cut(sampleCount: offset + 6 * frameLen, energySilentFrames: 6) == nil, "keep the 210 ms continuation")
    let closed = offset + 6 * frameLen
    check(stop.shouldRecheckClosed(48000, at: closed, energySilentFrames: 5), "recheck an unchecked voiced frame")
    check(stop.shouldRecheckClosed(64000, at: closed, energySilentFrames: 6), "a longer phrase can expose an opening quote")
    if stop.shouldRecheckClosed(48000, at: closed, energySilentFrames: 6) {
        stop.start(at: closed)
        stop.receive((session, 7, nil), session: session, generation: 7)
    }
    var resumed = stop
    resumed.resumeSpeech(at: offset + 6 * frameLen)
    check(resumed.shouldRecheckClosed(48000, at: closed, energySilentFrames: 6), "a new voice permits another closed check")
    check(resumed.cut(sampleCount: offset + 9 * frameLen, energySilentFrames: 9) == nil, "the continuation invalidates the candidate")
    check(stop.cut(sampleCount: offset + 9 * frameLen, energySilentFrames: 9) == 16320, "a true stop still cuts at the same sample")
}
checkClippedEnd()

func checkSteadyBackground() {
    let id = UUID(), n = 6 * 16000
    func cut(frames: Int = 9, floor: Float = 0.0062, rms: Float? = 0.006, interruption: Float = 0.02,
             canSend: Bool = false, timed: Bool = true, newWord: Bool = false) -> Int? {
        var stop = StopWordCheck()
        stop.noteSilero(0.9, threshold: 0.5, energy: true)
        let candidate = timed ? match(body, tailMs: 0, clipped: true) : match(noEnd, window: false)
        stop.start(at: n)
        stop.receive((id, 1, candidate), session: id, generation: 1)
        for i in 0..<frames {
            stop.observeFrame(onset: newWord && i == 4, speaking: true, possibleEcho: false,
                              at: n + i * frameLen, backgroundRMS: i == 4 ? rms : floor)
            if i > 0 { stop.noteSilero(i == 4 ? interruption : 0.02, threshold: 0.5, energy: true) }
        }
        return stop.cut(sampleCount: n + frames * frameLen, energySilentFrames: 0, canSend: canSend)
    }
    check(cut() == 8000, "a quiet fan cannot hold an actual stop until the fan shuts off")
    check(cut(floor: 0.000626, rms: 0.001825) == 8000, "weak room noise can fluctuate throughout a verified pause")
    check(cut(floor: 0.000626, rms: 0.001825, interruption: 0.4) == nil, "possible quiet speech must reset the pause")
    check(cut(floor: 0.001825, rms: 0.000626, newWord: true) == nil, "a quiet continuation still revokes the stop")
    check(cut(floor: 0.000626, rms: 0.003) == nil, "a louder onset breaks the weak background")
    check(cut(frames: 8) == nil, "keep the correction interval in steady noise")
    check(cut(rms: 0.009) == nil && cut(rms: nil) == nil, "a changing level or playback breaks the noise floor")
    check(cut(interruption: 0.4) == nil, "require consecutive low speech probabilities")
    check(cut(canSend: true) == nil && cut(timed: false) == nil, "no noise fallback for sends or uncertain timing")
    check(cut(newWord: true) == nil, "a resumed word still revokes the match")
}
checkSteadyBackground()

func checkFluctuatingRoom() {
    let id = UUID(), n = 6 * 16000
    let levels: [Float] = [0.00020, 0.00030, 0.00045, 0.00037, 0.00029, 0.00008, 0.00020, 0.00047, 0.00057, 0.00048, 0.00036]
    for threshold: Float in [0.0001, 0.0004] {
        var stop = StopWordCheck()
        stop.noteSilero(0.9, threshold: 0.5, energy: true)
        stop.start(at: n)
        stop.receive((id, 1, match(body, tailMs: 120, clipped: true)), session: id, generation: 1)
        var gap = 0
        for (i, rms) in levels.enumerated() {
            let at = n + i * frameLen
            let energy = rms > threshold
            let onset = energy && gap > 0
            let transient = onset && stop.possibleTransient([Float](repeating: rms, count: frameLen),
                threshold: threshold, rms: rms, quietFrames: gap, detectedVoice: false)
            stop.observeFrame(onset: onset, speaking: energy, possibleEcho: false, at: at,
                              possibleTransient: transient, backgroundRMS: rms)
            stop.noteSilero(0.04, threshold: 0.5, energy: energy, at: at)
            gap = energy ? 0 : gap + 1
        }
        let end = n + levels.count * frameLen
        var correction = stop
        correction.noteSilero(0.9, threshold: 0.5, energy: true, at: end)
        correction.start(at: end + frameLen)
        correction.receive((id, 1, match(body, tailMs: 480, clipped: true)), session: id, generation: 1)
        check(correction.cut(sampleCount: end + 10 * frameLen, energySilentFrames: 9) == nil,
              "a new voice over fluctuating noise must invalidate an earlier stop")
        stop.start(at: end)
        stop.receive((id, 1, match(body, tailMs: 450, clipped: true)), session: id, generation: 1)
        check(stop.cut(sampleCount: end, energySilentFrames: gap) != nil,
              "repeated weak noise must not invalidate the same stop at threshold \(threshold)")
    }
}
checkFluctuatingRoom()

func checkSileroCorrection() {
    let id = UUID(), n = 6 * 16000
    var stop = StopWordCheck()
    stop.noteSilero(0.9, threshold: 0.5, energy: true)
    for i in 0..<15 {
        let sample = n + i * frameLen
        stop.observeFrame(onset: false, speaking: true, possibleEcho: false, at: sample, backgroundRMS: 0.006)
        if i != 0 && i != 12 {
            stop.noteSilero(i == 4 || i == 5 ? 0.9 : 0.02, threshold: 0.5, energy: true, at: sample)
        }
    }
    let end = n + 15 * frameLen
    func cut(tailMs: Int) -> Int? {
        stop.start(at: end)
        stop.receive((id, 1, match(body, tailMs: tailMs, clipped: true)), session: id, generation: 1)
        return stop.cut(sampleCount: end, energySilentFrames: 0)
    }
    check(cut(tailMs: 450) == nil, "a new recognition cannot erase a correction heard only by Silero over a fan")
    check(cut(tailMs: 270) != nil, "a later stop that covers the new syllable can finish")
}
checkSileroCorrection()

func checkStopWindow() throws {
    let cfg = try JSONDecoder().decode(Config.self, from: Data(#"{"wakeWords":["音声入力"],"command":"true"}"#.utf8))
    var seg = Segmenter(cfg: cfg)
    let voice = [Float](repeating: 0.08, count: frameLen)
    let quiet = [Float](repeating: 0, count: frameLen)
    let full = 6 * Int(rate)
    for _ in 0..<120 { _ = seg.push(voice) }
    let rolling = seg.stopWindow(for: full)
    check(rolling.rolling && rolling.count == 48000, "a long continuous utterance retains the rolling window")
    for _ in 0..<10 { _ = seg.push(quiet) }
    check(seg.stopWindow(for: full).rolling, "a completed utterance leaves no new prefix to feed")
    for _ in 0..<4 { _ = seg.push(quiet) }
    for _ in 0..<20 { _ = seg.push(voice) }
    let last = seg.stopWindow(for: full)
    check(!last.rolling && last.count == 48000 + 24 * frameLen,
          "a stable prefix must retain the previous three seconds with the new phrase and its preroll")
    let quote = [Float](repeating: 0, count: full - 26 * frameLen) + voice + quiet
    let recording = quote + [Float](repeating: 0, count: 24 * frameLen)
    let closed = seg.stopWindow(for: full, closed: 24 * frameLen)
    check(closed.count == 48000 && !closed.rolling,
          "the final recognition preserves the last three seconds without repeating an older stop")
    check(seg.stopWindow(for: full, closed: 51000).count == 51000, "preserve the whole long closed utterance")
    for count in [last.count, closed.count] {
        let introduction = recording.suffix(count).contains(voice[0]) ? "例は「" : ""
        let heard = Transcript(runs: [(introduction, 0, 0.6), ("入力ストップ", 0.6, 1.2)])
        check(StopWordMatch(heard, words: words, sampleCount: count, window: true, clipped: true) == nil,
              "an opening quote before the pause protects a stop word in both recognition paths")
    }
    let short = seg.stopWindow(for: 30 * frameLen)
    check(!short.rolling && short.count == 30 * frameLen, "short recordings preserve the whole context")
    check(seg.stopWindow(for: 8 * frameLen).count == 8 * frameLen, "never include samples cut with the wake word")
}
try checkStopWindow()

func checkLateOnset() {
    let quiet = [Float](repeating: 0, count: frameLen)
    var onset = quiet
    onset[frameLen - 1] = -0.0076
    func wait(_ samples: [Float]) -> Bool {
        StopWordCheck.mayBeResuming(samples, threshold: 0.005)
    }
    check(wait(quiet + onset), "a very late new onset can be quiet on average")
    check(!wait(onset + quiet) && !wait(onset + onset), "a transient only buys one frame")
    check(!wait(quiet + quiet), "do not delay a quiet end")
}
checkLateOnset()

func checkDetectorBoundary() {
    let valid = StopDetection(word: "ストップ", startSample: 8000, endSample: 16000, standalone: false, confidence: 0.9, source: "test")
    let match = StopWordMatch(detection: valid, sampleCount: 16480, window: true, clipped: true)
    check(match?.cut == 8480, "StopWordMatch(detection:) computes cut from startSample")

    let oobStart = StopDetection(word: "ストップ", startSample: 16480, endSample: 16480, standalone: false, confidence: 0.9, source: "test")
    check(StopWordMatch(detection: oobStart, sampleCount: 16480, window: true, clipped: true) == nil,
          "StopWordMatch rejects startSample >= sampleCount")

    let oobEnd = StopDetection(word: "ストップ", startSample: 8000, endSample: 17000, standalone: false, confidence: 0.9, source: "test")
    check(StopWordMatch(detection: oobEnd, sampleCount: 16480, window: true, clipped: true) == nil,
          "StopWordMatch rejects endSample > sampleCount")

    let missingEnd = StopDetection(word: "ストップ", startSample: 8000, endSample: nil, standalone: false, confidence: 0.9, source: "test")
    check(StopWordMatch(detection: missingEnd, sampleCount: 16480, window: true, clipped: true) == nil,
          "StopWordMatch rejects missing endSample for window")
    check(StopWordMatch(detection: missingEnd, sampleCount: 16480, window: false, clipped: false)?.cut == 8480,
          "StopWordMatch accepts missing endSample for closed utterance")

    let stopTr = Transcript(runs: [("今日は", 0.0, 0.5), ("ストップ", 0.5, 1.0)])
    let detStop = TranscriptStopWordDetector.detect(transcript: stopTr, words: ["ed", "ストップ"], sampleCount: 16480, window: true, clipped: false)
    check(detStop?.word == "ストップ" && detStop?.startSample == 8000 && detStop?.endSample == 16000,
          "TranscriptStopWordDetector matches ストップ")

    let edTr = Transcript(runs: [("確認します", 0.0, 0.6), ("ed", 0.6, 0.95)])
    let detEd = TranscriptStopWordDetector.detect(transcript: edTr, words: ["ed", "ストップ"], sampleCount: 16480, window: true, clipped: false)
    check(detEd?.word == "ed" && detEd?.startSample == 9600 && detEd?.endSample == 15200,
          "TranscriptStopWordDetector matches ed")

    let zeroDur = Transcript(runs: [("はい", 0.0, 0.4), ("ストッ", 0.4, 0.8), ("プ", 0.8, 0.8)])
    check(TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 12800, window: true, clipped: false, allowZeroDurationTail: false) == nil,
          "allowZeroDurationTail false rejects zero-duration final run with 0 ms trailing silence")
    check(TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 13760, window: true, clipped: false, allowZeroDurationTail: false) == nil,
          "allowZeroDurationTail false rejects zero-duration final run with 60 ms trailing silence")
    check(TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 14720, window: true, clipped: false, allowZeroDurationTail: false)?.word == "ストップ",
          "allowZeroDurationTail false accepts zero-duration final run once >= 90 ms silence follows")
    check(TranscriptStopWordDetector.detect(transcript: zeroDur, words: ["ストップ"], sampleCount: 12800, window: true, clipped: false, allowZeroDurationTail: true)?.word == "ストップ",
          "allowZeroDurationTail true accepts zero-duration final run with 0 ms trailing silence")

    for second in [Double.nan, .infinity, -.infinity, 1e300] {
        let bad = Transcript(runs: [("本文", 0.0, 0.5), ("ス", 0.6, 0.7), ("ト", second, second), ("ップ", 0.8, 0.9)])
        let detection = TranscriptStopWordDetector.detect(transcript: bad, words: ["ストップ"], sampleCount: 16000, window: false, clipped: false)
        check(detection?.startSample == 9600 && detection?.secondLetter == 9600, "a second letter at \(second) falls back to the start")
    }
    let endless = Transcript(runs: [("。", 0.0, .infinity), ("ストップ", 0.5, 0.9)])
    check(stopWordStart(endless, stopWords: ["ストップ"]) == nil, "stopWordStart is never infinite")
    let marks = "あ" + String(repeating: "。", count: 24) + "x"
    let began = Date()
    check(withoutSpokenStop(marks, words: ["。"]) == marks && Date().timeIntervalSince(began) < 1, "a stop word of marks alone matches nothing, quickly")

    struct FixedDetector: StopWordDetector {
        let id: String
        let result: StopDetection?
        func detect(_ input: StopDetectionInput) async -> StopDetection? { result }
    }
    let semaphore = DispatchSemaphore(value: 0)
    let fallback = StopDetection(word: "ed", startSample: 8000, endSample: 14000, standalone: false, confidence: 0.8, source: "second")
    let third = StopDetection(word: "ストップ", startSample: 4000, endSample: 14000, standalone: false, confidence: 0.9, source: "third")
    let composite = CompositeStopDetector(detectors: [
        FixedDetector(id: "first", result: nil),
        FixedDetector(id: "second", result: fallback),
        FixedDetector(id: "third", result: third),
    ])
    let input = StopDetectionInput(samples: [Float](repeating: 0, count: 16480), stopWords: ["ed", "ストップ"], clipped: false, kind: .window)
    Task {
        let got = await composite.detect(input)
        check(got == fallback, "CompositeStopDetector returns the first non-nil match")
        semaphore.signal()
    }
    semaphore.wait()
}
checkDetectorBoundary()

if failures > 0 { exit(1) }
print("PASS stop words (\(checks) checks)")
