// Build and run (on macOS):
//   swiftc Sources/voice-switch/SuperwhisperModes.swift tests/macos/SuperwhisperResult/main.swift -o /tmp/superwhisper-result
//   /tmp/superwhisper-result; echo "exit=$?"
// The meta.json sequences are what superwhisper 3.0.1 wrote on 2026-10-16 (observed every 20 ms).
import Foundation

func check(_ ok: Bool, _ what: String) {
    print((ok ? "PASS " : "FAIL ") + what)
    if !ok { exit(1) }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("superwhisper-result-\(UUID().uuidString)").path
func write(_ run: String, _ json: String) {
    try! FileManager.default.createDirectory(atPath: "\(root)/\(run)", withIntermediateDirectories: true)
    try! json.write(toFile: "\(root)/\(run)/meta.json", atomically: true, encoding: .utf8)
}

func run(_ name: String, waitForLLM: Bool, steps: [(ms: UInt64, json: String)]) async -> String? {
    let dir = "\(root)/\(name)"
    try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let writer = Task {
        for step in steps {
            try? await Task.sleep(nanoseconds: step.ms * 1_000_000)
            try! FileManager.default.createDirectory(atPath: "\(dir)/100", withIntermediateDirectories: true)
            try! step.json.write(toFile: "\(dir)/100/meta.json", atomically: true, encoding: .utf8)
        }
    }
    let result = await awaitResult(in: dir, since: 100, waitForLLM: waitForLLM)
    writer.cancel()
    return result
}

let placeholder = #"{"result":"","processingTime":0,"duration":0}"#
let transcribed = #"{"result":"ああなるほど。","processingTime":1006,"duration":6261}"#
let transcribedPending = #"{"result":"ああなるほど。","processingTime":1006,"duration":6261,"languageModelKey":"claude-sonnet-5-5"}"#
let polished = #"{"result":"ああなるほど。","processingTime":1006,"duration":6261,"llmResult":"なるほど。","languageModelProcessingTime":1398}"#
let heardNothing = #"{"result":"","processingTime":18,"duration":3000}"#

Task {
    var checks = 0
    let quick = await awaitResult(in: "\(root)/quick", since: 100, restoreFocus: {
        checks += 1
        if checks == 1 { write("quick/100", transcribed) }
    })
    check(quick == "ああなるほど。" && checks == 1, "a ready transcript never waits out the focus guard")
    checks = 0
    let later = await awaitResult(in: "\(root)/later", since: 100, restoreFocus: {
        checks += 1
        if checks == 3 { write("later/100", polished) }
    })
    check(later == "なるほど。" && checks == 3, "focus is restored while waiting for the recording")
    write("ambiguous/100", polished)
    write("ambiguous/101", placeholder)
    let ambiguous = await awaitResult(in: "\(root)/ambiguous", since: 100, requireSingleRecording: true)
    check(ambiguous == nil, "a second writer cannot substitute a transcript for a named action")
    check(await run("llm", waitForLLM: true, steps: [(0, placeholder), (700, transcribed), (1400, polished)]) == "なるほど。",
          "the placeholder write is not a finished run; the language model result is awaited")
    check(await run("plain", waitForLLM: false, steps: [(0, placeholder), (700, transcribed)]) == "ああなるほど。",
          "without a language model the transcribed result is final")
    check(await run("llm-no-switch", waitForLLM: false, steps: [(0, placeholder), (700, transcribedPending), (1400, polished)]) == "なるほど。",
          "a run whose language model is still to write is awaited even when voice-switch did not switch modes")
    checks = 0
    let noModel = await awaitResult(in: "\(root)/no-model", since: 100, preserveTranscriptModeNames: ["raw"], expectedModeName: "raw", restoreFocus: {
        checks += 1
        if checks == 1 { write("no-model/100", #"{"modeName":"raw","result":"ああなるほど。","processingTime":100,"duration":6261,"languageModelKey":""}"#) }
    })
    check(noModel == "ああなるほど。" && checks == 1, "an empty languageModelKey means the mode has no language model to wait for")
    check(await run("silent", waitForLLM: true, steps: [(0, placeholder), (500, heardNothing)]) == "",
          "a filled duration with an empty result is a run that heard no words")
    let newest = "\(root)/newest"
    try! FileManager.default.createDirectory(atPath: "\(newest)/100", withIntermediateDirectories: true)
    try! #"{"result":"古い。","processingTime":900,"duration":3000,"llmResult":"古い。","languageModelProcessingTime":1200}"#
        .write(toFile: "\(newest)/100/meta.json", atomically: true, encoding: .utf8)
    try! FileManager.default.createDirectory(atPath: "\(newest)/101", withIntermediateDirectories: true)
    try! transcribedPending.write(toFile: "\(newest)/101/meta.json", atomically: true, encoding: .utf8)
    let polisher = Task {
        try? await Task.sleep(nanoseconds: 700_000_000)
        try! polished.write(toFile: "\(newest)/101/meta.json", atomically: true, encoding: .utf8)
    }
    let newestText = await awaitResult(in: newest, since: 100, waitForLLM: false)
    polisher.cancel()
    check(newestText == "なるほど。", "while the newest run waits for its language model, an older finished run is not taken")
    let protectedModes = ["整文", "自動整文", "", " "]
    let protected = "\(root)/protected"
    write("protected/100", polished)
    write("protected/101", transcribed)
    var marked = false
    let retained = await awaitResult(in: protected, since: 100, excluding: ["100"], waitForLLM: true,
                                     preserveTranscriptModeNames: protectedModes, onRetained: { marked = true }) { event in
        if event == "started id=101" {
            write("protected/101", #"{"modeName":"整文","duration":3000,"result":"送らないで","llmResult":"送って"}"#)
        }
    }
    check(retained == "送らないで", "only the final pair from the new recording is used")
    check(marked, "the final pair marks the retained original")
    check(await awaitResult(in: protected, since: 100, preserveTranscriptModeNames: protectedModes) == nil,
          "two new recordings cannot be attributed to one handoff")
    write("protected/101", #"{"modeName":"匿名化","duration":3000,"result":"内線1234","llmResult":"","languageModelProcessingTime":200}"#)
    let withheld = await awaitResult(in: protected, since: 100, excluding: ["100"], preserveTranscriptModeNames: protectedModes)
    check(withheld?.isEmpty != false, "an empty redaction cannot expose the original")
    write("protected/100", "{")
    write("protected/101", polished)
    check(await awaitResult(in: protected, since: 100, preserveTranscriptModeNames: protectedModes) == nil,
          "a second recording with incomplete metadata also prevents delivery")
    do { try FileManager.default.createDirectory(atPath: "\(protected)/102", withIntermediateDirectories: true) }
    catch { print("FAIL creating a second recording folder"); exit(1) }
    check(await awaitResult(in: protected, since: 101, preserveTranscriptModeNames: protectedModes) == nil,
          "an empty recording folder also prevents delivery")
    write("replaced/100", transcribedPending)
    marked = false
    let replaced = await awaitResult(in: "\(root)/replaced", since: 100, preserveTranscriptModeNames: protectedModes,
                                     onRetained: { marked = true }) { event in
        if event == "started id=100" {
            do { try FileManager.default.moveItem(atPath: "\(root)/replaced/100", toPath: "\(root)/closed") }
            catch { print("FAIL moving a pending recording"); exit(1) }
            write("replaced/101", polished)
        }
    }
    check(replaced == nil, "a different recording cannot replace one that disappeared while waiting")
    check(!marked, "an ambiguous recording cannot mark an original")
    let modes = [#"{"key":"edit","name":"整文","languageModelID":"model"}"#, #"{"key":"plain","name":"そのまま"}"#]
    let pendingMode = superwhisperModeUsesLLM("edit", activeMode: "plain", modeJsons: modes)
    check(pendingMode && superwhisperModeUsesLLM("plain", activeMode: "edit", modeJsons: modes),
          "neither the requested nor the current mode can cancel the other's wait")
    write("single/100", #"{"modeName":"自動整文","duration":3000,"result":"原文"}"#)
    check(await awaitResult(in: "\(root)/single", since: 100, preserveTranscriptModeNames: protectedModes,
                            onRetained: { marked = true }) == "原文" && !marked,
          "the second protected mode can deliver a completed plain transcript")
    for extra in [#""languageModelProcessingTime":200"#, #""llmResult":"""#, #""llmResult":"","languageModelProcessingTime":0"#,
                  #""llmResult":"","languageModelProcessingTime":true"#, #""llmResult":"","languageModelProcessingTime":null"#] {
        write("single/100", #"{"modeName":"整文","duration":3000,"result":"原文",\#(extra)}"#)
        _ = await awaitResult(in: "\(root)/single", since: 100, preserveTranscriptModeNames: protectedModes,
                              onRetained: { marked = true })
        check(!marked, "no recovery prompt without an explicit empty rewrite and a finished model")
    }
    for names in [[], ["", " "]] {
        check(await awaitResult(in: protected, since: 100, preserveTranscriptModeNames: names) == "なるほど。",
              "empty settings leave the newest completed recording available")
    }
    for mode in ["匿名化", "", " "] {
        write("protected/101", #"{"modeName":"\#(mode)","duration":3000,"result":"内線1234"}"#)
        let redacted = await awaitResult(in: protected, since: 101, excluding: ["102"], waitForLLM: false,
                                         preserveTranscriptModeNames: protectedModes, onRetained: { marked = true }) { event in
            if event == "started id=101" {
                write("protected/101", #"{"modeName":"\#(mode)","duration":3000,"result":"内線1234","llmResult":"非公開"}"#)
            }
        }
        check(redacted == "非公開", "a changed preference cannot expose pending raw text in another or unknown mode")
        check(!marked, "redaction cannot mark an original")
    }
    let now = Int(Date().timeIntervalSince1970)
    let pending = "\(root)/pending"
    let late = "\(pending)/\(now - 40)"
    try! FileManager.default.createDirectory(atPath: late, withIntermediateDirectories: true)
    let llmPending = #"{"result":"ああなるほど。","processingTime":1006,"duration":6261,"languageModelKey":"claude-sonnet-5-5"}"#
    try! llmPending.write(toFile: "\(late)/meta.json", atomically: true, encoding: .utf8)
    let finisher = Task {
        try? await Task.sleep(nanoseconds: 600_000_000)
        try! polished.write(toFile: "\(late)/meta.json", atomically: true, encoding: .utf8)
    }
    let began = Date()
    let settled = await awaitRunsSettled(in: pending, now: now)
    finisher.cancel()
    check(settled && Date().timeIntervalSince(began) >= 0.5,
          "recovery after a timed-out handoff waits until that run's language model has finished")
    check(await awaitRunsSettled(in: "\(root)/none", now: now), "no run in flight settles at once")
    try? FileManager.default.removeItem(atPath: root)
    exit(0)
}
dispatchMain()
