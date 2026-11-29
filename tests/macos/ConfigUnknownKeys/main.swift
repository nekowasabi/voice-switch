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
let triage = data(setting(json("config.example.json"), "dictation.triage",
                          ["enabled": false, "graceSeconds": 60, "routes": ["look_up": [route]], "memo": ["command": "cat"]]))
expect(check(triage) == nil, "dictation.triage routes and memo pass --check (\(check(triage) ?? ""))")

// 5. Keys the Windows app reads and macOS intentionally does not (platform_parity.json gaps for macos) never warn.
let contract = json("tests/parity/contracts/platform_parity.json")
let gaps = (contract["allowed_config_field_gaps"] as? [[String: Any]] ?? [])
    .filter { $0["platform"] as? String == "macos" }.compactMap { $0["key"] as? String }
var withGaps = json("config.example.json")
for key in gaps { withGaps = setting(withGaps, key, NSNull()) }
expect(check(data(withGaps)) == nil, "macOS-ignored keys \(gaps) pass --check (\(check(data(withGaps)) ?? ""))")

// 6. A member a type only computes (NoWakeWordConfig.enabled) is not a setting.
let computed = check(data(setting(json("config.example.json"), "dictation.noWakeWord.enabled", true)))
expect(computed?.contains("dictation.noWakeWord.enabled") == true, "--check names dictation.noWakeWord.enabled (\(computed ?? "passed"))")

exit(failures == 0 ? 0 : 1)
