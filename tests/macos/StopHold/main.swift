// Every order of up to 6 events through the real StopHold and PasteTicket, driven as the frame loop drives them.
// The recognizer is replaced by what was really said, so each result is the one a perfect listening would give.
// Build and run (on macOS): python3 -m unittest tests/test_stop_hold.py
import Foundation

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok, failures < 10 { print("FAIL \(what())") }
    if !ok { failures += 1 }
}

enum Event: Character, CaseIterable {
    case word = "w", stop = "s", echo = "e", noise = "n", quiet = "q", finish = "f", result = "r"
}

/// (short window, long window) texts and whether each is a stop command by itself, then the text in front of the stop the
/// listening must decide on, nil for no stop. A phrase is a short window that a pause parts from the words before it.
func windows() {
    let cases: [(short: (String, Bool), long: (String, Bool), phrase: Bool, before: String?, why: String)] = [
        (("ストップ", true), ("散歩に行きます。ストップ。", true), false, "散歩に行きます", "both hear it"),
        (("ストップ", true), ("散歩に行きますトップ", false), false, "", "ます plus a misheard トップ is not a joined word"),
        (("トップ", true), ("散歩に行きますトップ", true), false, "散歩に行きます", "heard as an alternative only"),
        (("ストップ", true), ("かぎかっこ「散歩に行きます。ストップ", false), false, "かぎかっこ散歩に行きます", "an open quote does not hide the stop"),
        (("ストップ", true), ("", false), false, "", "the long window heard nothing"),
        (("ストップ", true), ("東京から大阪までノンストップ", false), false, nil, "ノンストップ"),
        (("ストップ", true), ("聞いていた音楽をストップ", false), false, nil, "音楽をストップ"),
        (("ストップ", true), ("聞いていた音楽をストップ", false), true, "聞いていた音楽を", "音楽を, a pause, ストップ"),
        (("ストップ", true), ("公園までダッシュストップ", false), false, nil, "ダッシュストップ"),
        (("ストップ", true), ("公園までダッシュストップストップ", false), false, "公園までダッシュストップ", "the stop word again"),
        (("音楽をストップ", false), ("昨日は音楽をストップ", false), true, nil, "a pause before 音楽をストップ"),
        (("", false), ("散歩に行きます", false), false, nil, "nobody heard it"),
    ]
    for one in cases {
        for words in [["ストップ"], ["ストップ", "すとっぷ"]] {
            func window(_ count: Int, _ heard: (text: String, stop: Bool), phrase: Bool = false) -> StopWindow {
                let before = normalize(heard.text).replacingOccurrences(of: "ス?トップ$", with: "", options: .regularExpression)
                return StopWindow(count: count, text: heard.text, stop: heard.stop ? StopDetection(
                    word: "ストップ", startSample: 10, endSample: count - 10, standalone: before.isEmpty, confidence: 1, source: "test", before: before, secondLetter: 20) : nil, phrase: phrase)
            }
            let heard = [window(100, one.short, phrase: one.phrase), window(200, one.long)]
            for order in [heard, heard.reversed()] {
                let stop = StopHold.heardStop(order, sampleCount: 300, stopWords: words)
                check(stop?.before == one.before, "windows \(words): \(one.why): \(stop?.before ?? "no stop")")
                if stop != nil { check(stop?.sound == 220..<290 && stop?.end == 290, "the stop word is placed in the recording: \(one.why)") }
            }
        }
    }
}

/// What Apple Speech wrote for real recordings and synthetic speech: the audio behind the stop word by itself, then the
/// last 1.5, 3 and 6 s of the recording.
func wordsBehind() {
    let cases: [(after: String, windows: [String], before: String, on: Bool)] = [
        ("です", ["ロックです", "散歩に行きますストップです", "公園まで散歩に行きますストップです"], "散歩に行きます", true),
        ("です", ["ドップです", "散歩に行きますトップです", "公園まで散歩に行きますトップです"], "散歩に行きます", true),
        ("という", ["ストップという", "ストップ", "散歩に行きますストップ"], "散歩に行きます", true),
        ("あしたの予定", ["あしたの予定", "ストップ", "散歩に行きますストップ"], "散歩に行きます", true),
        ("", ["新しいストップウォッチ", "駅前のお店で新しいストップウォッチ", "駅前のお店で新しいストップウォッチ"], "店で新しい", true),
        ("ロッチ", ["ストップどっち", "ストップ", "新しいストップ"], "新しい", true),
        // Room noise after a real stop word.
        ("はい", ["はい", "ストップ", "散歩に行きますストップ"], "散歩に行きます", false),
        ("", ["はい", "ストップ", "行きますテスト"], "散歩に行きます", false),
        ("ピ", ["", "ストップ", "散歩に行きますストップ"], "散歩に行きます", false),
        ("", ["ストップ", "ストップは", "散歩に行きますストップ"], "散歩に行きます", false),
        // The end of the stop word, and the stop word said again.
        ("トップ", ["行きますトップ", "散歩に行きますストップ", "公園まで散歩に行きますストップ"], "散歩に行きます", false),
        ("プ", ["ストップ", "散歩に行きますストップ", "散歩に行きますストップ"], "散歩に行きます", false),
        ("ストップ", ["ストップストップ", "散歩に行きますストップストップ", "散歩に行きますストップストップ"], "散歩に行きます", false),
        ("", ["", "", ""], "", false),
        // A wake word, from its first letters on.
        ("音声", ["ストップ音声", "散歩に行きますストップ音声", "散歩に行きますストップ音声"], "散歩に行きます", false),
        ("音声入力明日の", ["音声入力明日の", "ストップ音声入力明日の", "散歩に行きますストップ音声入力明日の"], "散歩に行きます", false),
        ("音楽を", ["ストップ音楽を", "散歩に行きますストップ音楽を", "散歩に行きますストップ音楽を"], "散歩に行きます", true),
    ]
    for one in cases {
        let stop = HeardStop(sound: 0..<1, end: 1, before: one.before)
        check(StopHold.wentOn(after: one.after, windows: one.windows, stop: stop, stopWords: ["ed", "入力ストップ", "ストップ"], wakeWords: ["音声入力"]) == one.on,
              "words behind the stop word: \(one.after) \(one.windows)")
    }
}

struct World {
    var hold = StopHold()
    var audio: [Event] = []      // one per frame
    var listening: Int?          // samples the running listening covers
    var known = 0                // frames a finished listening covered
    var pasted = false

    func lastWord(_ frames: Int) -> Int? { audio.prefix(frames).lastIndex { $0 != .quiet && $0 != .noise } }
    func endsWithStop(_ frames: Int) -> Bool { lastWord(frames).map { audio[$0] == .stop } ?? false }

    mutating func frame(_ sound: Event) {
        audio.append(sound)
        let count = audio.count * frameLen
        hold.observe(voice: sound != .quiet, own: sound != .quiet && sound != .echo, sampleCount: count)
        if hold.startListening(sampleCount: count, quiet: sound == .quiet) { listening = count }
    }

    mutating func finish(_ order: String) {
        guard let end = listening else { return }
        listening = nil
        known = end / frameLen
        guard let stop = hold.stop else {
            // The recognizer cannot tell whose stop word it is.
            let heard = lastWord(known).flatMap { [.stop, .echo].contains(audio[$0]) ? HeardStop(sound: $0 * frameLen..<($0 + 1) * frameLen, end: ($0 + 1) * frameLen, before: "") : nil }
            let ticket = hold.finishListening(heard: heard)
            check((ticket != nil) == endsWithStop(known), "\(order): the user's stop word must stop at once, and nothing else may")
            return
        }
        let after = audio[(stop.heard.end / frameLen)..<known]
        let resumed = hold.finishListening(wentOn: after.contains(.word))
        check(resumed == after.contains(.word), "\(order): only words after the stop take it back")
        check(stop.ticket.verdict == (resumed ? .discard : nil), "\(order): the ticket must say the same")
    }

    mutating func result(_ order: String) async {
        guard let ticket = hold.stop?.ticket else { return }
        let verdict = await ticket.decide(limit: .zero)
        check(verdict == .paste, "\(order): an open stop pastes")
        check(!ticket.revoke(), "\(order): nothing takes a paste back")
        pasted = true
    }
}

func run() async {
    windows()
    wordsBehind()
    let events = Event.allCases
    for length in 1...6 {
        for number in 0..<Int(pow(Double(events.count), Double(length))) {
            var world = World(), rest = number, order = ""
            for _ in 0..<length where !world.pasted {
                let event = events[rest % events.count]
                rest /= events.count
                order.append(event.rawValue)
                switch event {
                case .finish: world.finish(order)
                case .result: await world.result(order)
                default: world.frame(event)
                }
                if world.hold.stop == nil, let newest = world.audio.lastIndex(where: { $0 != .quiet }) {
                    check(world.hold.settled == (world.listening == nil && world.known > newest), "\(order): settled means the newest sound was heard")
                }
            }
            // The user falls silent: whatever happened before, a stop word said last must still stop the recording.
            guard !world.pasted else { continue }
            for _ in 0..<3 { world.frame(.quiet); world.finish(order + "|") }
            if world.endsWithStop(world.audio.count) { check(world.hold.stop != nil, "\(order): silence after a stop word must stop") }
            let said = world.audio.last { [.word, .stop].contains($0) }
            check(world.hold.stop == nil || said == .stop, "\(order): nothing but the user's last word stops")
        }
    }

    // A pause is listened to again and again, but not once the shortest window holds only silence.
    var hold = StopHold()
    hold.observe(voice: true, own: true, sampleCount: frameLen)
    check(!hold.startListening(sampleCount: frameLen, quiet: false), "no listening while the user talks")
    var looks = 0
    for frame in 2...200 where hold.startListening(sampleCount: frame * frameLen, quiet: true) {
        _ = hold.finishListening(heard: nil)
        looks += 1
    }
    check(looks == 1500 / 30 - 1, "one pause is listened to for 1.5 s, not \(looks) frames")

    // A listening can hear the stop word and drop the "です" it already covers. Another one must follow.
    hold = StopHold()
    for frame in 1...3 { hold.observe(voice: true, own: true, sampleCount: frame * frameLen) }
    _ = hold.startListening(sampleCount: 3 * frameLen, quiet: true)
    check(hold.finishListening(heard: HeardStop(sound: 0..<2 * frameLen, end: 2 * frameLen, before: "")) != nil, "the stop word stops")
    check(hold.startListening(sampleCount: 3 * frameLen, quiet: false), "voice behind the stop word is listened to again")
    check(hold.finishListening(wentOn: true) && hold.stop == nil, "and takes the stop back")

    // The user's words, then a video that says the stop word.
    hold = StopHold()
    for frame in 1...20 { hold.observe(voice: true, own: frame <= 8, sampleCount: frame * frameLen) }
    _ = hold.startListening(sampleCount: 20 * frameLen, quiet: true)
    check(hold.finishListening(heard: HeardStop(sound: 10 * frameLen..<18 * frameLen, end: 18 * frameLen, before: "")) == nil, "a video cannot stop the recording")

    let clock = ContinuousClock()
    let quick = PasteTicket()
    var took = await clock.measure { check(await quick.decide(limit: .seconds(5)) == .paste, "nothing unheard: paste") }
    check(took < .milliseconds(100), "nothing unheard: no wait")
    let slow = PasteTicket()
    slow.note(unheard: true)
    took = await clock.measure { check(await slow.decide(limit: .milliseconds(100)) == .paste, "still unheard at the limit: paste") }
    check(took >= .milliseconds(100) && took < .seconds(2), "the wait is bounded")
    for discard in [true, false] {
        let ticket = PasteTicket()
        ticket.note(unheard: true)
        Task { try? await Task.sleep(for: .milliseconds(30)); if discard { _ = ticket.revoke() } else { ticket.note(unheard: false) } }
        took = await clock.measure { check(await ticket.decide(limit: .seconds(5)) == (discard ? .discard : .paste), "the listening decides within the wait") }
        check(took < .seconds(2), "the wait ends with the listening")
    }
}

let done = DispatchSemaphore(value: 0)
Task { await run(); done.signal() }
done.wait()
if failures > 0 { print("FAIL stop hold (\(failures) of \(checks))"); exit(1) }
print("PASS stop hold (\(checks) checks)")
