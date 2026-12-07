#if os(macOS)
import Darwin
import Foundation
import os
import whisper

/// Second recognizer an automatic recording must agree with before it reaches Superwhisper.
/// Prefers speech.cpp (`parakeet-tdt_ctc-0.6b-ja-dialogue`, fallback `parakeet-tdt_ctc-0.6b-ja`) when installed,
/// and falls back to whisper.cpp (`ggml-large-v3-turbo-q5_0.bin`) when speech.cpp is absent or unavailable.
public enum WhisperGate {
    public static let modelPath = NSHomeDirectory() + "/Library/Application Support/voice-switch/models/ggml-large-v3-turbo-q5_0.bin"
    static let dialogueModel = "parakeet-tdt_ctc-0.6b-ja-dialogue"
    static let legacyParakeetModel = "parakeet-tdt_ctc-0.6b-ja"

    private struct WorkerState: Sendable {
        var process: Process?
        var stdin: FileHandle?
        var stdout: FileHandle?
        var stdoutBuffer = Data()
        var failedAt: Date?
        var loggedFallback = false
        var nextId: Int = 0
        var starting = false
    }

    private static let workerLock = NSLock()
    private static let workerState = OSAllocatedUnfairLock<WorkerState>(initialState: WorkerState())
    private static let retryAfter: TimeInterval = 60
    private static let requestTimeoutSeconds: TimeInterval = 10
    private static let startupTimeoutSeconds: TimeInterval = 180

    public static var isSpeechCppInstalled: Bool { SpeechWorker.executable() != nil }

    private enum SpeechWorker {
        static func executable() -> String? {
            if ProcessInfo.processInfo.environment["VOICE_SWITCH_DISABLE_SPEECH_CPP"] == "1" { return nil }
            let candidates = [
                NSHomeDirectory() + "/.local/bin/speech",
                "/opt/homebrew/bin/speech",
                "/usr/local/bin/speech",
            ]
            for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
            let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/speech"
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
            return nil
        }

        private static func readLine(fd: Int32, buffer: inout Data, deadline: Date) -> String? {
            while true {
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    return String(data: lineData, encoding: .utf8)
                }
                let remainingMs = Int32(max(1, min(1000, Int(deadline.timeIntervalSinceNow * 1000))))
                if deadline.timeIntervalSinceNow <= 0 { return nil }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, remainingMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if ready == 0 {
                    if deadline.timeIntervalSinceNow <= 0 { return nil }
                    continue
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n <= 0 { return nil }
                buffer.append(contentsOf: chunk[..<n])
            }
        }

        private static func startModel(_ exe: String, model: String) throws -> WorkerState {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["worker", model]
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("voice-switch-speech-worker.err")
            if !FileManager.default.fileExists(atPath: errURL.path) {
                FileManager.default.createFile(atPath: errURL.path, contents: nil)
            }
            if let errHandle = try? FileHandle(forWritingTo: errURL) {
                _ = try? errHandle.seekToEnd()
                p.standardError = errHandle
            } else {
                p.standardError = FileHandle.nullDevice
            }
            try p.run()
            var state = WorkerState(process: p, stdin: inPipe.fileHandleForWriting, stdout: outPipe.fileHandleForReading)
            let deadline = Date().addingTimeInterval(startupTimeoutSeconds)
            while let line = readLine(fd: outPipe.fileHandleForReading.fileDescriptor, buffer: &state.stdoutBuffer, deadline: deadline) {
                let kind = jsonStringField(line, "type")
                if kind == "ready" {
                    log("word agreement: \(model) ready pid=\(p.processIdentifier)")
                    return state
                }
                if kind == "fatal" {
                    p.terminate()
                    throw NSError(domain: "voice-switch.speech-cpp", code: 2, userInfo: [NSLocalizedDescriptionKey: "speech worker fatal for \(model)"])
                }
            }
            p.terminate()
            throw NSError(domain: "voice-switch.speech-cpp", code: 3, userInfo: [NSLocalizedDescriptionKey: "speech worker exited or timed out before ready (\(model))"])
        }

        /// Returns the running worker's state. When the worker is not up, startup is kicked off on a
        /// background thread and this throws, so the caller falls back to Whisper at once instead of
        /// blocking behind model startup (up to startupTimeoutSeconds per model, two models in a row)
        /// while holding workerLock. The 10 s request timeout never covered that wait.
        private static func readyState(_ exe: String) throws -> WorkerState {
            let state = workerState.withLock { $0 }
            if let proc = state.process, proc.isRunning {
                return state
            }
            if let failedAt = state.failedAt, Date().timeIntervalSince(failedAt) < retryAfter {
                throw NSError(domain: "voice-switch.speech-cpp", code: 1, userInfo: [NSLocalizedDescriptionKey: "speech worker cooling down"])
            }
            startInBackground(exe)
            throw NSError(domain: "voice-switch.speech-cpp", code: 8, userInfo: [NSLocalizedDescriptionKey: "speech worker not ready; starting in background"])
        }

        private static func startInBackground(_ exe: String) {
            let shouldStart = workerState.withLock { state -> Bool in
                if state.starting { return false }
                state.starting = true
                return true
            }
            guard shouldStart else { return }
            Thread.detachNewThread {
                do {
                    let started: WorkerState
                    do {
                        started = try startModel(exe, model: dialogueModel)
                    } catch {
                        log("word agreement: \(dialogueModel) unavailable (\(error.localizedDescription)), trying \(legacyParakeetModel)")
                        started = try startModel(exe, model: legacyParakeetModel)
                    }
                    workerState.withLock { current in
                        var next = started
                        next.nextId = current.nextId
                        next.loggedFallback = current.loggedFallback
                        current = next
                    }
                } catch {
                    workerState.withLock {
                        $0.process = nil
                        $0.stdin = nil
                        $0.stdout = nil
                        $0.stdoutBuffer.removeAll()
                        $0.failedAt = Date()
                        $0.starting = false
                    }
                }
            }
        }

        static func transcribe(_ samples: [Float], exe: String) throws -> String {
            workerLock.lock()
            defer { workerLock.unlock() }
            var state = try readyState(exe)
            guard let stdinHandle = state.stdin, let stdoutHandle = state.stdout, let proc = state.process else {
                throw NSError(domain: "voice-switch.speech-cpp", code: 4, userInfo: [NSLocalizedDescriptionKey: "speech worker handles missing"])
            }
            let reqId = workerState.withLock { s -> String in
                s.nextId += 1
                return String(s.nextId)
            }
            var pcm = Data(capacity: samples.count * 2)
            for sample in samples {
                let clamped = max(-1.0 as Float, min(1.0 as Float, sample))
                var int16 = Int16((clamped * 32767.0).rounded()).littleEndian
                withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
            }
            do {
                let chunkBytes = 32_000
                var seq = 0
                while seq * chunkBytes < pcm.count {
                    let start = seq * chunkBytes
                    let end = min(pcm.count, start + chunkBytes)
                    let b64 = pcm[start..<end].base64EncodedString()
                    let line = "{\"type\":\"chunk\",\"id\":\"\(reqId)\",\"seq\":\(seq),\"pcm\":\"\(b64)\"}\n"
                    try stdinHandle.write(contentsOf: Data(line.utf8))
                    seq += 1
                }
                let reqLine = "{\"type\":\"transcribe\",\"id\":\"\(reqId)\",\"sample_rate\":16000}\n"
                try stdinHandle.write(contentsOf: Data(reqLine.utf8))
                let deadline = Date().addingTimeInterval(requestTimeoutSeconds)
                while let line = readLine(fd: stdoutHandle.fileDescriptor, buffer: &state.stdoutBuffer, deadline: deadline) {
                    guard jsonStringField(line, "id") == reqId else {
                        if jsonStringField(line, "type") == "error" {
                            throw NSError(domain: "voice-switch.speech-cpp", code: 5, userInfo: [NSLocalizedDescriptionKey: "speech worker error"])
                        }
                        continue
                    }
                    switch jsonStringField(line, "type") {
                    case "end":
                        let text = jsonStringField(line, "text") ?? ""
                        let updatedBuffer = state.stdoutBuffer
                        workerState.withLock { $0.stdoutBuffer = updatedBuffer }
                        return text
                    case "progress":
                        continue
                    default:
                        throw NSError(domain: "voice-switch.speech-cpp", code: 6, userInfo: [NSLocalizedDescriptionKey: "speech worker unexpected response"])
                    }
                }
                throw NSError(domain: "voice-switch.speech-cpp", code: 7, userInfo: [NSLocalizedDescriptionKey: "speech worker timeout or EOF"])
            } catch {
                proc.terminate()
                workerState.withLock {
                    $0.process = nil
                    $0.stdin = nil
                    $0.stdout = nil
                    $0.stdoutBuffer.removeAll()
                }
                throw error
            }
        }
    }

    private static let context: Result<OpaquePointer, Error> = Result {
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw NSError(domain: "voice-switch.whisper", code: 1, userInfo: [NSLocalizedDescriptionKey: "Whisper model missing at \(modelPath); run make model"])
        }
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let ctx = whisper_init_from_file_with_params(modelPath, params) else {
            throw NSError(domain: "voice-switch.whisper", code: 2, userInfo: [NSLocalizedDescriptionKey: "Whisper model failed to load"])
        }
        // ggml's Metal device teardown at exit aborts while a context still holds its buffers, so every exit()
        // crashed. Registered after init, this runs before that static destructor.
        liveContext = ctx
        atexit { if let ctx = liveContext { whisper_free(ctx) } }
        return ctx
    }
    private nonisolated(unsafe) static var liveContext: OpaquePointer?
    private static let lock = NSLock()

    /// Japanese transcript of 16 kHz mono samples. Prefers speech.cpp worker when installed, falling back to Whisper.
    public static func transcribe(_ samples: [Float]) throws -> String {
        if samples.isEmpty { return "" }
        if let exe = SpeechWorker.executable() {
            do {
                return try SpeechWorker.transcribe(samples, exe: exe)
            } catch {
                let shouldLog = workerState.withLock { state -> Bool in
                    if state.loggedFallback { return false }
                    state.loggedFallback = true
                    return true
                }
                if shouldLog {
                    log("word agreement: speech.cpp unavailable (\(error.localizedDescription)), falling back to whisper")
                }
            }
        }
        lock.lock()
        defer { lock.unlock() }
        let ctx = try context.get()
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.n_threads = Int32(max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        return try "ja".withCString { language in
            params.language = language
            guard whisper_full(ctx, params, samples, Int32(samples.count)) == 0 else {
                throw NSError(domain: "voice-switch.whisper", code: 3, userInfo: [NSLocalizedDescriptionKey: "Whisper inference failed"])
            }
            return (0 ..< whisper_full_n_segments(ctx)).map { String(cString: whisper_full_get_segment_text(ctx, $0)) }.joined()
        }
    }
}
#endif
