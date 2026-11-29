// Jev contract, Swift side: the real request builders (jevRequestBody, jevBodyRequestBody), the response entry
// (parseJevAnswers) and the triage read (TriageClassifier.probabilities) against tests/parity/fixtures/jev_contract.json,
// then the same responses served as an HTTP 200 to the real requestJev, jevPick and jevBodyPick through a URLProtocol stub.
// Built and run by tests/test_jev_contract.py. The triage request is TriageRequest, whose envelope tests/triage/app/main.swift checks.
import Foundation
import Synchronization

var failures = 0
func fail(_ message: String) {
    failures += 1
    print("FAIL jev contract (swift): \(message)")
}

func object(_ data: Data?) -> NSDictionary? {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
}

guard CommandLine.arguments.count == 2,
      let fixture = object(try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))),
      let requests = fixture["requests"] as? [[String: Any]],
      let responses = fixture["responses"] as? [[String: Any]] else {
    print("usage: jev-contract <tests/parity/fixtures/jev_contract.json>")
    exit(2)
}

var built: [String: Int] = [:]
for row in requests {
    let name = row["name"] as? String ?? "?"
    let kind = row["kind"] as? String ?? "?"
    let dictation = row["dictation"] as? String ?? ""
    let sent: Data?
    switch kind {
    case "pane":
        let panes = (row["panes"] as? [[String: String]] ?? []).map {
            PaneLabel(id: $0["id"] ?? "", window: $0["window"] ?? "", title: $0["title"] ?? "", command: $0["command"] ?? "")
        }
        sent = jevRequestBody(dictation, panes, agents: row["agents"] as? [String: [String]] ?? [:])
    case "body":
        sent = jevBodyRequestBody(dictation, row["candidates"] as? [String] ?? [])
    case "triage":
        continue  // Python's ask_jev sends it; Swift's TriageRequest is checked by tests/triage/app/main.swift
    default:
        fail("request \(name): unknown kind \(kind)")
        continue
    }
    built[kind, default: 0] += 1
    if object(sent) != row["body"] as? NSDictionary {
        fail("request \(name): sent \(sent.flatMap { String(data: $0, encoding: .utf8) } ?? "nil")")
    }
}
for kind in ["pane", "body"] where built[kind, default: 0] == 0 { fail("no \(kind) request row was built") }

func answer(_ raw: Any) -> JevAnswer? {
    guard let fields = raw as? [String: Any] else { return nil }
    if let noul = fields["noul"] as? Double { return .noul(noul) }
    guard let choice = fields["choice"] as? String, let confidence = fields["confidence"] as? Double else { return nil }
    return .choice(choice, confidence: confidence)
}

/// Serves the current fixture body as Jev's HTTP 200 and counts the requests that reached it.
final class StubJev: URLProtocol {
    static let served = Mutex((body: Data(), hits: 0))

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.typesafe.ai" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.served.withLock { state in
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

func describe(_ outcome: JevOutcome) -> String {
    switch outcome {
    case .off: return "off"
    case .error: return "error"
    case .pick(let pick): return "pick \(pick.pane ?? "none") \(pick.confidence)"
    }
}

func describe(_ outcome: JevBodyOutcome) -> String {
    switch outcome {
    case .off: return "off"
    case .error: return "error"
    case .pick(let pick): return "pick \(pick.choice ?? "none") \(pick.confidence)"
    }
}

URLProtocol.registerClass(StubJev.self)
setenv("TYPESAFE_API_KEY", "k-contract", 1)  // requestJev is off without a key; the stub answers before any network
let panes = [PaneLabel(id: "%0", window: "a", title: "", command: ""), PaneLabel(id: "%1", window: "b", title: "", command: "")]
var seen: Set<String> = []  // "<kind> accepted" or "<kind> rejected": an empty or one-sided list proves nothing
for row in responses {
    let name = row["name"] as? String ?? "?"
    let body = Data((row["body"] as? String ?? "").utf8)
    let want = (row["answers"] as? [String: Any] ?? [:]).compactMapValues(answer)
    let wantTriage = row["triage"] as? [String: Double]
    let got = parseJevAnswers(body)
    if got != want { fail("response \(name): got \(got), want \(want)") }
    seen.insert("pane " + (parseJevPick(want, catalog: panes.map(\.id)) == nil ? "rejected" : "accepted"))
    seen.insert("body " + (parseJevBodyPick(want, catalog: ["c0", "c1"]) == nil ? "rejected" : "accepted"))
    seen.insert("triage " + (wantTriage == nil ? "rejected" : "accepted"))
    // The app reads triage strictly (TriageService.swift requestJev strict: true): one unreadable answer drops them all.
    let triage = TriageClassifier.probabilities(parseJevAnswers(body, strict: true))
    if triage != wantTriage {
        fail("response \(name): triage read \(String(describing: triage)), want \(String(describing: wantTriage))")
    }

    StubJev.served.withLock { $0 = (body: body, hits: 0) }
    let reply = await requestJev(Data("{}".utf8), logPrefix: "jev contract")
    if reply != .answers(want) { fail("response \(name) over HTTP 200: requestJev gave \(reply), want \(want)") }
    // An accepted row needs .answers: comparing only inside .answers let a strict read that always failed pass.
    let strictReply = await requestJev(Data("{}".utf8), logPrefix: "jev contract", strict: true)
    let strictTriage: [String: Double]? = if case .answers(let typed) = strictReply {
        TriageClassifier.probabilities(typed)
    } else {
        nil
    }
    if strictTriage != wantTriage {
        fail("response \(name) over HTTP 200: strict requestJev gave \(strictReply), want \(String(describing: wantTriage))")
    }
    let pick = describe(await jevPick("", panes, agents: [:]))
    let wantPick = describe(parseJevPick(want, catalog: panes.map(\.id)).map(JevOutcome.pick) ?? .error)
    if pick != wantPick { fail("response \(name) over HTTP 200: jevPick gave \(pick), want \(wantPick)") }
    let bodyPick = describe(await jevBodyPick("", candidates: ["first", "second"]))
    let wantBody = describe(parseJevBodyPick(want, catalog: ["c0", "c1"]).map(JevBodyOutcome.pick) ?? .error)
    if bodyPick != wantBody { fail("response \(name) over HTTP 200: jevBodyPick gave \(bodyPick), want \(wantBody)") }
    let hits = StubJev.served.withLock { $0.hits }
    if hits != 4 { fail("response \(name): the stub served \(hits) of 4 requests") }
}

for kind in ["pane", "body", "triage"] {
    for outcome in ["accepted", "rejected"] where !seen.contains("\(kind) \(outcome)") {
        fail("no response row has a \(kind) read that is \(outcome)")
    }
}

if failures == 0 {
    print("PASS jev contract (swift): \(built["pane", default: 0]) pane and \(built["body", default: 0]) body requests, "
        + "\(responses.count) responses read and served over HTTP 200")
}
exit(failures == 0 ? 0 : 1)
