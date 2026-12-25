// Unknown config keys on macOS, through the real ConfigFile: launch (strict: false) loads and logs one
// "unknown key <path>" line per key no setting reads; --check (strict: true) throws an error naming the path.
//   main <repo root> <scratch dir>   exits 1 when any case fails
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let scratch = CommandLine.arguments[2]
var failures = 0
func expect(_ ok: Bool, _ what: String) {
    print("\(ok ? "PASS" : "FAIL") \(what)")
    if !ok { failures += 1 }
}

func json(_ name: String) -> [String: Any] {
    let data = FileManager.default.contents(atPath: root.appendingPathComponent(name).path) ?? Data()
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

/// Sets a dotted path ("dictation.triage") inside a config object, making the objects on the way.
func setting(_ object: [String: Any], _ path: String, _ value: Any) -> [String: Any] {
    var copy = object
    let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
    if parts.count == 1 {
        copy[parts[0]] = value
    } else {
        copy[parts[0]] = setting(copy[parts[0]] as? [String: Any] ?? [:], parts[1], value)
    }
    return copy
}

/// Writes the config, loads it as launch does, and returns the lines it logged, or nil when the load threw.
func launch(_ config: Data) -> [String]? {
    let path = scratch + "/config.json"
    let capture = scratch + "/stdout.txt"
    FileManager.default.createFile(atPath: path, contents: config)
    fflush(stdout)
    let saved = dup(1)
    let fd = open(capture, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    dup2(fd, 1)
    let loaded = (try? ConfigFile(path: path)) != nil
    fflush(stdout)
    dup2(saved, 1)
    close(fd)
    let lines = ((try? String(contentsOfFile: capture, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    return loaded ? lines : nil
}

/// The error --check reports for the config, or nil when it passes.
func check(_ config: Data) -> String? {
    let path = scratch + "/config.json"
    FileManager.default.createFile(atPath: path, contents: config)
    do { _ = try ConfigFile(path: path, strict: true); return nil } catch { return "\(error)" }
}

func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
func unknownLines(_ lines: [String]) -> [String] { lines.filter { $0.contains("unknown key") } }

// 1. Every committed example macOS loads gives no warning and passes --check; the macOS examples must load.
let examples = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
    .filter { $0.hasPrefix("config.example") && $0.hasSuffix(".json") }.sorted()
expect(examples.contains("config.example.json"), "config.example.json is among the committed examples")
for name in examples {
    let raw = FileManager.default.contents(atPath: root.appendingPathComponent(name).path) ?? Data()
    guard let lines = launch(raw) else {
        expect(name.contains(".windows"), "\(name) is rejected on macOS only because it is a Windows example")
        continue
    }
    expect(unknownLines(lines).isEmpty, "\(name) logs no unknown key at launch \(unknownLines(lines))")
    expect(check(raw) == nil, "\(name) passes --check \(check(raw) ?? "")")
}

let modesKey = "dictation.preserveTranscriptModeNames"
expect(check(data(setting(json("config.example.json"), modesKey, ["整文", "自動整文"]))) == nil,
       "--check accepts both cleanup mode names")
for invalid: Any in ["整文", ["整文", 1], ["整文", NSNull()]] {
    expect(launch(data(setting(json("config.example.json"), modesKey, invalid))) == nil,
           "launch rejects invalid cleanup mode names")
}

// 1b. transcriptReplacements: a before-to-after object, or a list whose "before" is one spoken form or several.
let replacementsKey = "dictation.transcriptReplacements"
func replacements(_ value: Any) -> [String: String]? {
    let path = scratch + "/replacements.json"
    FileManager.default.createFile(atPath: path, contents: data(setting(json("config.example.json"), replacementsKey, value)))
    return (try? ConfigFile(path: path, strict: true))?.cfg.dictation?.transcriptReplacements
}
expect(replacements(["a": "x"]) == ["a": "x"], "the object form is read as written")
expect(replacements([["before": ["a", "b"], "after": "x"], ["before": "c", "after": "y"]]) == ["a": "x", "b": "x", "c": "y"],
       "the list form reads one spoken form or several")
expect(replacements([["before": "a", "after": "x"], ["before": ["a"], "after": "y"]]) == ["a": "y"], "a spoken form listed twice keeps the last")
expect(replacements([Any]()) == [:], "an empty list is an empty dictionary")
for invalid: Any in [["a": ["x"]], [["before": "a"]], [["after": "x"]], [["before": [1], "after": "x"]], ["a"], "a"] {
    expect(launch(data(setting(json("config.example.json"), replacementsKey, invalid))) == nil, "launch rejects transcriptReplacements \(invalid)")
}
let entryTypo = check(data(setting(json("config.example.json"), replacementsKey, [["before": "a", "after": "x", "afterr": "y"]])))
expect(entryTypo?.contains("dictation.transcriptReplacements[0].afterr") == true, "--check names a typo in an entry (\(entryTypo ?? "passed"))")

// 2. One typo key: launch still loads and warns once naming its path; --check fails naming it.
let typo = data(setting(json("config.example.json"), "dictation.endSilenseMs", 1200))
let typoLines = launch(typo)
expect(typoLines != nil, "a config with a typo key still loads at launch")
expect(unknownLines(typoLines ?? []).count == 1 && unknownLines(typoLines ?? [])[0].contains("unknown key dictation.endSilenseMs"),
       "launch logs exactly one warning naming dictation.endSilenseMs \(unknownLines(typoLines ?? []))")
let typoError = check(typo)
expect(typoError?.contains("dictation.endSilenseMs") == true, "--check fails naming dictation.endSilenseMs (\(typoError ?? "passed"))")

// 3. A typo inside an array element is named with its index.
var mac = json("config.example.macos-url.json")
if var macOS = mac["macOS"] as? [String: Any], var actions = macOS["actions"] as? [[String: Any]], !actions.isEmpty {
    actions[0]["urll"] = "x"
    macOS["actions"] = actions
    mac["macOS"] = macOS
}
let nested = check(data(mac))
expect(nested?.contains("macOS.actions[0].urll") == true, "--check names macOS.actions[0].urll (\(nested ?? "passed"))")

// 4. Keys read by two containers on one decoder (a triage route: Route and WakeAction) are known.
let route: [String: Any] = ["url": "https://example.com/?q={text}", "heavy": false, "graceSeconds": 5, "name": "search"]
let called = route.merging(["callNames": ["Muse", "ミューズ"]]) { _, n in n }
let triage = data(setting(json("config.example.json"), "dictation.triage",
                          ["enabled": false, "graceSeconds": 60, "routes": ["look_up": [route, called], "delegate": called], "memo": ["command": "cat"]]))
expect(check(triage) == nil, "dictation.triage routes and memo pass --check (\(check(triage) ?? ""))")

for invalid: Any in ["Muse", ["Muse", 1], ["　"], NSNull()] {
    let bad = setting(route, "callNames", invalid)
    let config = data(setting(json("config.example.json"), "dictation.triage.routes", ["look_up": [bad]]))
    expect(launch(config) == nil && check(config) != nil, "invalid callNames rejected at launch and --check")
}

// 5. Keys the Windows app reads and macOS intentionally does not (platform_parity.json gaps for macos) never warn.
let contract = json("tests/parity/contracts/platform_parity.json")
let gaps = (contract["allowed_config_field_gaps"] as? [[String: Any]] ?? [])
    .filter { $0["platform"] as? String == "macos" }.compactMap { $0["key"] as? String }
var withGaps = json("config.example.json")
for key in gaps { withGaps = setting(withGaps, key, NSNull()) }
expect(check(data(withGaps)) == nil, "macOS-ignored keys \(gaps) pass --check (\(check(data(withGaps)) ?? ""))")
// The loop above checks nothing while the list is empty, and macOS excludes only the windows section: a macos gap
// would need its own exclusion in UnknownConfigKeys, so the list must stay empty until one is added there.
expect(gaps.isEmpty, "platform_parity.json lists no config key macOS ignores (\(gaps))")

// 7. The windows section is read by the Windows app, which matches names ignoring case, so every casing of it passes;
// the same name below the root is a real typo.
for name in ["windows", "Windows", "WINDOWS"] {
    var other = json("config.example.json")
    other[name] = ["actions": [["name": "x", "wakeWords": ["x"], "url": "alter://action/x"]]]
    expect(check(data(other)) == nil, "a root \(name) section passes --check (\(check(data(other)) ?? ""))")
}
let nestedWindows = check(data(setting(json("config.example.json"), "dictation.windows", 1)))
expect(nestedWindows?.contains("dictation.windows") == true, "--check names dictation.windows (\(nestedWindows ?? "passed"))")

// 8. A literal key holding "." or "[n]" is not the nested setting it spells.
for (literal, example) in [("dictation.endSilenceMs", "config.example.json"), ("macOS.actions[0].url", "config.example.macos-url.json")] {
    var spelled = json(example)
    expect(spelled[literal.components(separatedBy: ".")[0]] != nil, "\(example) has the section \(literal) spells")
    spelled[literal] = 1
    let error = check(data(spelled))
    expect(error?.contains("\"\(literal)\"") == true, "--check names the root key \(literal) in quotes (\(error ?? "passed"))")
    let warned = unknownLines(launch(data(spelled)) ?? [])
    expect(warned.count == 1 && warned[0].contains(literal), "launch warns once naming the root key \(literal) \(warned)")
}

/// The example config with raw JSON members spliced in before its own, for values JSONSerialization cannot write.
func spliced(_ members: String) -> Data {
    let text = String(decoding: data(json("config.example.json")), as: UTF8.self)
    return Data(("{" + members + "," + text.dropFirst()).utf8)
}

// 9. A value JSONDecoder skips but JSONSerialization rejects (1e9999) neither hides its key nor breaks the check.
let huge = spliced(#""unrecognized": 1e9999"#)
let hugeLines = launch(huge)
expect(hugeLines != nil, "a config with an unknown 1e9999 value still loads at launch")
expect(unknownLines(hugeLines ?? []).count == 1 && unknownLines(hugeLines ?? [])[0].contains("unknown key unrecognized"),
       "launch warns naming unrecognized \(hugeLines ?? [])")
let hugeError = check(huge)
expect(hugeError?.contains("unrecognized") == true, "--check names unrecognized (\(hugeError ?? "passed"))")
let hugeWindows = spliced(#""windows": {"unused": 1e9999}"#)
expect(check(hugeWindows) == nil, "a 1e9999 inside the windows section passes --check (\(check(hugeWindows) ?? ""))")
let hugeWindowsLines = launch(hugeWindows)
expect(hugeWindowsLines.map { $0.filter { $0.contains("config warning") }.isEmpty } == true,
       "a 1e9999 inside the windows section logs no config warning \(hugeWindowsLines ?? [])")

// 10. A key written twice is reported once.
let twice = launch(spliced(#""typo": 1, "typo": 2"#)) ?? []
expect(unknownLines(twice).count == 1, "a duplicated typo key warns once \(unknownLines(twice))")

// 6. A member a type only computes (NoWakeWordConfig.enabled) is not a setting.
let computed = check(data(setting(json("config.example.json"), "dictation.noWakeWord.enabled", true)))
expect(computed?.contains("dictation.noWakeWord.enabled") == true, "--check names dictation.noWakeWord.enabled (\(computed ?? "passed"))")

// 11. A timing out of range still loads, is pulled to the nearest end of 0...one day, and is named in the log.
// Past that the sample arithmetic traps: -1 and 1e300 for maxSeconds, 1e15 ms elsewhere.
func timings(_ raw: Data) -> [Double?] {
    let path = scratch + "/timings.json"
    FileManager.default.createFile(atPath: path, contents: raw)
    guard let c = (try? ConfigFile(path: path, strict: true))?.cfg else { return [] }
    let ms = [c.hangoverMs, c.prerollMs, c.minSpeechMs, c.earlyWakeMs, c.dictation?.startTimeoutMs, c.dictation?.noWakeWord?.minHandoffMs]
    return [c.maxSeconds, c.dictation?.maxSeconds] + ms.map { $0.map(Double.init) }
}
let timingKeys = ["maxSeconds", "dictation.maxSeconds", "hangoverMs", "prerollMs", "minSpeechMs", "earlyWakeMs",
                  "dictation.startTimeoutMs", "dictation.noWakeWord.minHandoffMs"]
func timed(_ seconds: Double, _ ms: Int) -> Data {
    data(timingKeys.reduce(json("config.example.json")) { setting($0, $1, $1.hasSuffix("Seconds") ? seconds as Any : ms as Any) })
}
for (seconds, ms, wantSeconds, wantMs) in [(-1.0, -1, 0.0, 0.0), (1e300, Int.max, 86_400, 86_400_000), (-1e300, Int.min, 0, 0)] {
    let got = timings(timed(seconds, ms)), logged = launch(timed(seconds, ms)) ?? []
    expect(got == [wantSeconds, wantSeconds] + Array(repeating: wantMs, count: 6), "timings \(seconds) and \(ms) are clamped \(got)")
    expect(timingKeys.allSatisfy { key in logged.filter { $0.contains("config warning: \(key) ") }.count == 1 }, "each clamped timing is named once")
}
for (seconds, ms) in [(0.0, 0), (2.5, 300), (86_400, 86_400_000)] {
    expect(timings(timed(seconds, ms)) == [seconds, seconds] + Array(repeating: Double(ms), count: 6), "timings \(seconds) and \(ms) are kept")
    expect((launch(timed(seconds, ms)) ?? []).allSatisfy { !$0.contains("out of range") }, "timings \(seconds) and \(ms) log no range warning")
}
expect(timings(Data(#"{"wakeWords":["a"],"command":"true"}"#.utf8)) == Array(repeating: nil, count: 8), "absent timings stay absent")

exit(failures == 0 ? 0 : 1)
