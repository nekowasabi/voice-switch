// TriageService end to end with Jev's HTTP 200 stubbed through a URLProtocol (as tests/jev_contract/main.swift does):
// the real classification, restore and cache, checked by the stage each row ends in and how many sends ran.
// Built and run by tests/triage_service_cases.py. Usage: triage-service <Resources/triage_questions.json>
import Foundation
import Synchronization

var failures = 0
func fail(_ message: String) {
    failures += 1
    print("FAIL triage service: \(message)")
}

guard CommandLine.arguments.count == 2 else {
    print("usage: triage-service <Resources/triage_questions.json>")
    exit(2)
}
let questions = URL(fileURLWithPath: CommandLine.arguments[1])

/// Serves the current body as Jev's HTTP 200 and counts the requests that reached it.
final class StubJev: URLProtocol {
    static let served = Mutex((body: Data(), hits: 0, destinations: [String]()))

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.typesafe.ai" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
        stream.open()
        defer { stream.close() }
        let json = (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any]
        let context = json?["state"] as? [String: Any]
        let route = context?["route"] as? [String: String]
        let body = Self.served.withLock { state in
            if let destination = route?["destination"] { state.destinations.append(destination) }
            state.hits += 1
            return state.body
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

func serve(_ body: Data) { StubJev.served.withLock { $0 = (body: body, hits: 0, destinations: []) } }
var hits: Int { StubJev.served.withLock { $0.hits } }

/// A sure, light computer_change request said with a wake word: it goes out on its own once its 0 s grace ends.
let nine: [String: Double] = [
    "wants_action": 0.95, "is_filler": 0.02, "kind_self_task": 0.02, "kind_look_up": 0.02, "kind_write_text": 0.02,
    "kind_computer_change": 0.95, "kind_delegate": 0.02, "needs_local": 0.05, "keep_note": 0.05,
]
let table = nine.filter { TriageClassifier.questionIDs.contains($0.key) }

func body(_ answers: [String: Double], extra: [String: Any] = [:]) -> Data {
    let typed = answers.mapValues { ["type": "noul", "noul": $0] as [String: Any] }.merging(extra) { _, given in given }
    return (try? JSONSerialization.data(withJSONObject: ["answers": typed, "model": "jev-latest"])) ?? Data()
}

final class Sends {
    var count = 0
    var succeeds = true
    var texts: [String] = []
    var commands: [String] = []  // where each send went, by its route's command
}

/// Candidates told apart by command and name, as a config lists them.
let stubs = ["A": "/usr/bin/true", "B": "/usr/bin/env true", "C": "/bin/echo"]
func candidates(_ names: [String]) -> String {
    "[" + names.map { "{\"command\": \"\(stubs[$0] ?? "")\", \"heavy\": false, \"name\": \"\($0)\"}" }
        .joined(separator: ", ") + "]"
}

@MainActor
final class Run {
    let home: URL
    let sends = Sends()
    let service: TriageService

    convenience init?(home: URL, grace: Double, kind: String = "computer_change", command: String = "/usr/bin/true",
                      routes: String? = nil) {
        let route = routes ?? "{\"command\": \"\(command)\", \"heavy\": false, \"name\": \"stub\"}"
        let json = "{\"enabled\": true, \"graceSeconds\": \(grace), \"routes\": {\"\(kind)\": \(route)}}"
        guard let settings = try? JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8)) else { return nil }
        self.init(home: home, settings: settings)
    }

    init(home: URL, settings: TriageSettings) {
        self.home = home
        let sends = sends
        service = TriageService(settings: settings, journalDir: home.appendingPathComponent("journal").path, home: home,
                                questionsURL: { questions }, runAction: { action, text, _, _ in
                                    sends.texts.append(text)
                                    sends.count += 1
                                    if case .command(let command) = action.delivery { sends.commands.append(command) }
                                    return sends.succeeds
                                })
        service.start()
    }

    func stage(_ id: UUID) -> TriageExecution.Stage? { service.stage(of: id.uuidString.lowercased()) }

    func reasons(_ id: UUID) -> [String]? { service.review.first { $0.id == id.uuidString.lowercased() }?.reasons }

    /// Spins the main run loop until the row leaves the waiting stages (by default said, pending and executing), then a
    /// little more for a late send.
    func settle(_ id: UUID, waiting: [TriageExecution.Stage] = [.said, .pending, .approved, .executing, .ran]) {
        let end = Date().addingTimeInterval(10)
        while Date() < end, stage(id).map(waiting.contains) ?? true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    @discardableResult
    func say(_ id: UUID = UUID(), text: String = "画面を明るくして") -> UUID {
        DictationHistory.shared.add(id: id, text: "\(text) \(id.uuidString.prefix(8))",
                                    origin: WakeOrigin(rule: .strict, inputIdleSeconds: nil))
        return id
    }
}

func freshHome(_ name: String) -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("triage-service-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

@MainActor
func expect(_ name: String, _ run: Run, _ id: UUID, stage: TriageExecution.Stage, sends: Int, reasons: [String]? = nil) {
    let got = run.stage(id)
    if got != stage || run.sends.count != sends {
        fail("\(name): stage \(got.map(\.rawValue) ?? "nil"), \(run.sends.count) sends; want \(stage.rawValue), \(sends) sends")
    }
    if let reasons, run.reasons(id) != reasons {
        fail("\(name): reasons \(run.reasons(id) ?? []), want \(reasons)")
    }
}

@MainActor
func expectStarts(_ run: Run, _ expected: [String]) {
    let file = run.home.appendingPathComponent("Library/Application Support/voice-switch/proposals.jsonl")
    do {
        let rows = try Data(contentsOf: file).split(separator: 10).map {
            try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] ?? [:]
        }
        let starts = rows.filter { $0["stage"] as? String == "executing" }
        let triggers = starts.map { $0["sendTrigger"] as? String ?? "unknown" }
        if triggers != expected || rows.contains(where: { $0["stage"] as? String != "executing" && $0["sendTrigger"] != nil }) {
            fail("send starts: \(triggers), want \(expected) on executing rows only")
        }
    } catch { fail("send starts: \(error)") }
}

URLProtocol.registerClass(StubJev.self)
setenv("TYPESAFE_API_KEY", "k-triage-service", 1)  // requestJev is off without a key; the stub answers before any network
var runs: [Run] = []  // a service whose row is still pending keeps its timer; holding it keeps the cases apart
@MainActor
func run(_ name: String, home: URL? = nil, grace: Double = 0, kind: String = "computer_change",
         command: String = "/usr/bin/true", routes: String? = nil) -> Run? {
    guard let made = Run(home: home ?? freshHome(name), grace: grace, kind: kind, command: command, routes: routes) else {
        fail("\(name): the triage settings did not load")
        return nil
    }
    runs.append(made)
    return made
}

// Top-level code is not isolated in Swift 5 mode; the service and its timers live on the main actor.
@MainActor
func runCases() {
    // 1. The classification read, Jev answering over HTTP 200.
    let failed = ["振り分けに失敗"]
    if let r = run("nine") {
        serve(body(nine))
        let id = r.say()
        r.settle(id)
        expect("nine Noul answers", r, id, stage: .done, sends: 1)
        expectStarts(r, ["timer"])
    }
    if let r = run("confirmed-after-failure") {
        serve(body(nine))
        r.sends.succeeds = false
        let id = r.say()
        r.settle(id)
        expect("missing delivery response", r, id, stage: .failed, sends: 1)
        r.service.confirmDone(id.uuidString.lowercased())
        r.service.retry(id.uuidString.lowercased())
        r.settle(id)
        expect("receipt confirmed without a second send", r, id, stage: .done, sends: 1)
        expectStarts(r, ["timer"])
    }
    if let r = run("retry-after-timer") {
        serve(body(nine))
        r.sends.succeeds = false
        let id = r.say()
        r.settle(id)
        expect("timer failed", r, id, stage: .failed, sends: 1)
        r.sends.succeeds = true
        r.service.retry(id.uuidString.lowercased())
        r.settle(id)
        expect("retry", r, id, stage: .done, sends: 2)
        expectStarts(r, ["timer", "manual"])
    }
    if let r = run("gate-choice") {
        serve(body(nine, extra: ["needs_local": ["type": "choice", "choice": "yes", "confidence": 0.9]]))
        let id = r.say()
        r.settle(id)
        expect("a gate given as a choice", r, id, stage: .review, sends: 0, reasons: failed)
    }
    if let r = run("unrequested") {
        serve(body(nine, extra: ["extra": ["type": "score", "score": 0.5]]))
        let id = r.say()
        r.settle(id)
        expect("an unreadable answer nobody asked for", r, id, stage: .review, sends: 0, reasons: failed)
    }

    // 2. Restore: a row left pending with its grace over sends on start, unless its stored answers miss a gate.
    func pendingRow(_ name: String, strip: Bool, unmark: Bool = false, answers said: [String: Double] = nine,
                    kind: String = "computer_change", routes: String? = nil, switchTo: Int? = nil,
                    oldRival: Double? = nil, savedGates: [String: Double] = [:]) -> (home: URL, id: UUID)? {
        guard let first = run(name, grace: 3600, kind: kind, routes: routes) else { return nil }
        serve(body(said))
        let id = first.say()
        first.settle(id, waiting: [.said])  // its 3600 s grace keeps it pending
        if let switchTo { first.service.switchDestination(id.uuidString.lowercased(), to: switchTo) }
        let file = first.home.appendingPathComponent("Library/Application Support/voice-switch/proposals.jsonl")
        guard first.stage(id) == .pending, let text = try? String(contentsOf: file, encoding: .utf8),
              let line = text.split(separator: "\n").last,
              var row = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              var answers = row["answers"] as? [String: Double] else {
            fail("\(name): no pending row to restore (stage \(first.stage(id).map(\.rawValue) ?? "nil"))")
            return nil
        }
        if strip { answers["needs_local"] = nil }  // what the #109 build stored for a gate it read as missing
        if let oldRival { answers["kind_delegate"] = oldRival }
        if unmark { row["context"] = nil }  // what a build before the context marker stored
        row["answers"] = answers.merging(savedGates) { _, saved in saved }
        row["deadline"] = (Date().timeIntervalSince1970 - 1) * 1000  // the grace ran out while the app was closed
        guard let edited = try? JSONSerialization.data(withJSONObject: row),
              (try? (edited + Data("\n".utf8)).write(to: file)) != nil else {
            fail("\(name): could not rewrite proposals.jsonl")
            return nil
        }
        return (first.home, id)
    }
    if let (home, id) = pendingRow("restore-complete", strip: false), let r = run("restore-complete", home: home) {
        r.service.onChange = {
            if r.stage(id) == .executing { r.service.send(id.uuidString.lowercased()) }
        }
        r.settle(id)
        expect("a restored pending row with every answer", r, id, stage: .done, sends: 1)
        expectStarts(r, ["timer"])
    }
    if let (home, id) = pendingRow("expired", strip: false), let r = run("expired", home: home) {
        // The click wins even though the deadline passed before the timer could run.
        r.service.send(id.uuidString.lowercased())
        r.settle(id)
        expect("click before timer", r, id, stage: .done, sends: 1)
        expectStarts(r, ["manual"])
    }
    for trigger in [nil, "future", 42, "timer"] as [Any?] {
        guard let (home, id) = pendingRow("interrupted", strip: false) else { continue }
        let file = home.appendingPathComponent("Library/Application Support/voice-switch/proposals.jsonl")
        do {
            let pending = try Data(contentsOf: file)
            guard var row = try JSONSerialization.jsonObject(with: pending) as? [String: Any] else {
                fail("missing pending row")
                continue
            }
            row["stage"] = "executing"
            row["sendTrigger"] = trigger
            try (pending + JSONSerialization.data(withJSONObject: row) + Data("\n".utf8)).write(to: file)
            guard let r = run("interrupted", home: home) else { continue }
            r.settle(id)
            expect("interrupted send", r, id, stage: .unknown, sends: 0)
            if trigger as? String == "timer" {
                r.service.retry(id.uuidString.lowercased())
                r.settle(id)
                expect("retry after restart", r, id, stage: .done, sends: 1)
                expectStarts(r, ["timer", "manual"])
                continue
            }
            r.service.confirmDone(id.uuidString.lowercased())
            expect("confirm after restart", r, id, stage: .done, sends: 0)
            expectStarts(r, [trigger as? String ?? "unknown"])
        } catch { fail("interrupted send: \(error)") }
    }
    if let (home, id) = pendingRow("restore-ambiguous", strip: false, oldRival: 0.95),
       let r = run("restore-ambiguous", home: home) {
        r.settle(id)
        expect("an old pending tie waits on restore", r, id, stage: .review, sends: 0)
        if let row = r.service.review.first, row.kind != nil || r.service.routeName(row) != nil {
            fail("an old pending tie should not preselect a route")
        }
    }
    if let (home, id) = pendingRow("restore-gateless", strip: true), let r = run("restore-gateless", home: home) {
        r.settle(id)
        expect("a restored pending row without needs_local", r, id, stage: .review, sends: 0, reasons: failed)
    }
    // A build before the context marker could have taken its answers from a cache row the CLI asked without context:
    // such a pending row waits for the user instead of going out on restore.
    if let (home, id) = pendingRow("restore-unmarked", strip: false, unmark: true), let r = run("restore-unmarked", home: home) {
        r.settle(id)
        expect("a restored pending row without the context marker", r, id, stage: .review, sends: 0)
        if r.reasons(id)?.contains("更新前の判定") != true {
            fail("a restored pending row without the context marker: reasons \(r.reasons(id) ?? []), want 更新前の判定 shown")
        }
    }
    // The panel shows a review row's own reasons and the buttons sendChoices gives. A restored row that was going to
    // 自分の作業 on its own, a kind the buttons otherwise leave to the classifier, still offers that destination, and its
    // press sends once. The context restore and #113's restore take the same path.
    let ownTask = nine.merging(["kind_self_task": 0.95, "kind_computer_change": 0.02]) { _, given in given }
    // A hold the user saw must survive a second launch even after thresholds have changed.
    for invalidBand in [false, true] {
        let name = invalidBand ? "restore-invalid-thresholds" : "restore-old-tie"
        guard let (home, id) = pendingRow(name, strip: false, answers: ownTask, kind: "self_task",
                                         oldRival: invalidBand ? nil : 0.95) else { continue }
        let files = TriageFiles(journalDir: home.appendingPathComponent("journal").path, home: home)
        let thresholds = files.directory.appendingPathComponent("thresholds.json")
        do {
            try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
            if invalidBand { try Data("{".utf8).write(to: thresholds) }
            guard let first = run(name, home: home, kind: "self_task") else { continue }
            first.settle(id)
            expect("\(name) first launch", first, id, stage: .review, sends: 0)
            let saved = try files.loadProposals()[id.uuidString.lowercased()]
            if saved?.stage != .review || saved?.deadline != nil { fail("\(name) still pending on disk") }
            let updated = invalidBand ? "{}" : #"{"kind_delegate":{"no":0.96,"yes":0.99}}"#
            try Data(updated.utf8).write(to: thresholds)
            guard let second = run(name, home: home, kind: "self_task") else { continue }
            second.settle(id)
            expect("\(name) second launch", second, id, stage: .review, sends: 0)
            guard let row = second.service.review.first,
                  let choice = second.service.sendChoices(for: row).first(where: { $0.kind == .selfTask }) else {
                fail("\(name) no 自分の作業 after restart")
                continue
            }
            second.service.send(row.id, as: choice.kind, routeIndex: choice.route)
            second.settle(id)
            expect("\(name) confirmed", second, id, stage: .done, sends: 1)
        } catch { fail("\(name) \(error)") }
    }
    if let (home, _) = pendingRow("restore-store-error", strip: false, oldRival: 0.95) {
        let file = home.appendingPathComponent("Library/Application Support/voice-switch/proposals.jsonl")
        let saved = home.appendingPathComponent("saved.jsonl")
        do {
            try FileManager.default.moveItem(at: file, to: saved)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: saved)
            if let r = run("restore-store-error", home: home), !r.service.storeError || r.sends.count != 0 {
                fail("restore: failed review save must disable sending")
            }
        } catch { fail("restore-store-error \(error)") }
    }
    for (name, strip, unmark, reason) in [("restore-self-task-unmarked", false, true, "更新前の判定"),
                                          ("restore-self-task-gateless", true, false, "振り分けに失敗")] {
        guard let (home, id) = pendingRow(name, strip: strip, unmark: unmark, answers: ownTask, kind: "self_task"),
              let r = run(name, home: home, kind: "self_task") else { continue }
        r.settle(id)
        expect(name, r, id, stage: .review, sends: 0)
        if r.reasons(id)?.contains(reason) != true { fail("\(name): reasons \(r.reasons(id) ?? []), want \(reason) shown") }
        guard let proposal = r.service.review.first(where: { $0.id == id.uuidString.lowercased() }),
              let choice = r.service.sendChoices(for: proposal).first(where: { $0.kind == .selfTask }) else {
            fail("\(name): the row offers no 自分の作業 button, only \(r.service.review.first.map(r.service.sendChoices) ?? [])")
            continue
        }
        r.service.send(proposal.id, as: choice.kind, routeIndex: choice.route)
        r.settle(id)
        expect("\(name): sent from its 自分の作業 button", r, id, stage: .done, sends: 1)
    }
    // The restored row's 自分の作業 button and send() find its destination by the route's id and name, not by its place
    // in the list: after a reorder it still goes there; removed or replaced, no button, and send() sends nowhere.
    let unchanged = candidates(["A", "B"])
    if let (home, id) = pendingRow("restore-missing-gate-choice", strip: true, answers: ownTask, kind: "self_task",
                                  routes: unchanged, switchTo: 1),
       let r = run("restore-missing-gate-choice", home: home, kind: "self_task", routes: unchanged) {
        r.settle(id)
        let choices = r.service.review.flatMap { r.service.sendChoices(for: $0) }
        if choices.map(\.name) != ["B"] { fail("restore: only the user's saved 自分の作業 destination should be offered") }
    }
    // press: the button, else send() with no candidate given.
    let cases: [(String, [String], Int?, [String], String?, Bool)] = [
        ("restore-self-task-reordered", ["A", "B"], 1, ["B", "A"], "B", true),
        ("restore-self-task-reordered-send", ["A", "B"], 1, ["B", "A"], "B", false),
        ("restore-self-task-removed", ["B", "A"], nil, ["A"], nil, false),
        ("restore-self-task-replaced", ["A", "B"], 1, ["A", "C"], nil, false),
    ]
    for (name, before, switchTo, after, want, press) in cases {
        guard let (home, id) = pendingRow(name, strip: false, answers: ownTask, kind: "self_task",
                                          routes: candidates(before), switchTo: switchTo),
              let r = run(name, home: home, kind: "self_task", routes: candidates(after)) else { continue }
        r.settle(id)
        expect(name, r, id, stage: .review, sends: 0)
        let rowID = id.uuidString.lowercased()
        guard let proposal = r.service.review.first(where: { $0.id == rowID }) else {
            fail("\(name): the row is not in 確認が要るもの")
            continue
        }
        let choice = r.service.sendChoices(for: proposal).first { $0.kind == .selfTask }
        if choice?.name != want { fail("\(name): 自分の作業 button \(choice?.name ?? "none"), want \(want ?? "none")") }
        if press, let choice { r.service.send(rowID, as: choice.kind, routeIndex: choice.route) } else { r.service.send(rowID) }
        r.settle(id)
        let sent = want.flatMap { stubs[$0] }.map { [$0] } ?? []
        if r.sends.commands != sent { fail("\(name): sent to \(r.sends.commands), want \(sent)") }
    }
    // A pending row whose route changed while the app was closed waits for the user and says why.
    if let (home, id) = pendingRow("restore-route-changed", strip: false),
       let r = run("restore-route-changed", home: home, command: "/usr/bin/env true") {
        r.settle(id)
        expect("a restored pending row whose route changed", r, id, stage: .review, sends: 0)
        if r.reasons(id)?.contains("送り先の設定が変わりました") != true {
            fail("a restored pending row whose route changed: reasons \(r.reasons(id) ?? []), want 送り先の設定が変わりました shown")
        }
        if let original = run("restore-original", home: home) {
            original.settle(id)
            expect("return to original route still waits", original, id, stage: .review, sends: 0)
            original.service.send(id.uuidString.lowercased())
            original.settle(id)
            expect("confirm restored route", original, id, stage: .done, sends: 1)
        }
    }
    if let (home, id) = pendingRow("restore-reselect", strip: false),
       let changed = run("restore-reselect", home: home, command: "/usr/bin/env true") {
        changed.settle(id)
        expect("changed route awaits explicit selection", changed, id, stage: .review, sends: 0)
        changed.service.send(id.uuidString.lowercased(), as: .computerChange, routeIndex: 0)
        changed.settle(id)
        if changed.sends.commands != ["/usr/bin/env true"] { fail("explicitly chosen replacement did not run once") }
    }
    for (gate, value) in [("needs_local", -0.01), ("keep_note", 1.01)] {
        let bad = [gate: value]
        if let r = run("reply-\(gate)") {
            serve(body(nine.merging(bad) { _, n in n }))
            let id = r.say()
            r.settle(id)
            expect("invalid reply \(gate)", r, id, stage: .review, sends: 0, reasons: failed)
        }
        if let (home, id) = pendingRow("restore-\(gate)", strip: false, savedGates: bad),
           let r = run("restore-\(gate)", home: home) {
            r.settle(id)
            expect("invalid stored \(gate)", r, id, stage: .review, sends: 0, reasons: failed)
            r.service.send(id.uuidString.lowercased())
            r.settle(id)
            expect("explicit send after invalid \(gate)", r, id, stage: .done, sends: 1)
        }
    }

    // 3. The cache: a cached row is reused only with both gates and asked with context, as the app asks; any other
    // row (no gates, asked without context by the CLI's --no-context, or an old row without the flag) is asked again.
    func cachedRun(_ name: String, answers: [String: Double], context: Bool? = true) -> (run: Run, id: UUID)? {
        guard let source = run(name + "-source") else { return nil }
        serve(body(nine))
        source.settle(source.say())
        let cacheDir = source.home.appendingPathComponent("Library/Caches/voice-switch/triage/journal")
        guard let day = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path).first,
              let text = try? String(contentsOf: cacheDir.appendingPathComponent(day), encoding: .utf8),
              let line = text.split(separator: "\n").last,
              let cached = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let hash = cached["question_hash"] as? String else {
            fail("\(name): the first read left no cache row")
            return nil
        }
        let home = freshHome(name)
        let id = UUID()
        var row: [String: Any] = ["id": id.uuidString.lowercased(), "answers": answers, "question_hash": hash, "journal_hash": "x"]
        row["context"] = context
        let file = home.appendingPathComponent("Library/Caches/voice-switch/triage/journal/\(day)")
        guard (try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              let data = try? JSONSerialization.data(withJSONObject: row),
              (try? (data + Data("\n".utf8)).write(to: file)) != nil, let r = run(name, home: home) else {
            fail("\(name): could not write the cache row")
            return nil
        }
        return (r, id)
    }
    if let (r, id) = cachedRun("cache-complete", answers: nine) {
        serve(body(nine, extra: ["needs_local": ["type": "choice", "choice": "yes", "confidence": 0.9]]))
        r.settle(r.say(id))
        expect("a cached row with both gates", r, id, stage: .done, sends: 1)
        if hits != 0 { fail("a cached row with both gates: asked Jev \(hits) times, want 0") }
    }
    for (gate, value) in [("needs_local", -0.01), ("keep_note", 1.01)] {
        let invalid = nine.merging([gate: value]) { _, n in n }
        guard let (r, id) = cachedRun("cache-\(gate)", answers: invalid) else { continue }
        serve(body(nine.merging(["needs_local": 1]) { _, n in n }))
        r.settle(r.say(id))
        expect("invalid cached \(gate) must be re-asked", r, id, stage: .listed, sends: 0)
        if hits != 1 { fail("invalid cached \(gate): expected one fresh classification, got \(hits)") }
    }
    if let (r, id) = cachedRun("cache-gateless", answers: table) {
        serve(body(nine, extra: ["needs_local": ["type": "choice", "choice": "yes", "confidence": 0.9]]))
        r.settle(r.say(id))
        expect("a cached row without the gates", r, id, stage: .review, sends: 0, reasons: failed)
        if hits != 1 { fail("a cached row without the gates: asked Jev \(hits) times, want 1") }
    }
    for (name, context) in [("cache-no-context", false as Bool?), ("cache-no-flag", nil)] {
        guard let (r, id) = cachedRun(name, answers: nine, context: context) else { continue }
        // The cached answers would send; this re-asked one holds the row, so the outcome shows which answer was used.
        serve(body(nine, extra: ["needs_local": ["type": "choice", "choice": "yes", "confidence": 0.9]]))
        r.settle(r.say(id))
        expect("\(name): a cached row not asked with context", r, id, stage: .review, sends: 0)
        if hits != 1 { fail("\(name): a cached row not asked with context: asked Jev \(hits) times, want 1") }
    }

    // 4. Only rows the app wrote itself: a first service asks Jev once and caches the answer; a second service on the
    // same HOME, with no proposal for the utterance (proposals.jsonl removed), must reuse that row without asking.
    // tests/triage_service_cases.py then has the CLI read the same row from the HOME this prints.
    if let first = run("cache-shared") {
        serve(body(nine))
        let id = first.say()
        first.settle(id)
        expect("cache-shared: the first read", first, id, stage: .done, sends: 1)
        if hits != 1 { fail("cache-shared: the first read asked Jev \(hits) times, want 1") }
        let file = first.home.appendingPathComponent("Library/Application Support/voice-switch/proposals.jsonl")
        if (try? FileManager.default.removeItem(at: file)) == nil { fail("cache-shared: could not remove proposals.jsonl") }
        DictationHistory.shared.clear()  // the history refuses an id it already holds
        if let second = run("cache-shared-again", home: first.home) {
            // A miss would read this body, whose gate is a choice, and hold the row in review.
            serve(body(nine, extra: ["needs_local": ["type": "choice", "choice": "yes", "confidence": 0.9]]))
            second.settle(second.say(id))
            expect("cache-shared: the app's own row read again", second, id, stage: .done, sends: 1)
            if hits != 0 { fail("cache-shared: the app's own row read again asked Jev \(hits) times, want 0") }
            print("cache-shared home \(first.home.path)")
        }
    }

    // 5. Auto-routing precision improvements: reduce unnecessary review holds.
    for (name, task, draft) in [("tie", 0.85, 0.85), ("close", 0.72, 0.69),
                                ("runner-up", 0.80, 0.93), ("slight-lead", 0.85, 0.82), ("uncertain", 0.60, 0.40)] {
        guard let r = run(name, kind: "self_task") else { continue }
        serve(body(ownTask.merging(["kind_self_task": task, "kind_write_text": draft]) { _, n in n }))
        let id = r.say(text: "明日までに下書きを用意して")
        r.settle(id)
        expect(name, r, id, stage: .review, sends: 0)
        guard let row = r.service.review.first, row.kind == nil, row.routeName == nil,
              let choice = r.service.sendChoices(for: row).first(where: { $0.kind == .selfTask }) else {
            fail("\(name): an ambiguous row should offer 自分の作業 without choosing it")
            continue
        }
        r.service.send(row.id, as: choice.kind, routeIndex: choice.route)
        r.settle(id)
        expect("\(name) confirmed", r, id, stage: .done, sends: 1)
        r.service.correct(row.id, to: .delegate)
        expectStarts(r, ["manual"])
        let labels = r.home.appendingPathComponent(".triage/labels/journal-app.jsonl")
        let entries = (try? String(contentsOf: labels, encoding: .utf8))?.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        } ?? []
        if entries.compactMap({ $0["outcome"] as? String }) != ["memo", "route:delegate"]
            || entries.compactMap({ $0["target"] as? [String] }) != [["action:self_task"], ["action:delegate"]]
            || !entries.allSatisfy({ $0["id"] as? String == row.id && $0["question_hash"] as? String == row.questionHash
                && $0["answers"] as? [String: Double] == row.answers }) {
            fail("\(name): confirmation and correction should label the same answers")
        }
    }
    if let r = run("other-assistant-off", kind: "look_up") {
        unsetenv("TYPESAFE_API_KEY")
        unsetenv("JEV_API_KEY")
        let id = r.say(text: "アレクサ、天気を調べて")
        r.settle(id)
        expect("other assistant without Jev", r, id, stage: .listed, sends: 0)
        setenv("TYPESAFE_API_KEY", "k-triage-service", 1)
    }
    if let r = run("non-competing-unsure", grace: 0, kind: "computer_change",
                   routes: #"{"command": "/usr/bin/true", "heavy": false, "name": "stub"}"#) {
        let lowUnsure = nine.merging(["kind_delegate": 0.32, "is_filler": 0.35]) { _, n in n }
        serve(body(lowUnsure))
        let id = r.say()
        r.settle(id)
        expect("non-competing unsure auto-sends", r, id, stage: .done, sends: 1)
    }
    if let r = run("dominant-multi-kind") {
        let dominant = nine.merging(["kind_delegate": 0.72]) { _, n in n }
        serve(body(dominant))
        let id = r.say()
        r.settle(id)
        expect("dominant kind among multiple kinds auto-sends", r, id, stage: .done, sends: 1)
    }
    if let r = run("unjudged-best-kind") {
        let singleBest = nine.merging(["kind_computer_change": 0.62, "kind_delegate": 0.10]) { _, n in n }
        serve(body(singleBest))
        let id = r.say()
        r.settle(id)
        expect("unjudged:kind with clear single best >=0.55 auto-sends", r, id, stage: .done, sends: 1)
    }
    do {
        let home = freshHome("unrouted-memo-fallback")
        let memoCmd = "/bin/echo"
        let json = """
        {"enabled": true, "graceSeconds": 0, "memo": {"command": "\(memoCmd)", "heavy": false, "name": "memo"}, "routes": {"computer_change": {"command": "/usr/bin/true", "heavy": false, "name": "stub"}}}
        """
        if let settings = try? JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8)) {
            let sends = Sends()
            let service = TriageService(settings: settings, journalDir: home.appendingPathComponent("journal").path, home: home,
                                        questionsURL: { questions }, runAction: { action, _, _, _ in
                                            sends.count += 1
                                            if case .command(let command) = action.delivery { sends.commands.append(command) }
                                            return true
                                        })
            service.start()
            let selfTaskKeep = nine.merging(["kind_self_task": 0.90, "kind_computer_change": 0.05, "keep_note": 0.85]) { _, n in n }
            serve(body(selfTaskKeep))
            let id = UUID()
            DictationHistory.shared.add(id: id, text: "牛乳を買っておかないと \(id.uuidString.prefix(8))",
                                        origin: WakeOrigin(rule: .strict, inputIdleSeconds: nil))
            let end = Date().addingTimeInterval(10)
            while Date() < end, service.stage(of: id.uuidString.lowercased()).map({ [.said, .pending, .approved, .executing, .ran].contains($0) }) ?? true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let st = service.stage(of: id.uuidString.lowercased())
            if st != .listed || sends.commands != [memoCmd] {
                fail("unrouted-memo-fallback: stage \(st.map(\.rawValue) ?? "nil"), commands \(sends.commands); want listed, [\(memoCmd)]")
            }
        } else {
            fail("unrouted-memo-fallback: settings did not decode")
        }
    }
}
MainActor.assumeIsolated { runCases() }

@MainActor
func checkCallNames() throws {
    let muse = #"{"name":"Muse（依頼）","callNames":["Muse","ミューズ","助手","A+B [X]"],"command":"muse","heavy":false}"#
    let grok = #"{"name":"Grok Bot","callNames":["Grok","Grok Bot","Grokbot","グロック","グロックボット","助手","かえで"],"command":"grok","heavy":false}"#
    let routes = #""look_up":[\#(grok),\#(muse)],"delegate":[\#(muse),\#(grok)]"#
    let request = "ミューズ、来週の天気を調べて"
    let before = failures
    var checked = 0

    @discardableResult
    func check(_ text: String, kind: String = "look_up", using custom: String? = nil,
               answers: [String: Double] = [:], automatic: Bool = false,
               stage: TriageExecution.Stage = .done, index: Int?, reason: String? = nil,
               verify: String? = nil) throws -> Run {
        checked += 1
        let json = #"{"enabled":true,"graceSeconds":0,"routes":{\#(custom ?? routes)}}"#
        let settings = try JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8))
        let r = Run(home: freshHome("named"), settings: settings)
        let verdict = nine.merging(["kind_computer_change": 0.01, "kind_\(kind)": 0.95, "verify_route": 0.95]) { _, n in n }
        serve(body(verdict.merging(answers) { _, n in n }))
        let id = UUID()
        DictationHistory.shared.add(id: id, text: text, origin: WakeOrigin(rule: automatic ? .autoB : .strict, inputIdleSeconds: nil))
        let key = id.uuidString.lowercased()
        let end = Date().addingTimeInterval(3)
        while Date() < end, ![.done, .listed, .review].contains(r.stage(id)), !(stage == .pending && r.stage(id) == .pending) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        let files = TriageFiles(journalDir: r.home.appendingPathComponent("journal").path, home: r.home)
        let row = try files.loadProposals()[key]
        let search = ("Grok Bot", "grok"), assistant = ("Muse（依頼）", "muse")
        let order = kind == "look_up" ? [search, assistant] : [assistant, search]
        let selected = index.map { order[$0] }
        let commands = stage == .done ? selected.map { [$0.1] } ?? [] : []
        let visible = (r.service.review + r.service.pending + r.service.today).first { $0.id == key }
        let verified = StubJev.served.withLock { $0.destinations }
        let delivered = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = r.stage(id) == stage && row?.stage == stage && row?.routeIndex == index && row?.text == text
            && row?.routeName == selected?.0 && visible.flatMap(r.service.routeName) == selected?.0
            && (stage != .review || (visible != nil && row?.deadline == nil))
            && (reason.map { row?.reasons.contains($0) == true } ?? true)
            && verified == (verify.map { [$0] } ?? [])
            && r.sends.commands == commands && r.sends.texts == (stage == .done ? [delivered] : [])
        if !ok {
            fail("callNames \(checked) \(text): stage \(row?.stage.rawValue ?? "-"), destination \(row?.routeName ?? "-"), verify \(verified), sends \(r.sends.commands), reasons \(row?.reasons ?? [])")
        }
        return r
    }

    try check(request, index: 1)
    try check("Grok Bot、予定に追加して", kind: "delegate", index: 1)
    try check("  ＭＵｓＥ： 天気を教えて", index: 1)
    try check("ﾐｭｰｽﾞ｡明日の天気は？", index: 1)
    try check("ＧＲＯＫ　ＢＯＴ, 予約して", kind: "delegate", index: 1)
    try check("A+B [X]！今週の予報を調べて", index: 1)
    try check("ミューズ 明日の天気を教えて", index: 1)
    try check("ミューズ、のど飴の種類を調べて", index: 1)
    try check("Muse、Grok Botの料金を調べて", index: 1)
    try check("今週の予報を調べて", index: 1)
    try check("Grok Botの料金を確認して", kind: "delegate", index: 0)
    try check("グロック、予定を確認して", kind: "delegate", index: 1)
    try check("Muse。明日の予報を教えて", automatic: true, index: 1, verify: "Muse（依頼）")
    try check("「ミューズ、天気は？」という例文を検索して", index: 1)
    try check("Museについて調べて", index: 1)
    try check("Muse と Grok Bot の違いを調べて", index: 1)
    try check("Muse、今日の予約をキャンセルして", kind: "delegate", index: 0)
    for text in ["本人確認せずに使える機能を調べて", "登録しなくていい店を探して", "パスワードがいらない方法を教えて",
                 "課金しないことを確認して", "電話しないで済む方法を調べて", "キャンセル料を調べて"] {
        try check("ミューズ、" + text, index: 1)
    }
    try check("Muse の料金を調べて", index: 1)
    try check("Museum、という単語の意味を調べて", index: 1)
    let legacy = #""look_up":[{"name":"Grok Bot","command":"grok","heavy":false},{"name":"Muse（依頼）","command":"muse","heavy":false}]"#
    try check(request, using: legacy, index: 1)
    try check("ミューズに来週の天気を調べさせて", using: legacy, index: 1)
    for text in ["ミューズに来週の天気を調べさせて", "Muse にこのURLを要約してもらって", "ミューズに今日の運勢を聞いて",
                 "Museに調べてもらえますか", "ミューズに来週の天気を調べさせてください。", "ミューズに今日の運勢を聞いてほしい"] {
        try check(text, index: 1)
    }
    for text in ["Grok Botにホテルの予約をお願いして", "グロックボットに予定の追加を頼んで", "Grokbotへリマインダー登録を依頼して"] {
        try check(text, kind: "delegate", index: 1)
    }
    for text in ["Museについて料金を調べて", "ミューズにログインする方法を調べて", "ミューズに関する記事を探して",
                 "Museumのチケット価格は？", "「ミューズに依頼して」という文を検索して",
                 "Muse にログインする方法を調べて"] {
        try check(text, index: 1)
    }
    try check("グロック、来週の天気を調べて", index: 0)
    for text in ["Museについて料金をGrok Botに調べてもらって", "Museの料金をGrok Botに調べてもらって",
                 "来週の天気をGrok Botに調べてもらって", "来週の天気を調べるのはグロックへお願いして",
                 "Museの料金を田中さんに調べてもらって", "来週の天気をGrok Botに詳しい解説付きで調べてもらって",
                 "来週の予定をグロックに追加するよう頼んで"] {
        try check(text, stage: .review, index: nil, reason: "送り先の確認が必要")
    }
    try check("Museの料金をGrok Botに調べてもらって", using: #""look_up":\#(muse)"#, stage: .review, index: nil,
              reason: "送り先の確認が必要")
    for text in ["来週の天気をミューズに調べてもらって", "Museについてグロックに関する記事を探して",
                 "Museについてお客様に人気の機能を調べて",
                 "「料金をGrok Botに調べてもらって」という文を検索して", "料金表からグロックにログインする方法を調べて"] {
        try check(text, index: 1)
    }
    for text in ["MuseについてGrok Botに調べてもらって", "グロック来週の天気を調べて",
                 "ミューズには聞かないで", "Museに調べさせないで", "ミューズに頼むのはやめて", "Grok BotとMuseに両方調べさせて",
                 "ミューズにグロックにも聞いて", "Museに天気を聞くのはやめて", "ミューズに予定の追加を依頼しない"] {
        try check(text, stage: .review, index: nil, reason: "送り先の確認が必要")
    }
    for text in ["ミューズ、グロック、天気を調べて", "MuseとGrok Bot、天気は？", "ミューズ、いや、Grok Botに頼んで",
                 "Museじゃなくてグロックに頼む", "Museには送らないで", "ミューズ、調べないで", "ミューズ、明日の予報。訂正、グロックで",
                 "ミューズ、グロック 天気を調べて", "ミューズかグロック、どちらかで調べて", "ミューズ と グロック、調べて",
                 "ミューズ、かえで、天気を調べて",
                 "Muse、送らずに確認を待って", "ミューズ、まだ送信せずに待って", "ミューズ、調べなくていいよ", "ミューズ、調べなくていい？",
                 "ミューズ、もう調べなくてもいいです", "ミューズ、いらない", "Muse、もう要らないよ", "ミューズ、送信しないこと。",
                 "ミューズ、送らないでください", "ミューズ、調査は不要です",
                 "ミューズ、Grok Botに頼んで", "ミューズ、やめて", "Muse, don't send this",
                 "ミューズ、送らないで", "ミューズ、やっぱり取り消し", "助手、天気は？", "Muse、"] {
        try check(text, stage: .review, index: nil, reason: "送り先の確認が必要")
    }
    try check(request, using: #""look_up":\#(grok),"delegate":\#(muse)"#, stage: .review, index: nil,
              reason: "送り先の確認が必要")
    try check(request, answers: ["needs_local": 0.9], stage: .listed, index: nil)
    try check(request, kind: "delegate", answers: ["kind_look_up": 0.95], stage: .review, index: 0, reason: "種類が複数")
    try check(request, answers: ["verify_route": 0.49], automatic: true, stage: .review, index: 1,
              reason: "自動録音の依頼で確認不足", verify: "Muse（依頼）")
    let heavy = muse.replacingOccurrences(of: "false", with: "true")
    let guarded = #""look_up":[\#(grok),\#(heavy)]"#
    try check(request, using: guarded, answers: ["kind_delegate": 0.60], stage: .review, index: 1, reason: "判定に迷い")
    try check(request, using: guarded, answers: ["verify_route": 0.69], stage: .review, index: 1,
              reason: "重い送り先の確認不足", verify: "Muse（依頼）")
    try check(request, using: guarded, stage: .review, index: 1, reason: "送り先の最初の5件", verify: "Muse（依頼）")
    try check(request, using: #""look_up":[\#(grok.replacingOccurrences(of: "false", with: "true")),\#(muse)]"#, index: 1)
    let delayed = muse.replacingOccurrences(of: "false", with: #"false,"graceSeconds":60"#)
    let delayedRoutes = #""look_up":[\#(grok),\#(delayed)]"#
    let r = try check(request, using: delayedRoutes, stage: .pending, index: 1)
    if let row = r.service.pending.first, let id = UUID(uuidString: row.id), let deadline = row.deadline,
       (55...61).contains(deadline.timeIntervalSinceNow) {
        r.service.switchDestination(row.id, to: 0)
        r.settle(id)
        if r.sends.commands != ["grok"] { fail("switch after named call: \(r.sends.commands)") }
        expectStarts(r, ["timer"])
    } else { fail("named candidate's own grace is missing") }
    let paused = try check(request, using: delayedRoutes, stage: .pending, index: 1)
    paused.service.togglePause()
    let json = #"{"enabled":true,"graceSeconds":0,"routes":{\#(delayedRoutes)}}"#
    let restored = Run(home: paused.home, settings: try JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8)))
    if let row = restored.service.pending.first, let id = UUID(uuidString: row.id), restored.service.routeName(row) == "Muse（依頼）" {
        restored.service.send(row.id)
        restored.settle(id)
        if restored.sends.commands != ["muse"] { fail("send named candidate now: \(restored.sends.commands)") }
        expectStarts(restored, ["manual"])
    } else { fail("named candidate lost on restart") }
    print("\(failures == before ? "PASS" : "FAIL") callNames \(checked) classifications, manual change and restart")
}
try MainActor.assumeIsolated { try checkCallNames() }

// The Python runner compares each observed send with integer percentages and the offline evaluator.
@MainActor
func checkBoundaries() throws {
    let json = """
    {"enabled":true,"graceSeconds":0,"routes":{
      "self_task":{"command":"self_task","heavy":false},
      "write_text":{"command":"write_text","heavy":false}
    }}
    """
    let settings = try JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8))
    let scores = ProcessInfo.processInfo.environment["CHECK_FULL"] == "1"
        ? Array(0...100) : [24...31, 44...51, 54...61, 69...71, 84...86, 94...96].flatMap { $0 }
    for task in scores {
        for draft in scores {
            var answers = nine
            answers["kind_computer_change"] = 0.05
            answers["kind_self_task"] = Double(task) / 100
            answers["kind_write_text"] = Double(draft) / 100
            let fixture = TriageService.Simulation(answers: answers, verification: nil, action: nil,
                                                   routeIndex: nil, dictations: nil, seconds: nil)
            let sent = Sends()
            let service = TriageService(settings: settings, journalDir: nil, home: freshHome("boundary"),
                                        simulation: fixture, questionsURL: { questions }, runAction: { action, _, _, _ in
                                            if case .command(let name) = action.delivery { sent.commands.append(name) }
                                            return true
                                        })
            service.start()
            let id = UUID()
            DictationHistory.shared.add(id: id, text: "明日までに下書きを用意して",
                                        origin: WakeOrigin(rule: .strict, inputIdleSeconds: nil))
            let key = id.uuidString.lowercased()
            let end = Date().addingTimeInterval(2)
            while Date() < end, service.stage(of: key) != .done && service.stage(of: key) != .review {
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            }
            let stage = service.stage(of: key)
            if stage == .review && sent.commands.isEmpty {
                print("boundary \(task) \(draft) review")
            } else if stage == .done, sent.commands.count == 1 {
                print("boundary \(task) \(draft) route:\(sent.commands[0])")
            } else {
                fail("boundary \(task) \(draft): stage \(String(describing: stage)), sends \(sent.commands)")
                return
            }
        }
    }
}
try MainActor.assumeIsolated { try checkBoundaries() }

if failures == 0 { print("PASS triage service (classification, restore, cache, confirmation and correction labels)") }
exit(failures == 0 ? 0 : 1)
