import AppKit
import VoiceSwitchCore
import os

let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let bundle = "com.superduper.superwhisper"
struct TestState {
    var mic = false
    var unreadable = false
    var locked = false
    var mode = "input"
    var safe = true
    var launch = true
    var start = 0
    var stop = 0
    var ignoredStops = 0
    var activeID: String?
    var omitFolder = false
    var noMic = false
    var folderLag = 0
    var startLag = 0
    var switchLag = 0
    var finalMode = "整文"
}
let fake = OSAllocatedUnfairLock(initialState: TestState())
struct DictationConfig {
    var recordingsDir: String? = scratch.path
    var superwhisperMode: String? = "input"
    var preserveTranscriptModeNames: [String]?
    var transcriptReplacements: [String: String]?
}
func sidField(_ id: UUID?) -> String { id?.uuidString ?? "-" }
func log(_ message: String) { print(message) }
func micInUse(by ids: [String], failClosed: Bool = false) -> String? {
    fake.withLock { $0.unreadable ? (failClosed ? "unavailable" : nil) : ($0.mic ? bundle : nil) }
}
func readSuperwhisperModeJsons() -> [String] {
    fake.withLock {
        $0.safe ? [#"{"key":"input","name":"整文","autoPaste":false}"#] : [#"{"key":"input","name":"整文","autoPaste":true}"#]
    }
}
func readSuperwhisperActiveMode() -> String? { fake.withLock { $0.mode } }
func restoreFocusIfSuperwhisper(_ target: NSRunningApplication?) async {}
func recoverSuperwhisperMode(target: NSRunningApplication?) async -> Bool { true }
func switchSuperwhisperMode(_ key: String, target: NSRunningApplication?) async -> Bool {
    let lag = fake.withLock { $0.switchLag }
    try? await Task.sleep(for: .milliseconds(lag))
    return readSuperwhisperActiveMode() == key
}
final class Owner {
    deinit { fake.withLock { $0.locked = false } }
}
enum MacModeRestoreStore {
    static func acquire() throws -> Owner {
        try fake.withLock { st in
            if st.locked { throw CocoaError(.fileLocking) }
            st.locked = true
            return Owner()
        }
    }
    static func read() throws -> String? { nil }
}
func metadata(_ id: String, _ mode: String = "整文", _ complete: Bool = false) throws {
    let path = scratch.appendingPathComponent(id)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    let json = #"{"duration":\#(complete ? 1000 : 0),"modeName":"\#(mode)","result":"\#(complete ? "明日の会議" : "")"}"#
    try json.write(to: path.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
}
enum Platform {
    static let defaultRecordingsDir = scratch.path
    static func expandPath(_ p: String) -> String { p }
}
func openSuperwhisperURL(_ url: String, wait: Bool = false) throws -> Bool {
    guard wait else { fatalError() }
    switch url {
    case "superwhisper://record/start":
        let (ok, lag) = fake.withLock { st in
            st.start += 1
            return (st.launch, st.startLag)
        }
        if !ok { return false }
        Task {
            try? await Task.sleep(for: .milliseconds(lag))
            let folderLag = fake.withLock { $0.folderLag }
            if folderLag > 0 {
                fake.withLock { $0.mic = true }
                try? await Task.sleep(for: .milliseconds(folderLag))
            }
            let id = String(Int(Date().timeIntervalSince1970))
            // Why: one lock over ID, folder and mic. A stop sent once the folder appeared ran between the steps, and the
            // late mic = true made the recorder send a second stop (98bb096 moved only the ID; it failed again 2026-12-23).
            fake.withLock { st in
                st.activeID = st.omitFolder ? nil : id
                if !st.omitFolder {
                    do { try metadata(id) } catch { fatalError("write failed") }
                }
                st.mic = !st.noMic
            }
        }
        return true
    case "superwhisper://record/stop":
        let (id, name) = fake.withLock { st in
            st.stop += 1
            if st.stop <= st.ignoredStops { return (nil as String?, st.finalMode) }
            st.mic = false
            return (st.activeID, st.finalMode)
        }
        if let id {
            do { try metadata(id, name, true) } catch { fatalError() }
        }
        return true
    default: fatalError()
    }
}
func wait(_ predicate: () -> Bool) async {
    for _ in 0..<1500 {
        if predicate() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    fatalError("timeout")
}
func check(_ condition: Bool, _ label: String) {
    if !condition { fatalError(label) }
    print("PASS \(label)")
}
func reset() async throws {
    await wait { fake.withLock { !$0.locked } }
    fake.withLock { $0 = TestState() }
    if FileManager.default.fileExists(atPath: scratch.path) { try FileManager.default.removeItem(at: scratch) }
}
@main
struct Tests {
    static func main() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        func make() -> DirectRecording { DirectRecording(cfg: DictationConfig(), target: nil, sessionID: UUID()) }
        func stats(_ n: Int, _ m: Int) -> Bool { fake.withLock { $0.start == n && $0.stop == m } }
        fake.withLock { $0.safe = false }
        var d = make()
        try await Task.sleep(for: .milliseconds(50))
        check(await d.finish() == nil && stats(0, 0), "unsafe mode rejected")
        try await reset()
        fake.withLock { $0.mode = "default" }
        d = make()
        try await Task.sleep(for: .milliseconds(50))
        check(await d.finish() == nil && stats(0, 0) && readSuperwhisperActiveMode() == "default", "do not switch from an auto-paste mode")
        try await reset()
        fake.withLock { $0.mic = true }
        d = make()
        try await Task.sleep(for: .milliseconds(50))
        check(await d.finish() == nil && stats(0, 0), "preexisting microphone preserved")
        try await reset()
        fake.withLock { $0.launch = false }
        d = make()
        await wait { stats(1, 0) }
        check(
            await d.finish() == nil && stats(1, 0) && readSuperwhisperActiveMode() == "input",
            "failed launch does not trigger a stop")
        try await reset()
        let queuedSilence = ContinuousClock.now
        d = make()
        await wait { d.recordingBegan() }
        check(!d.recordingBegan(by: queuedSilence), "queued silence predates microphone activation")
        let second = make()
        try await Task.sleep(for: .milliseconds(30))
        check(await second.finish() == nil && stats(1, 0), "exclusivity")
        check(
            await d.finish() == "明日の会議" && stats(1, 1) && readSuperwhisperActiveMode() == "input",
            "one start stop and verified transcript")
        check(await d.finish() == nil && stats(1, 1), "second finish cannot deliver")
        try await reset()
        fake.withLock { $0.ignoredStops = 2 }
        d = make()
        await wait { d.recordingBegan() }
        check(await d.finish() == "明日の会議" && stats(1, 3) && !fake.withLock { $0.mic },
              "retry ignored stops only for the same recording and deliver once")
        try await reset()
        fake.withLock { $0.switchLag = 100 }
        d = make()
        await wait { fake.withLock { $0.locked } }
        d.cancel()
        await wait { fake.withLock { !$0.locked } }
        check(stats(0, 0) && readSuperwhisperActiveMode() == "input", "cancel before mode change never starts")
        try await reset()
        fake.withLock { $0.startLag = 3100 }
        d = make()
        await wait { stats(1, 0) }
        check(!d.recordingBegan(), "accepted start is not a mic observation")
        d.cancel()
        await wait { fake.withLock { !$0.locked } }
        check(await d.finish() == nil && stats(1, 1), "cancel during startup still stops")
        try await reset()
        fake.withLock { $0.folderLag = 300 }
        d = make()
        await wait { d.recordingBegan() }
        check(await d.finish() == "明日の会議" && stats(1, 1), "finish waits for a delayed recording folder")
        try await reset()
        fake.withLock { $0.omitFolder = true }
        d = make()
        await wait { d.recordingBegan() }
        d.cancel()
        await wait { fake.withLock { !$0.locked } }
        check(stats(1, 1) && !fake.withLock { $0.mic }, "cancel observed mic without folder")
        try await reset()
        fake.withLock { $0.noMic = true }
        d = make()
        await wait { stats(1, 0) }
        d.cancel()
        await wait { fake.withLock { !$0.locked } }
        check(stats(1, 0), "accepted URL with no observed mic does not stop another session")
        try await reset()
        var release: DirectRecording? = make()
        await wait { release?.recordingBegan() == true }
        release = nil
        await wait { fake.withLock { !$0.locked } }
        check(stats(1, 1), "deinit stops recording")
        await wait { DirectRecording.pending.wait(timeout: .now()) == .success }
        try await reset()
        d = make()
        await wait { d.recordingBegan() }
        fake.withLock { $0.unreadable = true }
        check(await d.finish() == nil && stats(1, 0), "unknown microphone owner cannot authorize stop")
        try await reset()
        fake.withLock { $0.finalMode = "別モード" }
        d = make()
        await wait { d.recordingBegan() }
        check(await d.finish() == nil && stats(1, 1), "unexpected final mode withheld")
        try await reset()
        d = make()
        await wait { d.recordingBegan() }
        try metadata(String(Int(Date().timeIntervalSince1970) + 3))
        check(await d.finish() == nil && stats(1, 0), "replaced recording is never stopped")
    }
}
