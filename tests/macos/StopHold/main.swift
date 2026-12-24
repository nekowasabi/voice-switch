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

enum Event: Character, CaseIterable { case word = "w", stop = "s", noise = "n", quiet = "q", finish = "f", result = "r" }

/// (short window, long window) texts and whether each is a stop command by itself, then what the listening must decide.
func windows() {
    let cases: [(short: (String, Bool), long: (String, Bool), stop: Bool, why: String)] = [
        (("ストップ", true), ("散歩に行きます。ストップ。", true), true, "both hear it"),
        (("ストップ", true), ("散歩に行きますトップ", false), true, "ます plus a misheard トップ is not a joined word"),
        (("トップ", true), ("散歩に行きますトップ", true), true, "heard as an alternative only"),
        (("ストップ", true), ("かぎかっこ「散歩に行きます。ストップ", false), true, "an open quote does not hide the stop"),
        (("ストップ", true), ("", false), true, "the long window heard nothing"),
        (("ストップ", true), ("東京から大阪までノンストップ", false), false, "ノンストップ"),
        (("ストップ", true), ("聞いていた音楽をストップ", false), false, "音楽をストップ"),
        (("", false), ("散歩に行きます", false), false, "nobody heard it"),
    ]
    for one in cases {
        for words in [["ストップ"], ["ストップ", "すとっぷ"]] {
            let heard = [(count: 1, text: one.short.0, stop: one.short.1), (count: 2, text: one.long.0, stop: one.long.1)]
            check(StopHold.heardStop(heard, stopWords: words) == one.stop, "windows \(words): \(one.why)")
            check(StopHold.heardStop(heard.reversed(), stopWords: words) == one.stop, "windows in the other order: \(one.why)")
        }
    }
}

struct World {
    var hold = StopHold()
    var audio: [Event] = []      // one per frame
    var listening: Int?          // samples the running listening covers
    var known = 0                // frames a finished listening covered
    var pasted = false

    func endsWithStop(_ frames: Int) -> Bool { audio.prefix(frames).last { $0 != .quiet && $0 != .noise } == .stop }

    mutating func frame(_ sound: Event) {
        audio.append(sound)
        let count = audio.count * frameLen
        hold.observe(voice: sound != .quiet, sampleCount: count)
        if hold.startListening(sampleCount: count, quiet: sound == .quiet) { listening = count }
    }

    mutating func finish(_ order: String) {
        guard let end = listening else { return }
        listening = nil
        known = end / frameLen
        guard let stop = hold.stop else {
            let ticket = hold.finishListening(heardStop: endsWithStop(known))
            check((ticket != nil) == endsWithStop(known), "\(order): a heard stop word must stop at once, and nothing else may")
            return
        }
        let after = audio[(stop.end / frameLen)..<known]
        let resumed = hold.finishListening(agreedCharacters: after.contains { $0 == .word || $0 == .stop } ? 4 : 0)
        check(resumed == after.contains { $0 == .word || $0 == .stop }, "\(order): only words after the stop take it back")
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
                if !world.pasted, let newest = world.audio.lastIndex(where: { $0 != .quiet }) {
                    check(world.hold.settled == (world.listening == nil && world.known > newest), "\(order): settled means the newest sound was heard")
                }
            }
            // The user falls silent: whatever happened before, a stop word said last must still stop the recording.
            guard !world.pasted else { continue }
            for _ in 0..<3 { world.frame(.quiet); world.finish(order + "|") }
            check((world.hold.stop != nil) == world.endsWithStop(world.audio.count), "\(order): silence after a stop word must stop")
        }
    }

    // A pause is listened to again and again, but not once the shortest window holds only silence.
    var hold = StopHold()
    hold.observe(voice: true, sampleCount: frameLen)
    check(!hold.startListening(sampleCount: frameLen, quiet: false), "no listening while the user talks")
    var looks = 0
    for frame in 2...200 where hold.startListening(sampleCount: frame * frameLen, quiet: true) {
        _ = hold.finishListening(heardStop: false)
        looks += 1
    }
    check(looks == 1500 / 30 - 1, "one pause is listened to for 1.5 s, not \(looks) frames")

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
