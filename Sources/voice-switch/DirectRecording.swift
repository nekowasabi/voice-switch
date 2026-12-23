#if os(macOS)
import AppKit
import VoiceSwitchCore
import os

final class DirectRecording: Sendable {
    private struct Settings: Sendable {
        let selectDedicated: Bool
        let directory: String
        let mode: String?
        let protectedNames: [String]?
        let replacements: [String: String]?
    }

    struct Result: Sendable {
        let text: String
        let segments: [SuperwhisperSegment]
    }

    static let pending = DispatchGroup()

    private struct State {
        var began: ContinuousClock.Instant?
        var stop: AsyncStream<Void>.Continuation?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let result: Task<Result?, Never>
    func recordingBegan(by time: ContinuousClock.Instant = .now) -> Bool {
        state.withLock { $0.began.map { $0 <= time } ?? false }
    }

    init(cfg: DictationConfig, target: NSRunningApplication?, sessionID: UUID, selectDedicated: Bool = false) {
        let (stream, stop) = AsyncStream<Void>.makeStream()
        let state = OSAllocatedUnfairLock(initialState: State(stop: stop))
        self.state = state
        let wake = ProcessInfo.processInfo.systemUptime
        let settings = Settings(selectDedicated: selectDedicated, directory: cfg.recordingsDir ?? Platform.defaultRecordingsDir, mode: cfg.superwhisperMode,
                                protectedNames: cfg.preserveTranscriptModeNames, replacements: cfg.transcriptReplacements)
        Self.pending.enter()
        result = Task(priority: .userInitiated) {
            defer { Self.pending.leave() }
            return await Self.record(settings, target: target, sessionID: sessionID, wake: wake, state: state, stream: stream)
        }
    }

    deinit { cancel() }

    private func stop() -> Bool {
        let signal = state.withLock { state in
            defer { state.stop = nil }
            return state.stop
        }
        signal?.finish()
        return signal != nil
    }

    func cancel() { _ = stop() }

    func finish() async -> String? {
        await finishDetailed()?.text
    }

    func finishDetailed() async -> Result? {
        guard stop() else { return nil }
        return await result.value
    }

    private static let bundle = "com.superduper.superwhisper"

    /// Superwhisper's on-screen windows big enough to be its recorder, so a new one marks the recorder opening.
    private static func windowIDs() -> Set<Int> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
        return Set(list.compactMap { window -> Int? in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let id = window[kCGWindowNumber as String] as? Int, let bounds = window[kCGWindowBounds as String] as? [String: Double],
                  bounds["Width"] ?? 0 >= 60, bounds["Height"] ?? 0 >= 25 else { return nil }
            return id
        })
    }

    private static func send(_ command: String) -> Bool {
        (try? openSuperwhisperURL("superwhisper://record/\(command)", wait: true)) == true
    }

    private static func record(_ settings: Settings, target: NSRunningApplication?, sessionID: UUID, wake: TimeInterval,
                               state: OSAllocatedUnfairLock<State>, stream: AsyncStream<Void>) async -> Result? {
        func note(_ event: String) { log("direct recording: \(event) \(sidField(sessionID))") }
        func elapsed(_ start: TimeInterval) -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        let dir = Platform.expandPath(settings.directory)
        guard let mode = DirectMode(settings.mode, modeJsons: readSuperwhisperModeJsons(), preserveTranscriptModeNames: settings.protectedNames) else {
            note("a unique no-paste transcription mode or explicitly protected cleanup mode is required")
            return nil
        }
        guard state.withLock({ $0.stop != nil }), let owner = try? MacModeRestoreStore.acquire(),
              micInUse(by: [bundle], failClosed: true) == nil else {
            note("busy or cancelled before start")
            return nil
        }
        defer { withExtendedLifetime(owner) {} }
        if (try? MacModeRestoreStore.read()) != nil, !(await awaitRunsSettled(in: dir)) {
            note("previous recording is still in flight")
            return nil
        }
        guard await recoverSuperwhisperMode(target: target) else { note("earlier mode not restored"); return nil }
        guard state.withLock({ $0.stop != nil }) else { note("cancelled before start"); return nil }
        // Why: restoring an auto-paste mode even two seconds after llmResult pasted the suffix a second time.
        guard settings.selectDedicated || readSuperwhisperActiveMode() == mode.key else {
            note("select the dedicated no-paste mode before dictating")
            return nil
        }
        // Why: activeModeKey can outlive the effective mode after a Superwhisper relaunch.
        guard await switchSuperwhisperMode(mode.key, target: target) else { note("mode \(mode.key) not selected"); return nil }
        func modeConfirmed() -> Bool {
            readSuperwhisperActiveMode() == mode.key && DirectMode(mode.key, modeJsons: readSuperwhisperModeJsons(), preserveTranscriptModeNames: settings.protectedNames) == mode
        }
        let files = FileManager.default
        let existing = files.fileExists(atPath: dir) ? try? files.contentsOfDirectory(atPath: dir) : []
        guard modeConfirmed(), let existing, micInUse(by: [bundle], failClosed: true) == nil,
              state.withLock({ $0.stop != nil }) else {
            note("mode, folder or microphone not ready, or cancelled")
            return nil
        }
        let previous = Set(existing)
        let since = Int(Date().timeIntervalSince1970) - 1
        func folders() -> [String] { recordingFolders(in: dir, since: since, excluding: previous) }
        let windowsBefore = windowIDs()
        let requested = ProcessInfo.processInfo.systemUptime
        note("start requested wakeMs=\(elapsed(wake)) windowsBefore=\(windowsBefore.count)")
        guard send("start") else {
            note("start failed")
            return nil
        }
        note("start sent requestMs=\(elapsed(requested))")
        // Why: the user judges a recording by Superwhisper's window, which no other log line observes (2026-12-20).
        Task.detached(priority: .utility) {
            while ProcessInfo.processInfo.systemUptime - requested < 15 {
                if !windowIDs().subtracting(windowsBefore).isEmpty {
                    log("direct recording: window visible requestMs=\(Int((ProcessInfo.processInfo.systemUptime - requested) * 1000)) \(sidField(sessionID))")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            log("direct recording: window not seen within 15 s \(sidField(sessionID))")
        }
        await restoreFocusIfSuperwhisper(target)
        note("focus restored requestMs=\(elapsed(requested))")
        var id: String?
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if micInUse(by: [bundle]) == bundle {
                if state.withLock({ $0.began == nil }) {
                    state.withLock { $0.began = .now }
                    note("microphone active wakeMs=\(elapsed(wake)) requestMs=\(elapsed(requested))")
                }
                let current = folders()
                if current.count == 1 { id = current.first; note("recording folder found requestMs=\(elapsed(requested))"); break }
                // Why: during cold launch Superwhisper can ignore stop until its recording folder exists.
                if current.count > 1 { break }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard state.withLock({ $0.began != nil }) else {
            note("microphone never observed, not stopping another session")
            return nil
        }
        var end = stream.makeAsyncIterator()
        _ = await end.next()
        let current = folders()
        // Why: stop has no recording ID. Never stop a replacement after a manual cancel and restart.
        guard current.count <= 1, id == current.first else {
            note("recording replaced, not stopping another session")
            return nil
        }
        if let holder = micInUse(by: [bundle], failClosed: true) {
            guard holder == bundle else { note("microphone owner unknown"); return nil }
            guard send("stop") else { note("stop failed"); return nil }
            note("stop requested")
            // Why: a successful URL can be ignored during startup. Never retry after a change of owner or recording.
            let stopDeadline = ContinuousClock.now + .seconds(10)
            while let id, ContinuousClock.now < stopDeadline, micInUse(by: [bundle]) == bundle {
                try? await Task.sleep(for: .seconds(1))
                guard modeConfirmed(), folders() == [id], micInUse(by: [bundle], failClosed: true) == bundle else { break }
                guard send("stop") else { note("stop retry failed"); return nil }
                note("stop retried")
            }
        }
        guard let id else { note("recording folder not confirmed"); return nil }
        var segments: [SuperwhisperSegment] = []
        let text = await awaitResult(in: dir, since: since, excluding: previous, waitForLLM: mode.waitForLLM,
                                     preserveTranscriptModeNames: settings.protectedNames,
                                     transcriptReplacements: settings.replacements, direct: (id, mode.name),
                                     restoreFocus: { await restoreFocusIfSuperwhisper(target) },
                                     onSegments: { segments = $0 }, onRun: note)
        guard let text, modeConfirmed(), folders() == [id] else {
            note("result, mode or recording not confirmed")
            return nil
        }
        return Result(text: text, segments: segments)
    }
}
#endif
