import AppKit
import Carbon
import VoiceSwitchCore

func fail(_ message: String) -> Never {
    fputs("FAIL \(message)\n", stderr)
    exit(1)
}

let bundle = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("Receiver.app")
guard let id = Bundle(url: bundle)?.bundleIdentifier, id.hasPrefix("local.voice-switch.axcheck.") else {
    fail("試験用アプリの識別子が不正です")
}
let receiver = Process(), input = Pipe(), output = Pipe()
receiver.executableURL = bundle.appendingPathComponent("Contents/MacOS/Receiver")
receiver.standardInput = input
receiver.standardOutput = output
alarm(30)
try receiver.run()
let response = output.fileHandleForReading
guard response.readData(ofLength: 1) == Data([1]),
      NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier) == [receiver.processIdentifier]
else { fail("試験用アプリを一意に特定できません") }

let send = CommandLine.arguments.contains("--send")
let session = CGSessionCopyCurrentDictionary() as? [String: Any]
let locked = session?["CGSSessionScreenIsLocked"] as? Bool == true
    || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
let blocked = locked || !AXIsProcessTrusted() || IsSecureEventInputEnabled()
let history = DictationHistory.shared
let body = "修正を確認しました"
let origin = WakeOrigin(rule: .strict, inputIdleSeconds: nil)
@MainActor
func check(_ title: String, _ field: String, sending: Bool = false, expected: Bool = false) async throws {
    var config = ["bundleID": id, "windowTitle": title, "fieldIdentifier": field]
    if send { config["sendKey"] = "Meta+Enter" }
    let data = try JSONSerialization.data(withJSONObject: ["name": "開発", "wakeWords": ["開発用のチャットに"], "target": config])
    guard case .target(let target) = try JSONDecoder().decode(WakeAction.self, from: data).delivery else {
        fail("target を読み取れません")
    }
    let session = UUID()
    let text = "「\(body)」と入れて" + (sending ? "送信" : "。送らないで")
    for attempt in 1...2 {
        let delivered = await deliverVoiceTarget(target, transcript: text, samples: [], sessionID: session, origin: origin,
            expectedGeneration: history.generation, speakerVerified: true, stillCurrent: { true })
        guard delivered == (expected && attempt == 1), history.select(session) == body else {
            fail("\(title)/\(field) 試行=\(attempt) 成功=\(delivered) 本文回収=\(history.select(session) == body)")
        }
    }
}

if !blocked {
    for field in ["duplicate", "secure", "existing", "disabled", "missing"] { try await check("開発", field) }
    for title in ["同名", "不在"] { try await check(title, "draft") }
}
try await check("開発", "draft", expected: !blocked)
if send && !blocked { try await check("開発", "send", sending: true, expected: true) }
let mode = blocked ? "blocked" : (send ? "send" : "draft")
try input.fileHandleForWriting.write(contentsOf: Data("\(mode)\n".utf8))
print(String(decoding: response.readDataToEndOfFile(), as: UTF8.self), terminator: "")
receiver.waitUntilExit()
guard receiver.terminationStatus == 0 else { fail("受け手の検査に失敗しました") }
if blocked {
    print("PASS 保護中の入力拒否と履歴からの本文回収。SKIP ロック中=\(locked) AX許可=\(AXIsProcessTrusted()) セキュア入力=\(IsSecureEventInputEnabled()) のため正例と個別の照合条件は未検証")
    exit(77)
}
print("PASS 重複・セキュア欄・既存本文・無効欄・不一致・再試行・履歴回収・背面入力")
if !send { print("SKIP 送信キーは専用の操作環境で --send を指定した場合のみ検証") }
