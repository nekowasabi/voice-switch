import Foundation

struct Example: Decodable {
    let name, modeName, result, llm: String
    let keepOriginal: Bool
    let replacements: [String: String]?
}

let fixture = URL(fileURLWithPath: "tests/parity/fixtures/superwhisper_result.json")
let cases = try JSONDecoder().decode([Example].self, from: Data(contentsOf: fixture))

var failed = false
for c in cases {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(c.name)
    let run = dir.appendingPathComponent("100")
    try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
    var meta: [String: Any] = ["duration": 3000, "processingTime": 420, "result": c.result,
                               "llmResult": c.llm, "languageModelProcessingTime": 200]
    if !c.modeName.isEmpty { meta["modeName"] = c.modeName }
    try JSONSerialization.data(withJSONObject: meta).write(to: run.appendingPathComponent("meta.json"))
    var events: [String] = []
    var retained = false
    let normal = await awaitResult(in: dir.path, since: 100, waitForLLM: true, transcriptReplacements: c.replacements,
                                   onRetained: { retained = true })
    let disabled = await awaitResult(in: dir.path, since: 100, waitForLLM: true,
                                     preserveTranscriptModeNames: [], onRetained: { retained = true })
    let defaultUnmarked = !retained
    let actual = await awaitResult(in: dir.path, since: 100, waitForLLM: true,
                                   preserveTranscriptModeNames: ["整文", "自動整文", "", " "],
                                   transcriptReplacements: c.replacements,
                                   onRetained: { retained = true }) { events.append($0) }
    let ok = actual == (c.keepOriginal ? c.result : c.llm)
        && normal == (c.llm.isEmpty ? c.result : c.llm)
        && disabled == normal && defaultUnmarked && retained == (c.keepOriginal && !c.llm.isEmpty)
        && events.contains { $0.hasPrefix("result id=100 ") }
        && !events.contains { (!c.result.isEmpty && $0.contains(c.result)) || (!c.llm.isEmpty && $0.contains(c.llm)) }
    print(ok ? "PASS" : "FAIL", c.name, actual == c.result ? "original" : actual == c.llm ? "polished" : "other")
    if !ok { failed = true }
}
exit(failed ? 1 : 0)
