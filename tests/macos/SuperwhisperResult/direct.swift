import Foundation

@main
struct DirectResultTests {
    static func main() async throws {
        func check(_ ok: Bool, _ label: String) {
            guard ok else { fatalError(label) }
            print("PASS \(label)")
        }
        let direct = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: direct) }
        func write(_ id: String, _ json: String) throws {
            try FileManager.default.createDirectory(atPath: "\(direct)/\(id)", withIntermediateDirectories: true)
            try json.write(toFile: "\(direct)/\(id)/meta.json", atomically: true, encoding: .utf8)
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
            check(DirectMode("input", modeJsons: [unsafe]) == nil, "direct recording requires a named no-paste mode")
        }
        let expected = (id: "101", modeName: "整文")
        try write("101", #"{"modeName":"整文","duration":1200,"result":"途中","llmResult":"途中","appVersion":"test"}"#)
        var polls = 0
        let settled = await awaitResult(in: direct, since: 100, direct: expected, restoreFocus: {
            polls += 1
            if polls == 2 {
                do { try write("101", #"{"modeName":"整文","duration":1200,"result":"確定","llmResult":"確定","appVersion":"test","roundTripTime":1200}"#) }
                catch { fatalError("cannot finalize test recording: \(error)") }
            }
        })
        check(settled == "確定", "direct recording stays in no-paste mode until processing completes")
        let raw = #"{"modeName":"整文","duration":5533,"result":"午後の予定","languageModelKey":"local","appVersion":"test","roundTripTime":9329}"#
        for protected in [true, false] {
            try write("101", raw)
            polls = 0
            let fallback = await awaitResult(in: direct, since: 100, waitForLLM: true,
                preserveTranscriptModeNames: protected ? ["整文"] : nil, direct: expected, restoreFocus: {
                    polls += 1
                    if polls == 2 {
                        do { try write("101", #"{"modeName":"整文","duration":5533,"result":"午後の予定","llmResult":"変換済み"}"#) }
                        catch { fatalError("cannot finalize test recording: \(error)") }
                    }
                })
            check(polls == (protected ? 1 : 2) && fallback == (protected ? "午後の予定" : "変換済み"), "only a verified cleanup mode can use a completed raw result")
        }
        try write("100", polished)
        try write("101", #"{"modeName":"整文","duration":1200,"result":"原文","llmResult":"整文済み"}"#)
        check(await awaitResult(in: direct, since: 100, excluding: ["100"], direct: expected) == "整文済み",
              "a matching direct recording ignores earlier captures")
        check(await awaitResult(in: direct, since: 100, excluding: ["100"], expectedModeName: "整文") == "整文済み",
              "file handoff accepts the dedicated no-paste mode without a direct recording ID")
        check(await awaitResult(in: direct, since: 100, excluding: ["100"], expectedModeName: "別モード") == nil,
              "file handoff never pastes again when another mode handled the recording")
        check(await awaitResult(in: direct, since: 100, expectedModeName: "整文") == nil,
              "a second recording prevents a local paste")
        check(await awaitResult(in: direct, since: 100, direct: expected) == nil, "a concurrent capture invalidates a direct result")
        check(await awaitResult(in: direct, since: 100, excluding: ["100"], direct: ("102", "整文")) == nil,
              "a different folder cannot stand in for a lost direct recording")
        for invalid in [polished, #"{"modeName":"別モード","duration":1200,"result":"原文","llmResult":"整文済み"}"#,
                        #"{"modeName":"整文","duration":1200,"result":"原文","llmResult":"","languageModelProcessingTime":100}"#] {
            try write("101", invalid)
            check(await awaitResult(in: direct, since: 100, excluding: ["100"], direct: expected) == nil,
                  "a mismatched or withheld result cannot release a local prefix")
        }
        try write("101", #"{"modeName":"整文","duration":1200,"result":""}"#)
        check(await awaitResult(in: direct, since: 100, excluding: ["100"], direct: expected) == "",
              "only a verified silent recording returns an empty direct result")
    }
}
