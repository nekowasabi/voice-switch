// voice-switch: say a wake word on its own -> run a configured command.
//
// mic -> 16 kHz mono -> energy VAD cuts utterances -> short ones go to on-device STT
// (Apple Speech on macOS) -> whole-utterance match against config wake words.
//
// usage (macOS): VoiceSwitch.app / voice-switch [--check|--simulate|--fire|--vad-selftest|--hud-labels]
//
// Build: default `make` → macOS app; `PC=wsl make` → Windows (.NET runtime).
import Foundation

#if os(macOS)
import AppKit
import VoiceSwitchCore

setvbuf(stdout, nil, _IOLBF, 0)
// A command action that exits before reading its stdin must fail the write with EPIPE, not kill the app.
signal(SIGPIPE, SIG_IGN)

private enum CLIMode: String, CaseIterable {
    case enrollSpeaker = "--enroll-speaker"
    case speakerCut = "--speaker-cut"
    case hudLabels = "--hud-labels"
    case vadSelftest = "--vad-selftest"
    case fire = "--fire"
    case check = "--check"
    case stopEval = "--stop-eval"
    case hotkeyTest = "--hotkey-test"
    case simulate = "--simulate"
}

let logURL = Platform.logURL
var args = Array(CommandLine.arguments.dropFirst())
private let mode: CLIMode?
if let first = args.first, first.hasPrefix("--") {
    guard let parsed = CLIMode(rawValue: first) else {
        let valid = CLIMode.allCases.map(\.rawValue).joined(separator: "|")
        FileHandle.standardError.write(Data("unknown mode: \(first)\nusage: voice-switch [\(valid)]\n".utf8))
        exit(1)
    }
    mode = parsed
    args.removeFirst()
} else {
    mode = nil
}
let configPath = Platform.defaultConfigPath

switch mode {
case .enrollSpeaker?:
        guard args.count >= 2 else { print("usage: --enroll-speaker <out.json> <16k-mono-pcm16.wav>..."); exit(1) }
        do { try SpeakerGate.enroll(args[0], Array(args.dropFirst())); exit(0) }
        catch { log("speaker enrollment failed: \(error)"); exit(1) }
case .speakerCut?:
    // Verification only: prints how many samples SpeakerGate.withoutOtherSpeakers keeps, for comparison with the measured rule.
    guard args.count == 2 else { print("usage: --speaker-cut <enrollment.json> <16k-mono-pcm16.wav>"); exit(1) }
    let cfg = Config(speakerEnrollment: args[0])
    do { print("kept=\(SpeakerGate.withoutOtherSpeakers(try SpeakerGate.readWave(args[1]), cfg: cfg).count)"); exit(0) }
    catch { log("speaker cut failed: \(error)"); exit(1) }
case .hudLabels?:
    // Verification only: shows every HUD glyph, writes glyphs.txt (and a PNG per glyph when screen recording is
    // allowed) into the given folder, and fails unless every glyph is distinct, drawn, centered, and every sequence holds.
    guard args.count == 1 else { print("usage: --hud-labels <evidence-dir>"); exit(1) }
    let dir = URL(fileURLWithPath: args[0])
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let hud = HUD()
    let steps: [(String, () -> Void)] = [
        ("followup", { hud.show(.followup) }),
        ("listening", { hud.show(.listening) }),
        ("waiting", { hud.show(.waiting) }),
        ("recording", { hud.show(.recording) }),
        ("autoRecording", { hud.show(.autoRecording) }),
        ("stopping", { hud.show(.stopping) }),
        ("processing", { hud.show(.idle); hud.deliver(.processing) }),
        ("failed", { hud.deliver(.failed) }),
        ("done", { hud.deliver(.done) }),
        // An automatic recording shows the same saved glyph as a retained original.
        ("history", {
            hud.show(.idle)
            DictationHistory.shared.add(id: UUID(), text: "hud label proof", origin: WakeOrigin(rule: .autoB, inputIdleSeconds: nil))
            hud.historyAvailable()
        }),
        ("paused", { hud.notify(.paused) }),
        ("resumed", { hud.notify(.resumed) }),
    ]
    var lines: [String] = [], labels: [String] = [], failures: [String] = []
    for (name, step) in steps {
        step()
        RunLoop.main.run(until: Date() + 0.3)
        guard let panel = app.windows.first(where: { $0 is NSPanel && $0.isVisible }),
              let glyphView = panel.contentView?.subviews.compactMap({ $0 as? HUDGlyphView }).first,
              let glyph = hud.visibleGlyph else {
            failures.append("\(name): HUD not visible"); continue
        }
        labels.append(glyph.rawValue)
        // Centering is checked in the glyph's own superview space, where its constraints live.
        let frame = glyphView.frame
        let host = glyphView.superview?.bounds ?? .zero
        let centered = abs(frame.midX - host.midX) < 0.5 && abs(frame.midY - host.midY) < 0.5
        lines.append("phase=\(name) glyph=\(glyph.rawValue) frame=\(Int(frame.width))x\(Int(frame.height)) hud=\(Int(panel.frame.width))x\(Int(panel.frame.height)) centered=\(centered ? "yes" : "no")")
        if !centered { failures.append("\(name): glyph is not centered in the HUD") }
        if frame.width > host.width || frame.height > host.height { failures.append("\(name): glyph is larger than the HUD") }
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l", String(panel.windowNumber), dir.appendingPathComponent("\(name).png").path]
        try? shot.run()
        shot.waitUntilExit()
    }
    if Set(labels).count != HUDLabel.allCases.count {
        failures.append("expected \(HUDLabel.allCases.count) distinct glyphs, saw \(Set(labels).count): \(labels.joined(separator: ","))")
    }
    func visibleGlyph() -> String {
        hud.visibleGlyph?.rawValue ?? "hidden"
    }
    // Each step: what to do, how long to let timers run, and what the HUD must then show.
    let sequences: [(String, [(String, (HUD) -> Void, TimeInterval, String)])] = [
        ("wake-during-auto", [("listening", { $0.show(.listening) }, 0.1, HUDLabel.listening.rawValue),
                              ("waiting", { $0.show(.waiting) }, 0.1, HUDLabel.waiting.rawValue)]),
        ("stop-resumed", [("stopping", { $0.show(.stopping) }, 0.1, HUDLabel.stopping.rawValue),
                          ("recording", { $0.show(.recording) }, 0.1, HUDLabel.recording.rawValue)]),
        ("ended-then-done", [("ended", { $0.show(.ended) }, 0.3, HUDLabel.processing.rawValue),
                             ("done", { $0.deliver(.processing); $0.deliver(.done) }, 0.3, HUDLabel.done.rawValue),
                             ("1.3s", { _ in }, 1.0, "hidden")]),
        ("failed-hides", [("failed", { $0.deliver(.processing); $0.deliver(.failed) }, 0.3, HUDLabel.failed.rawValue),
                          ("3.3s", { _ in }, 3.0, "hidden")]),
        ("new-dictation-wins", [("waiting", { $0.deliver(.processing); $0.show(.waiting) }, 0.3, HUDLabel.waiting.rawValue),
                                ("idle", { $0.show(.idle) }, 0.3, HUDLabel.processing.rawValue)]),
        ("saved-survives-done", [("done", { $0.deliver(.saved); $0.deliver(.done) }, 0.3, HUDLabel.saved.rawValue)]),
        ("dropped-ended-hides", [("ended", { $0.show(.ended) }, 0.3, HUDLabel.processing.rawValue),
                                 ("1.7s", { _ in }, 1.4, "hidden")]),
        // The pause notice covers a dictation label for 1 s, then the dictation label comes back.
        ("notice-then-phase", [("paused", { $0.show(.waiting); $0.notify(.paused) }, 0.3, HUDLabel.paused.rawValue),
                               ("1.3s", { _ in }, 1.0, HUDLabel.waiting.rawValue)]),
    ]
    for (name, steps) in sequences {
        let settled = Date() + 3
        while visibleGlyph() != "hidden" && Date() < settled { RunLoop.main.run(until: Date() + 0.1) }
        let seq = HUD()
        var seen: [String] = [], ok = true
        for (step, act, wait, want) in steps {
            act(seq)
            RunLoop.main.run(until: Date() + wait)
            let got = seq.visibleGlyph?.rawValue ?? "hidden"
            seen.append("\(step)=\(got)")
            if got != want { ok = false; failures.append("sequence \(name): \(step) showed \(got), wanted \(want)") }
        }
        lines.append("sequence=\(name) \(ok ? "ok" : "FAIL") \(seen.joined(separator: " "))")
        seq.show(.idle)
        seq.deliver(nil)
    }
    // superwhisper's own toggle key, as measured on 2026-10-17: the run folder appears empty when recording starts; a stop
    // writes meta.json as the mic closes and judges it later, while Esc deletes the folder or leaves it empty.
    let placeholder: [String: Any] = ["duration": 0, "processingTime": 0, "result": ""]
    let judgedLater: [(String, [String: Any]?, Bool, DirectRunEnd)] = [
        ("polished", ["duration": 5753, "result": "テスト", "llmResult": "テスト。", "languageModelKey": "k", "languageModelProcessingTime": 1221], false, .done),
        ("heard-nothing", ["duration": 900, "processingTime": 120, "result": ""], false, .failed),
        ("esc-deleted", nil, true, .cancelled),
        ("esc-empty", nil, false, .cancelled),
    ]
    for (name, judged, deleted, want) in judgedLater {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-switch-direct-\(UUID().uuidString)")
        let run = root.appendingPathComponent(String(Int(Date().timeIntervalSince1970)))
        try? FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        func writeMeta(_ meta: [String: Any]) { try? JSONSerialization.data(withJSONObject: meta).write(to: run.appendingPathComponent("meta.json")) }
        let since = Int(Date().timeIntervalSince1970) - 1
        if deleted { try? FileManager.default.removeItem(at: run) } else if judged != nil { writeMeta(placeholder) }
        var got: DirectRunEnd?
        let began = Date()
        Task { @MainActor in got = await awaitDirectRun(in: root.path, since: since, current: { true }) }
        RunLoop.main.run(until: Date() + 0.5)
        let early = got
        if let judged { writeMeta(judged) }
        let deadline = Date() + 3
        while got == nil && Date() < deadline { RunLoop.main.run(until: Date() + 0.1) }
        let seconds = Date().timeIntervalSince(began)
        try? FileManager.default.removeItem(at: root)
        let ok = early == nil && got == want && seconds < 2.5
        lines.append("direct=\(name) \(ok ? "ok" : "FAIL") end=\(got.map { "\($0)" } ?? "none") seconds=\(String(format: "%.1f", seconds))")
        if !ok { failures.append("direct \(name): wanted \(want) within 2.5 s, got \(got.map { "\($0)" } ?? "none") after \(seconds) s, early=\(String(describing: early))") }
    }
    lines += failures.map { "FAIL \($0)" }
    lines.append(failures.isEmpty ? "PASS: every HUD glyph is distinct, centered, and fits the HUD; every sequence holds" : "FAIL: \(failures.count) check(s)")
    let report = lines.joined(separator: "\n") + "\n"
    try? report.write(to: dir.appendingPathComponent("glyphs.txt"), atomically: true, encoding: .utf8)
    print(report, terminator: "")
    exit(failures.isEmpty ? 0 : 1)
case .vadSelftest?:
    // Catches an app bundle that lost the Silero resource; the runtime gate itself fails open.
    let silence = [Float](repeating: 0, count: Int(rate))
    guard (try? SpeechGate.voicedWindows(silence)) == 0,
          SpeakerGate.minimumScore(0.4, voicedSamples: 32000, forTarget: true) == 0.4,
          SpeakerGate.minimumScore(0.4, voicedSamples: 32000, forTarget: false) < 0.4,
          SpeakerGate.minimumScore(0.4, voicedSamples: 48000, forTarget: false) == 0.4,
          !SpeakerGate.accepts(silence, cfg: Config(speakerEnrollment: "unused")) else {
        print("vad-selftest: FAILED (speech gate)")
        exit(1)
    }
    guard WhisperGate.isSpeechCppInstalled || FileManager.default.fileExists(atPath: WhisperGate.modelPath) else {
        print("vad-selftest: FAILED (Whisper model missing at \(WhisperGate.modelPath); run make model)")
        exit(1)
    }
    vadSelftest()
    exit(0)
case .fire?:
    do {
        let cfg = try ConfigFile(path: configPath).cfg
        guard Platform.runMacAction(cfg, wait: true) else { exit(1) }
        RunLoop.main.run(until: Date() + 1)
        exit(0)
    } catch { log("fatal: \(error)"); exit(1) }
case .check?:
    Task {
        do { try await check(args, cfg: ConfigFile(path: configPath, strict: true).cfg); exit(0) } catch { log("fatal: \(error)"); exit(1) }
    }
    dispatchMain()
case .stopEval?:
    Task {
        do { try await stopEval(args, cfg: ConfigFile(path: configPath).cfg); exit(0) } catch { log("fatal: \(error)"); exit(1) }
    }
    dispatchMain()
case .hotkeyTest?:
    Hotkeys.begin { CFRunLoopStop(CFRunLoopGetMain()) }
    CFRunLoopRunInMode(.defaultMode, 8, false)
    if let c = Hotkeys.end() {
        log("hotkey-test: dictation \(c == .finish ? "finished" : "cancelled") by hotkey")
    }
    log("hotkey-test: tap idle, keys pass through")
    RunLoop.main.run(until: Date() + 8)
    exit(0)
case .simulate?:
    guard args.count == 1 || Replay.enabled || (args.count == 3 && args[1] == "--triage-fixture") else {
        log("usage: --simulate <audio> [replay [--reference <audio>]|--triage-fixture <fixture.json>]")
        exit(1)
    }
    let fixture = try args.count == 3 ? JSONDecoder().decode(TriageService.Simulation.self,
        from: Data(contentsOf: URL(fileURLWithPath: args[2]))) : nil
    let fixtureHome = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    if fixture != nil || Replay.enabled {
        let nativeHome = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        guard let fixtureHome, fixtureHome.resolvingSymlinksInPath().path != nativeHome,
              ProcessInfo.processInfo.environment["VOICE_SWITCH_CONFIG"]?.isEmpty == false else {
            log("\(Replay.enabled ? "replay" : "triage simulation"): set an isolated HOME and VOICE_SWITCH_CONFIG")
            exit(1)
        }
    }
    if Replay.enabled {
        guard let fixtureHome, ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == fixtureHome.path,
              URL(fileURLWithPath: configPath).resolvingSymlinksInPath().deletingLastPathComponent() == fixtureHome.resolvingSymlinksInPath()
        else { log("replay: config and CFFIXED_USER_HOME must be in the isolated HOME"); exit(1) }
    }
    let config = try ConfigFile(path: configPath, strict: Replay.enabled)
    if Replay.enabled {
        guard let dc = config.cfg.dictation, dc.missCaptureDir == nil,
              (dc.noWakeWord == nil && dc.superwhisperMode == nil) ||
                (dc.noWakeWord?.enabled == true && dc.superwhisperMode == "replay"),
              dc.triage == nil, config.cfg.macOS == nil, config.cfg.macrowhisper == nil,
              SpeakerGate.evaluator(config.cfg) == nil,
              dc.excludeBundleIDs?.isEmpty != false,
              config.cfg.skipWhileMicInUseBy?.isEmpty != false else {
            log("replay: expected plain wake-word dictation"); exit(1)
        }
        if dc.noWakeWord != nil {
            // Why: the caller must choose the word check, so a missing link cannot swap a 0.1 s recognizer for a 1 s one unseen.
            guard ["0", "1"].contains(ProcessInfo.processInfo.environment["VOICE_SWITCH_DISABLE_SPEECH_CPP"]),
                  FileManager.default.fileExists(atPath: WhisperGate.modelPath) else {
                log("replay: automatic capture needs the isolated local Whisper model"); exit(1)
            }
        }
    }
    let fallback = fixture == nil ? nil : fixtureHome?.appendingPathComponent("Library/Application Support/voice-switch/journal").path
    let listener = Listener(config: config, journalFallback: fallback)
    let app = NSApplication.shared
    if Replay.enabled { app.setActivationPolicy(.accessory); app.finishLaunching() }
    let hud = HUD()
    listener.onPhase = { log("phase: \($0)"); Replay.mark("show\t\($0)"); hud.show($0, icon: $1) }
    listener.onDelivery = { hud.deliver($0) }
    let dictation = listener.config.cfg.dictation
    let triage: TriageService? = MainActor.assumeIsolated {
        guard let fixture, let fixtureHome else { return nil }
        DictationJournal.bind(dictation?.journalDir, journalTaskFile: dictation?.journalTaskFile, fallback: fallback)
        guard let settings = dictation?.triage, settings.enabled == true else { return nil }
        let service = TriageService(settings: settings, journalDir: dictation?.journalDir, home: fixtureHome, simulation: fixture,
                                    stopWords: listener.config.cfg.stopWords ?? [])
        service.start()
        return service
    }
    if let dictations = fixture?.dictations {
        for text in dictations {
            let id = UUID()
            DictationJournal.note(id, delivery: .history)
            DictationHistory.shared.add(id: id, text: text, origin: WakeOrigin(rule: .autoB, inputIdleSeconds: nil))
        }
    } else {
        Task {
            do {
                if !Replay.enabled { try await ensureModel(Locale(identifier: listener.config.cfg.locale ?? "ja_JP")) }
                var samples = try loadSamples(args[0])
                Replay.mark("input\t\(samples.count)")
                samples += [Float](repeating: 0, count: Int(rate) * 5)
                var playback: [Float]?
                if Replay.enabled, args.count == 4 {
                    let source = try loadSamples(args[3])
                    guard source.count <= samples.count else { log("replay: reference longer than input"); exit(1) }
                    playback = source + [Float](repeating: 0, count: samples.count - source.count)
                }
                await listener.feed(samples, realtime: Replay.enabled || ProcessInfo.processInfo.environment["SIMULATE_REALTIME"] != nil,
                                    playback: playback)
            } catch { log("fatal: \(error)"); exit(1) }
        }
    }
    withExtendedLifetime(triage) { RunLoop.main.run(until: Date() + min(40, max(1, fixture?.seconds ?? 40))) }
    if Replay.enabled { log("replay: timed out before input drained"); exit(1) }
    exit(0)
case nil:
    if isatty(STDOUT_FILENO) == 0 {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        freopen(logURL.path, "a", stdout)
        freopen(logURL.path, "a", stderr)
        setvbuf(stdout, nil, _IOLBF, 0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate(configPath: configPath)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

#else
#error("voice-switch supports macOS only; the Windows runtime is dotnet/")
#endif
