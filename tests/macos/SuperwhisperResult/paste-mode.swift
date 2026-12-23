import Foundation

@main
struct PasteModeTests {
    static func main() async throws {
        func check(_ ok: Bool, _ label: String) {
            guard ok else { fatalError(label) }
            print("PASS \(label)")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func write(_ id: String, _ json: String) throws {
            try FileManager.default.createDirectory(atPath: "\(dir)/\(id)", withIntermediateDirectories: true)
            try json.write(toFile: "\(dir)/\(id)/meta.json", atomically: true, encoding: .utf8)
        }
        let polished = #"{"duration":1200,"result":"原文","llmResult":"整文済み"}"#
        let safe = #"{"key":"input","name":"整文","autoPaste":false,"languageModelID":"local"}"#
        check(DirectMode("input", modeJsons: [safe]) == nil, "unapproved LLM may redact text")
        let directMode = DirectMode("input", modeJsons: [safe], preserveTranscriptModeNames: ["整文"])
        check(directMode?.name == "整文" && directMode?.waitForLLM == true, "direct mode resolves its display name and waits for the language model")
        check(DirectMode("整文", modeJsons: [safe], preserveTranscriptModeNames: ["整文"]) == directMode, "direct mode also accepts a display name")
        check(DirectMode("input", modeJsons: [safe, #"{"key":"other","name":"整文"}"#], preserveTranscriptModeNames: ["整文"]) == nil,
              "duplicate names cannot identify the recording mode")
        for unsafe in [#"{"key":"input","name":"翻訳","autoPaste":false,"translateToEnglish":true}"#,
                       #"{"key":"input","name":"加工","autoPaste":false,"scriptEnabled":true}"#,
                       #"{"key":"input","name":"整文"}"#, #"{"key":"input","name":"整文","autoPaste":true}"#,
                       #"{"key":"input","name":"整文","autoPaste":0}"#, #"{"key":"input","autoPaste":false}"#] {
            check(DirectMode("input", modeJsons: [unsafe]) == nil, "a paste mode must be a named no-paste mode")
        }
        try write("100", polished)
        try write("101", #"{"modeName":"整文","duration":1200,"result":"原文","llmResult":"整文済み"}"#)
        check(await awaitResult(in: dir, since: 100, excluding: ["100"], expectedModeName: "整文") == "整文済み",
              "file handoff accepts the dedicated no-paste mode and ignores earlier captures")
        check(await awaitResult(in: dir, since: 100, excluding: ["100"], expectedModeName: "別モード") == nil,
              "file handoff never pastes again when another mode handled the recording")
        check(await awaitResult(in: dir, since: 100, expectedModeName: "整文") == nil,
              "a second recording prevents a local paste")
    }
}
