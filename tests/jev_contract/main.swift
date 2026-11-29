// Jev contract, Swift side: the real request builders (jevRequestBody, jevBodyRequestBody) and the response entry
// (parseJevAnswers) against tests/parity/fixtures/jev_contract.json. Built and run by tests/test_jev_contract.py.
// The triage request is TriageRequest, whose envelope tests/triage/app/main.swift checks.
import Foundation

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

var built = 0
for row in requests {
    let name = row["name"] as? String ?? "?"
    let dictation = row["dictation"] as? String ?? ""
    let sent: Data?
    switch row["kind"] as? String {
    case "pane":
        let panes = (row["panes"] as? [[String: String]] ?? []).map {
            PaneLabel(id: $0["id"] ?? "", window: $0["window"] ?? "", title: $0["title"] ?? "", command: $0["command"] ?? "")
        }
        sent = jevRequestBody(dictation, panes, agents: row["agents"] as? [String: [String]] ?? [:])
    case "body":
        sent = jevBodyRequestBody(dictation, row["candidates"] as? [String] ?? [])
    default:
        continue
    }
    built += 1
    if object(sent) != row["body"] as? NSDictionary {
        fail("request \(name): sent \(sent.flatMap { String(data: $0, encoding: .utf8) } ?? "nil")")
    }
}

func answer(_ raw: Any) -> JevAnswer? {
    guard let fields = raw as? [String: Any] else { return nil }
    if let noul = fields["noul"] as? Double { return .noul(noul) }
    guard let choice = fields["choice"] as? String, let confidence = fields["confidence"] as? Double else { return nil }
    return .choice(choice, confidence: confidence)
}

for row in responses {
    let name = row["name"] as? String ?? "?"
    let want = (row["answers"] as? [String: Any] ?? [:]).compactMapValues(answer)
    let got = parseJevAnswers(Data((row["body"] as? String ?? "").utf8))
    if got != want { fail("response \(name): got \(got), want \(want)") }
}

if failures == 0 { print("PASS jev contract (swift): \(built) requests, \(responses.count) responses") }
exit(failures == 0 ? 0 : 1)
