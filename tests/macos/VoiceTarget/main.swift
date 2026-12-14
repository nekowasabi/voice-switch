import Foundation
@testable import VoiceSwitchCore

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let sample = try Data(contentsOf: url)
let parsed = try ConfigFile(path: url.path, strict: true).cfg
let verdict = wakeVerdict(Transcript(runs: [("開発用のチャットに", 0, 1), ("修正を確認しましたと入れて送信", 1, 3)]),
                          sets: wakeSets(parsed), tailSilentFrames: 0, closed: true)
guard verdict?.action?.name == "development", verdict?.action?.shortcut == "Control+Shift+F6",
      verdict?.start?.cutAt == 1 else {
    fatalError("Expected a target wake and an intact body")
}
print("PASS target wake and configuration")

guard case .target(let target) = verdict?.action?.delivery else { fatalError("Missing target") }
let candidate = String(decoding: sample, as: UTF8.self)
func rejects(_ from: String, _ to: String) throws {
    let path = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("invalid.json")
    let data = Data(candidate.replacingOccurrences(of: from, with: to).utf8)
    precondition(data != sample, "Fixture did not contain \(from)")
    _ = try JSONSerialization.jsonObject(with: data)
    try data.write(to: path)
    precondition((try? ConfigFile(path: path.path)) == nil, "Accepted \(to)")
}
try rejects("Meta+Enter", "Meta+KeyQ")
try rejects("message", " ")
try rejects(#""dictation": {"#, #""dictation": {"triage":{"routes":{"delegate":{"target":{"bundleID":"A","windowTitle":"B","fieldIdentifier":"C"}}}},"#)
try rejects("開発用のチャットに", "音声、入力")
try rejects("開発用のチャットに", "入力ストップ")
try rejects("Control+Shift+F6", "bad")
try rejects("Control+Shift+F6", "Meta+Enter")
try rejects(#""actions": ["#, #""actions": [{"name":"other","command":"cat","wakeWords":["別室に"],"shortcut":"Super+Enter"},"#)
try rejects(#""dictation":"#, #""pauseShortcut":"Win+Enter","dictation":"#)
try rejects(#""target":"#, #""command": "cat", "target":"#)
try rejects(#""target":"#, #""url": "https://example.invalid", "target":"#)
try rejects(#""target":"#, #""superwhisperMode": "automatic", "target":"#)
try rejects(#""actions": ["#, #""actions": [{"name":"other","command":"cat","wakeWords":["開発用のチャットに。"]},"#)
try rejects(#""actions": ["#, #""actions": [{"name":"development","command":"cat","wakeWords":["他"]},"#)
print("PASS exclusive target, selectors, send key and wake collisions")

let tree: [String: [String: Any]] = [
    "other": ["AXTitle": "別室", "AXRole": "AXWindow", "AXChildren": ["otherBody"]],
    "otherBody": ["AXIdentifier": "message", "AXRole": "AXTextArea", "AXWindow": "other", "AXEnabled": true],
    "dev": ["AXTitle": "開発", "AXRole": "AXWindow", "AXChildren": ["group"]],
    "group": ["AXChildren": ["body", "search"]],
    "body": ["AXIdentifier": "message", "AXRole": "AXTextArea", "AXWindow": "dev", "AXEnabled": true],
    "search": ["AXIdentifier": "search", "AXRole": "AXTextField", "AXWindow": "dev", "AXEnabled": true],
]
func selected(_ node: String, _ key: String, _ replacement: Any) -> String? {
    selectVoiceField(target, windows: ["other", "dev"]) { id, attribute in
        id == node && attribute == key ? replacement : tree[id]?[attribute]
    }?.control
}
precondition(selected("body", "AXRole", "AXTextField") == "body")
precondition(selected("other", "AXTitle", "開発") == nil)
precondition(selected("dev", "AXRole", "AXApplication") == nil)
precondition(selected("search", "AXIdentifier", "message") == nil)
precondition(selected("body", "AXWindow", "other") == nil)
precondition(selected("body", "AXSubrole", "AXSecureTextField") == nil)
precondition(selected("body", "AXSubrole", 1) == nil)
precondition(selected("body", "AXRole", "AXButton") == nil)
precondition(selected("body", "AXEnabled", false) == nil)
precondition(selected("group", "AXChildren", ["body", "group"]) == nil)
precondition(selected("group", "AXChildren", ["body"] + Array(repeating: "unknown", count: 1024)) == nil)
let interrupted = try? selectVoiceField(target, windows: ["dev"]) { id, attribute -> Any? in
    guard id != "search" else { throw CocoaError(.fileReadUnknown) }
    return tree[id]?[attribute]
}
precondition(interrupted == nil)
print("PASS unique window, nested field, wrong owner, secure or disabled control and incomplete traversal")

@MainActor
final class FakeUI: VoiceTargetUI {
    var ids: [Int?] = [1, 1, 1]
    var focusOK = true
    var writeOK = true
    var pressOK = true
    var current = true
    var value = ""
    var onFocus: () -> Void = {}
    var onWrite: () -> Void = {}
    var attempts: [String] = []
    func resolve(_ target: VoiceTarget) -> Int? {
        ids.isEmpty ? nil : ids.removeFirst()
    }
    func focus(_ field: Int) async -> Bool { attempts.append("focus"); onFocus(); return focusOK }
    func focused(_ field: Int) -> Bool { focusOK }
    func read(_ field: Int) -> String? { value }
    func write(_ text: String, to field: Int) -> Bool {
        precondition(field == 1)
        attempts.append("write " + text)
        value = text
        onWrite()
        return writeOK
    }
    func press(_ key: VoiceTarget.SendKey, in field: Int) -> Bool {
        precondition(field == 1)
        attempts.append(key.rawValue)
        return pressOK
    }
}

let history = DictationHistory.shared
var triageCalls = 0
history.onTriageEntry = { _, _, _, _ in triageCalls += 1 }
let wake = WakeOrigin(rule: .strict, inputIdleSeconds: nil)
let send = "「修正を確認しました」と入れて送信"
let body = "修正を確認しました"
let written = "write " + body
let sent = ["focus", written, "Meta+Enter"]
let once = UUID()
let silence = [Float](repeating: 0, count: 10 * frameLen)
let syllable = [Float](repeating: 0.04, count: frameLen)
let quietStart = [Float](repeating: 0.001, count: frameLen)
precondition(TargetCommand.verificationAudio(silence + syllable, whisperRMS: nil) == Array(silence.suffix(frameLen)) + syllable)
precondition(TargetCommand.verificationAudio(syllable + silence, whisperRMS: nil) == syllable + silence)
let briefPause = Array(silence.prefix(3 * frameLen)) + syllable
precondition(TargetCommand.verificationAudio(briefPause, whisperRMS: nil) == briefPause)
let whispered = quietStart + silence + syllable
precondition(TargetCommand.verificationAudio(whispered, whisperRMS: 0.0002) == whispered)
func confirmed(_ part: String, _ whole: String, address: String = "開発用のチャットに", at time: Double? = 1) -> Bool {
    let full = Transcript(runs: [(address, 0, time), (whole, time, 4)])
    let words = [address, "別室に"]
    return TargetCommand(part, targetWords: words)?.matches(full, target: target, sets: wakeSets(parsed), targetWords: words) == true
}
precondition(confirmed(send, "、修正を確認しましたと入れて送信。"))
precondition(confirmed("確認しましたと入れて", "確認しましたと入れて。"))
precondition(!confirmed("3時半ですと入れて送信", "短時半ですと入れて送信"))
precondition(!confirmed("質に昨日の修正と入れて送信。", "別室に昨日の修正と入れて送信。"))
precondition(!confirmed(send, send, address: "音声入力"))
precondition(!confirmed(send, send, address: "別のチャットに"))
precondition(!confirmed(send, send, at: nil))
precondition(!confirmed(send, send + "しないで"))
precondition(!confirmed(send, send + "？"))
precondition(!confirmed("15と入れて送信", "1.5と入れて送信"))
precondition(!confirmed("確認しましたと入れて", "確認しましたと入れて送信"))
print("PASS destination, command, punctuation and body agreement across the wake cut")

@MainActor
func check(_ transcript: String, _ expected: [String], success: Bool, saved: String? = nil, id: UUID = UUID(),
           destination: VoiceTarget = target, verified: Bool = true, complete: Bool = true, origin: WakeOrigin = wake,
           samples: [Float] = [], prepare: (FakeUI) -> Void = { _ in }) async {
    let ui = FakeUI()
    prepare(ui)
    let result = await deliverVoiceTarget(destination, transcript: transcript, samples: samples, sessionID: id, origin: origin,
        expectedGeneration: history.generation, speakerVerified: verified, complete: complete, targetWords: ["別室に"],
        stillCurrent: { ui.current }, ui: ui)
    precondition(result == success && ui.attempts == expected, "\(transcript): \(result) \(ui.attempts)")
    if let saved { precondition(history.select(id) == saved) }
    precondition(triageCalls == 0)
    if id == once {
        let row = history.snapshot().first { $0.id == id }?.delivery?.rawValue ?? "missing"
        let writes = ui.attempts.filter { $0.hasPrefix("write ") }.count
        let keys = ui.attempts.filter { $0 == "Meta+Enter" }.count
        print("T1", row, writes, keys, triageCalls)
    }
}

func ending(_ slope: Double, silenceMs: Int = 300) -> [Float] {
    let tone = (0..<8000).map { i -> Float in
        let t = Double(i) / 16000
        let tail = max(0, t - 0.28)
        return Float(0.1 * sin(2 * Double.pi * (165 * t + slope * tail * tail / 2)))
    }
    return tone + [Float](repeating: 0, count: silenceMs * 16)
}
for gap in [60, 300, 900, 960, 1020, 1080, 2100] {
    await check(send, [], success: false, saved: body, samples: ending(440, silenceMs: gap))
    await check(send, sent, success: true, samples: ending(-180, silenceMs: gap))
}
await check(send, sent, success: true, samples: ending(0))
await check("「修正を確認しました」と入れて", [written], success: true, samples: ending(440))

let draftOnly = VoiceTarget(bundleID: target.bundleID, windowTitle: target.windowTitle, fieldIdentifier: target.fieldIdentifier, sendKey: nil)
await check(send, [], success: false, saved: body, destination: draftOnly)
await check("修正を確認しましたと入れて", [written], success: true, destination: draftOnly) { $0.focusOK = false }
for key in [VoiceTarget.SendKey.enter, .controlEnter] {
    let recipient = VoiceTarget(bundleID: target.bundleID, windowTitle: target.windowTitle, fieldIdentifier: target.fieldIdentifier, sendKey: key)
    await check(send, ["focus", written, key.rawValue], success: true, destination: recipient)
}
await check(send, sent, success: true, saved: body, id: once)
await check(send, [], success: false, saved: body, id: once)
let uncertain = UUID()
await check(send, sent, success: false, saved: body, id: uncertain) { $0.pressOK = false }
await check(send, [], success: false, saved: body, id: uncertain)
await check("『修正を確認しました』と入れて。送らないで", [written], success: true, saved: body)
await check("修正を確認しましたと入力して、送信しないで。", [written], success: true)
await check("修正を確認しましたと入れて送信。やっぱり送らないで", [written], success: true)
await check("修正を確認しましたと入れて", [written], success: true)
await check("修正を確認しました と 入れて 送信して。", sent, success: true)
await check("「送信」と入れて", ["write 送信"], success: true)
await check("「修正を確認しました」を入力して、送信してください。", sent, success: true)
await check("修正を確認しましたと入れて、送らないでください", [written], success: true)
await check("取消、修正を確認しましたと入れて送信", [], success: false)
await check("「取消」と入れて", ["write 取消"], success: true)
await check("キャンセル、違う人にメモと入れて送って", [], success: false)
await check("「送信するな」と入れて送信", ["focus", "write 送信するな", "Meta+Enter"], success: true)
for correction in ["送信するな。", "送信しなくていい。", "やめて、", "やっぱり別の人に、", "開発用のチャットではなく総務に、"] {
    await check(correction + "本文と入れて送信", [], success: false)
}
for hold in ["送信するのは保留", "転送することは保留", "送信は一旦保留", "送信の方は保留", "送信は止めて", "送信をお待ちください"] {
    await check(hold + "、本文と入れて送信", [], success: false)
}
for correction in ["送信はしません。", "送信を保留。", "保留にして", "一旦保留してください。", "いったん送信保留、", "転送は見送ります。", "送りません。", "いいえ、総務に"] {
    await check(correction + "本文と入れて送信", [], success: false)
}
await check("「送信は保留」と入れて送信", ["focus", "write 送信は保留", "Meta+Enter"], success: true)
await check("「送らないで」と入れて送信", ["focus", "write 送らないで", "Meta+Enter"], success: true)
await check("「A、B! と入れて送信」と入れて", ["write A、B! と入れて送信"], success: true)
await check("、修正を確認しましたと、入れて送信。", sent, success: true)
await check("「別室にいます」と入れて", ["write 別室にいます"], success: true)
await check("「列室に昨日の修正」と入れて", ["write 列室に昨日の修正"], success: true)
await check("別室で確認しますと入れて", ["write 別室で確認します"], success: true)
await check("明日に変更と入れて", ["write 明日に変更"], success: true)
for text in ["送って", "と入れて送信", "「」と入れて送信", "「本文と入れて送信", "修正を確認しました",
             "列室に昨日の修正と入れて送信", "別質に確認と入れて送信",
             "いや、別室に修正を確認しましたと入れて送信", "別 室 に、本文と入れて",
             "送らないで、修正を確認しましたと入れて送信", "送信しないで、本文と入れて送信",
             send + "？", send + "という指示", send + "。やっぱり取消", send + "。取り消して",
             send + "。送信しないで。送信", "修正を確認しましたと入れて送信と入れて送信"] {
    await check(text, [], success: false)
}
await check(send, [], success: false, verified: false)
await check(send, [], success: false, saved: body, complete: false)
var playback = TargetPlayback.clear
playback.observe(playing: true, audible: true, speaking: true, onset: true)
print("T2 Render", playback)
playback.observe(playing: false, audible: false, speaking: false, onset: false)
print("T2 Silence", playback)
playback.observe(playing: false, audible: false, speaking: true, onset: true)
print("T2 Gap", playback)
playback.observe(playing: true, audible: true, speaking: true, onset: false)
print("T2 Render", playback)
await check(send, [], success: false, saved: body, complete: playback != .unverified)
await check(send, [], success: false, origin: WakeOrigin(rule: .autoB, inputIdleSeconds: nil))
print("PASS strict intent, quoted body, denial, cancellation, replay and speaker")
await check(send, [], success: false, saved: body) { $0.ids = [nil] }
await check(send, [], success: false, saved: body) { $0.value = "既存の下書き" }
await check(send, ["focus"], success: false) { $0.focusOK = false }
await check(send, ["focus"], success: false) { $0.ids = [1, 2] }
await check("修正を確認しましたと入れて", [], success: false, saved: body) { $0.ids = [1, 2] }
await check(send, ["focus"], success: false, saved: body) { ui in ui.onFocus = { [weak ui] in ui?.current = false } }
await check(send, ["focus"], success: false, saved: body) { ui in ui.onFocus = { [weak ui] in ui?.value = "編集中" } }
await check(send, ["focus", written], success: false, saved: body) { $0.writeOK = false }
await check(send, ["focus", written], success: false) { $0.ids = [1, 1, nil] }
await check(send, ["focus", written], success: false) { $0.ids = [1, 1, 2] }
await check(send, ["focus", written], success: false) { ui in ui.onWrite = { [weak ui] in ui?.focusOK = false } }
await check(send, ["focus", written], success: false) { ui in ui.onWrite = { [weak ui] in ui?.value += "追記" } }
await check(send, ["focus", written], success: false) { ui in ui.onWrite = { [weak ui] in ui?.current = false } }
await check(send, ["focus", written], success: false) { $0.onWrite = { history.clear() } }
print("PASS lost focus, changed target or text, stale session and history-only recovery")
