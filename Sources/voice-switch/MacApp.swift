// macOS app: menu bar, Apple Speech, CoreAudio, CGEvent hotkeys.
#if os(macOS)
import AppKit
import VoiceSwitchCore
import Carbon
import os
import AVFoundation
import Foundation
import ServiceManagement
import Speech

let work = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

enum Replay {
    // Why: older binaries reject this argument, so a verification run cannot silently start a real handoff.
    static let enabled = (CommandLine.arguments.count == 4
        || (CommandLine.arguments.count == 6 && CommandLine.arguments[4] == "--reference"))
        && CommandLine.arguments[1] == "--simulate" && CommandLine.arguments[3] == "replay"

    /// Turns the undoable stop on (StopHold): milliseconds from a stop to its stand-in transcription result.
    static let stopHoldResultMs = enabled ? ProcessInfo.processInfo.environment["VOICE_SWITCH_STOP_HOLD_MS"].flatMap(Int.init) : nil

    static func mark(_ event: @autoclosure () -> String, at time: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        if enabled { print("replay\t\(time)\t\(event())") }
    }
}

func pcmBuffer(_ samples: [Float]) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: work, frameCapacity: AVAudioFrameCount(samples.count))!
    b.frameLength = b.frameCapacity
    samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    return b
}

/// One-shot or streaming conversion. Streaming keeps the resampler state across calls.
func convert(_ input: AVAudioPCMBuffer, with conv: AVAudioConverter, flush: Bool) -> AVAudioPCMBuffer? {
    let ratio = conv.outputFormat.sampleRate / input.format.sampleRate
    let cap = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
    guard let out = AVAudioPCMBuffer(pcmFormat: conv.outputFormat, frameCapacity: cap) else { return nil }
    var fed = false
    var err: NSError?
    conv.convert(to: out, error: &err) { _, status in
        if fed { status.pointee = flush ? .endOfStream : .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return input
    }
    if let err { log("convert failed: \(err)"); return nil }
    return out
}

struct TranscribeTimeoutError: Error, CustomStringConvertible {
    let seconds: TimeInterval
    var description: String { "timed out after \(Int(seconds.rounded(.up)))s" }
}

/// One-shot Apple Speech with the Windows-matching deadline (RESEARCH hyp 2).
/// On timeout, throws `TranscribeTimeoutError` so callers take the existing `transcribe failed` path.
/// cancelAll alone still waits for children; `transcribeUnbounded` hard-stops via cancelAndFinishNow.
struct SpeechTranscriptSet: Sendable {
    let primary: Transcript
    let alternatives: [Transcript]
}

func transcribe(_ samples: [Float], locale: Locale, prepared: Task<Transcript, Error>? = nil) async throws -> Transcript {
    try await transcribeDetailed(samples, locale: locale, prepared: prepared).primary
}

func transcribeDetailed(
    _ samples: [Float],
    locale: Locale,
    contextualStrings: [String] = [],
    includeAlternatives: Bool = false,
    prepared: Task<Transcript, Error>? = nil
) async throws -> SpeechTranscriptSet {
    let limit = transcribeDeadlineSeconds(audioSeconds: Double(samples.count) / rate)
    return try await withThrowingTaskGroup(of: SpeechTranscriptSet.self) { group in
        group.addTask {
            if let prepared, contextualStrings.isEmpty, !includeAlternatives {
                let primary = try await withTaskCancellationHandler {
                    try await prepared.value
                } onCancel: { prepared.cancel() }
                return SpeechTranscriptSet(primary: primary, alternatives: [])
            }
            let (stream, input) = AsyncStream<[Float]>.makeStream()
            input.yield(samples)
            input.finish()
            return try await transcribeDetailedUnbounded(
                stream,
                locale: locale,
                contextualStrings: contextualStrings,
                includeAlternatives: includeAlternatives
            )
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            throw TranscribeTimeoutError(seconds: limit)
        }
        do {
            guard let result = try await group.next() else {
                throw TranscribeTimeoutError(seconds: limit)
            }
            group.cancelAll()
            if Replay.enabled { Replay.mark("recognition\t\(result.primary.text)") }
            return result
        } catch {
            group.cancelAll()
            if Replay.enabled, !Task.isCancelled { Replay.mark("recognition-error") }
            throw error
        }
    }
}

/// Characters Apple Speech and Whisper both wrote for `samples`, compared with `NoWakePolicy.minAgreedCharacters`.
func agreedWordCount(_ samples: [Float], locale: Locale) async throws -> Int {
    async let whisperText = Task.detached { try WhisperGate.transcribe(samples) }.value
    async let appleText = transcribe(samples, locale: locale).text
    return NoWakePolicy.agreedWithWhisper(apple: try await appleText, whisper: try await whisperText)
}

struct SpeechStopWordDetector: StopWordDetector {
    struct DiagnosticResult: Sendable {
        let detection: StopDetection?
        let primaryText: String?
        let alternativeTexts: [String]
        let recognizerFailed: Bool
        let elapsedMs: Int
        let quoteRejected: Bool

        init(detection: StopDetection?, primaryText: String?, alternativeTexts: [String],
             recognizerFailed: Bool, elapsedMs: Int, quoteRejected: Bool = false) {
            self.detection = detection
            self.primaryText = primaryText
            self.alternativeTexts = alternativeTexts
            self.recognizerFailed = recognizerFailed
            self.elapsedMs = elapsedMs
            self.quoteRejected = quoteRejected
        }
    }

    let id: String
    let locale: Locale
    let useContextualStrings: Bool
    let useAlternatives: Bool
    let allowZeroDurationTail: Bool

    static func production(locale: Locale) -> SpeechStopWordDetector {
        SpeechStopWordDetector(
            id: "prod",
            locale: locale,
            useContextualStrings: false,
            useAlternatives: true,
            allowZeroDurationTail: false
        )
    }

    func detectDetailed(_ input: StopDetectionInput, prepared: Task<Transcript, Error>? = nil) async -> DiagnosticResult {
        let began = Date()
        let isWindow = input.kind == .window
        if let existing = input.existingTranscript {
            let elapsed = Int(Date().timeIntervalSince(began) * 1000)
            let match = TranscriptStopWordDetector.detect(
                transcript: existing,
                words: input.stopWords,
                sampleCount: input.samples.count,
                window: isWindow,
                clipped: input.clipped,
                source: "\(id):primary",
                confidence: 1.0,
                allowZeroDurationTail: allowZeroDurationTail
            )
            let existingQuoted = stopWordRejectedByQuote(existing, stopWords: input.stopWords) || hasUnclosedQuote(existing.text)
            if match != nil || !useAlternatives || existingQuoted {
                return DiagnosticResult(detection: match, primaryText: existing.text, alternativeTexts: [], recognizerFailed: false, elapsedMs: elapsed, quoteRejected: match == nil && existingQuoted)
            }
        }

        let hints = useContextualStrings ? input.stopWords : []
        var primary: Transcript
        var alternatives: [Transcript] = []

        if let prepared, hints.isEmpty, useAlternatives {
            guard let firstPass = try? await transcribeDetailed(
                input.samples,
                locale: locale,
                contextualStrings: [],
                includeAlternatives: false,
                prepared: prepared
            ) else {
                let elapsed = Int(Date().timeIntervalSince(began) * 1000)
                return DiagnosticResult(detection: nil, primaryText: nil, alternativeTexts: [], recognizerFailed: true, elapsedMs: elapsed)
            }
            primary = firstPass.primary
            if let match = TranscriptStopWordDetector.detect(
                transcript: primary,
                words: input.stopWords,
                sampleCount: input.samples.count,
                window: isWindow,
                clipped: input.clipped,
                source: "\(id):primary",
                confidence: 1.0,
                allowZeroDurationTail: allowZeroDurationTail
            ) {
                let elapsed = Int(Date().timeIntervalSince(began) * 1000)
                return DiagnosticResult(detection: match, primaryText: primary.text, alternativeTexts: [], recognizerFailed: false, elapsedMs: elapsed)
            }
            if stopWordRejectedByQuote(primary, stopWords: input.stopWords) || hasUnclosedQuote(primary.text) {
                let elapsed = Int(Date().timeIntervalSince(began) * 1000)
                return DiagnosticResult(detection: nil, primaryText: primary.text, alternativeTexts: [], recognizerFailed: false, elapsedMs: elapsed, quoteRejected: true)
            }
            if let altPass = try? await transcribeDetailed(
                input.samples,
                locale: locale,
                contextualStrings: [],
                includeAlternatives: true,
                prepared: nil
            ) {
                primary = altPass.primary
                alternatives = altPass.alternatives
            }
        } else {
            guard let set = try? await transcribeDetailed(
                input.samples,
                locale: locale,
                contextualStrings: hints,
                includeAlternatives: useAlternatives,
                prepared: prepared
            ) else {
                let elapsed = Int(Date().timeIntervalSince(began) * 1000)
                return DiagnosticResult(detection: nil, primaryText: nil, alternativeTexts: [], recognizerFailed: true, elapsedMs: elapsed)
            }
            primary = set.primary
            alternatives = set.alternatives
        }
        let elapsed = Int(Date().timeIntervalSince(began) * 1000)
        let altTexts = alternatives.map(\.text)
        if let match = TranscriptStopWordDetector.detect(
            transcript: primary,
            words: input.stopWords,
            sampleCount: input.samples.count,
            window: isWindow,
            clipped: input.clipped,
            source: "\(id):primary",
            confidence: 1.0,
            allowZeroDurationTail: allowZeroDurationTail
        ) {
            return DiagnosticResult(detection: match, primaryText: primary.text, alternativeTexts: altTexts, recognizerFailed: false, elapsedMs: elapsed)
        }
        let primaryQuoted = stopWordRejectedByQuote(primary, stopWords: input.stopWords) || hasUnclosedQuote(primary.text)
        if useAlternatives && !stopWordRejectedByQuote(primary, stopWords: input.stopWords) && !hasUnclosedQuote(primary.text) {
            for (idx, alt) in alternatives.enumerated() {
                if let match = TranscriptStopWordDetector.detect(
                    transcript: alt,
                    words: input.stopWords,
                    sampleCount: input.samples.count,
                    window: isWindow,
                    clipped: input.clipped,
                    source: "\(id):alt\(idx)",
                    confidence: max(0.5, 0.9 - Float(idx) * 0.1),
                    allowZeroDurationTail: allowZeroDurationTail
                ) {
                    return DiagnosticResult(detection: match, primaryText: primary.text, alternativeTexts: altTexts, recognizerFailed: false, elapsedMs: elapsed)
                }
            }
        }
        return DiagnosticResult(detection: nil, primaryText: primary.text, alternativeTexts: altTexts, recognizerFailed: false, elapsedMs: elapsed, quoteRejected: primaryQuoted)
    }

    func detect(_ input: StopDetectionInput) async -> StopDetection? {
        await detectDetailed(input).detection
    }
}

/// `heard` is a transcript of `u` already taken this frame, so the utterance is not recognized twice.
/// Runs beside the frame loop, so it may wait on the recognizer.
func stopWordCut(_ u: [Float], heard: Transcript?, stopWords: [String], locale: Locale, quiet: Bool, kind: String,
                 clipped: Bool, sessionID: UUID, prepared: Task<Transcript, Error>?, isolatedTail: [Float]? = nil) async -> StopWordMatch? {
    let head = "stop check: kind=\(kind) utt=\(u.count * 1000 / Int(rate)) ms"
    let windowKind = StopWindowKind(rawValue: kind) ?? .window
    let input = StopDetectionInput(samples: u, stopWords: stopWords, clipped: clipped, kind: windowKind, existingTranscript: heard)
    let detector = SpeechStopWordDetector.production(locale: locale)
    let result = await detector.detectDetailed(input, prepared: prepared)
    if result.recognizerFailed {
        log("\(head) recognizer=failed \(sidField(sessionID))")
        return .none
    }
    if !quiet, let text = result.primaryText {
        log("dictating: \(text)  [utt \(u.count * 1000 / Int(rate)) ms]")
    }
    var match = result.detection.flatMap {
        StopWordMatch(detection: $0, sampleCount: u.count, window: windowKind == .window, clipped: clipped)
    }
    var usedIsolatedTail = false
    if match == nil, !result.quoteRejected, let tail = isolatedTail, tail.count < u.count,
       let primaryText = result.primaryText, !hasUnclosedQuote(primaryText) {
        let tailInput = StopDetectionInput(samples: tail, stopWords: stopWords, clipped: false, kind: .utterance)
        let tailResult = await detector.detectDetailed(tailInput, prepared: nil)
        if let det = tailResult.detection {
            match = StopWordMatch(detection: det, sampleCount: tail.count, window: false, clipped: false,
                                  before: textBeforeStop(primaryText, words: stopWords) ?? "")
            usedIsolatedTail = match != nil
        }
    }
    if kind != "window" || match != nil {
        let tailSuffix = usedIsolatedTail ? " isolatedTail=true" : ""
        log("\(head) recognizer=ok matched=\(match == nil ? "no" : "heard") cut=\((match?.cut ?? 0) * 1000 / Int(rate)) ms\(tailSuffix) \(sidField(sessionID))")
    }
    return match
}

/// Listens to the end of `samples` with every one of `StopHold.windows` at once, and to the last phrase by itself.
func endsWithStopWord(_ samples: [Float], phrase: Int?, stopWords: [String], locale: Locale) async -> HeardStop? {
    let detector = SpeechStopWordDetector.production(locale: locale)
    return await withTaskGroup(of: StopWindow.self) { group in
        let windows = Set(StopHold.windows.map { min($0, samples.count) }).map { (count: $0, phrase: false) }
        for (count, isPhrase) in windows + (phrase.map { [(count: $0, phrase: true)] } ?? []) {
            group.addTask {
                let result = await detector.detectDetailed(StopDetectionInput(
                    samples: Array(samples.suffix(count)), stopWords: stopWords, clipped: !isPhrase && count < samples.count,
                    kind: isPhrase ? .utterance : .window))
                return StopWindow(count: count, text: result.primaryText ?? "", stop: result.detection, phrase: isPhrase)
            }
        }
        return StopHold.heardStop(await group.reduce(into: []) { $0.append($1) }, sampleCount: samples.count, stopWords: stopWords)
    }
}

/// Listens to what follows a stop word: the audio behind it by itself, and `StopHold.windows` for the same words in place.
func wentOn(_ samples: [Float], after stop: HeardStop, stopWords: [String], wakeWords: [String], locale: Locale) async -> Bool {
    let counts = [samples.count - stop.end] + Set(StopHold.windows.map { min($0, samples.count) }).sorted()
    let texts = await withTaskGroup(of: (Int, String).self) { group in
        for (index, count) in counts.enumerated() {
            group.addTask { (index, (try? await transcribe(Array(samples.suffix(count)), locale: locale).text) ?? "") }
        }
        return await group.reduce(into: Array(repeating: "", count: counts.count)) { $0[$1.0] = $1.1 }
    }
    return StopHold.wentOn(after: texts[0], windows: Array(texts.dropFirst()), stop: stop, stopWords: stopWords, wakeWords: wakeWords)
}

/// Hard-stops SpeechAnalyzer on cancel (Windows KillProcess intent).
/// `withThrowingTaskGroup.cancelAll` still waits for children; analyzeSequence/finalize may ignore
/// Task cancellation alone, so without cancelAndFinishNow the deadline never frees the group.
func transcribeUnbounded(_ chunks: AsyncStream<[Float]>, locale: Locale) async throws -> Transcript {
    try await transcribeDetailedUnbounded(chunks, locale: locale).primary
}

func transcribeDetailedUnbounded(
    _ chunks: AsyncStream<[Float]>,
    locale: Locale,
    contextualStrings: [String] = [],
    includeAlternatives: Bool = false
) async throws -> SpeechTranscriptSet {
    let reportingOptions: Set<SpeechTranscriber.ReportingOption> = includeAlternatives ? [.alternativeTranscriptions] : []
    let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: reportingOptions, attributeOptions: [.audioTimeRange])
    let an = SpeechAnalyzer(modules: [tr])
    if !contextualStrings.isEmpty {
        let context = AnalysisContext()
        context.contextualStrings = [.general: contextualStrings]
        try await an.setContext(context)
    }
    let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [tr])
    var audio = chunks
    if let format, format.sampleRate != rate {
        // Why: separately resampling each 30 ms chunk can shift word times at the seams.
        var combined: [Float] = []
        for await part in chunks { combined += part }
        try Task.checkCancellation()
        audio = AsyncStream { $0.yield(combined); $0.finish() }
    }
    let stream = audio.map { samples in
        var input = pcmBuffer(samples)
        if let format, format != work, let conv = AVAudioConverter(from: work, to: format),
           let out = convert(input, with: conv, flush: true) { input = out }
        return AnalyzerInput(buffer: input)
    }
    let collect = Task { () throws -> SpeechTranscriptSet in
        var primaryRuns: [(text: String, start: Double?, end: Double?)] = []
        var prefixRunsBeforeLast: [(text: String, start: Double?, end: Double?)] = []
        var lastAlternatives: [[(text: String, start: Double?, end: Double?)]] = []
        for try await r in tr.results {
            try Task.checkCancellation()
            var chunkRuns: [(text: String, start: Double?, end: Double?)] = []
            for run in r.text.runs {
                let range = run.audioTimeRange
                chunkRuns.append((String(r.text[run.range].characters), range?.start.seconds, range?.end.seconds))
            }
            if includeAlternatives, !chunkRuns.isEmpty {
                prefixRunsBeforeLast = primaryRuns
                lastAlternatives = r.alternatives.map { alt in
                    alt.runs.map { run in
                        let range = run.audioTimeRange
                        return (String(alt[run.range].characters), range?.start.seconds, range?.end.seconds)
                    }
                }
            }
            primaryRuns.append(contentsOf: chunkRuns)
        }
        let altTranscripts = includeAlternatives
            ? lastAlternatives.map { Transcript(runs: prefixRunsBeforeLast + $0) }
            : []
        return SpeechTranscriptSet(primary: Transcript(runs: primaryRuns), alternatives: altTranscripts)
    }
    return try await withTaskCancellationHandler {
        do {
            try Task.checkCancellation()
            if let end = try await an.analyzeSequence(stream) {
                try Task.checkCancellation()
                try await an.finalizeAndFinish(through: end)
            } else {
                await an.cancelAndFinishNow()
            }
            return try await collect.value
        } catch {
            collect.cancel()
            await an.cancelAndFinishNow()
            throw error
        }
    } onCancel: {
        collect.cancel()
        // Must hard-stop SpeechAnalyzer so cancelAll can return (Windows KillProcess equivalent).
        Task { await an.cancelAndFinishNow() }
    }
}

func ensureModel(_ locale: Locale) async throws {
    let tr = SpeechTranscriber(locale: locale, preset: .transcription)
    if let req = try await AssetInventory.assetInstallationRequest(supporting: [tr]) {
        log("downloading speech model for \(locale.identifier)")
        try await req.downloadAndInstall()
    }
}

// MARK: modes

func check(_ paths: [String], cfg: Config) async throws {
    let locale = Locale(identifier: cfg.locale ?? "ja_JP")
    try await ensureModel(locale)
    let sets = wakeSets(cfg)
    for path in paths {
        let samples = try loadSamples(path) + [Float](repeating: 0, count: Int(rate)) // trailing silence ends the utterance
        if ProcessInfo.processInfo.environment["VS_VAD_TRACE"] != nil {
            // Offline word-end study: Silero probability beside the raw level of the same 32 ms window.
            for (n, p) in try SpeechGate.probabilities(samples).enumerated() {
                let w = samples[n * SpeechGate.window ..< min((n + 1) * SpeechGate.window, samples.count)]
                let rms = (w.reduce(0) { $0 + $1 * $1 } / Float(w.count)).squareRoot()
                FileHandle.standardError.write(Data("vad-trace\t\(path)\t\(n * 32)\t\(p)\t\(rms)\n".utf8))
            }
            continue
        }
        var seg = Segmenter(cfg: cfg)
        var silero = SileroStream()
        var verdicts: [String] = []
        var earlyHit = false // one early verdict per utterance; the hangover verdict still follows for comparison
        var probeReadyMs = 0
        for i in stride(from: 0, to: samples.count - frameLen + 1, by: frameLen) {
            let frame = Array(samples[i ..< i + frameLen])
            let event = seg.push(frame)
            for p in silero.push(frame) { seg.noteVoice(p) }
            let probeBegan = Date()
            if event == nil, !earlyHit, let probe = try await seg.recognizeProbe({ try await transcribe($0, locale: locale) }) {
                let tr = probe.transcript
                let at = (i + frameLen) * 1000 / Int(rate)
                // The frame loop waits for earlier probes even when this probe reuses their result.
                probeReadyMs = max(at, probeReadyMs) + Int(Date().timeIntervalSince(probeBegan) * 1000)
                let stt = probeReadyMs - at
                if let early = wakeVerdict(tr, sets: sets, tailSilentFrames: seg.probeSilentFrames, closed: false) {
                    let action = early.action.map { " action=\($0.name)" } ?? ""
                    verdicts.append(early.start.map { "early-dictate@\(at)ms+stt\(stt):\($0.rest)\(action)" } ?? "early-wake@\(at)ms+stt\(stt)\(action)")
                    earlyHit = true
                }
            }
            guard let event else { continue }
            if case .tail = event { continue }
            earlyHit = false
            let (u, isHead) = switch event { case let .utterance(u): (u, false); case let .head(u): (u, true); case .tail: ([], false) }
            let began = Date()
            let tr = try await transcribe(u, locale: locale)
            if let verdict = wakeVerdict(tr, sets: sets, tailSilentFrames: 0, closed: !isHead) {
                let timing = "@\((i + frameLen) * 1000 / Int(rate))ms+stt\(Int(Date().timeIntervalSince(began) * 1000))"
                let action = verdict.action.map { " action=\($0.name)" } ?? ""
                verdicts.append(verdict.start.map { "dictate\(timing):\($0.rest)\(action)" } ?? "wake\(timing)\(action)")
            } else {
                verdicts.append(tr.text)
            }
        }
        print("\(path)\t\(verdicts)")
        // stderr keeps stdout in the format scripts and the Windows --check share.
        FileHandle.standardError.write(Data("\(path)\tvoiced=\(try SpeechGate.voicedWindows(samples))\n".utf8))
        let apple = try await transcribe(samples, locale: locale).text
        let whisper = (try? WhisperGate.transcribe(samples)) ?? "<unavailable>"
        let agreed = whisper == "<unavailable>" ? 0 : NoWakePolicy.agreedWithWhisper(apple: apple, whisper: whisper)
        FileHandle.standardError.write(Data("\(path)\tagreed=\(agreed)\tapple=\(apple)\twhisper=\(whisper)\n".utf8))
    }
}

private struct StopEvalManifestItem: Decodable {
    let id: String
    let path: String
    let split: String
    let category: String
    let expected_word: String?
    let stop_words: [String]?
    let window_sec: Double?
}

private struct StopEvalRecord: Encodable {
    let id: String
    let mode: String
    let split: String
    let category: String
    let expected_word: String?
    let matched: Bool
    let raw_detected: Bool
    let detected_word: String?
    let source: String?
    let start_ms: Int?
    let end_ms: Int?
    let cut_ms: Int?
    let window_ms: Int
    let tail_silence_ms: Int?
    let elapsed_ms: Int
    let primary_text: String?
    let alternatives: [String]
    let recognizer_failed: Bool
}

private enum StopEvalMode: String, CaseIterable {
    case h0
    case h1a
    case h1b
    case h1ab
    case h1abc
    case prod

    func detector(locale: Locale) -> SpeechStopWordDetector {
        switch self {
        case .prod:
            return SpeechStopWordDetector.production(locale: locale)
        case .h0:
            return SpeechStopWordDetector(id: rawValue, locale: locale, useContextualStrings: false, useAlternatives: false, allowZeroDurationTail: false)
        case .h1a:
            return SpeechStopWordDetector(id: rawValue, locale: locale, useContextualStrings: true, useAlternatives: false, allowZeroDurationTail: false)
        case .h1b:
            return SpeechStopWordDetector(id: rawValue, locale: locale, useContextualStrings: false, useAlternatives: true, allowZeroDurationTail: false)
        case .h1ab:
            return SpeechStopWordDetector(id: rawValue, locale: locale, useContextualStrings: true, useAlternatives: true, allowZeroDurationTail: false)
        case .h1abc:
            return SpeechStopWordDetector(id: rawValue, locale: locale, useContextualStrings: true, useAlternatives: true, allowZeroDurationTail: true)
        }
    }
}

func stopEval(_ args: [String], cfg: Config) async throws {
    let validModes = StopEvalMode.allCases.map(\.rawValue).joined(separator: ",")
    guard let manifestPath = args.first, !manifestPath.hasPrefix("-") else {
        throw NSError(domain: "voice-switch.stop-eval", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "usage: --stop-eval <manifest.jsonl> [--modes \(validModes)] [--pad-silence-ms <ms>] [--out <results.jsonl>]"
        ])
    }
    var modes = StopEvalMode.allCases
    var padSilenceMs = 0
    var outPath: String?
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--modes":
            guard i + 1 < args.count else {
                throw NSError(domain: "voice-switch.stop-eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "--modes requires a value"])
            }
            let rawModes = args[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            modes = try rawModes.map { raw in
                guard let mode = StopEvalMode(rawValue: raw) else {
                    throw NSError(domain: "voice-switch.stop-eval", code: 2, userInfo: [NSLocalizedDescriptionKey: "unknown mode: \(raw) (valid: \(validModes))"])
                }
                return mode
            }
            i += 2
        case "--pad-silence-ms":
            guard i + 1 < args.count, let ms = Int(args[i + 1]), ms >= 0 else {
                throw NSError(domain: "voice-switch.stop-eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "--pad-silence-ms requires a non-negative integer"])
            }
            padSilenceMs = ms
            i += 2
        case "--out":
            guard i + 1 < args.count else {
                throw NSError(domain: "voice-switch.stop-eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "--out requires a path"])
            }
            outPath = args[i + 1]
            i += 2
        default:
            throw NSError(domain: "voice-switch.stop-eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "unknown option: \(args[i])"])
        }
    }
    let locale = Locale(identifier: cfg.locale ?? "ja_JP")
    let detectors = modes.map { $0.detector(locale: locale) }
    try await ensureModel(locale)

    let rawManifest = try String(contentsOfFile: manifestPath, encoding: .utf8)
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()
    let defaultWords = cfg.stopWords ?? ["ed", "ストップ"]

    let items: [StopEvalManifestItem] = try rawManifest
        .split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .map { try decoder.decode(StopEvalManifestItem.self, from: Data($0.utf8)) }

    let silencePad = padSilenceMs > 0 ? [Float](repeating: 0, count: Int(rate) * padSilenceMs / 1000) : []
    var lines: [String] = []
    lines.reserveCapacity(items.count * detectors.count)
    for item in items {
        var samples = try loadSamples(item.path)
        if !silencePad.isEmpty { samples += silencePad }
        let windowSec = item.window_sec ?? 3.0
        let windowCap = max(1, Int((windowSec * rate).rounded()))
        let tail = samples.count > windowCap ? Array(samples.suffix(windowCap)) : samples
        let clipped = samples.count > tail.count
        let words = item.stop_words ?? defaultWords
        let input = StopDetectionInput(samples: tail, stopWords: words, clipped: clipped, kind: .window)
        let windowMs = tail.count * 1000 / Int(rate)

        for detector in detectors {
            let result = await detector.detectDetailed(input)
            let match = result.detection.flatMap {
                StopWordMatch(detection: $0, sampleCount: tail.count, window: true, clipped: clipped)
            }
            let endMs = result.detection?.endSample.map { $0 * 1000 / Int(rate) }
            let record = StopEvalRecord(
                id: item.id,
                mode: detector.id,
                split: item.split,
                category: item.category,
                expected_word: item.expected_word,
                matched: match != nil,
                raw_detected: result.detection != nil,
                detected_word: result.detection?.word,
                source: result.detection?.source,
                start_ms: result.detection.map { $0.startSample * 1000 / Int(rate) },
                end_ms: endMs,
                cut_ms: match.map { $0.cut * 1000 / Int(rate) },
                window_ms: windowMs,
                tail_silence_ms: endMs.map { windowMs - $0 },
                elapsed_ms: result.elapsedMs,
                primary_text: result.primaryText,
                alternatives: result.alternativeTexts,
                recognizer_failed: result.recognizerFailed
            )
            let data = try encoder.encode(record)
            guard let jsonLine = String(data: data, encoding: .utf8) else { continue }
            lines.append(jsonLine)
        }
    }

    let output = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    if let outPath {
        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try output.write(to: outURL, atomically: true, encoding: .utf8)
        log("stop-eval: wrote \(lines.count) records to \(outPath)")
    } else {
        print(output, terminator: "")
    }
}

/// Any audio file as 16 kHz mono float samples.
func loadSamples(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    guard let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768),
          let converter = AVAudioConverter(from: raw.format, to: work) else { throw CocoaError(.fileReadCorruptFile) }
    var samples: [Float] = []
    // Why: AVAudioFile can return a short successful read. A 12 s float WAV lost the last 512 samples.
    while file.framePosition < file.length {
        let remaining = file.length - file.framePosition
        try file.read(into: raw, frameCount: AVAudioFrameCount(min(remaining, Int64(raw.frameCapacity))))
        guard raw.frameLength > 0, let buf = convert(raw, with: converter, flush: file.framePosition >= file.length),
              let channel = buf.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(buf.frameLength)))
    }
    return samples
}

// MARK: dictation handoff

/// One file at a time, so a result in the recordings folder is never attributed to the wrong handoff.
let handoffBusy = OSAllocatedUnfairLock(initialState: false)

func superwhisperPreferencesPath() -> String {
    Platform.expandPath(Platform.superwhisperRoot + "/preferences.json")
}

func superwhisperModesDir() -> String {
    Platform.expandPath(Platform.superwhisperRoot + "/modes")
}

func openSuperwhisperURL(_ url: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", "-b", "com.superduper.superwhisper", "--", url]
    try p.run()
}

func readSuperwhisperActiveMode(preferencesPath: String = superwhisperPreferencesPath()) -> String? {
    // Current Superwhisper keeps the active mode in its defaults domain, not in preferences.json.
    let domain = "com.superduper.superwhisper" as CFString
    _ = CFPreferencesAppSynchronize(domain)
    if let key = CFPreferencesCopyAppValue("activeModeKey" as CFString, domain) as? String, !key.isEmpty {
        return key
    }
    guard let data = FileManager.default.contents(atPath: preferencesPath),
          let text = String(data: data, encoding: .utf8) else { return nil }
    return activeSuperwhisperMode(text)
}

func readSuperwhisperModeJsons(modesDir: String = superwhisperModesDir()) -> [String] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: modesDir) else { return [] }
    return names.filter { $0.hasSuffix(".json") }.sorted().compactMap { name in
        guard let data = fm.contents(atPath: (modesDir as NSString).appendingPathComponent(name)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Restore focus while Superwhisper is frontmost (mode URL and file URL both may steal it).
func restoreFocusIfSuperwhisper(_ target: NSRunningApplication?) async {
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.superduper.superwhisper" {
        await MainActor.run { _ = target?.activate() }
    }
}

/// Switches Superwhisper mode via `superwhisper://mode?key=` and polls activeMode up to ~3 s.
func switchSuperwhisperMode(_ key: String, target: NSRunningApplication?) async -> Bool {
    let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
    do {
        try openSuperwhisperURL("superwhisper://mode?key=\(encoded)")
    } catch {
        log("superwhisper mode: switch to \(key) failed to start: \(error)")
        return false
    }
    for _ in 0 ..< 30 {
        try? await Task.sleep(nanoseconds: 100_000_000)
        await restoreFocusIfSuperwhisper(target)
        if readSuperwhisperActiveMode() == key { return true }
    }
    log("superwhisper mode: \(key) not active after 3 s; continuing")
    return false
}

/// Requested is true only when the configured mode is confirmed active; Previous is what to restore.
/// A failed 3 s poll must leave requested false so Decide stays on the Superwhisper path (no paste):
/// otherwise Superwhisper may still be on an autoPaste mode → double delivery (B2).
func enterSuperwhisperMode(_ wanted: String?, target: NSRunningApplication?) async -> (requested: Bool, previous: String?) {
    guard let wanted, !wanted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return (false, nil)
    }
    let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let key = resolveSuperwhisperModeKey(trimmed, modeJsons: readSuperwhisperModeJsons()) else {
        log("superwhisper mode \"\(trimmed)\" not found; using the active mode")
        return (false, nil)
    }
    guard let active = readSuperwhisperActiveMode() else {
        log("superwhisper mode: activeMode is unreadable; using the active mode")
        return (false, nil)
    }
    if active == key { return (true, nil) }
    do { try MacModeRestoreStore.write(ModeRestore(previous: active, temporary: key)) }
    catch { log("superwhisper mode: cannot save recovery state; no mode switch"); return (false, nil) }
    log("superwhisper mode: \(key) (was \(active))")
    _ = await switchSuperwhisperMode(key, target: target)
    // Gate on the post-switch read, not switchSuperwhisperMode's Bool alone — same contract as Windows EnterModeAsync.
    guard readSuperwhisperActiveMode() == key else {
        return (false, active)
    }
    return (true, active)
}

func recoverSuperwhisperMode(target: NSRunningApplication?) async -> Bool {
    do {
        guard let state = try MacModeRestoreStore.read() else { return true }
        switch state.decide(readSuperwhisperActiveMode()) {
        case .unknown: return false
        case .restore:
            guard await switchSuperwhisperMode(state.previous, target: target) else { return false }
            log("superwhisper mode restored from recovery state")
        case .clear: break
        }
        try MacModeRestoreStore.clear()
        return true
    } catch {
        log("superwhisper mode recovery unavailable; local history required")
        return false
    }
}

/// At launch and before each wake-word handoff. The switch is sent even when the stored activeModeKey already names the
/// mode: superwhisper ran a recording in `message` while storing `default` (2026-10-28 13:25:10), so the stored value is not trusted.
func selectPasteMode(_ wanted: String) async {
    guard let key = resolveSuperwhisperModeKey(wanted.trimmingCharacters(in: .whitespacesAndNewlines), modeJsons: readSuperwhisperModeJsons()) else {
        log("superwhisper mode \"\(wanted)\" not found; pasteMode ignored")
        return
    }
    let active = readSuperwhisperActiveMode()
    if active != key { log("superwhisper mode: \(key) selected (was \(active ?? "unknown"))") }
    _ = await switchSuperwhisperMode(key, target: nil)
}

/// Clipboard + Cmd+V into the wake-time app. Used when mode auto-paste is off and pane did not take it.
func pasteDictation(_ text: String, target: NSRunningApplication?, pane: String? = nil) -> Bool {
    // Why: a refused paste used to leave only "delivery: failed", with no way to tell which guard refused it.
    func refuse(_ why: String) -> Bool {
        log("paste: refused \(why) target=\(target?.bundleIdentifier ?? "none")")
        return false
    }
    guard AXIsProcessTrusted(), let target, let idle = MacInputActivity.idleSeconds(), idle >= 1 else {
        return refuse("trusted=\(AXIsProcessTrusted()) idle=\(MacInputActivity.idleSeconds().map { String(format: "%.2f", $0) } ?? "unknown")")
    }
    let lastInput = ProcessInfo.processInfo.systemUptime - idle
    if target.bundleIdentifier == "com.github.wez.wezterm" {
        // Why: WezTerm exposes a window, not an editable AX field. Never paste to a different pane or press Enter.
        guard let pane else { return refuse("wezterm: no tmux pane was recorded at the wake") }
        guard activeWezTermPane(target) == pane else { return refuse("wezterm: the active pane is not the wake-time pane") }
        let safety = macPasteSafety(target: target, lastInput: lastInput, verifiedPane: true).safety
        guard safety.allowsPaste else { return refuse("wezterm: \(safety.refusal)") }
        return stickyPasteToPane(pane, PasteField.oneLine(text)) || refuse("wezterm: tmux did not take the paste")
    }
    guard target.activate(), NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
        return refuse("the app did not come to the front")
    }
    let pb = NSPasteboard.general
    let previous = pb.pasteboardItems ?? []
    var snapshot: [[NSPasteboard.PasteboardType: Data]] = []
    var bytes = 0
    for item in previous {
        var values: [NSPasteboard.PasteboardType: Data] = [:]
        for type in item.types {
            guard let data = item.data(forType: type) else { return refuse("clipboard: \(type.rawValue) cannot be read back, so it could not be restored") }
            bytes += data.count
            guard bytes <= 8 * 1024 * 1024 else { return refuse("clipboard: over 8 MB, too large to restore") }
            values[type] = data
        }
        snapshot.append(values)
    }
    // Why: the field is read after the app is in front; a background app reports a stale or missing focus.
    let (safety, field) = macPasteSafety(target: target, lastInput: lastInput)
    log("paste: field role=\(field.role ?? "-") subrole=\(field.subrole ?? "-") writable=\(field.valueSettable) composing=\(field.markedTextLength) secureInput=\(IsSecureEventInputEnabled()) target=\(target.bundleIdentifier ?? "unknown")")
    guard safety.allowsPaste else { return refuse(safety.refusal) }
    pb.clearContents()
    let copied = pb.setString(field.textToPaste(text), forType: .string)
    let owned = pb.changeCount
    func restore() {
        guard pb.changeCount == owned else { return }
        let items = snapshot.map { values in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        pb.clearContents()
        if !items.isEmpty { pb.writeObjects(items) }
    }
    let last = macPasteSafety(target: target, lastInput: lastInput).safety
    guard copied, last.allowsPaste,
          let source = CGEventSource(stateID: .hidSystemState),
          let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else {
        restore()
        return refuse(copied ? last.allowsPaste ? "the paste key could not be made" : last.refusal : "clipboard: the text could not be written")
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { restore() }
    return true
}

/// Holds a paste back while keys or the pointer are in use, instead of losing it (PasteWait).
func waitForPasteIdle() async {
    var waited = 0.0
    while case .wait(let seconds) = PasteWait.next(idleSeconds: MacInputActivity.idleSeconds(), waited: waited) {
        if waited == 0 { log("paste: waiting for input to go quiet") }
        try? await Task.sleep(for: .seconds(seconds + 0.05))
        waited += seconds + 0.05
    }
}

/// The paste conditions, plus what the app shows for the element that has the keyboard (nil or false when unreadable).
func macPasteSafety(target: NSRunningApplication, lastInput: TimeInterval, verifiedPane: Bool = false) -> (safety: PasteSafety, field: PasteField) {
    var field = PasteField(role: nil, subrole: nil, valueSettable: false)
    var shown: CFTypeRef?
    if AXUIElementCopyAttributeValue(AXUIElementCreateApplication(target.processIdentifier), kAXFocusedUIElementAttribute as CFString, &shown) == .success,
       let shown, CFGetTypeID(shown) == AXUIElementGetTypeID() {
        let element = shown as! AXUIElement
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        var writable = DarwinBoolean(false)
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        _ = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        var marked: CFTypeRef?
        var range = CFRange()
        if AXUIElementCopyAttributeValue(element, "AXTextInputMarkedRange" as CFString, &marked) == .success, let marked,
           CFGetTypeID(marked) == AXValueGetTypeID() { AXValueGetValue(marked as! AXValue, .cfRange, &range) }
        field = PasteField(role: role as? String, subrole: subrole as? String,
                           valueSettable: AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success && writable.boolValue,
                           markedTextLength: range.length)
    }
    var plain = field.acceptsText
    if verifiedPane {
        // WezTerm shows a window, not a field: the caller checked the tmux pane, so require the app's single window.
        var count = 0
        plain = field.role == "AXWindow" && field.subrole == "AXStandardWindow"
            && AXUIElementGetAttributeValueCount(AXUIElementCreateApplication(target.processIdentifier), kAXWindowsAttribute as CFString, &count) == .success && count == 1
    }
    var compositionClear = false
    if let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
       let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) {
        let type = unsafeBitCast(property, to: CFString.self)
        compositionClear = field.compositionClear(keyboardLayout: CFEqual(type, kTISTypeKeyboardLayout))
    }
    let currentInput = MacInputActivity.idleSeconds().map { ProcessInfo.processInfo.systemUptime - $0 }
    return (PasteSafety(targetFocused: NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
        plainTextField: plain && !IsSecureEventInputEnabled(), compositionClear: compositionClear,
        clipboardRestorable: true, inputUnchanged: currentInput.map { abs($0 - lastInput) < 0.02 } ?? false), field)
}

/// superwhisper transcribes the file. Wake-word audio switches to `dictation.pasteMode` when set (else keeps the active
/// mode) and lets superwhisper paste.
/// Automatic audio switches to `dictation.superwhisperMode`, which must have auto-paste off, and stays in history.
/// An action's text goes only to its URL, so it switches to its own mode or, failing that, `dictation.superwhisperMode`.
/// notDispatched means the caller should fall back to local history; noResult means superwhisper returned no words.
enum HandoffOutcome { case notDispatched, noResult, delivered }

// MARK: sticky target

let stickyTargetKey = "stickyTarget"

func stickyTargetOverride() -> Bool? {
    guard UserDefaults.standard.object(forKey: stickyTargetKey) != nil else { return nil }
    return UserDefaults.standard.bool(forKey: stickyTargetKey)
}

final class StickySession {
    var state: StickyState
    let pid: pid_t
    let bundleID: String?
    let element: AXUIElement?
    let field: StickyField?
    let window: AXUIElement?
    let paneID: String?
    let capturedAt: Date
    /// Read after deliverSticky: where the text went, or history when nothing pasted it (deliveries counts the paste).
    var journalDelivery: JournalDelivery { .reached(paneID == nil ? .sticky : .pane, delivered: state.deliveries > 0) }
    /// bundleID is in macOS.stickyEnterApps.
    var enter = false
    /// Set right before deliverSticky.
    var pasteRules = PasteRules()
    /// The target app's bundle, drawn in the HUD instead of the mic so a sticky dictation shows where its text goes.
    var appPath: String?
    init(state: StickyState, pid: pid_t, bundleID: String?, element: AXUIElement?, field: StickyField?, window: AXUIElement?, paneID: String?, capturedAt: Date) {
        self.state = state
        self.pid = pid
        self.bundleID = bundleID
        self.element = element
        self.field = field
        self.window = window
        self.paneID = paneID
        self.capturedAt = capturedAt
    }
}

func runProcessCapped(executable: String, args: [String], capMs: Int) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let deadline = Date().addingTimeInterval(Double(capMs) / 1000)
    while p.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
    }
    if p.isRunning {
        p.terminate()
        return nil
    }
    p.waitUntilExit()
    guard p.terminationStatus == 0,
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty
    else { return nil }
    return text
}

func parentPID(_ pid: pid_t) -> pid_t? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}

func descends(_ pid: pid_t, from ancestor: pid_t) -> Bool {
    var p = pid
    for _ in 0..<32 {
        if p == ancestor { return true }
        guard p > 1, let next = parentPID(p) else { return false }
        p = next
    }
    return false
}

func stickyTmuxPanes(terminalPID: pid_t) -> Set<String> {
    guard let out = runProcessCapped(executable: tmuxExecutable, args: ["list-clients", "-F", "#{client_pid} #{pane_id}"], capMs: 400) else { return [] }
    var panes: Set<String> = []
    for line in out.split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count == 2, let pid = pid_t(parts[0]), isPaneID(parts[1]) else { return [] }
        if descends(pid, from: terminalPID) { panes.insert(parts[1]) }
    }
    return panes
}

private func activeWezTermPane(_ target: NSRunningApplication?) -> String? {
    guard let target, target.bundleIdentifier == "com.github.wez.wezterm", target.isActive else { return nil }
    let panes = stickyTmuxPanes(terminalPID: target.processIdentifier)
    return panes.count == 1 ? panes.first : nil
}

/// argv only, never a shell. stdin feeds load-buffer.
func stickyTmux(_ args: [String], stdin: String? = nil) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tmuxExecutable)
    p.arguments = args
    let input = Pipe()
    if stdin != nil { p.standardInput = input }
    do { try p.run() } catch {
        log("sticky: tmux \(args[0]) failed to start")
        return false
    }
    if let stdin {
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
    }
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        log("sticky: tmux \(args[0]) exited \(p.terminationStatus)")
        return false
    }
    return true
}

/// One paste-buffer -p: tmux adds the bracketed-paste marks only when the pane asked for them, and a failure cannot
/// leave an open mark behind.
func stickyPasteToPane(_ id: String, _ text: String) -> Bool {
    let buffer = "voice-switch-sticky"
    return stickyTmux(["load-buffer", "-b", buffer, "-"], stdin: text)
        && stickyTmux(["paste-buffer", "-p", "-d", "-b", buffer, "-t", id])
}

/// An app keeps its focused element in the background, so this alone does not say where CGEvent lands.
func stickyFocusIs(_ pid: pid_t, _ element: AXUIElement) -> Bool {
    let appEl = AXUIElementCreateApplication(pid)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
        let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return false }
    return CFEqual(focused as! AXUIElement, element)
}

private func stickyAttribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

// Why: AXFocused targets the wrapper, and AXPress opens its attachment picker. The editor is in the middle.
@MainActor private func focusMuseComposer(_ element: AXUIElement, window: AXUIElement?, pid: pid_t) -> Bool {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let window,
          let frontWindow = stickyAttribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
          CFEqual(frontWindow, window),
          let position = stickyAttribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let dimensions = stickyAttribute(element, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
          size.width > 2 * size.height, size.height > 0 else { return false }
    let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left),
          AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(center.x), Float(center.y), &hit) == .success,
          let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid,
          let hitWindow = stickyAttribute(hit, kAXWindowAttribute), CFEqual(hitWindow, window),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          !IsSecureEventInputEnabled(), stickyFocusIs(pid, element) else { return false }
    down.setIntegerValueField(.mouseEventClickState, value: 1)
    up.setIntegerValueField(.mouseEventClickState, value: 1)
    // Why: postToPid loses the window-relative mouse location across processes.
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    return true
}

/// activate() can return before, or without, the app coming to the front (macOS 14 cooperative activation).
@MainActor func stickyFrontIs(_ pid: pid_t) async -> Bool {
    for _ in 0..<10 {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return false
}

@MainActor func captureStickyTarget(_ mac: MacOSActions?) -> StickySession? {
    guard stickyEnabled(configFlag: mac?.stickyTarget, override: stickyTargetOverride()) else {
        log("sticky: wake word heard while sticky is off")
        return nil
    }
    guard let front = NSWorkspace.shared.frontmostApplication else {
        let state = stickyStep(StickyState.initial(on: true), .start(.noField))
        return StickySession(state: state, pid: -1, bundleID: nil, element: nil, field: nil, window: nil, paneID: nil, capturedAt: Date())
    }
    let pid = front.processIdentifier
    let bundle = front.bundleIdentifier
    var kind: StickyKind = .noField
    var element: AXUIElement?
    var field: StickyField?
    var window: AXUIElement?
    if !AXIsProcessTrusted() {
        log("sticky: accessibility not trusted, no field")
        kind = .noField
    } else {
        let appEl = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused)
        if focusErr == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let el = focused as! AXUIElement
            var subrole: CFTypeRef?
            let subErr = AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subrole)
            let secureSubrole = subErr == .success && (subrole as? String) == "AXSecureTextField"
            if IsSecureEventInputEnabled() || secureSubrole {
                kind = .secure
                element = el
            } else {
                field = stickyField(bundleID: bundle) { stickyAttribute(el, $0) }
                if field != nil, field != .museBusy {
                    kind = .field
                    element = el
                    var win: CFTypeRef?
                    if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &win) == .success,
                        let win, CFGetTypeID(win) == AXUIElementGetTypeID()
                    {
                        window = (win as! AXUIElement)
                    }
                } else {
                    kind = .noField
                }
            }
        } else {
            kind = .noField
            if IsSecureEventInputEnabled() { kind = .secure }
        }
    }
    let panes = kind == .secure ? [] : stickyTmuxPanes(terminalPID: pid)
    var windows = 0
    if panes.count == 1 {
        let app = AXUIElementCreateApplication(pid)
        if AXUIElementGetAttributeValueCount(app, kAXWindowsAttribute as CFString, &windows) != .success { windows = 0 }
    }
    kind = stickyCaptureKind(kind, bundleID: bundle, panes: panes, windows: windows)
    let paneID = kind == .tmux ? panes.first : nil
    if kind == .tmux || kind == .noField {
        element = nil
        field = nil
        window = nil
    }
    let state = stickyStep(StickyState.initial(on: true), .start(kind))
    let session = StickySession(state: state, pid: pid, bundleID: bundle, element: element, field: field, window: window, paneID: paneID, capturedAt: Date())
    session.enter = bundle.map { (mac?.stickyEnterApps ?? []).contains($0) } ?? false
    session.appPath = front.bundleURL?.path
    log("sticky: captured kind=\(kind) app=\(bundle ?? "-") pane=\(paneID ?? "-") enter=\(session.enter)")
    return session
}

func stickyFallback(_ session: StickySession, text: String, reason: String) {
    if session.state.phase == .delivering {
        session.state = stickyStep(session.state, .pasteFail)
    }
    let pb = NSPasteboard.general
    pb.clearContents()
    _ = pb.setString(text, forType: .string)
    log("sticky: fallback chars=\(text.count) reason=\(reason)")
}

extension DictationConfig {
    var pasteRules: PasteRules {
        PasteRules(replacements: transcriptReplacements, trimBracketPunctuation: trimBracketPunctuation,
                   trimSymbolPunctuation: trimSymbolPunctuation, spokenSymbols: spokenSymbols)
    }
}

/// `text` is what was said and decides the Return; the target, or the clipboard on a fallback, gets it with the
/// session's paste rules applied.
@MainActor func deliverSticky(_ session: StickySession, text: String, stillCurrent: () -> Bool) async {
    let pasted = replaceForPaste(text, session.pasteRules)
    func current() -> Bool { !Task.isCancelled && stillCurrent() }
    guard current() else { return }
    let enter = session.enter && deliveryInstruction(text) != nil
    let chars = pasted.count
    if text.isEmpty {
        session.state = stickyStep(session.state, .stop(false))
        log("sticky: empty chars=0")
        return
    }
    let elapsed = Int(Date().timeIntervalSince(session.capturedAt))
    session.state = stickyAdvanceAge(session.state, max(0, elapsed))
    var gone = false
    if session.pid != -1 {
        if let app = NSRunningApplication(processIdentifier: session.pid) {
            if app.isTerminated { gone = true }
        } else {
            gone = true
        }
    }
    if !gone, let el = session.element {
        var probe: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &probe) == .invalidUIElement {
            gone = true
        }
    }
    if !gone, let win = session.window {
        var probe: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &probe) == .invalidUIElement {
            gone = true
        }
    }
    if gone {
        session.state = stickyStep(session.state, .targetGone)
    }
    let frontBefore = NSWorkspace.shared.frontmostApplication
    if let frontBefore, frontBefore.processIdentifier != session.pid {
        session.state = stickyStep(session.state, .switchApp)
    }
    var secureNow = IsSecureEventInputEnabled()
    if !secureNow, let el = session.element {
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subrole) == .success,
            (subrole as? String) == "AXSecureTextField"
        {
            secureNow = true
        }
    }
    session.state = stickyStep(session.state, .stop(true))
    if secureNow {
        if session.state.phase == .delivering {
            session.state = stickyStep(session.state, .pasteFail)
        }
        stickyFallback(session, text: pasted, reason: "secure")
        return
    }
    guard stickyMayPaste(session.state) else {
        stickyFallback(session, text: pasted, reason: "not-pasteable")
        return
    }
    if session.state.kind == .tmux, let pane = session.paneID {
        guard stickyPasteToPane(pane, pasted) else {
            session.state = stickyStep(session.state, .pasteFail)
            stickyFallback(session, text: pasted, reason: "tmux-send-failed")
            return
        }
        session.state = stickyStep(session.state, .pasteOk)
        if stickyMayEnter(session.state) {
            if !enter || (current() && stickyTmux(["send-keys", "-t", pane, "Enter"])) {
                // The model has no paste-only end: enterOk without the key ends delivery the same way.
                session.state = stickyStep(session.state, .enterOk)
            } else {
                // Already pasted, so the clipboard copy would only invite a second paste.
                session.state = stickyStep(session.state, .enterFail)
            }
        }
        log("sticky: tmux chars=\(chars) enter=\(enter && session.state.phase == .delivered)")
        return
    }
    guard session.pid != -1,
        let target = NSRunningApplication(processIdentifier: session.pid),
        !target.isTerminated,
        let element = session.element, let captured = session.field
    else {
        session.state = stickyStep(session.state, .pasteFail)
        stickyFallback(session, text: pasted, reason: "target-gone")
        return
    }
    _ = target.activate()
    if let win = session.window {
        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
    }
    func field() -> StickyField? {
        stickyField(bundleID: session.bundleID) { stickyAttribute(element, $0) }
    }
    if captured == .text {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
    func backToUser() {
        if current(), NSWorkspace.shared.frontmostApplication == target, let back = frontBefore,
           back.processIdentifier != session.pid, !back.isTerminated { _ = back.activate() }
    }
    func refuse(_ reason: String) {
        session.state = stickyStep(session.state, .pasteFail)
        guard current() else { return }
        stickyFallback(session, text: pasted, reason: reason)
        backToUser()
    }
    // CGEvent goes to whatever is frontmost, so the target must be front, not only focused inside its own app.
    guard await stickyFrontIs(session.pid), stickyFocusIs(session.pid, element) else {
        refuse("focus-mismatch")
        return
    }
    guard current() else { return }
    if captured != .text {
        guard captured == .museEmpty, field() == .museEmpty,
              focusMuseComposer(element, window: session.window, pid: session.pid) else {
            refuse("muse-focus")
            return
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        guard current(), stickyFocusIs(session.pid, element), field() == .museEmpty else {
            refuse("muse-focus-changed")
            return
        }
    }
    let pb = NSPasteboard.general
    let previous = pb.pasteboardItems ?? []
    var snapshot: [[NSPasteboard.PasteboardType: Data]] = []
    var bytes = 0
    var restorable = true
    for item in previous {
        var values: [NSPasteboard.PasteboardType: Data] = [:]
        for type in item.types {
            guard let data = item.data(forType: type) else { restorable = false; break }
            bytes += data.count
            if bytes > 8 * 1024 * 1024 { restorable = false; break }
            values[type] = data
        }
        if !restorable { break }
        snapshot.append(values)
    }
    if !restorable {
        refuse("clipboard-snapshot")
        return
    }
    pb.clearContents()
    guard pb.setString(pasted, forType: .string) else {
        refuse("clipboard-set")
        return
    }
    let owned = pb.changeCount
    func postKey(_ key: Int64, flags: CGEventFlags) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
    // Rechecked at each key: the user can switch apps or land in a secure field between the steps.
    func stillTarget() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == session.pid && !IsSecureEventInputEnabled()
            && stickyFocusIs(session.pid, element) && current()
    }
    session.state = await stickyDeliverField(session.state, captured: captured, enter: enter, read: {
        stillTarget() ? field() : nil
    }) { key in
        switch key {
        case .paste: return stillTarget() && postKey(0x09, flags: .maskCommand)
        case .enter: return stillTarget() && postKey(0x24, flags: [])
        }
    }
    if session.state.deliveries == 0 {
        refuse(captured == .text ? "front-changed" : "muse-paste-unconfirmed")
        return
    }
    if session.state.phase == .fellBack {
        log("sticky: field chars=\(chars) reason=enter-unconfirmed")
        backToUser()
    }
    if session.state.deliveries > 0 {
        let items = snapshot.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        let capturedOwned = owned
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if pb.changeCount == capturedOwned {
                pb.clearContents()
                if !items.isEmpty { pb.writeObjects(items) }
            }
        }
    }
    log("sticky: field chars=\(chars) enter=\(enter && session.state.phase == .delivered)")
    if session.state.phase == .delivered, session.state.focus == .user, stillTarget(), let back = frontBefore, !back.isTerminated {
        if !back.activate() {
            log("sticky: focus return failed")
        }
    }
}

private func deliverWithoutAutoPaste(id: UUID, text: String, origin: WakeOrigin, generation: Int,
                                     policy: AutomaticTranscriptPolicy, target: NSRunningApplication?, pane: String?,
                                     pasteRules: PasteRules, current: () -> Bool) async -> JournalDelivery? {
    await deliverThenJournal(id: id, text: text, origin: origin, expectedGeneration: generation, policy: policy) {
        guard current() else { return nil }
        switch await routeDictation(text).disposition {
        case .sent: return .pane
        case .sendFailed, .skippedNoBody: return .history
        case .notRouted:
            // Why: `current` is not Sendable; check it here, right before the hop to the main actor.
            await waitForPasteIdle()
            let still = current()
            let pasted = replaceForPaste(text, pasteRules)
            let delivered = await MainActor.run { still && pasteDictation(pasted, target: target, pane: pane) }
            return .reached(.paste, delivered: delivered)
        }
    }
}

func handoff(_ samples: [Float], cfg: DictationConfig, target: NSRunningApplication?, pane: String? = nil, action: WakeAction?, origin: WakeOrigin = WakeOrigin(rule: .strict, inputIdleSeconds: nil), sessionID: UUID = UUID(), transcriptPolicy: AutomaticTranscriptPolicy = .disabled, stillCurrent: () -> Bool, sticky: StickySession? = nil, whisperRMS: Float?, spokenStop: SpokenStop = SpokenStop(), ticket: PasteTicket? = nil) async -> HandoffOutcome {
    if DictationHistory.shared.select(sessionID) != nil { return .delivered }
    let trimmedForHandoff = whisperRMS.map { Array(NoWakePolicy.whisperSamples(samples, rms: $0, padded: true)) }
        ?? Array(trimQuietTail(trimQuietHead(samples, rate: rate), rate: rate))
    guard !trimmedForHandoff.isEmpty else {
        log("dictation dropped: no speech above room noise \(sidField(sessionID))")
        return .noResult
    }
    guard let ownership = await acquireModeOwnership() else {
        log("superwhisper handoff: not dispatched, mode lock not acquired within 45 s \(sidField(sessionID))"); return .notDispatched
    }
    defer { withExtendedLifetime(ownership) {} }
    guard stillCurrent() else { return .delivered }
    let historyGeneration = DictationHistory.shared.generation
    let recordings = Platform.expandPath(cfg.recordingsDir ?? Platform.defaultRecordingsDir)
    if (try? MacModeRestoreStore.read()) != nil, !(await awaitRunsSettled(in: recordings)) {
        log("superwhisper mode: an earlier run is still in flight; recording goes to local history \(sidField(sessionID))")
        log("superwhisper handoff: not dispatched, an earlier run is still in flight \(sidField(sessionID))")
        return .notDispatched
    }
    guard await recoverSuperwhisperMode(target: target) else {
        log("superwhisper handoff: not dispatched, earlier mode switch not recovered \(sidField(sessionID))"); return .notDispatched
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("voice-switch")
    let wav = dir.appendingPathComponent("\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: wav) }
    let submitted = Date()
    // Why: an action can send to keypipe while Superwhisper pastes the same words into the foreground app.
    let controlled = origin.isAutomatic
    let stickySession = sticky
    let wantedMode = controlled ? cfg.superwhisperMode : action == nil ? nil : action?.superwhisperMode ?? cfg.superwhisperMode ?? readSuperwhisperActiveMode()
    let enteredMode = stickySession != nil ? cfg.superwhisperMode : wantedMode
    let exclusive = controlled || stickySession != nil || action != nil
    if exclusive {
        guard superwhisperAutoPasteDisabled(enteredMode, modeJsons: readSuperwhisperModeJsons()) else {
            log("superwhisper handoff: not dispatched, mode \(enteredMode ?? "-") missing or has auto-paste on \(sidField(sessionID))"); return .notDispatched
        }
    }
    var localPaste: DirectMode?
    if stickySession == nil, !controlled, action == nil, let mode = cfg.pasteMode {
        let modes = readSuperwhisperModeJsons()
        if superwhisperAutoPasteDisabled(mode, modeJsons: modes) {
            // Why: a finish key can promote an automatic recording to a file handoff in the no-paste wake mode.
            guard let dedicated = DirectMode(mode, modeJsons: modes, preserveTranscriptModeNames: cfg.preserveTranscriptModeNames) else {
                log("superwhisper handoff: not dispatched, paste mode \(mode) is not a unique no-paste mode \(sidField(sessionID))"); return .notDispatched
            }
            // Why: a recording started with Superwhisper's own key left its auto-paste mode active, and the finish key
            // then ended an automatic recording with no paste and no log line (2026-12-20). The switch is sent even when
            // the stored key already matches: at 02:12:53 the key read input while Superwhisper ran its auto-paste mode.
            await selectPasteMode(mode)
            // Gate on the read after the switch: a file opened in an auto-paste mode would be pasted by Superwhisper too.
            guard readSuperwhisperActiveMode() == dedicated.key else {
                log("superwhisper handoff: not dispatched, active mode \(readSuperwhisperActiveMode() ?? "unknown") is not \(dedicated.key) \(sidField(sessionID))"); return .notDispatched
            }
            localPaste = dedicated
        } else {
            await selectPasteMode(mode)
        }
    }
    // Why: Superwhisper pastes by itself here, so this is the last moment to take the stop back.
    if localPaste == nil, await ticket?.decide() == .discard { return .delivered }
    let entered: (requested: Bool, previous: String?)
    if stickySession == nil {
        entered = await enterSuperwhisperMode(wantedMode, target: target)
    } else {
        entered = await enterSuperwhisperMode(enteredMode, target: target)
    }
    let (modeRequested, previousMode) = entered
    if exclusive {
        guard modeRequested, superwhisperAutoPasteDisabled(enteredMode, modeJsons: readSuperwhisperModeJsons()) else {
            log("superwhisper handoff: not dispatched, mode \(enteredMode ?? "-") not entered (requested=\(modeRequested)) or has auto-paste on \(sidField(sessionID))")
            _ = await recoverSuperwhisperMode(target: target)
            return .notDispatched
        }
    }
    let previousRuns: Set<String>
    do {
        previousRuns = FileManager.default.fileExists(atPath: recordings)
            ? Set(try FileManager.default.contentsOfDirectory(atPath: recordings)) : []
    } catch {
        log("superwhisper handoff: not dispatched, recordings folder unreadable \(sidField(sessionID))")
        _ = await recoverSuperwhisperMode(target: target)
        return .notDispatched
    }
    var result: String?
    var originalRetained = false
    var launched = false
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try writeWAV(trimmedForHandoff, to: wav)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-a", "superwhisper", wav.path]
        guard stillCurrent() else {
            if previousMode != nil { _ = await recoverSuperwhisperMode(target: nil) }
            return .delivered
        }
        // Exit 0 means LaunchServices accepted the file, not that superwhisper ran; the run lines from awaitResult say that.
        p.terminationHandler = { log("superwhisper handoff: open exited status=\($0.terminationStatus) \(sidField(sessionID))") }
        log("superwhisper handoff: open audio=\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(trimmedForHandoff.count) / rate))s mode=\(enteredMode ?? "active") \(sidField(sessionID))")
        try p.run()
        launched = true
        let protect = !protectedTranscriptModes(cfg.preserveTranscriptModeNames).isEmpty
        let waitForLLM = localPaste?.waitForLLM ?? ((previousMode != nil || protect)
            && superwhisperModeUsesLLM(enteredMode, activeMode: protect ? readSuperwhisperActiveMode() : nil,
                                      modeJsons: readSuperwhisperModeJsons()))
        result = await awaitResult(in: recordings, since: Int(submitted.timeIntervalSince1970) - 2, excluding: previousRuns, waitForLLM: waitForLLM,
                                   preserveTranscriptModeNames: cfg.preserveTranscriptModeNames,
                                   transcriptReplacements: cfg.transcriptReplacements,
                                   requireSingleRecording: exclusive, expectedModeName: localPaste?.name,
                                   restoreFocus: {
                                       if stickySession == nil && stillCurrent() { await restoreFocusIfSuperwhisper(target) }
                                   },
                                   onRetained: { originalRetained = true },
                                   onRun: { log("superwhisper run: \($0) after \(Int(Date().timeIntervalSince(submitted) * 1000)) ms \(sidField(sessionID))") })
    } catch {
        log(cfg.noWakeWord?.enabled == true ? "dictation: handing off to superwhisper failed" : "dictation: handing off to superwhisper failed: \(error)")
    }
    // Restoring while superwhisper still works on the file lets it paste in the restored mode. With no judged run the
    // recovery state stays, and the next handoff or launch restores it once nothing is in flight.
    if previousMode != nil {
        if result != nil || !launched { _ = await recoverSuperwhisperMode(target: target) }
        else { log("superwhisper mode: kept \(enteredMode ?? "") until the run finishes \(sidField(sessionID))") }
    }
    guard launched else { return .notDispatched }
    guard let result = result.map(spokenStop.removed(from:)) else {
        log("dictation: no superwhisper result within 30 s \(sidField(sessionID))"); return .noResult
    }
    guard !result.isEmpty else {
        log("dictation: superwhisper heard no words \(sidField(sessionID))"); return spokenStop.words.isEmpty ? .noResult : .delivered
    }
    log("dictation: \(result.count) chars in \(Int(Date().timeIntervalSince(submitted) * 1000)) ms audio=\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(samples.count) / rate))s \(sidField(sessionID))")
    guard stillCurrent(), await ticket?.decide() != .discard else { return .delivered }
    if let stickySession {
        stickySession.pasteRules = cfg.pasteRules
        await deliverThenJournal(id: sessionID, text: result, origin: origin, expectedGeneration: historyGeneration, policy: transcriptPolicy) {
            await deliverSticky(stickySession, text: result, stillCurrent: stillCurrent)
            if stickySession.state.deliveries == 0 && (Task.isCancelled || !stillCurrent()) { return nil }
            return stickySession.journalDelivery
        }
        return .delivered
    }
    if controlled {
        DictationJournal.note(sessionID, delivery: .history)
        DictationHistory.shared.add(id: sessionID, text: result, origin: origin, expectedGeneration: historyGeneration, policy: transcriptPolicy)
        return .delivered
    }
    if let action {
        // Journaled before it runs: an action row never reaches triage, so a POST the receiver already processed is not resent.
        // Only a failure before anything left the machine reopens it for triage.
        DictationJournal.note(sessionID, delivery: .action)
        guard DictationHistory.shared.add(id: sessionID, text: result, origin: origin, expectedGeneration: historyGeneration, policy: transcriptPolicy) else { return .delivered }
        _ = await executeWakeAction(action, text: result, app: target?.bundleIdentifier,
                                    onNotSent: { DictationHistory.shared.reopenForTriage(sessionID) })
        return .delivered
    }
    if let localPaste {
        guard readSuperwhisperActiveMode() == localPaste.key,
              DirectMode(localPaste.key, modeJsons: readSuperwhisperModeJsons(),
                         preserveTranscriptModeNames: cfg.preserveTranscriptModeNames) == localPaste else {
            log("file handoff: result withheld, active mode \(readSuperwhisperActiveMode() ?? "unknown") is not \(localPaste.key) \(sidField(sessionID))"); return .noResult
        }
        let delivery = await deliverWithoutAutoPaste(id: sessionID, text: result, origin: origin, generation: historyGeneration,
                                                     policy: transcriptPolicy, target: target, pane: pane,
                                                     pasteRules: cfg.pasteRules, current: stillCurrent)
        log("file handoff: delivery=\(delivery?.rawValue ?? "none") \(sidField(sessionID))")
        return delivery == .paste || delivery == .pane ? .delivered : .noResult
    }
    guard let route = await deliverWakeDictation(id: sessionID, text: result, origin: origin, expectedGeneration: historyGeneration,
                                                 policy: transcriptPolicy, originalRetained: originalRetained) else { return .delivered }
    // Why: Superwhisper may already have pasted its rewrite. Offer the original without a second paste.
    if originalRetained {
        log("dictation: original retained, no second paste \(sidField(sessionID))")
    } else if decideDictationDelivery(modeRequested: false, route: route.disposition) == .superwhisper {
        log("dictation delivered: superwhisper")
    }
    return .delivered
}

private func runOffCooperativePool(
    onFailure: ((String) -> Void)?,
    onNotSent: (() -> Void)?,
    _ body: @escaping @Sendable (@escaping (String) -> Void, @escaping () -> Void) -> Bool
) async -> Bool {
    let result: (sent: Bool, failure: String?, notSent: Bool) = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            var failure: String?
            var notSent = false
            let sent = body({ failure = $0 }, { notSent = true })
            continuation.resume(returning: (sent, failure, notSent))
        }
    }
    if let failure = result.failure { onFailure?(failure) }
    if result.notSent { onNotSent?() }
    return result.sent
}

func executeWakeAction(_ action: WakeAction, text: String, app: String?, wait: Bool = false, quiet: Bool = false,
                       onFailure: ((String) -> Void)? = nil, onNotSent: (() -> Void)? = nil) async -> Bool {
    switch action.delivery {
    case .target:
        return false // Only the local transcript and its live session can authorize a field operation.
    case .post(let url):
        do {
            try await postAction(action, to: url, text: text)
            if !quiet { log("dictation delivered: post \(action.name)") }
            return true
        } catch {
            if !quiet { log("dictation action \(action.name) failed: \(error.localizedDescription)") }
            let failure = error as? PostActionError
            onFailure?(failure?.reason ?? "POST 通信失敗")
            // Only a missing token stops the POST before URLSession runs; any URLSession error may follow a sent request.
            if case .missingToken? = failure { onNotSent?() }
            return false
        }
    case .open(let url):
        if !quiet, GrokBotPrompt.isPrompt(url.rawValue), GrokBotPrompt.fit(text).1 {
            log("grokbot prompt text truncated to 1000 encoded chars for action \(action.name)")
        }
        let arguments = action.openArguments(input: text)
        if wait {
            return await runOffCooperativePool(onFailure: onFailure, onNotSent: onNotSent) { fail, notSent in
                let process = Platform.urlProcess(url)
                process.arguments = arguments
                return Platform.runURLProcess(process, wait: true, quiet: quiet, onFailure: fail, onNotLaunched: notSent)
            }
        }
        let process = Platform.urlProcess(url)
        process.arguments = action.openArguments(input: text)
        return Platform.runURLProcess(process, wait: wait, quiet: quiet, onFailure: onFailure, onNotLaunched: onNotSent)
    case .command(let command):
        let env = ["VOICE_SWITCH_APP": app ?? ""]
        let sent: Bool
        if wait {
            sent = await runOffCooperativePool(onFailure: onFailure, onNotSent: onNotSent) { fail, notSent in
                Platform.runCommand(command, stdin: text, environment: env, wait: true, quiet: quiet, onFailure: fail, onNotLaunched: notSent)
            }
        } else {
            sent = Platform.runCommand(command, stdin: text, environment: ["VOICE_SWITCH_APP": app ?? ""],
                                        wait: wait, quiet: quiet, onFailure: onFailure, onNotLaunched: onNotSent)
        }
        if !quiet { log("dictation delivered: command \(action.name)") }
        return sent
    }
}

extension TriageService {
    convenience init(settings: TriageSettings, journalDir: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     simulation: Simulation? = nil, stopWords: [String] = []) {
        self.init(settings: settings, journalDir: journalDir, home: home, simulation: simulation, stopWords: stopWords,
                  questionsURL: { Bundle.module.url(forResource: "triage_questions", withExtension: "json") },
                  runAction: { action, text, app, onFailure in
                      await executeWakeAction(action, text: text, app: app, wait: true, quiet: true, onFailure: onFailure)
                  })
    }
}

private enum PostActionError: LocalizedError {
    case missingToken(String)
    case invalidResponse
    case http(Int, String)

    var reason: String {
        switch self {
        case .missingToken: return "POST 認証設定なし"
        case .invalidResponse: return "POST の HTTP 応答なし"
        case .http(let status, _): return "HTTP \(status)"
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingToken(let env): return "environment variable \(env) is not set"
        case .http(_, let reply): return "\(reason) \(reply)"
        case .invalidResponse: return reason
        }
    }
}

/// POSTs `text` to the action's https url as the multipart fields from `postFields` with the bearer token from `tokenEnv`; the token is never in the config.
func postAction(_ action: WakeAction, to url: ActionURL, text: String) async throws {
    guard let env = action.tokenEnv, let token = ProcessInfo.processInfo.environment[env] else {
        throw PostActionError.missingToken(action.tokenEnv ?? "")
    }
    let boundary = "voice-switch-\(UUID().uuidString)"
    var body = Data()
    for (name, value) in action.postFields(text: text, recordedAtMs: Int64(Date().timeIntervalSince1970 * 1000)) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }
    body.append(Data("--\(boundary)--\r\n".utf8))
    var request = URLRequest(url: URL(string: url.rawValue)!, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    let (data, response) = try await URLSession.shared.upload(for: request, from: body)
    guard let status = (response as? HTTPURLResponse)?.statusCode else { throw PostActionError.invalidResponse }
    if !(200 ..< 300).contains(status) {
        // The status alone cannot tell a bad field from a receiver fault; the head of the reply can.
        let reply = String(decoding: data.prefix(300), as: UTF8.self)
        throw PostActionError.http(status, reply)
    }
}

/// The mode lock is per user and non-blocking, so wait for a handoff already in flight instead of dropping this one.
// ponytail: 100 ms polling for up to 45 s, longer than one handoff's 30 s result wait; a blocking flock on a worker thread if it ever matters.
func acquireModeOwnership() async -> MacModeOwnership? {
    for _ in 0 ..< 450 {
        if let ownership = try? MacModeRestoreStore.acquire() { return ownership }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return nil
}

func writeWAV(_ samples: [Float], to url: URL) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: pcmBuffer(samples))
}

/// Keeps a closed utterance of at most 3 s that did not wake: a WAV plus one misses.jsonl line {at, wav, text, ms}.
/// Wake attempts are short, and how a miss is misheard is not known in advance, so every short non-waking utterance is kept.
func keepMiss(_ samples: [Float], text: String, dir: String?) {
    guard let dir, samples.count <= Int(3 * rate) else { return }
    let folder = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
    let fm = FileManager.default
    let at = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let wav = folder.appendingPathComponent("\(at.replacingOccurrences(of: ":", with: "-")).wav")
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeWAV(samples, to: wav)
        let line = try JSONSerialization.data(withJSONObject: ["at": at, "wav": wav.path, "text": text, "ms": samples.count * 1000 / Int(rate)], options: [.sortedKeys, .withoutEscapingSlashes])
        let index = folder.appendingPathComponent("misses.jsonl")
        if !fm.fileExists(atPath: index.path) { fm.createFile(atPath: index.path, contents: nil) }
        let h = try FileHandle(forWritingTo: index)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: line + Data("\n".utf8))
        // ISO names sort by time; drop the oldest beyond 300 so the folder cannot fill the disk.
        let wavs = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".wav") }.sorted()
        for old in wavs.dropLast(300) { try? fm.removeItem(at: folder.appendingPathComponent(old)) }
    } catch {
        log("miss capture failed: \(error)")
    }
}

/// The samples from `cutAt` seconds on.
/// After an over-cap head with no wake, adopt the mean level while skipping as the new floor (Windows Segmenter.RebaseFloor).
func rebaseFloorAfterNoWake(_ seg: inout Segmenter) {
    let before = seg.noiseFloor
    seg.rebaseFloor()
    log(String(format: "dictation vad: floor rebased floor=%.4f->%.4f threshold=%.4f", before, seg.noiseFloor, seg.threshold))
}

func trimmed(_ samples: [Float], cutAt: Double) -> [Float] {
    Array(samples.dropFirst(min(samples.count, Int(cutAt * rate))))
}

// MARK: dictation hotkeys

/// superwhisper's own record/cancel shortcuts, borrowed while a dictation records. Outside that window the
/// tap passes every event through, so superwhisper's shortcuts behave as if voice-switch were not there.
/// The tap notifies the recording's own input stream, even when microphone callbacks have stopped.
enum Hotkeys {
    typealias Command = RecordingKeys.Command
    struct Shortcut: Equatable { var keyCode: Int64; var flags: CGEventFlags.RawValue }
    struct State {
        var keys = RecordingKeys()
        var shortcuts: [(Shortcut, Command)] = []
        var swallowUp: Set<Int64> = [] // keyUps of swallowed presses, so superwhisper never sees half a press
        var loggedMissing: Set<String> = []
        var passCancel = false
    }

    static let state = OSAllocatedUnfairLock(initialState: State())
    static let relevantFlags: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
    static let escape = Shortcut(keyCode: 53, flags: 0)
    nonisolated(unsafe) static var tap: CFMachPort?
    nonisolated(unsafe) static var triedTap = false

    /// Called when a dictation starts: re-read the shortcuts (the user may have changed them) and arm the tap.
    static func begin(finishOnly: Bool = false, notify: @escaping @Sendable () -> Void) {
        guard !Replay.enabled else { return }
        let defaults = UserDefaults(suiteName: "com.superduper.superwhisper")
        let keys = [("KeyboardShortcuts_toggleRecording", Command.finish), ("KeyboardShortcuts_cancelRecording", .cancel)]
        // superwhisper stores a shortcut only once the user changes it; its default cancel, Escape, is never written.
        // Why: an automatic recording opens on any sound, so its cancel key must still reach the app in front. Before
        // 2026-12-20 the key was ignored there, and a recording nobody confirmed held the listener for up to 60 s.
        let read = keys.map {
            (key: $0.0, command: $0.1, shortcut: defaults?.string(forKey: $0.0).flatMap(parseShortcut) ?? ($0.1 == .cancel ? escape : nil))
        }
        let shortcuts = read.compactMap { r in r.shortcut.map { ($0, r.command) } }
        let missing = read.filter { $0.shortcut == nil }.map(\.key)
        let newlyMissing = state.withLock { st in
            st.shortcuts = shortcuts
            st.keys = RecordingKeys(wake: notify)
            st.passCancel = finishOnly
            defer { st.loggedMissing.formUnion(missing) }
            return missing.filter { !st.loggedMissing.contains($0) }
        }
        for key in newlyMissing { log("hotkey: superwhisper shortcut \(key) missing or unreadable, that key is off") }
        DispatchQueue.main.async(execute: installTap)
    }

    @discardableResult
    static func end() -> Command? {
        state.withLock { $0.keys.end() }
    }

    static func disarmForReplacement() -> Bool {
        state.withLock { st in
            guard !st.keys.requested else { return false }
            _ = st.keys.end()
            return true
        }
    }

    /// {"carbonModifiers":2560,"carbonKeyCode":38}: Carbon key codes equal CGKeyCodes; modifiers need mapping.
    static func parseShortcut(_ json: String) -> Shortcut? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let code = obj["carbonKeyCode"] as? Int, let mods = obj["carbonModifiers"] as? Int else { return nil }
        var flags: CGEventFlags = []
        if mods & 256 != 0 { flags.insert(.maskCommand) }
        if mods & 512 != 0 { flags.insert(.maskShift) }
        if mods & 2048 != 0 { flags.insert(.maskAlternate) }
        if mods & 4096 != 0 { flags.insert(.maskControl) }
        return Shortcut(keyCode: Int64(code), flags: flags.rawValue)
    }

    static func installTap() {
        guard !triedTap else { return }
        triedTap = true
        guard AXIsProcessTrusted() else {
            triedTap = false
            log("hotkey interception disabled: Accessibility is not granted")
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, _ in Hotkeys.handle(type, event) },
                                           userInfo: nil) else {
            // Retried at the next dictation, in case Accessibility was granted in between.
            triedTap = false
            log("hotkey finish unavailable: grant Accessibility"); return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        log("hotkey: tap installed")
    }

    static func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard AXIsProcessTrusted() else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let pressed = Shortcut(keyCode: code, flags: event.flags.intersection(relevantFlags).rawValue)
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let (swallow, notify) = state.withLock { st -> (Bool, (@Sendable () -> Void)?) in
            if type == .keyUp { return (st.swallowUp.remove(code) != nil, nil) }
            // Why: a held finish key belongs to the original recording until key-up, even if a new one opens.
            if st.swallowUp.contains(code), autorepeat { return (true, nil) }
            guard st.keys.active, type == .keyDown,
                  let (_, command) = st.shortcuts.first(where: { $0.0 == pressed }) else { return (false, nil) }
            if command == .cancel, st.passCancel { return (false, st.keys.request(command)) }
            st.swallowUp.insert(code)
            return (true, st.keys.request(command))
        }
        notify?()
        return swallow ? nil : Unmanaged.passUnretained(event)
    }
}

func audioDeviceID(uid: String) -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cfUID = uid as CFString
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = withUnsafePointer(to: &cfUID) {
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
    }
    return status == noErr && id != 0 ? id : nil
}

private func audioProperty<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                              scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
    var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
}

private func audioObjectIDs(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

/// Physical microphones only. While voice processing runs, every output device grows an echo-reference input
/// stream (terminal type 'spkr' or 0) and an aggregate device appears; pinning one of those fails with -10851.
func inputDeviceIDs() -> [AudioDeviceID] {
    audioObjectIDs(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).filter { id in
        audioProperty(id, kAudioDevicePropertyTransportType, UInt32(0)) != kAudioDeviceTransportTypeAggregate
            && audioObjectIDs(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput).contains { stream in
                let terminal = audioProperty(stream, kAudioStreamPropertyTerminalType, UInt32(0)) ?? 0
                return terminal != 0 && terminal != kAudioStreamTerminalTypeSpeaker
            }
    }
}

func defaultInputDeviceID() -> AudioDeviceID? {
    audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)).flatMap { $0 == 0 ? nil : $0 }
}

func builtInInputDeviceID() -> AudioDeviceID? {
    inputDeviceIDs().first { audioProperty($0, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn }
}

func audioDeviceUID(_ id: AudioDeviceID) -> String? {
    audioProperty(id, kAudioDevicePropertyDeviceUID, nil as Unmanaged<CFString>?).flatMap { $0?.takeRetainedValue() as String? }
}

func audioDeviceName(_ id: AudioDeviceID) -> String {
    audioProperty(id, kAudioObjectPropertyName, nil as Unmanaged<CFString>?).flatMap { $0?.takeRetainedValue() as String? } ?? "device \(id)"
}

/// Where start() takes audio from. Both are raw input: voice processing changed the mic for every other app
/// (superwhisper recorded silence, measured 2026-10-28), so echo cancellation comes from HAL voice activity detection instead.
enum InputRoute: Equatable {
    case systemDefault
    case pinned(AudioDeviceID)

    var deviceID: AudioDeviceID? {
        switch self {
        case .systemDefault: return defaultInputDeviceID()
        case .pinned(let id): return id
        }
    }

    /// Keep the current input if every connected mic sends zeros; a silent RX has not recovered.
    static func resolve(candidates: [String], silent: Set<AudioDeviceID>, current: InputRoute?) -> (route: InputRoute, fallback: String?) {
        let plugged = inputDeviceIDs()
        let builtIn = builtInInputDeviceID()
        let skipDefault = defaultInputDeviceID().map(silent.contains) ?? false
        let live = choose(candidates, plugged: plugged.filter { !silent.contains($0) },
                          builtIn: builtIn.flatMap { silent.contains($0) ? nil : $0 }, skipDefault: skipDefault)
        if live.route != .systemDefault || !skipDefault { return live }
        if let current, let id = current.deviceID, plugged.contains(id) { return (current, nil) }
        return choose(candidates, plugged: plugged, builtIn: builtIn, skipDefault: false)
    }

    /// AVAudioEngine binds the system default input before a pin takes, so an ignored default mic was opened on every
    /// restart; a Bluetooth headset then switched profiles, posted a configuration change, and restarted forever (2026-11-29).
    static func steerDefault(off ignored: [String], candidates: [String]) {
        func named(_ id: AudioDeviceID, _ names: [String]) -> Bool { names.contains { $0 == audioDeviceName(id) || $0 == audioDeviceUID(id) } }
        guard !ignored.isEmpty, let current = defaultInputDeviceID(), named(current, ignored) else { return }
        let usable = inputDeviceIDs().filter { !named($0, ignored) }
        let builtIn = builtInInputDeviceID().flatMap { usable.contains($0) ? $0 : nil }
        guard var next = candidates.lazy.compactMap({ c in usable.first { named($0, [c]) } }).first ?? builtIn ?? usable.first else {
            log("default input \(audioDeviceName(current)) is in ignoredMicrophones, but no other mic is plugged in"); return
        }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &next)
        log("default input \(audioDeviceName(current)) is in ignoredMicrophones, moved it to \(audioDeviceName(next))\(status == noErr ? "" : " failed: \(status)")")
    }

    /// The first plugged-in candidate (a device UID or exact name) is used, then the built-in mic; an unplugged one
    /// stays in the list. No candidates means the system default unless skipDefault, which then takes any plugged mic.
    /// fallback names the rung taken, nil for the first.
    private static func choose(_ candidates: [String], plugged: [AudioDeviceID], builtIn: AudioDeviceID?, skipDefault: Bool) -> (route: InputRoute, fallback: String?) {
        if candidates.isEmpty && !skipDefault { return (.systemDefault, nil) }
        for (rank, candidate) in candidates.enumerated() {
            if let id = plugged.first(where: { audioDeviceUID($0) == candidate || audioDeviceName($0) == candidate }) {
                return (.pinned(id), rank == 0 ? nil : "fallback \(rank)")
            }
        }
        if let builtIn { return (.pinned(builtIn), "built-in") }
        if skipDefault, let first = plugged.first { return (.pinned(first), "live mic") }
        return (.systemDefault, "system default")
    }
}

/// Owns the microphone. stop() releases it fully (menu-bar mic indicator goes off).
final class Listener {
    let journalFallback: String?
    let config: ConfigFile
    private var engine = AVAudioEngine()
    private let localHistoryState = OSAllocatedUnfairLock(initialState: (busy: false, generation: 0))
    private enum CaptureFrame {
        case audio([Float], generation: Int, playback: SystemAudioTap.Frame? = nil, voice: Bool = false)
        case stopResult(Int)
        case command(UUID)
        case shortcut(String?, generation: Int)
    }
    private let cont: AsyncStream<CaptureFrame>.Continuation
    /// The icon rides with .waiting only: the action the wake word chose, so the HUD shows which mode opened.
    private let phaseCont: AsyncStream<(phase: Phase, icon: String?)>.Continuation
    private var pending: [Float] = []
    private(set) var running = false
    /// Capture is enabled; stays true while a failed restart is being retried, unlike `running`.
    private(set) var wanted = false
    /// Called on the main thread after each restart attempt so the menu bar can follow `running`.
    var onRestart: (() -> Void)?
    var onInputDevicesChanged: (() -> Void)?
    private var restartError: String?
    private var retryScheduled = false
    private var rerouteScheduled = false
    /// The device supplying HAL voice activity (0 = unavailable), when its current voice began,
    /// and when the last voice long enough to count ended.
    private let voiceActivity = OSAllocatedUnfairLock(initialState: (device: AudioDeviceID(0), onSince: Date?.none, lastVoiceEnd: Date.distantPast))
    private var voiceActivitySubscriptions = VoiceActivitySubscriptions()
    private var enabledVoiceDevices = Set<AudioDeviceID>()
    /// When the tap last delivered audio. Display sleep can make coreaudiod drop the input without
    /// AVAudioEngineConfigurationChange (2026-10-13 log), and every end condition counts frames, so a dictation open then never ends.
    private let lastBuffer = OSAllocatedUnfairLock(initialState: Date())
    private var stallRestarts = 0
    /// When the tap last got a non-zero sample. A DJI Rx with its transmitter off keeps delivering buffers of exact 0.0.
    private let lastSound = OSAllocatedUnfairLock(initialState: Date())
    /// Devices demoted for sending only exact zeros (main thread). IDs, not UIDs: a replugged device gets a new ID.
    private(set) var silent: Set<AudioDeviceID> = []
    // Why: HAL start/stop can block and wait for callbacks, so neither the main nor callback queue can own them.
    private let watchControl = DispatchQueue(label: "voice-switch.zero-watch.control")
    /// Open IOProcs and devices whose watcher failed; used on watchControl only, so the worker needs no Listener.
    private let watchState = OSAllocatedUnfairLock(initialState: (watchers: [AudioDeviceID: AudioDeviceIOProcID](), failed: Set<AudioDeviceID>()))
    /// Demoted devices a watcher heard; checkSilence revives them on the main thread.
    private let heardAgain = OSAllocatedUnfairLock(initialState: Set<AudioDeviceID>())
    /// The last configuration change of the running engine; checkSilence restarts after 0.5 s without sound (main thread).
    private var pendingConfigChange: (at: Date, engine: AVAudioEngine)?
    private let watchQueue = DispatchQueue(label: "voice-switch.zero-watch")
    // Measured 2026-11-24: a sending DJI transmitter never gave even 0.5 s of exact zeros; switched off, only zeros within ~1 s.
    static let zeroSeconds: TimeInterval = 2
    /// Monotonic recognition counter for complete lines (Windows id=N parity), starting at 1.
    private let nextRecognitionId = OSAllocatedUnfairLock(initialState: 1)
    private func takeRecognitionId() -> Int {
        nextRecognitionId.withLock { state in let id = state; state += 1; return id }
    }
    /// CoreAudio device UID; nil follows the system default input. Set only while stopped.
    var deviceUID: String?
    var fallbackUIDs: [String] = []
    /// config.json microphones; set, it replaces deviceUID and fallbackUIDs.
    var configuredMicrophones: [String]?
    /// config.json ignoredMicrophones: never the system default input while voice-switch listens.
    var ignoredMicrophones: [String] = []
    private var candidates: [String] { configuredMicrophones ?? deviceUID.map { [$0] + fallbackUIDs } ?? [] }
    private var activeRoute: InputRoute?
    private let systemAudioTap = SystemAudioTap(onLog: { log($0) })
    /// The mic being recorded from, for the menu; nil while not listening.
    var activeDeviceName: String? { running ? activeRoute?.deviceID.map(audioDeviceName) : nil }

    init(config: ConfigFile, journalFallback: String? = nil) {
        self.config = config
        self.journalFallback = journalFallback
        let (stream, cont) = AsyncStream<CaptureFrame>.makeStream()
        self.cont = cont
        let (phases, phaseCont) = AsyncStream<(phase: Phase, icon: String?)>.makeStream()
        self.phaseCont = phaseCont
        Task { await self.consume(stream) }
        Task { @MainActor [weak self] in for await next in phases { self?.onPhase?(next.phase, next.icon) } }
        if Replay.enabled { return }
        Listener.watchStart() // before the first CoreAudio call below, which hung a relaunched process for good (2026-12-16)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            guard let self, self.wanted, note.object as? AVAudioEngine === self.engine else { return }
            // Why: pinning also posts this notification. Reopening a live input can block on HAL format negotiation.
            self.pendingConfigChange = (Date(), self.engine)
        }
        // Unplugging the saved mic moves to the built-in one and plugging it back returns to it; neither always posts a configuration change.
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
                guard let self else { return }
                // Apply the connection hold before a route change can reopen capture.
                if selector == kAudioHardwarePropertyDevices { self.onInputDevicesChanged?() }
                // An unplug posts several notices within ~0.3 s. Restarting on each one reached AVAudioEngine.inputNode
                // while coreaudiod was still removing the device, and the main thread hung there (2026-11-20).
                guard !self.rerouteScheduled else { return }
                self.rerouteScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.rerouteScheduled = false
                    self?.reroute("input devices changed")
                }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.checkStall() }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkSilence() }
        // Loading Whisper and compiling its Metal kernels takes seconds; pay it now, not in front of the first automatic recording.
        if config.cfg.dictation?.noWakeWord?.enabled == true {
            Task.detached(priority: .utility) {
                do { _ = try WhisperGate.transcribe([Float](repeating: 0, count: Int(rate))); log("whisper: ready") }
                catch { log("whisper: unavailable, playback requires word agreement: \(error)") }
            }
        }
    }

    /// Restarts only when the saved mic and fallback list now pick another device than the one in use.
    func reroute(_ reason: String) {
        let plugged = inputDeviceIDs()
        silent.formIntersection(plugged)
        enabledVoiceDevices.formIntersection(plugged)
        guard wanted, InputRoute.resolve(candidates: candidates, silent: silent, current: activeRoute).route != activeRoute else { watchSilent(); return }
        log("\(reason), restarting input")
        restart()
    }

    private func checkSilence() {
        for id in heardAgain.withLock({ heard in defer { heard = [] }; return heard }) { revive(id) }
        if let change = pendingConfigChange, Date().timeIntervalSince(change.at) >= 0.5 {
            pendingConfigChange = nil
            if wanted, change.engine === engine, lastSound.withLock({ $0 }) <= change.at {
                log("audio configuration changed, restarting input")
                restart()
                return
            }
        }
        // Buffers must still be arriving: no buffers at all (display sleep) is checkStall's case, not a silent mic.
        guard running, let id = activeRoute?.deviceID, !silent.contains(id),
              Date().timeIntervalSince(lastBuffer.withLock { $0 }) < 1,
              Date().timeIntervalSince(lastSound.withLock { $0 }) >= Listener.zeroSeconds else { return }
        log("input \(audioDeviceName(id)) sends only exact zeros for \(Int(Listener.zeroSeconds)) s, skipping it")
        applySilent(silent.union([id]))
    }

    private func applySilent(_ s: Set<AudioDeviceID>) {
        silent = s
        if wanted, InputRoute.resolve(candidates: candidates, silent: silent, current: activeRoute).route != activeRoute { restart() } else { watchSilent() }
    }

    private func revive(_ id: AudioDeviceID) {
        guard wanted, running, silent.contains(id) else { return }
        log("input \(audioDeviceName(id)) sends sound again")
        // Why: the HAL watcher can hear a mic while its engine tap is still delivering zeros.
        if activeRoute?.deviceID == id {
            silent.remove(id)
            restart()
        } else {
            applySilent(silent.subtracting([id]))
        }
    }

    /// Keeps one IOProc open on each plugged-in demoted device while listening, and none otherwise.
    private func watchSilent() {
        let target = wanted && running ? silent : []
        watchControl.async { [watchState, heardAgain, watchQueue] in
            Listener.watchSilent(target, state: watchState, heard: heardAgain, queue: watchQueue)
        }
    }

    private static func watchSilent(_ target: Set<AudioDeviceID>,
                                    state: OSAllocatedUnfairLock<(watchers: [AudioDeviceID: AudioDeviceIOProcID], failed: Set<AudioDeviceID>)>,
                                    heard heardAgain: OSAllocatedUnfairLock<Set<AudioDeviceID>>, queue: DispatchQueue) {
        // Copied out so no HAL call runs under the lock.
        let saved = state.withLock { $0 }
        var watchers = saved.watchers, watchFailed = saved.failed
        defer { state.withLock { [watchers, watchFailed] in $0 = (watchers: watchers, failed: watchFailed) } }
        for (id, proc) in watchers where !target.contains(id) {
            AudioDeviceStop(id, proc)
            AudioDeviceDestroyIOProcID(id, proc)
            watchers[id] = nil
        }
        for id in target where watchers[id] == nil {
            let heard = OSAllocatedUnfairLock(initialState: false)
            var proc: AudioDeviceIOProcID?
            var status = AudioDeviceCreateIOProcIDWithBlock(&proc, id, queue) { _, input, _, _, _ in
                guard Listener.hasSound(input), heard.withLock({ seen in defer { seen = true }; return !seen }) else { return }
                heardAgain.withLock { _ = $0.insert(id) }
            }
            if status == noErr, let proc {
                status = AudioDeviceStart(id, proc)
                if status == noErr { watchers[id] = proc; continue }
                AudioDeviceDestroyIOProcID(id, proc)
            }
            if watchFailed.insert(id).inserted { log("zero watcher on \(audioDeviceName(id)) failed (\(status)), not watching it") }
        }
    }

    /// Any non-zero Float32 sample in the list; missing data counts as none, so a demoted mic does not flap back.
    private static func hasSound(_ list: UnsafePointer<AudioBufferList>) -> Bool {
        UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)).contains { buffer in
            guard let data = buffer.mData else { return false }
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float32.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float32>.size)
            return samples.contains { $0 != 0 }
        }
    }

    private func checkStall() {
        guard running else { return }
        let silentFor = Date().timeIntervalSince(lastBuffer.withLock { $0 })
        if silentFor < 10 { stallRestarts = 0; return }
        // ponytail: backoff doubles to 320 s so a long display sleep does not restart the engine every 10 s.
        guard silentFor >= 10 * pow(2, Double(min(stallRestarts, 5))) else { return }
        log("input stalled: no audio for \(Int(silentFor)) s, restarting")
        stallRestarts += 1
        halt(); activeRoute = nil; attemptStart()
    }

    private static var startWatchdog: DispatchSourceTimer?

    /// The user's own pause, for the watchdog to hand over: the main thread that owns ListeningPolicy cannot answer then.
    static let userPaused = OSAllocatedUnfairLock(initialState: {
        // Read once: an app opened from here would hand it on, and a later start by the user must listen.
        defer { unsetenv(ListeningPolicy.pausedKey) }
        return ProcessInfo.processInfo.environment[ListeningPolicy.pausedKey] != nil
    }())

    /// CoreAudio calls wait for coreaudiod without a limit, and AVFAudio can spin forever inside inputNode.inputFormat while
    /// a mic comes back (sample 2026-11-25). Either one on the main thread freezes the menu and HUD, in start(), halt()
    /// or the first listener registration (2026-12-16), so this watches the main run loop itself, not one call.
    /// Uptime does not advance during system sleep, and common modes keep answering under an alert or an open menu.
    static func watchStart() {
        let app = Bundle.main.bundlePath
        guard app.hasSuffix(".app"), startWatchdog == nil else { return }
        let countKey = "VOICE_SWITCH_HANG_RELAUNCHES"
        let environment = ProcessInfo.processInfo.environment
        let relaunches = environment[countKey].flatMap(Int.init) ?? 0
        let launched = DispatchTime.now().uptimeNanoseconds
        let answered = OSAllocatedUnfairLock(initialState: launched)
        var asked = false
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler {
            let last = answered.withLock { $0 }
            let seconds = (DispatchTime.now().uptimeNanoseconds - last) / 1_000_000_000
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                answered.withLock { $0 = DispatchTime.now().uptimeNanoseconds }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            let p = Process()
            switch hangAction(hungSeconds: seconds, healthySeconds: (last - launched) / 1_000_000_000, relaunches: relaunches, asked: asked) {
            case .none: return
            case .askUser:
                asked = true
                log("main thread hung for \(seconds) s after \(relaunches) relaunches, asking the user to restart coreaudiod")
                // Another process shows it, because this one's main thread cannot.
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", """
                display dialog "再起動しても応答が戻りません。macOS の音声機能（coreaudiod）が止まっている可能性があります。\n\nターミナルで次を実行してください。ほかのアプリの音声も一度切れます。\n\nsudo killall coreaudiod" with title "voice-switch" buttons {"OK"} default button 1 with icon caution
                """]
                do { try p.run() } catch { log("hang notice failed: \(error)") }
            case let .relaunch(count):
                log(asked ? "main thread answers again, relaunching" : "main thread hung for \(seconds) s, relaunching")
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["-n", app]
                p.environment = relaunchEnvironment(environment, countKey: countKey, count: count, paused: userPaused.withLock { $0 })
                try? p.run()
                p.waitUntilExit()
                fflush(stdout)
                _exit(0) // exit() would run atexit work that may wait on the hung main thread
            }
        }
        timer.resume()
        startWatchdog = timer
    }

    func start() throws {
        // Test seam for the hang watchdog: VOICE_SWITCH_TEST_START_HANG=<seconds> blocks start() like the CoreAudio spin.
        if let s = ProcessInfo.processInfo.environment["VOICE_SWITCH_TEST_START_HANG"].flatMap(Double.init) { Thread.sleep(forTimeInterval: s) }
        InputRoute.steerDefault(off: ignoredMicrophones, candidates: candidates)
        let (route, fallback) = InputRoute.resolve(candidates: candidates, silent: silent, current: activeRoute)
        // A pinned unit never follows the system default again, so a different route needs a fresh engine.
        if route != activeRoute { engine = AVAudioEngine(); activeRoute = route }
        if case .pinned(var id) = route {
            guard let au = engine.inputNode.audioUnit else { throw NSError(domain: "pin", code: 1) }
            var current = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            AudioUnitGetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &current, &size)
            // Setting it posts AVAudioEngineConfigurationChange; skipping a no-op set keeps restarts from looping.
            if current != id {
                let status = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, size)
                if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            }
        }
        let deviceName = route.deviceID.map(audioDeviceName) ?? "system default"
        if let fallback, let uid = candidates.first {
            // A plugged-in mic demoted for sending only zeros is not "not found"; say which, so the log alone tells them apart.
            let zeros = silent.contains { audioDeviceUID($0) == uid || audioDeviceName($0) == uid }
            log("input device \(uid) \(zeros ? "skipped (only zeros)" : "not found"), falling back to \(deviceName) (\(fallback))")
        }
        let node = engine.inputNode
        // outputFormat stays at the previous device's rate after CurrentDevice is switched
        // (48 kHz vs the webcam's 16 kHz), and a tap with that format gets no buffers at all.
        let fmt = node.inputFormat(forBus: 0)
        guard let conv = AVAudioConverter(from: fmt, to: work) else {
            throw NSError(domain: "convert", code: 1, userInfo: [NSLocalizedDescriptionKey: "input format \(fmt.sampleRate) Hz, \(fmt.channelCount) ch"])
        }
        pending = []
        node.removeTap(onBus: 0)
        let captureGeneration = localHistoryState.withLock { $0.generation }
        lastBuffer.withLock { $0 = Date() }
        lastSound.withLock { $0 = Date() }
        // 4096 frames was 256 ms per burst on a 16 kHz mic, which a stop word waited out before the HUD could react.
        // macOS may round the request, so the first buffer's real size is logged once per start.
        let sizeLogged = OSAllocatedUnfairLock(initialState: false)
        let playback = config.cfg.dictation?.echoCancellation == false ? nil : systemAudioTap
        node.installTap(onBus: 0, bufferSize: 512, format: fmt) { [self] buf, _ in
            lastBuffer.withLock { $0 = Date() }
            if !sizeLogged.withLock({ s in defer { s = true }; return s }) { log("tap: buffer \(buf.frameLength) frames at \(buf.format.sampleRate) Hz") }
            if let data = buf.floatChannelData {
                let count = Int(buf.frameLength) * buf.stride
                let channels = buf.format.isInterleaved ? 1 : Int(buf.format.channelCount)
                if (0 ..< channels).contains(where: { UnsafeBufferPointer(start: data[$0], count: count).contains { $0 != 0 } }) {
                    lastSound.withLock { $0 = Date() }
                }
            } else {
                lastSound.withLock { $0 = Date() }
            }
            guard let out = convert(buf, with: conv, flush: false) else { return }
            pending += UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
            while pending.count >= frameLen {
                // Why: recognition can stall longer than the playback buffer retains a frame.
                cont.yield(.audio(Array(pending.prefix(frameLen)), generation: captureGeneration,
                                  playback: playback?.drain(count: frameLen), voice: voiceBeingHeard()))
                pending.removeFirst(frameLen)
            }
        }
        // Why: Enabling HAL voice detection on a running input can race playback tap startup and block engine.stop().
        watchVoiceActivity(on: route.deviceID)
        engine.prepare()
        do { try engine.start() } catch {
            watchVoiceActivity(on: nil)
            throw error
        }
        running = true
        wanted = true
        if let playback {
            playback.start()
        } else {
            systemAudioTap.stop()
        }
        log("listening on \(deviceName) at \(fmt.sampleRate) Hz for \(config.cfg.wakeWords)")
        let detectorOn = voiceActivity.withLock { $0.device != 0 }
        let gateOn = detectorOn && config.cfg.dictation?.echoCancellation != false
        log("voice activity: HAL detector=\(detectorOn ? "on" : "off") gate=\(gateOn ? "on" : "off") minVoiceSeconds=\(Listener.minVoiceSeconds) on \(deviceName)")
        watchSilent()
    }

    /// Windows twin: MicCapture.Open. HAL voice activity detection runs on an echo-cancelled copy of the input,
    /// so speaker playback never turns it on (0 of 240 polls, measured 2026-10-28), and other apps keep the raw mic.
    private func watchVoiceActivity(on id: AudioDeviceID?) {
        voiceActivity.withLock { $0 = (0, nil, .distantPast) }
        // Why: disabling the old detector during a route change stalls CoreAudio's synchronous notifications.
        guard let id else {
            for device in enabledVoiceDevices { setVoiceActivityDetection(device, on: false) }
            return
        }
        guard setVoiceActivityDetection(id, on: true) else {
            log("echo cancellation unavailable, raw input: no voice activity detection on \(audioDeviceName(id))")
            return
        }
        voiceActivity.withLock { $0.device = id }
        let status = voiceActivitySubscriptions.watch(id) { [voiceActivity] in
            guard voiceActivity.withLock({ $0.device == id }) else { return true }
            let on = audioProperty(id, kAudioDevicePropertyVoiceActivityDetectionState, UInt32(0),
                                   scope: kAudioDevicePropertyScopeInput)
            return voiceActivity.withLock { state in
                guard state.device == id else { return true }
                guard let on else {
                    state.onSince = nil
                    state.lastVoiceEnd = .distantPast
                    return false
                }
                let now = Date()
                if on != 0 {
                    if state.onSince == nil { state.onSince = now }
                } else {
                    if let since = state.onSince, now.timeIntervalSince(since) >= Listener.minVoiceSeconds { state.lastVoiceEnd = now }
                    state.onSince = nil
                }
                return true
            }
        }
        if status != noErr {
            voiceActivity.withLock { $0 = (0, nil, .distantPast) }
            setVoiceActivityDetection(id, on: false)
            log("voice activity: input listener unavailable (status=\(status))")
        }
    }

    @discardableResult
    private func setVoiceActivityDetection(_ id: AudioDeviceID, on: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVoiceActivityDetectionEnable,
                                              mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = on ? 1 : 0
        guard AudioObjectHasProperty(id, &addr),
              AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr else { return false }
        if on { enabledVoiceDevices.insert(id) } else { enabledVoiceDevices.remove(id) }
        return true
    }

    // 90 ms (< 0.1 s) HAL + Silero voice gate so own speech opens immediately while speaker playback stays blocked.
    static let minVoiceSeconds = 0.09
    static let noVoiceActivity = "no voice activity (speaker playback is not a voice)"
    static func micHeldBy(_ busy: String) -> String { "\(busy) is using the microphone" }

    private func voiceBeingHeard() -> Bool {
        voiceActivity.withLock { $0.device != 0 && $0.onSince != nil }
    }

    /// True when no gate is set, or the detector has heard one voice for minVoiceSeconds now or within the last 1.5 s.
    private func voiceRecentlyActive() -> Bool {
        voiceActivity.withLock { state in
            let now = Date()
            if state.device == 0 { return true }
            if let since = state.onSince, now.timeIntervalSince(since) >= Listener.minVoiceSeconds { return true }
            return now.timeIntervalSince(state.lastVoiceEnd) < 1.5
        }
    }

    /// realtime paces frames like the mic does, which matters when the consumer awaits mid-stream.
    func feed(_ samples: [Float], realtime: Bool = false, playback: [Float]? = nil) async {
        let captureGeneration = localHistoryState.withLock { $0.generation }
        // Why: a 100 ms tap yields 3, 3, then 4 frames. Rounding each burst to 90 ms loses that cadence.
        let chunkMs = UInt32(ProcessInfo.processInfo.environment["SIMULATE_CHUNK_MS"] ?? "") ?? 30
        let chunkSamples = chunkMs == 0 ? frameLen : Int(chunkMs) * Int(rate) / 1000
        let began = DispatchTime.now().uptimeNanoseconds
        Replay.mark("begin\t\(chunkSamples / frameLen)", at: began)
        log("simulate: feed start chunkSamples=\(chunkSamples)")
        var captured = 0
        for i in stride(from: 0, to: samples.count - frameLen + 1, by: frameLen) {
            if realtime, i + frameLen > captured {
                captured = ((i + frameLen - 1) / chunkSamples + 1) * chunkSamples
                let due = began + UInt64(Double(captured) / rate * 1e9)
                let now = DispatchTime.now().uptimeNanoseconds
                if due > now { try? await Task.sleep(nanoseconds: due - now) }
                if chunkSamples != frameLen { Replay.mark("burst\t\(i / frameLen)") }
            }
            let chunkRange = i ..< i + frameLen
            let reference = playback.map { SystemAudioTap.Frame(samples: Array($0[chunkRange]), reset: nil) }
            cont.yield(.audio(Array(samples[chunkRange]), generation: captureGeneration, playback: reference))
        }
        if Replay.enabled { cont.finish() }
    }

    func startWithShortcut(_ action: String? = nil) {
        guard running else { return }
        // Why: a separate action-name slot could be consumed or overwritten by an earlier recording.
        cont.yield(.shortcut(action, generation: localHistoryState.withLock { $0.generation }))
    }

    func stop() { wanted = false; halt(); watchVoiceActivity(on: nil); watchSilent() }

    /// Automatic resume keeps `wanted` on failure and retries every 10 s.
    func startRetrying() { wanted = true; attemptStart() }

    private func halt() {
        let generation = localHistoryState.withLock { state in state.generation += 1; return state.generation }
        systemAudioTap.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        cont.yield(.audio([], generation: generation)) // tells consume() to drop any half-collected utterance
        log("paused")
    }

    struct Dictation {
        var samples: [Float]
        var terminalPane: String?
        var targetPlayback = TargetPlayback.clear
        var targetPrefix: [Float]?
        var targetRead: (body: SpeechPrefix, full: SpeechPrefix?)?
        var silentFrames: Int
        /// False while waiting for the text after a lone wake word; silence then means "nothing came", not "done".
        var heardSpeech: Bool
        /// Frontmost app when the wake word was heard; superwhisper pastes into whatever is frontmost.
        var target = Replay.enabled ? nil : NSWorkspace.shared.frontmostApplication
        /// Frames during which the mic hears our own confirmation sound, so it cannot count as the text starting.
        var deafFrames = 0
        var awaitingWakeRelease = false
        var action: WakeAction? = nil
        let origin: WakeOrigin
        let transcriptPolicy: AutomaticTranscriptPolicy
        let sessionID = UUID()
        let captureGeneration: Int
        let historyGeneration = DictationHistory.shared.generation
        /// Whether Apple Speech and Whisper agreed on words in it. An automatic recording records from its first sound but shows
        /// the recording HUD only once confirmed, so a cough no longer flashes it; one the user started is confirmed from the start.
        var confirmed: Bool
        var checks = AutomaticChecks()
        var speakerConfirmed = false
        var speakerCheckedSamples = 0
        /// Length of `samples` when the last agreement check started.
        var checkedSamples = 0
        var stop = StopWordCheck()
        /// Decides the stop instead of `stop` where the stop can be taken back (`canUndoStop`).
        var hold = StopHold()
        /// The delivery a stop of this recording started. After words took that stop back, the next stop waits for its end.
        var delivery: Task<Void, Never>? = nil
        var sticky: StickySession? = nil
        /// Stop words still said at the end of `samples`; they leave the text instead (`withoutSpokenStop`).
        var spokenStop = SpokenStop()
        init(samples: [Float], generation: Int, transcriptPolicy: AutomaticTranscriptPolicy, silentFrames: Int, heardSpeech: Bool, action: WakeAction? = nil, wakeAudio: [Float]? = nil,
             origin: WakeOrigin = WakeOrigin(rule: .strict, inputIdleSeconds: Replay.enabled ? nil : MacInputActivity.idleSeconds()), sticky: StickySession? = nil) {
            self.samples = samples
            // Why: a cut can turn 別室に into 質に. Keep the spoken address for one final check; a shortcut has no prefix.
            targetPrefix = action?.target == nil ? nil : wakeAudio.map { Array($0.dropLast(samples.count)) }
            self.captureGeneration = generation
            self.silentFrames = silentFrames
            self.heardSpeech = heardSpeech
            self.action = action
            self.origin = origin
            self.transcriptPolicy = transcriptPolicy
            self.sticky = sticky
            confirmed = !origin.isAutomatic
            if action == nil, sticky == nil { terminalPane = activeWezTermPane(target) }
        }
    }

    typealias Phase = DictationPhase

    /// Called on the main thread whenever the dictation phase changes.
    var onPhase: ((Phase, String?) -> Void)?

    /// Called on the main thread while superwhisper processes a handed-off recording; nil when it is done.
    var onDelivery: ((DeliveryState?) -> Void)?
    var onHandoffBusy: (@MainActor @Sendable () -> Void)?

    private func reportDelivery(_ state: DeliveryState?) {
        log("delivery: \(state.map { "\($0)" } ?? "done")")
        DispatchQueue.main.async { self.onDelivery?(state) }
    }

    private func consume(_ stream: AsyncStream<CaptureFrame>) async {
        var seg = Segmenter(cfg: config.cfg)
        var silero = SileroStream()
        var lastSileroVoice = false
        var detectionHPF = HighPassFilter(cutoffHz: 80, sampleRate: rate)
        var echoCanceller = PlaybackEchoCanceller()
        var dictation: Dictation?
        var shown = Phase.idle
        var shownIcon: String?
        var session = MacDictationSession()
        var speechPrefix: SpeechPrefix?
        func endPhrase(_ outcome: String) {
            log(session.phraseLog(outcome: outcome, threshold: seg.threshold))
            session.phraseOutcome = ""
        }
        let wakeCont = cont
        func armRecordingKeys() {
            guard let d = dictation else { return }
            let sessionID = d.sessionID
            Hotkeys.begin(finishOnly: d.origin.isAutomatic) { wakeCont.yield(.command(sessionID)) }
        }
        let stopCheck = LatestRecognition<StopWordCheck.Result>(onSequence: { wakeCont.yield(.stopResult($0)) })
        let wordCheck = LatestRecognition<(session: UUID, agreed: Bool?)>()
        let speakerCheck = LatestRecognition<(session: UUID, verdict: SpeakerGate.Verdict)>()
        // A recording closed by an undoable stop. It keeps growing here until its ticket is decided.
        var held: Dictation?
        // The recording as its last undoable stop closed it.
        var stopped: Dictation?
        let stopListening = LatestRecognition<(session: UUID, heard: HeardStop?)>()
        let heldListening = LatestRecognition<(session: UUID, wentOn: Bool)>()
        var replaySamples = 0
        var replayBody: [Float]?
        var replayPlayback = 0, replaySuppressed = 0
        func prepareTarget(_ d: inout Dictation, proposedCut: Int? = nil) {
            guard d.action?.target != nil, d.heardSpeech, d.targetRead == nil, SpeakerGate.evaluator(config.cfg) == nil else { return }
            var audio = d.samples
            if let proposedCut {
                audio.removeLast(session.stopCutCount(proposedCut, from: audio, target: true))
            } else {
                MacDictationSession.trimSilence(&audio, frames: d.silentFrames, minSpeechMs: config.cfg.minSpeechMs)
            }
            guard audio.count >= frames(ms: config.cfg.minSpeechMs ?? 300) * frameLen else { return }
            let locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
            func read(_ audio: [Float]) -> SpeechPrefix {
                SpeechPrefix(locale: locale, complete: audio) { try await transcribeUnbounded($0, locale: $1) }
            }
            // Why: a stop word or the last 300 ms of silence may still be followed by a correction. Only recognize here.
            let body = d.targetPrefix == nil ? audio : TargetCommand.verificationAudio(audio, whisperRMS: seg.whisperRMS)
            d.targetRead = (read(body), d.targetPrefix.map { read($0 + audio) })
        }
        @discardableResult
        func submitAndArm(_ d: Dictation, cfg: DictationConfig, reason: String) -> Task<Void, Never>? {
            session.armFollowup(isAutomatic: d.origin.isAutomatic, hasAction: d.action != nil, options: cfg.noWakeWord)
            session.clearRecentSpeech()
            if Replay.enabled {
                replayBody = d.samples
                guard let ticket = d.hold.stop?.ticket, let resultMs = Replay.stopHoldResultMs else {
                    Replay.mark("cut\t\(reason)")
                    return nil
                }
                Replay.mark("hold")
                return Task {
                    try? await Task.sleep(for: .milliseconds(resultMs))
                    Replay.mark("result")
                    let verdict = await ticket.decide()
                    Replay.mark("verdict\t\(verdict)")
                }
            }
            return submit(d, cfg: cfg, reason: reason, whisperRMS: seg.whisperRMS)
        }
        /// Only a text voice-switch pastes itself can wait for a verdict.
        func canUndoStop(_ d: Dictation) -> Bool {
            guard d.action == nil, d.sticky == nil else { return false }
            if Replay.enabled { return Replay.stopHoldResultMs != nil }
            let cfg = config.cfg.dictation
            return cfg?.stopHold == true && superwhisperAutoPasteDisabled(cfg?.pasteMode, modeJsons: readSuperwhisperModeJsons())
        }
        var undoable = false
        var activeGeneration = localHistoryState.withLock { $0.generation }
        for await frame in stream {
            var previousSession = dictation?.sessionID
            func followSession() {
                guard previousSession != dictation?.sessionID else { return }
                previousSession = dictation?.sessionID
                undoable = dictation.map(canUndoStop) ?? false
                // Why: a retired word or speaker check can otherwise hold the next recording behind a slow recognizer.
                stopCheck.cancel()
                stopListening.cancel()
                wordCheck.cancel()
                speakerCheck.cancel()
            }
            defer { followSession() }
            let currentGeneration = localHistoryState.withLock { $0.generation }
            if activeGeneration != currentGeneration {
                speechPrefix = nil
                seg = Segmenter(cfg: config.cfg); silero = SileroStream(); lastSileroVoice = false; detectionHPF.reset(); echoCanceller.reset()
                dictation = nil; held = nil; session = MacDictationSession(); Hotkeys.end()
                activeGeneration = currentGeneration
                shown = .idle
                shownIcon = nil
                phaseCont.yield((.idle, nil))
            }
            let rawFrame: [Float]
            let reference: SystemAudioTap.Frame?
            let capturedVoice: Bool
            let stopSequence: Int?
            switch frame {
            case let .audio(samples, captured, playback, voice):
                guard captured == currentGeneration else { continue }
                rawFrame = samples
                reference = config.cfg.dictation?.echoCancellation == false ? nil : playback
                capturedVoice = voice
                stopSequence = nil
            case let .stopResult(sequence):
                rawFrame = []
                reference = nil
                capturedVoice = false
                stopSequence = sequence
            case .command, .shortcut:
                if case let .shortcut(_, captured) = frame, captured != currentGeneration { continue }
                if case let .command(id) = frame, id != dictation?.sessionID { continue }
                rawFrame = []
                reference = nil
                capturedVoice = false
                stopSequence = nil
            }
            if Replay.enabled { replaySamples += rawFrame.count }
            let generation = currentGeneration
            switch reference?.reset {
            case .clear:
                if reference?.samples == nil { echoCanceller.resetForMissingReference() }
                else { echoCanceller.reset() }
            case .outputChanged: echoCanceller.resetForOutputChange()
            case nil: break
            }
            let echo = reference.map { echoCanceller.process(mic: rawFrame, ref: $0.samples ?? [], voice: capturedVoice) }
            let playbackActive = echo?.playbackActive == true
            let playbackSuppressed = echo?.playbackSuppressed == true
            let halRequired = !playbackActive && voiceActivity.withLock { $0.device != 0 } && config.cfg.dictation?.echoCancellation != false
            if Replay.enabled && playbackActive {
                replayPlayback += 1
                if playbackSuppressed { replaySuppressed += 1 }
            }
            let input = echo?.speechInput
            let rawDetection = input?.detection ?? rawFrame
            let filteredDetection = detectionHPF.process(rawDetection)
            let f = playbackSuppressed ? rawDetection : filteredDetection
            let audioFrame = input?.recording ?? rawFrame
            session.advance(sampleCount: rawFrame.count)
            // Set where the user ended it on purpose (stop word or superwhisper's shortcut), so the HUD confirms it.
            var endedByUser = false
            var voiceOnset = false
            // Derived from `dictation` after every frame (defer covers each `continue`) instead of at each place that sets it.
            defer {
                let listening = dictation == nil && config.cfg.dictation != nil
                    && !playbackSuppressed && seg.sourceReady
                    && NoWakePolicy.onSpeech(config.cfg.dictation?.noWakeWord, idleSeconds: 0, inFollowupWindow: session.inFollowupWindow) != nil
                    && !session.phraseForOtherApp && (lastAutomaticBlock == nil || lastAutomaticBlock == Listener.noVoiceActivity)
                    && (voiceOnset || session.heardVoice(halRequired: halRequired))
                // Why: automatic capture often starts during the wake word. Its preview must change when the word is accepted.
                let phase: Phase = endedByUser ? .ended
                    : dictation.map { !$0.checks.sourceReady ? .idle
                        : !$0.confirmed ? .listening
                        : !$0.heardSpeech ? .waiting
                        : $0.stop.shouldPreview(quietFrames: max(seg.energySilent, $0.silentFrames)) ? .stopping
                        : $0.origin.isAutomatic ? .autoRecording : .recording }
                    ?? (listening ? .listening : session.inFollowupWindow && config.cfg.dictation?.noWakeWord?.followup == true ? .followup : .idle)
                // .ended hides itself after a moment; the idle that follows it is not a change.
                let icon = dictation?.action?.icon ?? dictation?.sticky?.appPath
                if phase != shown || icon != shownIcon, !(shown == .ended && phase == .idle),
                   localHistoryState.withLock({ $0.generation == generation }) {
                    shown = phase
                    if Replay.enabled { Replay.mark("phase\t\(phase)\t\(replaySamples * 1000 / Int(rate))") }
                    shownIcon = icon
                    phaseCont.yield((phase, icon))
                    if phase == .ended, !Replay.enabled { playStopSound() }
                }
            }
            func closeForDelivery(_ d: Dictation) -> Bool {
                dictation = nil; session.clearRecentSpeech(); seg.reset()
                if !silero.isAvailable { silero = SileroStream(); lastSileroVoice = false }
                // Why: Escape can arrive while a stop result is queued. The last check must also disarm the tap.
                if Hotkeys.end() == .cancel {
                    session.clearFollowup()
                    log("dictation cancelled \(sidField(d.sessionID))")
                    return false
                }
                guard d.checks.sourceReady else {
                    Replay.mark("no-local-voice")
                    log("dictation dropped: no independent voice during playback \(sidField(d.sessionID))")
                    return false
                }
                return localHistoryState.withLock { $0.generation == generation }
            }
            func finishStop(_ d: inout Dictation) -> Bool {
                guard let cut = d.stop.cut(sampleCount: d.samples.count, energySilentFrames: max(seg.energySilent, d.silentFrames),
                                           canSend: d.action != nil || d.sticky?.enter == true) else {
                    if let proposed = d.stop.proposedCut { prepareTarget(&d, proposedCut: proposed) }
                    return false
                }
                guard !StopWordCheck.mayBeResuming(d.samples, threshold: seg.threshold) else { return false }
                guard closeForDelivery(d) else { return true }
                // Why: Apple Speech drops かぎかっこ閉じ and starts ストップ where it began, so a cut by time lost the bracket
                // (2026-12-23). Where voice-switch pastes the text itself, keep the audio whole like the finish key does.
                if !Replay.enabled, d.action == nil, d.sticky == nil,
                   superwhisperAutoPasteDisabled(config.cfg.dictation?.pasteMode, modeJsons: readSuperwhisperModeJsons()) {
                    d.spokenStop = SpokenStop(words: config.cfg.stopWords ?? [], before: d.stop.textBefore)
                } else {
                    d.samples.removeLast(session.stopCutCount(cut, from: d.samples, target: d.action?.target != nil))
                }
                endedByUser = true
                log("dictation finished by stop word \(sidField(d.sessionID))")
                if d.heardSpeech, !d.samples.isEmpty { submitAndArm(d, cfg: config.cfg.dictation ?? DictationConfig(), reason: finishReasonToken("stop word")) }
                return true
            }
            if case .command = frame, var d = dictation {
                speechPrefix = nil
                guard closeForDelivery(d) else { continue }
                endedByUser = true
                guard d.heardSpeech else {
                    log("dictation cancelled: nothing said after the wake word \(sidField(d.sessionID))")
                    continue
                }
                MacDictationSession.trimSilence(&d.samples, frames: d.silentFrames, minSpeechMs: config.cfg.minSpeechMs)
                submitAndArm(d, cfg: config.cfg.dictation ?? DictationConfig(), reason: finishReasonToken("hotkey"))
                continue
            }
            if case let .shortcut(name, _) = frame {
                speechPrefix = nil
                guard dictation?.origin.isAutomatic != false else { continue }
                let action: WakeAction?
                if let name {
                    guard let configured = config.cfg.action(named: name) else { log("action hotkey ignored: \(name) is not in the config"); continue }
                    guard !handoffBusy.withLock({ $0 }) else { log("action skipped: previous dictation still in flight"); continue }
                    if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? []) { log("skipped: \(busy) is using the microphone"); continue }
                    action = configured
                } else {
                    guard config.cfg.dictation != nil, automaticWakeBlock(requireVoice: false) == nil else { continue }
                    action = nil
                }
                // Why: the preceding automatic recording must not become part of the new target's message.
                seg.reset()
                silero = SileroStream()
                lastSileroVoice = false
                detectionHPF.reset()
                session = MacDictationSession()
                var next = Dictation(samples: [], generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord),
                                     silentFrames: 0, heardSpeech: false, action: action)
                if action != nil, UserDefaults.standard.bool(forKey: soundKey) {
                    actionWakeChime?.play()
                    next.deafFrames = frames(ms: 600)
                }
                dictation = next
                armRecordingKeys()
                DictationJournal.note(next.sessionID, manual: true)
                let label = action.map { "action-hotkey \($0.name)" } ?? "manual-hotkey \(next.origin.fields)"
                log("dictation session: \(label) \(sidField(next.sessionID))")
                continue
            }
            if let stopSequence {
                if let result = stopCheck.take(sequence: stopSequence), var d = dictation {
                    d.stop.receive(result, session: d.sessionID, generation: generation)
                    if let rejected = d.stop.lastRejectedEnd {
                        log("stop check: rejected by resumedAt end=\(rejected.end * 1000 / Int(rate)) ms resumedAt=\(rejected.resumedAt * 1000 / Int(rate)) ms \(sidField(d.sessionID))")
                    }
                    if !finishStop(&d) { dictation = d }
                }
                continue
            }
            if f.isEmpty {
                speechPrefix = nil
                seg = Segmenter(cfg: config.cfg); silero = SileroStream(); lastSileroVoice = false; detectionHPF.reset(); dictation = nil; held = nil
                session = MacDictationSession(); Hotkeys.end()
                continue
            }
            if dictation == nil, playbackSuppressed { session.discardUnverifiedPlayback(&seg) }
            seg.adaptFloor = dictation == nil
            let hal = !playbackActive && capturedVoice
            let previousEnergy = seg.lastWasEnergy
            let energyWasQuiet = seg.energySilent > 0
            // Silero runs every frame: idle frames feed wake/HUD gates, active dictation tracks silence for fast stop confirmation.
            let sileroProbs = silero.push(f)
            if !silero.isAvailable {
                lastSileroVoice = false
            } else if !sileroProbs.isEmpty {
                lastSileroVoice = sileroProbs.contains { $0 >= SpeechGate.threshold }
            }
            let detectedVoice = silero.isAvailable ? lastSileroVoice : capturedVoice
            let referenceAudible = (echo?.refRms ?? 0) >= echoCanceller.config.silenceRefRms
            let event = seg.push(f, recording: audioFrame, voice: hal, playback: playbackActive,
                                 detectedVoice: detectedVoice, independent: !playbackSuppressed && echoCanceller.independent,
                                 referenceAudible: referenceAudible)
            let listensForWake = dictation?.origin.isAutomatic != false && !playbackSuppressed
            if listensForWake {
                for p in sileroProbs { seg.noteVoice(p) }
            }
            let energy = seg.lastWasEnergy
            let speaking = seg.lastWasSpeech
            if var h = held, let stop = h.hold.stop {
                h.hold.observe(voice: detectedVoice && !playbackSuppressed, own: seg.ownVoice, sampleCount: h.samples.count + audioFrame.count)
                let result = heldListening.take()
                if let result { Replay.mark("listened after\t\(result.wentOn)") }
                // Why: a wake word said after the stop opened its own recording, so the stop was meant.
                let replaceable = dictation?.origin.isAutomatic != false
                if let result, result.session == h.sessionID, h.hold.finishListening(wentOn: replaceable && result.wentOn) {
                    dictation = h
                    held = nil
                    // Why: at the end of the frame it would cancel the listening this frame starts, and no stop word would be heard again.
                    followSession()
                    session.clearSpeech(); session.clearFollowup()
                    armRecordingKeys()
                    log("dictation resumed: words after the stop word \(sidField(h.sessionID))")
                } else {
                    h.samples += audioFrame
                    if h.hold.startListening(sampleCount: h.samples.count, quiet: false) {
                        let samples = h.samples, sessionID = h.sessionID, stopWords = config.cfg.stopWords ?? []
                        let wakeWords = wakeSets(config.cfg).flatMap(\.words)
                        let locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
                        heldListening.submit { (sessionID, await wentOn(samples, after: stop.heard, stopWords: stopWords, wakeWords: wakeWords, locale: locale)) }
                    }
                    held = stop.ticket.verdict == nil ? h : nil
                    if held == nil { heldListening.cancel() }
                }
            }
            // Automatic capture starts before the wake word is complete. Keep probing the same utterance.
            var earlyMatch: (samples: [Float], transcript: Transcript, verdict: WakeVerdict, stt: Int)?
            let locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
            defer {
                // Why: feed the beginning of the utterance while it is still being spoken. Only a completed probe can decide.
                let next: [Float]?
                if let d = dictation, !d.origin.isAutomatic {
                    let window = seg.stopWindow(for: d.samples.count)
                    next = !undoable && !window.rolling && window.count >= Int(rate * 0.3) && energy && d.heardSpeech
                        && !d.stop.pending && !d.stop.heard && config.cfg.stopWords?.isEmpty == false
                        ? (speechPrefix == nil ? Array(d.samples.suffix(window.count)) : audioFrame) : nil
                } else {
                    next = listensForWake && seg.wakeAllowed ? seg.audioForNextProbe(continuing: speechPrefix != nil) : nil
                }
                if let next {
                    if speechPrefix == nil {
                        speechPrefix = SpeechPrefix(locale: locale) { try await transcribeUnbounded($0, locale: $1) }
                    }
                    speechPrefix?.feed(next)
                } else { speechPrefix = nil }
            }
            let probeBegan = Date()
            // Why: an awaited wake probe would delay the words that take a stop back past its paste.
            if listensForWake, held == nil, seg.wakeAllowed, event == nil,
               let probe = try? await seg.recognizeProbe(automatic: dictation?.origin.isAutomatic == true, {
                   let prepared = speechPrefix?.take($0, locale: locale)
                   speechPrefix = nil
                   return try await transcribe($0, locale: locale, prepared: prepared)
               }) {
                guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
                let tr = probe.transcript
                let stt = Int(Date().timeIntervalSince(probeBegan) * 1000)
                let early = wakeVerdict(tr, sets: wakeSets(config.cfg), tailSilentFrames: seg.probeSilentFrames, closed: false)
                if let early { earlyMatch = (probe.samples, tr, early, stt) }
                if !probe.reused {
                    let earlyOrigin = WakeOrigin(rule: .strict, inputIdleSeconds: Replay.enabled ? nil : MacInputActivity.idleSeconds())
                    log("dictation recognition: complete id=\(takeRecognitionId()) \(earlyOrigin.fields) \(sidField(nil))")
                }
                // No transcript text: this line is logged with noWakeWord on too.
                log("wake probe: sttMs=\(stt) energySilentMs=\(seg.energySilent * 30) silentMs=\(seg.tailSilentFrames * 30) sileroSilentMs=\(seg.voiceSilentMs.map(String.init) ?? "-") bufMs=\(probe.samples.count * 1000 / Int(rate)) reused=\(probe.reused) hit=\(early != nil)")
            }
            var heardDuringAutomatic: Transcript?
            var automaticBegan: Date?
            if dictation?.origin.isAutomatic == true {
                let audio: (samples: [Float], closed: Bool)? = switch event {
                case let .utterance(u)?: (u, true)
                case let .head(u)?: (u, false)
                default: nil
                }
                var replaceAutomatic = earlyMatch != nil
                if let audio, seg.wakeAllowed {
                    automaticBegan = Date()
                    heardDuringAutomatic = try? await transcribe(audio.samples, locale: Locale(identifier: config.cfg.locale ?? "ja_JP"))
                    guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
                    if let heardDuringAutomatic {
                        replaceAutomatic = wakeVerdict(heardDuringAutomatic, sets: wakeSets(config.cfg), tailSilentFrames: 0, closed: audio.closed) != nil
                    }
                }
                if replaceAutomatic {
                    guard Hotkeys.disarmForReplacement() else { continue }
                    // Why: a wake word heard as other words reopened a finished recording, and its text would be lost here.
                    if let stopped, stopped.sessionID == dictation?.sessionID {
                        submitAndArm(stopped, cfg: config.cfg.dictation ?? DictationConfig(), reason: finishReasonToken("stop word"))
                    }
                    dictation = nil; session.clearSpeech()
                    log("dictation session: automatic replaced by wake word")
                }
            }
            if var d = dictation {
                if session.hasSpeech, !session.phraseOutcome.isEmpty { endPhrase("dictation opened \(d.origin.fields) \(sidField(d.sessionID))") }
                let dc = config.cfg.dictation ?? DictationConfig()
                let onset = (energy && energyWasQuiet) || (speaking && d.silentFrames > 0)
                if d.action?.target != nil {
                    d.targetPlayback.observe(playing: playbackActive, audible: referenceAudible, speaking: speaking, onset: onset)
                }
                let plainInput = !capturedVoice && d.action == nil && d.sticky == nil
                let possibleEcho = plainInput && playbackActive && !echoCanceller.independent && d.heardSpeech && !d.origin.isAutomatic
                let local = plainInput && !playbackActive && !seg.mixedWithPlayback
                let transient = local && onset && d.heardSpeech && d.stop.possibleTransient(
                    f, threshold: seg.threshold, rms: seg.lastRms, quietFrames: d.silentFrames, detectedVoice: detectedVoice)
                let frameStart = d.heardSpeech ? d.samples.count : 0
                let newVoice = !playbackActive && detectedVoice && !(local && d.stop.sileroTail)
                let effectiveSpeaking = energy || hal || newVoice
                d.stop.observeFrame(onset: onset, speaking: effectiveSpeaking,
                                    possibleEcho: possibleEcho, at: frameStart,
                                    possibleTransient: transient, previewShown: shown == .stopping, backgroundRMS: local ? seg.lastRms : nil)
                d.samples += audioFrame
                let sileroWasQuiet = d.stop.sileroQuiet
                d.silentFrames = speaking ? 0 : d.silentFrames + 1
                if speaking { d.targetRead = nil }
                for p in sileroProbs { d.stop.noteSilero(p, threshold: SpeechGate.threshold, energy: energy, at: frameStart) }
                if d.origin.isAutomatic {
                    let ready = d.checks.sourceReady
                    d.checks.observe(playback: playbackActive, independent: seg.heardIndependent)
                    if !ready && d.checks.sourceReady { armRecordingKeys() }
                }
                let speakerEval = SpeakerGate.evaluator(config.cfg)
                if d.origin.isAutomatic, speakerEval != nil, let spk = speakerCheck.take(), spk.session == d.sessionID {
                    switch spk.verdict {
                    case .reject(let score, let threshold, let voicedMs):
                        dictation = nil; session.clearRecentSpeech(); session.armOtherSpeakerCooldown(ms: 1500); Hotkeys.end()
                        log("dictation cancelled: automatic audio was another speaker score=\(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), score)) threshold=\(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), threshold)) voicedMs=\(voicedMs) \(sidField(d.sessionID))")
                        continue
                    case .accept:
                        d.speakerConfirmed = true
                    case .unconfigured, .tooShort:
                        break
                    }
                }
                if !d.confirmed, let check = wordCheck.take(), check.session == d.sessionID {
                    d.checks.agreement = check.agreed
                }
                if !d.confirmed, d.checks.confirmedWords, speakerEval == nil || d.speakerConfirmed {
                    d.confirmed = true
                    log("dictation session: automatic confirmed by agreed words \(sidField(d.sessionID))")
                }
                if d.origin.isAutomatic, d.checks.sourceReady, let speakerEval, !d.speakerConfirmed, !speakerCheck.pending {
                    let thresholdSamples = d.speakerCheckedSamples == 0 ? Int(rate * 1.5) : d.speakerCheckedSamples + Int(rate * 1.2)
                    if d.samples.count >= thresholdSamples {
                        d.speakerCheckedSamples = d.samples.count
                        let samples = d.samples, sessionID = d.sessionID
                        speakerCheck.submit {
                            await Task.detached { (sessionID, speakerEval(samples)) }.value
                        }
                    }
                }
                let wordInterval = d.checkedSamples == 0 ? Int(rate * 0.6) : Int(rate * 0.5)
                if !d.confirmed, d.checks.sourceReady, d.checks.needsProbe, !wordCheck.pending, d.samples.count - d.checkedSamples >= wordInterval {
                    d.checkedSamples = d.samples.count
                    let samples = d.samples, session = d.sessionID, locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
                    wordCheck.submit { (session, (try? await agreedWordCount(samples, locale: locale)).map { $0 >= NoWakePolicy.minAgreedCharacters }) }
                }
                let stopWords = config.cfg.stopWords ?? []
                // Why: the wait before the first word is cut away then, and the hold counts samples from the start.
                if undoable, d.heardSpeech {
                    d.hold.observe(voice: energy && !d.stop.sileroQuiet, own: seg.ownVoice, sampleCount: d.samples.count)
                    if case let .utterance(phrase)? = event { d.hold.closePhrase(count: phrase.count, sampleCount: d.samples.count) }
                    if let result = stopListening.take(), result.session == d.sessionID {
                        let ticket = d.hold.finishListening(heard: result.heard)
                        Replay.mark("listened\t\(ticket != nil)")
                        if let ticket {
                            guard closeForDelivery(d) else { continue }
                            endedByUser = true
                            log("dictation finished by stop word \(sidField(d.sessionID))")
                            var said = d
                            said.spokenStop = SpokenStop(words: stopWords, before: result.heard?.before ?? "")
                            let delivery = submitAndArm(said, cfg: dc, reason: finishReasonToken("stop word"))
                            // Why: a recording dropped on the way never asks for the verdict, and the held one would wait forever.
                            Task { await delivery?.value; _ = await ticket.decide() }
                            d.delivery = delivery
                            held = d
                            stopped = said
                            stopped?.delivery = delivery
                            stopped?.hold = StopHold()
                            continue
                        }
                    }
                    if seg.commandAllowed, !stopWords.isEmpty,
                       d.hold.startListening(sampleCount: d.samples.count, quiet: seg.energySilent > 0 || d.stop.sileroQuiet || seg.isSkipping) {
                        let samples = d.samples, sessionID = d.sessionID, phrase = d.hold.phrase(sampleCount: samples.count)
                        stopListening.submit { (sessionID, await endsWithStopWord(samples, phrase: phrase, stopWords: stopWords, locale: locale)) }
                    }
                }
                session.advanceStopCheck(sampleCount: rawFrame.count)
                if finishStop(&d) { continue }
                if case let .utterance(audio)? = event {
                    d.stop.closeUtterance(audio.count, in: d.samples)
                }
                let closedCount: Int? = switch event {
                case let .utterance(u)?, let .tail(u)?: u.count
                default: nil
                }
                let window = seg.stopWindow(for: d.samples.count, closed: closedCount)
                let extended = closedCount.map { window.count > $0 } ?? false
                let stopAudio: (u: [Float], heard: Transcript?, kind: String)? = switch event {
                case _ where closedCount != nil && (extended || heardDuringAutomatic == nil)
                    && !d.stop.shouldRecheckClosed(window.count, at: d.samples.count, energySilentFrames: seg.energySilent): nil
                case .utterance? where extended, .tail? where extended:
                    (Array(d.samples.suffix(window.count)), nil, "utterance")
                case let .utterance(u)?: (u, heardDuringAutomatic, "utterance")
                case let .tail(u)?: (u, nil, "tail")
                default: d.heardSpeech && d.silentFrames < frames(ms: config.cfg.hangoverMs ?? 300)
                    && d.stop.shouldProbe(sampleCount: d.samples.count, energySilentFrames: seg.energySilent,
                                          sileroWasQuiet: sileroWasQuiet, skipping: seg.isSkipping,
                                          fading: energy && !window.rolling && StopWordCheck.mayBeEnding(f, threshold: seg.threshold))
                    ? (Array(d.samples.suffix(window.count)), nil, "window") : nil
                }
                if let stopAudio, !undoable, seg.commandAllowed, let words = config.cfg.stopWords, !words.isEmpty {
                    let quiet = d.action?.target != nil || config.cfg.dictation?.noWakeWord?.enabled == true
                    let sessionID = d.sessionID
                    let clipped = d.samples.count > stopAudio.u.count && (extended || stopAudio.kind != "utterance")
                    let prepared = stopAudio.heard == nil ? speechPrefix?.take(stopAudio.u, locale: locale) : nil
                    speechPrefix = nil
                    let isolatedTail: [Float]? = if case let .utterance(u)? = event, extended { u } else { nil }
                    stopCheck.submit {
                        let match = await stopWordCut(stopAudio.u, heard: stopAudio.heard, stopWords: words, locale: locale, quiet: quiet,
                                                      kind: stopAudio.kind, clipped: clipped, sessionID: sessionID, prepared: prepared,
                                                      isolatedTail: isolatedTail)
                        return (sessionID, generation, match)
                    }
                    d.stop.start(at: d.samples.count)
                    session.resetStopCheck()
                }
                guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
                if !d.heardSpeech {
                    // HAL and Silero may both still be reacting to the wake word. New energy can start the body immediately.
                    if sileroProbs.contains(where: { $0 < 0.35 }) { d.awaitingWakeRelease = false }
                    let voice = silero.isAvailable ? !d.awaitingWakeRelease && sileroProbs.contains { $0 >= SpeechGate.threshold } : nil
                    if MacDictationSession.startsBody(energy: energy, hal: hal, voice: voice, chime: d.deafFrames > 0) {
                        // Drop the wait before the text, keeping a preroll so the first syllable is whole.
                        MacDictationSession.trimPreroll(&d.samples, targetPrefix: &d.targetPrefix, prerollMs: config.cfg.prerollMs)
                        d.heardSpeech = true
                    }
                    if d.deafFrames > 0 { d.deafFrames -= 1 }
                }
                let silenceMs = d.silentFrames * frameLen * 1000 / Int(rate)
                let endSilence = (d.origin.isAutomatic ? dc.noWakeWord?.endSilenceMs : nil) ?? dc.endSilenceMs ?? 1200
                if !d.stop.heard, !d.stop.pending, silenceMs >= 300, silenceMs < endSilence, endSilence - silenceMs <= 300 {
                    prepareTarget(&d)
                }
                dictation = d
                if !d.heardSpeech {
                    let startTimeoutMs = dc.startTimeoutMs ?? 3000
                    let maxWaitSamples = Int(rate) * max(startTimeoutMs * 2, 10_000) / 1000
                    if silenceMs >= startTimeoutMs || d.samples.count >= maxWaitSamples {
                        dictation = nil; session.clearRecentSpeech(); seg.reset(); Hotkeys.end()
                        log("dictation cancelled: nothing said after the wake word \(sidField(d.sessionID))")
                    }
                    continue
                }
                // A short silence timeout must not submit a provisional stop word as text.
                let atLimit = d.samples.count > Int((dc.maxSeconds ?? 60) * rate)
                let listened = !undoable || d.hold.settled
                guard d.stop.shouldEnd(silent: silenceMs >= endSilence && listened, atLimit: atLimit, sampleCount: d.samples.count) else { continue }
                let reason = atLimit ? "maxSeconds" : "\(silenceMs) ms silence"
                MacDictationSession.trimSilence(&d.samples, frames: d.silentFrames, minSpeechMs: config.cfg.minSpeechMs)
                if !atLimit, !d.origin.isAutomatic, d.action == nil, d.sticky == nil, d.stop.alignPreroll, d.samples.count > frameLen {
                    d.samples.removeFirst(frameLen)
                }
                // A whole maxSeconds with no word Apple Speech and Whisper agreed on was the room, not a voice. Lift the floor
                // as an idle over-cap head with no wake does; otherwise the next frame reads the same noise as speech and
                // reopens a session at once, and the mic HUD never leaves (model: .claude/skills/verify-hud-noise).
                if reason == "maxSeconds", d.origin.isAutomatic, !d.confirmed { rebaseFloorAfterNoWake(&seg) }
                let endThreshold = seg.threshold
                let endFloor = seg.noiseFloor
                let endEnergySilentMs = seg.energySilent * frameLen * 1000 / Int(rate)
                guard closeForDelivery(d) else { continue }
                log(String(format: "dictation ended by %@ after %ld ms of audio threshold=%.4f floor=%.4f energySilentMs=%ld %@",
                           reason, d.samples.count * 1000 / Int(rate), endThreshold, endFloor, endEnergySilentMs, sidField(d.sessionID)))
                submitAndArm(d, cfg: dc, reason: finishReasonToken(reason))
                continue
            }
            if speaking && !playbackSuppressed {
                let voice = playbackActive ? detectedVoice : seg.voiceSilentMs == 0
                session.noteSpeech(energy: energy, hal: hal, voice: voice, rms: seg.lastRms)
            } else if session.hasSpeech {
                session.noteGap(rms: seg.lastRms)
                if session.phraseGapExpired(hangoverMs: config.cfg.hangoverMs) {
                    if !session.phraseOutcome.isEmpty { endPhrase(session.phraseOutcome) }
                    session.finishIdlePhrase(sourceReady: seg.sourceReady)
                }
            }
            session.appendRecent(audioFrame, prerollMs: config.cfg.prerollMs, sourceReady: seg.sourceReady)
            let options = config.cfg.dictation?.noWakeWord
            // Starts even while the user types or moves the mouse; input idle no longer gates it.
            // Same short-circuit order as the single condition it replaces, so each clause can name itself in the phrase line.
            let longEnough = session.readyForAutomaticStart(halRequired: halRequired, sileroAvailable: silero.isAvailable, minSpeechMs: config.cfg.minSpeechMs)
            let modeSet = !(config.cfg.dictation?.superwhisperMode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Why: keep the first indication through gaps in this phrase; 30 ms frames can miss a 32 ms score.
            let onset = previousEnergy && energy && (!halRequired || hal) && sileroProbs.contains { $0 >= SpeechGate.threshold }
            voiceOnset = !longEnough && !playbackActive && session.hasSpeech && (onset || shown == .listening)
                && modeSet && options?.enabled == true && !session.inOtherSpeakerCooldown && automaticWakeBlock(requireVoice: false) == nil
            let idle = speaking && longEnough && modeSet && !session.inOtherSpeakerCooldown
                ? (Replay.enabled ? 0 : MacInputActivity.idleSeconds()) : nil
            let origin = idle.flatMap { NoWakePolicy.onSpeech(options, idleSeconds: $0, inFollowupWindow: session.inFollowupWindow) }
            if speaking {
                session.phraseOutcome = !longEnough ? "shorter than minSpeechMs"
                    : session.inOtherSpeakerCooldown ? "automatic wake blocked: other speaker cooldown"
                    : !modeSet ? "superwhisperMode unset"
                    : idle == nil ? "input idle unavailable" : origin == nil ? "NoWakePolicy.onSpeech nil" : "allowed but no audio"
            }
            if let origin, earlyMatch == nil, heardDuringAutomatic == nil {
                if session.phraseForOtherApp {
                    session.phraseOutcome = "automatic wake blocked: phrase began while another app held the microphone"
                } else if !seg.sourceReady {
                    session.phraseOutcome = "automatic wake blocked: no independent voice during playback"
                } else if !automaticWakeAllowed(playbackActive: playbackActive, playbackSuppressed: playbackSuppressed) {
                    if lastAutomaticBlock == Listener.noVoiceActivity { session.holdPhraseForVoice() }
                    if let block = lastAutomaticBlock, (config.cfg.skipWhileMicInUseBy ?? []).contains(where: { block == Listener.micHeldBy($0) }) { session.phraseForOtherApp = true }
                    session.phraseOutcome = "automatic wake blocked: \(lastAutomaticBlock ?? "-")"
                } else {
                    // The whole phrase with its preroll, even when it overlaps typing, after a phrase the gate held back.
                    let held = session.takeHeldPhrase()
                    if !held.isEmpty { log("dictation session: automatic keeps \(held.count * 1000 / Int(rate)) ms held for voice activity") }
                    let samples = held + session.recent
                    if !samples.isEmpty {
                        // Finish only: the user is mid-task elsewhere and their Escape belongs to that app. The finish key is the manual
                        // stop for when the stop word is misheard.
                        dictation = Dictation(samples: samples, generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: true, origin: origin)
                        let playing = playbackActive || seg.mixedWithPlayback
                        dictation?.checks.observe(playback: playing, independent: !playing || seg.heardIndependent)
                        if Replay.enabled { Replay.mark("auto-open") }
                        if dictation?.checks.sourceReady == true { armRecordingKeys() }
                        log("dictation session: automatic \(origin.fields) \(sidField(dictation?.sessionID))")
                        endPhrase("session opened \(sidField(dictation?.sessionID))")
                        continue
                    }
                }
            }
            if let (buf, tr, early, stt) = earlyMatch {
                let hit = early.start
                let earlyAction = early.action
                let start = config.cfg.dictation == nil && earlyAction == nil ? nil : hit
                guard start != nil || hit == nil else { continue } // a continuing transcript without dictation is not a wake
                if earlyAction != nil, handoffBusy.withLock({ $0 }) { log("action skipped: previous dictation still in flight"); continue }
                if !Replay.enabled, earlyAction == nil, let excluded = config.cfg.dictation?.excludeBundleIDs, !excluded.isEmpty,
                   let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, excluded.contains(id) {
                    log("dictation skipped: \(id) is excluded"); continue
                }
                if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? []) { log("skipped: \(busy) is using the microphone"); continue }
                if earlyAction?.target == nil, config.cfg.dictation?.noWakeWord?.enabled != true { log("early: \(tr.text)\(earlyAction.map { " action=\($0.name)" } ?? "")  [buf \(buf.count * 1000 / Int(rate)) ms, stt \(stt) ms]") }
                let stickyCapture: StickySession? = early.sticky ? await MainActor.run { captureStickyTarget(config.cfg.macOS) } : nil
                guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
                let awaitingWakeRelease = seg.voiceSilentMs == 0
                let targetPlayback = seg.targetPlayback
                seg.reset()
                if let start {
                    dictation = Dictation(samples: trimmed(buf, cutAt: start.cutAt), generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: true, action: earlyAction, wakeAudio: buf, sticky: stickyCapture)
                    log("dictation started early (cut at \(Int(start.cutAt * 1000)) ms)\(earlyAction.map { " action=\($0.name)" } ?? "")")
                    armRecordingKeys()
                } else if config.cfg.dictation != nil || earlyAction != nil {
                    dictation = Dictation(samples: [], generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: false, action: earlyAction, wakeAudio: buf, sticky: stickyCapture)
                    dictation?.awaitingWakeRelease = awaitingWakeRelease
                    if earlyAction != nil, UserDefaults.standard.bool(forKey: soundKey) {
                        actionWakeChime?.play()
                        dictation?.deafFrames = frames(ms: 600)
                    }
                    log("dictation started early (waiting for text)\(earlyAction.map { " action=\($0.name)" } ?? "")")
                    armRecordingKeys()
                } else {
                    Macrowhisper.prepare(config.cfg.macrowhisper)
                    Platform.runMacAction(config.cfg)
                }
                if earlyAction?.target != nil { dictation?.targetPlayback = targetPlayback }
                continue
            }
            guard let event, seg.wakeAllowed else { continue }
            // Only a dictation listens for a stop word at the end of a long utterance.
            if case .tail = event { continue }
            let (u, isHead) = switch event { case let .utterance(u): (u, false); case let .head(u): (u, true); case .tail: ([], false) }
            if !Replay.enabled {
                config.reloadIfChanged()
                DictationJournal.bind(config.cfg.dictation?.journalDir, journalTaskFile: config.cfg.dictation?.journalTaskFile,
                                      fallback: journalFallback)
            }
            seg.cfg = config.cfg
            let transcript: Transcript
            let began = automaticBegan ?? Date()
            do {
                if let heardDuringAutomatic { transcript = heardDuringAutomatic }
                else { transcript = try await transcribe(u, locale: Locale(identifier: config.cfg.locale ?? "ja_JP")) }
            } catch {
                log(config.cfg.dictation?.noWakeWord?.enabled == true ? "transcribe failed" : "transcribe failed: \(error)")
                // Over-cap head that timed out / failed STT: same trap as empty/no-wake; lift the floor (Windows RebaseFloor).
                if isHead { rebaseFloorAfterNoWake(&seg) }
                continue
            }
            guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
            let t = transcript.text
            let strictMatch = speaksWake(transcript)
            let relaxed = !strictMatch && !isHead && !transcript.beginsWithQuote && config.cfg.dictation?.noWakeWord?.relaxedReadingDistance2 == true
                && !(config.cfg.dictation?.superwhisperMode?.isEmpty ?? true)
                && macRelaxedWake(t, wakeWords: config.cfg.wakeWords)
            let recognitionOrigin = WakeOrigin(rule: relaxed ? .relaxedD2 : .strict, inputIdleSeconds: Replay.enabled ? nil : MacInputActivity.idleSeconds())
            let recognitionId = takeRecognitionId()
            if !isHead { WakeMissLabel.shared.observe(id: recognitionId, origin: recognitionOrigin, at: Date()) }
            log("dictation recognition: complete id=\(recognitionId) \(recognitionOrigin.fields) \(sidField(nil))")
            // Logged too, so misses that transcribe to nothing are visible when tuning.
            guard !t.isEmpty else {
                if config.cfg.dictation?.noWakeWord?.enabled != true { log("heard: (empty, \(u.count * 1000 / Int(rate)) ms)") }
                if !isHead { keepMiss(u, text: "", dir: config.cfg.dictation?.missCaptureDir) }
                // Over-cap head with no text: same trap as steady noise; lift the floor (Windows RebaseFloor).
                if isHead { rebaseFloorAfterNoWake(&seg) }
                continue
            }
            let stopWords = config.cfg.stopWords ?? []
            if !isHead, stopWords.map(normalize).contains(t), stopWordStart(transcript, stopWords: stopWords) != nil {
                if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? []) {
                    // Only when observed busy. Prefer a stop-only URL: mic state can change before delivery.
                    if config.cfg.dictation?.noWakeWord?.enabled != true { log("heard: \(t)  -> stop \(busy)") }
                    Platform.runMacAction(config.cfg, stop: true)
                } else {
                    if config.cfg.dictation?.noWakeWord?.enabled != true { log("heard: \(t)  (stop word, nothing is recording)") }
                }
                continue
            }
            let verdict = wakeVerdict(transcript, sets: wakeSets(config.cfg), tailSilentFrames: 0, closed: !isHead)
            let hit = verdict != nil && verdict?.action == nil && verdict?.start == nil
            if verdict == nil, !isHead { keepMiss(u, text: t, dir: config.cfg.dictation?.missCaptureDir) }
            // Utterance length shows whether the VAD holds on past the word; stt is recognizer time.
            if verdict?.action?.target == nil, config.cfg.dictation?.noWakeWord?.enabled != true { log("heard: \(t)\(hit ? "  -> wake" : "")  [utt \(u.count * 1000 / Int(rate)) ms, stt \(Int(Date().timeIntervalSince(began) * 1000)) ms]") }
            let start = verdict?.action != nil || config.cfg.dictation == nil ? nil : verdict?.start
            if let action = verdict?.action {
                guard !handoffBusy.withLock({ $0 }) else {
                    log("action skipped: previous dictation still in flight"); continue
                }
                if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? []) {
                    log("skipped: \(busy) is using the microphone"); continue
                }
                if let start = verdict?.start {
                    dictation = Dictation(samples: trimmed(u, cutAt: start.cutAt), generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: true,
                                          action: action, wakeAudio: u)
                    log("dictation started (cut at \(Int(start.cutAt * 1000)) ms) -> action \(action.name)")
                } else {
                    dictation = Dictation(samples: [], generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: false, action: action, wakeAudio: u)
                    if UserDefaults.standard.bool(forKey: soundKey) {
                        actionWakeChime?.play()
                        dictation?.deafFrames = frames(ms: 600)
                    }
                    log("dictation started (waiting for text) -> action \(action.name)")
                }
                if action.target != nil { dictation?.targetPlayback = seg.targetPlayback }
                armRecordingKeys()
                continue
            }
            if !hit && start == nil && relaxed, recognitionOrigin.inputIdleSeconds != nil,
               automaticWakeAllowed(playbackActive: playbackActive, playbackSuppressed: playbackSuppressed) {
                dictation = Dictation(samples: [], generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: false, origin: recognitionOrigin)
                armRecordingKeys()
                log("dictation session: wake-only \(recognitionOrigin.fields) \(sidField(dictation?.sessionID))")
                continue
            }
            // Over-cap head and recognizer found no wake: steady noise must not keep skipping forever (Windows RebaseFloor).
            if isHead && start == nil {
                rebaseFloorAfterNoWake(&seg)
                continue
            }
            guard hit || start != nil else { continue }
            if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? []) {
                // superwhisper://record toggles, so firing while it records would stop it; a dictation
                // started then would be the user's speech already being recorded by superwhisper.
                log("skipped: \(busy) is using the microphone"); continue
            }
            // People pause after the wake word ("音声入力、…"), which ends the utterance at the wake word alone.
            // With dictation on, a lone wake word therefore opens a dictation that waits for the text.
            guard start != nil || config.cfg.dictation != nil else {
                Macrowhisper.prepare(config.cfg.macrowhisper)
                Platform.runMacAction(config.cfg)
                continue
            }
            if !Replay.enabled, let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
               config.cfg.dictation?.excludeBundleIDs?.contains(id) == true {
                log("dictation skipped: \(id) is excluded"); continue
            }
            let stickyCapture: StickySession? = verdict?.sticky == true ? await MainActor.run { captureStickyTarget(config.cfg.macOS) } : nil
            guard localHistoryState.withLock({ $0.generation == generation }) else { continue }
            if let start {
                dictation = Dictation(samples: trimmed(u, cutAt: start.cutAt), generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: true, sticky: stickyCapture)
                log("dictation started (cut at \(Int(start.cutAt * 1000)) ms)")
            } else {
                dictation = Dictation(samples: [], generation: generation, transcriptPolicy: AutomaticTranscriptPolicy(config.cfg.dictation?.noWakeWord), silentFrames: 0, heardSpeech: false, sticky: stickyCapture)
                // Only here: in a one-breath dictation the user is already talking and the sound would be recorded.
                if !Replay.enabled, UserDefaults.standard.bool(forKey: soundKey) {
                    NSSound(named: "Tink")?.play()
                    dictation?.deafFrames = frames(ms: 600) // frames queued during STT predate the sound, so leave margin
                }
                log("dictation started (waiting for text)")
            }
            armRecordingKeys()
        }
        if Replay.enabled {
            while let ticket = held?.hold.stop?.ticket, ticket.verdict == nil { try? await Task.sleep(for: .milliseconds(10)) }
            guard !stopCheck.pending, dictation == nil else { log("replay: unfinished dictation or stop check"); exit(1) }
            Replay.mark("drained")
            Replay.mark("playback\t\(replayPlayback)\t\(replaySuppressed)")
            // Transcribe the cut body after the timed run, without invoking any delivery or history code.
            if let replayBody, !replayBody.isEmpty {
                let body = try? await transcribe(replayBody, locale: Locale(identifier: config.cfg.locale ?? "ja_JP"))
                Replay.mark("body\t\(body?.text ?? "")")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Replay.mark("end"); exit(0) }
        }
    }

    private func speaksWake(_ transcript: Transcript) -> Bool {
        wakeVerdict(transcript, sets: wakeSets(config.cfg), tailSilentFrames: 0, closed: true) != nil
    }

    /// Checked on every voiced frame, so only a change of reason is logged.
    private var lastAutomaticBlock: String?

    private func automaticWakeAllowed(playbackActive: Bool = false, playbackSuppressed: Bool = false) -> Bool {
        let block = automaticWakeBlock(playbackActive: playbackActive, playbackSuppressed: playbackSuppressed)
        if let block, block != lastAutomaticBlock { log("automatic wake blocked: \(block)") }
        lastAutomaticBlock = block
        return block == nil
    }

    private func automaticWakeBlock(playbackActive: Bool = false, playbackSuppressed: Bool = false, requireVoice: Bool = true) -> String? {
        if localHistoryState.withLock({ $0.busy }) { return "previous recording still transcribing" }
        if playbackActive {
            if playbackSuppressed { return "playback echo suppressed" }
        } else if requireVoice && config.cfg.dictation?.echoCancellation != false && !voiceRecentlyActive() {
            return Listener.noVoiceActivity
        }
        if let busy = micInUse(by: config.cfg.skipWhileMicInUseBy ?? [], failClosed: true) { return Listener.micHeldBy(busy) }
        if let excluded = config.cfg.dictation?.excludeBundleIDs, !excluded.isEmpty {
            guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return "frontmost app unknown" }
            if excluded.contains(id) { return "\(id) is excluded" }
        }
        return nil
    }

    private func restart() { halt(); attemptStart() }

    private func attemptStart() {
        do { try start(); restartError = nil } catch {
            // One log line per distinct error, the retry repeats every 10 s while the device is away.
            if restartError != "\(error)" { restartError = "\(error)"; log("restart failed, retrying every 10 s: \(error)") }
            // The one recovery seen in the field (2026-10-03 log) went through a fresh engine; start() builds one when the route is unset.
            activeRoute = nil
            if !retryScheduled {
                retryScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self else { return }
                    self.retryScheduled = false
                    if self.wanted, !self.running { self.attemptStart() }
                }
            }
        }
        onRestart?()
    }

    private func claimLocalHistory(_ d: Dictation) -> Int? {
        localHistoryState.withLock { state -> Int? in
            guard !state.busy && state.generation == d.captureGeneration else { return nil }
            state.busy = true
            return state.generation
        }
    }

    private func storeLocal(_ d: Dictation) async {
        guard let generation = claimLocalHistory(d) else { log("local history transcription busy; recording discarded \(sidField(d.sessionID))"); return }
        defer { localHistoryState.withLock { $0.busy = false } }
        await transcribeToHistory(d, generation: generation)
    }

    private func transcribeToHistory(_ d: Dictation, generation: Int) async {
        let historyGeneration = d.historyGeneration
        do {
            let transcript = try await transcribe(d.samples, locale: Locale(identifier: config.cfg.locale ?? "ja_JP"))
            guard localHistoryState.withLock({ $0.generation == generation }) else { return }
            log("dictation recognition: complete id=\(takeRecognitionId()) \(d.origin.fields) \(sidField(d.sessionID))")
            let text = d.spokenStop.removed(from: transcript.runs.map(\.text).joined())
            if d.origin.isAutomatic || d.action != nil {
                // Why: an unverified action may be recovered locally, never redirected to another recipient.
                DictationJournal.note(d.sessionID, delivery: d.action == nil ? .history : .action)
                DictationHistory.shared.add(id: d.sessionID, text: text, origin: d.origin, expectedGeneration: historyGeneration, policy: d.transcriptPolicy)
                return
            }
            let pasteRules = config.cfg.dictation?.pasteRules ?? PasteRules()
            await deliverThenJournal(id: d.sessionID, text: text, origin: d.origin, expectedGeneration: historyGeneration, policy: d.transcriptPolicy) {
                if let sticky = d.sticky {
                    sticky.pasteRules = pasteRules
                    func current() -> Bool {
                        localHistoryState.withLock { $0.generation == generation } && DictationHistory.shared.generation == historyGeneration
                    }
                    await deliverSticky(sticky, text: text, stillCurrent: current)
                    if sticky.state.deliveries == 0 && (Task.isCancelled || !current()) { return nil }
                    return sticky.journalDelivery
                }
                await waitForPasteIdle()
                let target = d.target
                let pasted = replaceForPaste(text, pasteRules)
                return .reached(.paste, delivered: await MainActor.run { pasteDictation(pasted, target: target) })
            }
        } catch { log("local history transcription failed") }
    }

    /// Words after the stop word reopened the recording: this delivery leaves no text behind.
    private func takenBack(_ d: Dictation) async -> Bool {
        guard await d.hold.stop?.ticket.decide() == .discard else { return false }
        log("dictation taken back: words after the stop word \(sidField(d.sessionID))")
        reportDelivery(nil)
        return true
    }

    private func claimHandoff(_ d: Dictation) -> Bool {
        let claimed = handoffBusy.withLock { busy in
            defer { busy = true }
            return !busy
        }
        if claimed { return true }
        log("dictation dropped: previous one still in flight \(sidField(d.sessionID))")
        if d.action == nil, d.sticky == nil, let onHandoffBusy { DispatchQueue.main.async(execute: onHandoffBusy) }
        return false
    }

    /// The delivery it started, or nil when the recording was dropped.
    private func submit(_ d: Dictation, cfg: DictationConfig, reason: String, whisperRMS: Float?) -> Task<Void, Never>? {
        let captured = d.captureGeneration
        guard localHistoryState.withLock({ $0.generation == captured }) else { return nil }
        let token = finishReasonToken(reason)
        DictationJournal.note(d.sessionID, endReason: token, recordingSeconds: Double(d.samples.count) / rate, focus: d.target.map(DictationJournal.focus(of:)))
        log("dictation session: end reason=\(token) \(d.origin.fields) seconds=\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(d.samples.count) / rate)) \(sidField(d.sessionID))")
        // A wake word followed straight by the stop word leaves a few frames. Superwhisper returns nothing for them and
        // the 30 s wait holds the handoff lock, so the next wake dictation and every automatic session behind it stall.
        if d.samples.count < frames(ms: config.cfg.minSpeechMs ?? 300) * frameLen {
            log("dictation dropped: audio shorter than minSpeechMs (\(d.samples.count * 1000 / Int(rate)) ms) reason=\(token) \(sidField(d.sessionID))")
            return nil
        }
        // Why: the delivery of a stop that was taken back may still hold the handoff. Its recording goes on here.
        let earlier = d.delivery
        if d.origin.isAutomatic {
            let activeSamples = whisperRMS.map { NoWakePolicy.whisperSamples(d.samples, rms: $0).count }
                ?? NoWakePolicy.activeSampleCount(d.samples)
            if NoWakePolicy.belowMinHandoff(sampleCount: activeSamples, rate: rate, options: cfg.noWakeWord, endedByStopWord: token == "StandaloneStop") {
                log("dictation dropped: automatic audio shorter than minHandoffMs (\(activeSamples * 1000 / Int(rate)) ms) reason=\(token) \(sidField(d.sessionID))")
                return nil
            }
            let delivery =
            Task {
                await earlier?.value
                // A cough or a keystroke still opens superwhisper and leaves its own empty or "よっ!" entry; Silero finds no voice in them.
                do {
                    if try SpeechGate.voicedWindows(d.samples) < 2 {
                        log("dictation dropped: automatic audio had no speech reason=\(token) \(sidField(d.sessionID))")
                        return
                    }
                } catch {
                    guard d.checks.canSkipFailedCheck else {
                        log("dictation dropped: speech unverified during playback \(sidField(d.sessionID))")
                        return
                    }
                    log("speech gate failed; handing off anyway: \(error)")
                }
                guard SpeakerGate.accepts(d.samples, cfg: config.cfg) else {
                    log("dictation dropped: automatic speaker not verified reason=\(token) \(sidField(d.sessionID))")
                    return
                }
                // Silero still hears a voiced cough as speech. Whisper and Apple Speech each invent their own words for it,
                // while spoken words come out the same from both, so only a recording they agree on reaches superwhisper.
                // A recording confirmed while it was recorded already agreed; checking it again would only delay superwhisper.
                if !d.confirmed {
                    let began = Date()
                    do {
                        let shared = try await agreedWordCount(d.samples, locale: Locale(identifier: config.cfg.locale ?? "ja_JP"))
                        log("dictation agreement: shared=\(shared) ms=\(Int(Date().timeIntervalSince(began) * 1000)) \(sidField(d.sessionID))")
                        if shared < NoWakePolicy.minAgreedCharacters {
                            log("dictation dropped: automatic audio had no agreed words reason=\(token) \(sidField(d.sessionID))")
                            return
                        }
                    } catch {
                        guard d.checks.canSkipFailedCheck else {
                            log("dictation dropped: words unverified during playback \(sidField(d.sessionID))")
                            return
                        }
                        log("word agreement failed; handing off anyway: \(error)")
                    }
                }
                guard let generation = claimLocalHistory(d) else { log("local history transcription busy; recording discarded \(sidField(d.sessionID))"); return }
                defer { localHistoryState.withLock { $0.busy = false } }
                var d = d
                d.samples = SpeakerGate.withoutOtherSpeakers(d.samples, cfg: config.cfg)
                // superwhisper takes focus when it opens the file; hand it back to wherever the user is now, not where the session began.
                // Ending it with the stop word or the finish key shows the user meant to dictate into the app in front, so it is handed
                // off like a wake-word dictation and superwhisper pastes it. One that ended on silence or maxSeconds stays history-only.
                let origin = token == "StandaloneStop" || token == "FinishCommand" ? WakeOrigin(rule: .strict, inputIdleSeconds: d.origin.inputIdleSeconds) : d.origin
                if origin != d.origin { log("dictation session: automatic ended by \(token), pasting like a wake-word dictation \(sidField(d.sessionID))") }
                reportDelivery(.processing)
                let outcome = await handoff(d.samples, cfg: cfg, target: NSWorkspace.shared.frontmostApplication,
                                            pane: d.terminalPane, action: nil, origin: origin, sessionID: d.sessionID, transcriptPolicy: d.transcriptPolicy,
                                            stillCurrent: { self.localHistoryState.withLock { $0.generation == generation }
                                                && DictationHistory.shared.generation == d.historyGeneration }, whisperRMS: whisperRMS, spokenStop: d.spokenStop,
                                            ticket: d.hold.stop?.ticket)
                if await takenBack(d) { return }
                if outcome == .notDispatched { await transcribeToHistory(d, generation: generation) }
                reportDelivery(outcome == .delivered ? .done : .failed)
            }
            return delivery
        }
        guard earlier != nil || claimHandoff(d) else { return nil }
        let delivery =
        Task {
            if let earlier {
                await earlier.value
                guard claimHandoff(d) else { return }
            }
            defer { handoffBusy.withLock { $0 = false } }
            if let target = d.action?.target {
                // Why: Superwhisper can rewrite the send instruction or auto-paste it into the frontmost app.
                let ui = MacTargetUI()
                reportDelivery(.processing)
                let generation = d.captureGeneration
                let locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
                let speakerAllowed = SpeakerGate.accepts(d.samples, cfg: config.cfg, forTarget: true)
                guard speakerAllowed else {
                    log("dictation dropped: target speaker not verified \(sidField(d.sessionID))")
                    reportDelivery(.failed)
                    return
                }
                let targetWords = config.cfg.macOS?.actions?.filter { $0.target != nil }.flatMap(\.wakeWords) ?? []
                let body = d.targetPrefix == nil ? d.samples : TargetCommand.verificationAudio(d.samples, whisperRMS: whisperRMS)
                // Why: both recordings are immutable. Neither recognition needs to wait for the other's result.
                let prepared = d.targetRead?.body.take(body, locale: locale)
                async let bodyResult = try? transcribe(body, locale: locale, prepared: prepared)
                var full: Transcript?
                if let prefix = d.targetPrefix, token != "MaximumDuration" {
                    let audio = prefix + d.samples
                    full = try? await transcribe(audio, locale: locale, prepared: d.targetRead?.full?.take(audio, locale: locale))
                }
                guard let transcript = await bodyResult else {
                    reportDelivery(.failed)
                    return
                }
                let text = transcript.runs.map(\.text).joined()
                var complete = running && token != "MaximumDuration"
                if d.targetPrefix != nil, complete {
                    let command = TargetCommand(text, targetWords: targetWords)
                    complete = full.map { command?.matches($0, target: target, sets: wakeSets(config.cfg), targetWords: targetWords) == true } ?? false
                }
                let delivered = await deliverVoiceTarget(target, transcript: text, samples: d.samples,
                    sessionID: d.sessionID, origin: d.origin, expectedGeneration: d.historyGeneration,
                    speakerVerified: speakerAllowed, complete: complete && d.targetPlayback != .unverified, targetWords: targetWords,
                    stillCurrent: { [localHistoryState] in localHistoryState.withLock { $0.generation == generation } }, ui: ui)
                reportDelivery(delivered ? .done : .failed)
                return
            }
            var d = d
            d.samples = SpeakerGate.withoutOtherSpeakers(d.samples, cfg: config.cfg)
            let generation = d.captureGeneration
            reportDelivery(.processing)
            let outcome = await handoff(d.samples, cfg: cfg, target: d.target,
                                        pane: d.terminalPane, action: d.action, origin: d.origin, sessionID: d.sessionID, transcriptPolicy: d.transcriptPolicy,
                                        stillCurrent: { self.localHistoryState.withLock { $0.generation == generation }
                                            && DictationHistory.shared.generation == d.historyGeneration }, sticky: d.sticky, whisperRMS: whisperRMS,
                                        spokenStop: d.spokenStop, ticket: d.hold.stop?.ticket)
            if await takenBack(d) { return }
            if outcome == .notDispatched { await storeLocal(d) }
            let fellBack = d.sticky?.state.phase == .fellBack
            let withheldAction = d.action != nil && outcome == .notDispatched
            reportDelivery(outcome == .noResult || fellBack || withheldAction ? .failed : .done)
        }
        return delivery
    }

}

/// First bundle ID in the list whose process is reading an input device, via CoreAudio's per-process objects.
/// superwhisper keeps input closed while idle and opens it only while recording.
func micInUse(by bundleIDs: [String], failClosed: Bool = false) -> String? {
    guard !bundleIDs.isEmpty else { return nil }
    func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    let system = AudioObjectID(kAudioObjectSystemObject)
    var addr = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return failClosed ? "microphone status unavailable" : nil }
    var procs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &procs) == noErr else { return failClosed ? "microphone status unavailable" : nil }
    let bundleID = { (proc: AudioObjectID) -> String? in
        var bundle: Unmanaged<CFString>?
        var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var bundleAddr = address(kAudioProcessPropertyBundleID)
        guard AudioObjectGetPropertyData(proc, &bundleAddr, 0, nil, &bundleSize, &bundle) == noErr else { return nil }
        return bundle?.takeRetainedValue() as String?
    }
    var known = processBundles.withLock { $0 }.filter { procs.contains($0.key) }
    // An unreadable ID is kept as "" and read again once that process records, so failClosed still sees it.
    for proc in procs where known[proc] == nil { known[proc] = bundleID(proc) ?? "" }
    let seen = known
    processBundles.withLock { $0 = seen }
    for proc in procs {
        // Why: each read is a synchronous coreaudiod round trip, and polls asked every audio process several times
        // a second. A process object's bundle ID never changes, so an app we do not watch needs no further read.
        if let bundle = known[proc], !bundle.isEmpty, !bundleIDs.contains(bundle) { continue }
        var running: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = address(kAudioProcessPropertyIsRunningInput)
        guard AudioObjectGetPropertyData(proc, &runAddr, 0, nil, &runningSize, &running) == noErr else {
            if failClosed { return "microphone status unavailable" }
            continue
        }
        guard running != 0 else { continue }
        guard let id = bundleID(proc) else {
            if failClosed { return "microphone process unavailable" }
            continue
        }
        guard bundleIDs.contains(id) else { continue }
        // superwhisper 3.4's Muffle keeps its own audio tap running after a recording ends, so IsRunningInput stays 1
        // with no input device until the app quits (2026-11-21). Only a process with an input device holds the mic.
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var devicesSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(proc, &devicesAddr, 0, nil, &devicesSize) == noErr else {
            if failClosed { return "microphone status unavailable" }
            continue
        }
        if devicesSize > 0 { return id }
    }
    return nil
}


private let processBundles = OSAllocatedUnfairLock(initialState: [AudioObjectID: String]())
private let micPollQueue = DispatchQueue(label: "mic-poll", qos: .utility)

/// micInUse for the timers: they run while paused too, and a stuck coreaudiod must not freeze the menu through them.
/// `then` runs on the main queue.
private func pollMicInUse(by bundleIDs: [String], then: @escaping (String?) -> Void) {
    var answer: String?
    let poll = DispatchWorkItem { answer = micInUse(by: bundleIDs) }
    poll.notify(queue: .main, execute: DispatchWorkItem { then(answer) })
    micPollQueue.async(execute: poll)
}

// MARK: menu bar app

let deviceKey = "inputDeviceUID"
let fallbackKey = "inputFallbackUIDs"
let soundKey = "confirmationSound"

/// Soft pops on the notes Windows plays (TraySettings.Synthesize), so each chime reads the same on both platforms.
/// One envelope spans every note and the phase runs on across the pitch step: a decay per note fell to silence
/// between the notes, and a two-note chime was heard as the chime playing twice.
private func chime(_ name: String, _ notes: [Double]) -> NSSound? {
    let noteSamples = Int(rate) * 120 / 1000
    let total = Double(noteSamples * notes.count)
    var phase = 0.0
    let samples = (0 ..< noteSamples * notes.count).map { i -> Float in
        phase += 2 * .pi * notes[i / noteSamples] / rate
        let env = min(1, Double(i) / 80) * pow(1 - Double(i) / total, 3 / Double(notes.count))
        return Float(sin(phase) * env * 9000 / 32768)
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-switch-\(name)-chime.wav")
    guard (try? writeWAV(samples, to: url)) != nil else { return nil }
    defer { try? FileManager.default.removeItem(at: url) }
    return NSSound(contentsOf: url, byReference: false)
}

/// Stop falls A5 -> E5, so it reads differently from the wake Tink.
private let stopChime = chime("stop", [880.0, 659.25])
/// An action's wake rises A5 -> E6, so a wireless mic away from the screen still tells it from dictation by ear.
private let actionWakeChime = chime("action-wake", [880.0, 1318.51])

func playStopSound() {
    if UserDefaults.standard.bool(forKey: soundKey) { stopChime?.play() }
}

/// Draws one `HUDLabel` in a 24x24 design space. Recording and processing animate at 30 fps while visible;
/// every other glyph is static, so a hidden HUD costs nothing.
final class HUDGlyphView: NSView {
    private(set) var glyph: HUDLabel = .waiting
    private var pendingReplayDraw = false
    /// The waking action's icon: drawn instead of the mic while .waiting, and under a red dot while .recording, so an
    /// action dictation stays distinct from a plain one; nil draws the usual glyph.
    var actionImage: NSImage? { didSet { needsDisplay = true } }
    private var ticker: Timer?
    private var began = Date()

    override var isFlipped: Bool { false }

    func show(_ glyph: HUDLabel) {
        // A glyph that reappears after the HUD hid starts its animation from zero, so a second dictation pulses again.
        if self.glyph != glyph || ticker == nil { began = Date() }
        self.glyph = glyph
        pendingReplayDraw = Replay.enabled
        let animated = glyph == .recording || glyph == .autoRecording || glyph == .processing
        if animated, ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.needsDisplay = true }
        } else if !animated {
            stop()
        }
        needsDisplay = true
    }

    /// Call when the HUD hides, so the animation timer does not outlive the visible pill.
    func stop() {
        ticker?.invalidate()
        ticker = nil
    }

    deinit { ticker?.invalidate() }

    override func draw(_: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        // AppKit drawing completion only. The compositor and physical panel are unobserved.
        defer {
            if pendingReplayDraw, window?.isVisible == true {
                Replay.mark("draw\t\(glyph.rawValue)")
                pendingReplayDraw = false
            }
        }
        if glyph == .waiting || glyph == .recording, let actionImage {
            actionImage.draw(in: bounds)
            if glyph == .recording {
                let dot = side * 0.32
                ctx.setFillColor(Ink.red.cgColor)
                ctx.fillEllipse(in: CGRect(x: bounds.maxX - dot, y: bounds.maxY - dot, width: dot, height: dot))
            }
            return
        }
        ctx.saveGState()
        ctx.translateBy(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
        ctx.scaleBy(x: side / 24, y: side / 24)
        drawGlyph()
        ctx.restoreGState()
    }

    /// Fixed colors, matching `ColorFor` in DictationHud.cs. Dynamic colors would resolve to black over the dark
    /// HUD material in light mode, because the panel does not inherit the HUD appearance from the window.
    private enum Ink {
        static let white = NSColor(srgbRed: 0.949, green: 0.949, blue: 0.957, alpha: 1)
        static let red = NSColor(srgbRed: 1, green: 0.271, blue: 0.227, alpha: 1)
        static let blue = NSColor(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1)
        static let green = NSColor(srgbRed: 0.188, green: 0.820, blue: 0.345, alpha: 1)
        static let gray = NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1)
    }

    private func color(for glyph: HUDLabel) -> NSColor {
        switch glyph {
        case .listening: return Ink.white.withAlphaComponent(0.65)
        case .waiting: return Ink.white
        case .recording, .failed: return Ink.red
        case .autoRecording: return Ink.blue
        case .stopping: return NSColor(srgbRed: 1, green: 179 / 255, blue: 64 / 255, alpha: 1)
        case .done, .saved: return Ink.green
        case .processing: return Ink.white.withAlphaComponent(0.9)
        case .paused: return Ink.gray
        case .followup: return Ink.white.withAlphaComponent(0.8)
        case .resumed: return Ink.white.withAlphaComponent(0.75)
        }
    }

    private func stroke(_ path: NSBezierPath, _ color: NSColor, width: CGFloat = 1.8) {
        color.setStroke()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private func drawGlyph() {
        let color = color(for: glyph)
        switch glyph {
        case .listening:
            let waveform = NSBezierPath()
            for (i, height) in [4, 10, 16, 10, 4].enumerated() {
                waveform.move(to: NSPoint(x: 4 + 4 * i, y: 12 - height / 2))
                waveform.line(to: NSPoint(x: 4 + 4 * i, y: 12 + height / 2))
            }
            stroke(waveform, color, width: 2)
        case .waiting:
            mic(color)
        case .resumed:
            // A play triangle: "listening is back on", next to the pause bars it toggles with.
            let play = NSBezierPath()
            play.move(to: NSPoint(x: 9, y: 17))
            play.line(to: NSPoint(x: 17.5, y: 12))
            play.line(to: NSPoint(x: 9, y: 7))
            play.close()
            stroke(play, color, width: 1.7)
        case .recording, .autoRecording:
            let elapsed = Date().timeIntervalSince(began)
            let pulse = elapsed.truncatingRemainder(dividingBy: 1.4) / 1.4
            color.withAlphaComponent(0.4 * (1 - pulse)).setFill()
            NSBezierPath(ovalIn: NSRect(x: 12 - 5.5 - 5 * pulse, y: 12 - 5.5 - 5 * pulse,
                                        width: 11 + 10 * pulse, height: 11 + 10 * pulse)).fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 6.5, y: 6.5, width: 11, height: 11)).fill()
        case .stopping:
            stroke(NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 18, height: 18)), color)
            color.setFill()
            NSBezierPath(rect: NSRect(x: 8, y: 8, width: 8, height: 8)).fill()
        case .processing:
            let track = NSBezierPath()
            track.appendArc(withCenter: NSPoint(x: 12, y: 12), radius: 8.5, startAngle: 0, endAngle: 360, clockwise: false)
            stroke(track, Ink.white.withAlphaComponent(0.18), width: 2)
            let angle = Date().timeIntervalSince(began) / 1.1 * 360
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 12, y: 12), radius: 8.5, startAngle: angle - 90, endAngle: angle + 10, clockwise: false)
            stroke(arc, color, width: 2.2)
        case .done:
            let check = NSBezierPath()
            check.move(to: NSPoint(x: 6, y: 11.5))
            check.line(to: NSPoint(x: 9.7, y: 7.8))
            check.line(to: NSPoint(x: 18, y: 16.2))
            stroke(check, color, width: 1.9)
        case .saved:
            // A check with an underline: the result was also filed into history.
            let check = NSBezierPath()
            check.move(to: NSPoint(x: 6, y: 13))
            check.line(to: NSPoint(x: 9.5, y: 9.5))
            check.line(to: NSPoint(x: 17, y: 17))
            stroke(check, color)
            let rule = NSBezierPath()
            rule.move(to: NSPoint(x: 8, y: 5.5))
            rule.line(to: NSPoint(x: 16, y: 5.5))
            stroke(rule, color, width: 1.6)
        case .failed:
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: 6.5, y: 17.5))
            cross.line(to: NSPoint(x: 17.5, y: 6.5))
            cross.move(to: NSPoint(x: 17.5, y: 17.5))
            cross.line(to: NSPoint(x: 6.5, y: 6.5))
            stroke(cross, color, width: 1.9)
        case .paused:
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 8.7, y: 6, width: 2.4, height: 12), xRadius: 1.2, yRadius: 1.2).fill()
            NSBezierPath(roundedRect: NSRect(x: 12.9, y: 6, width: 2.4, height: 12), xRadius: 1.2, yRadius: 1.2).fill()
        case .followup:
            // A loop arrow: the follow-up window is open without a wake word. The head sits on the arc's end
            // (330°), not its start, so it reads as an arrow rather than a stray tick.
            let loop = NSBezierPath()
            loop.appendArc(withCenter: NSPoint(x: 12, y: 12), radius: 7, startAngle: 50, endAngle: 330, clockwise: false)
            let end = CGFloat(330) * .pi / 180
            let tip = NSPoint(x: 12 + 7 * cos(end), y: 12 + 7 * sin(end))
            let travel = NSPoint(x: -sin(end), y: cos(end))
            let normal = NSPoint(x: cos(end), y: sin(end))
            let back = NSPoint(x: tip.x - travel.x * 3.4, y: tip.y - travel.y * 3.4)
            loop.move(to: NSPoint(x: back.x + normal.x * 2.4, y: back.y + normal.y * 2.4))
            loop.line(to: tip)
            loop.line(to: NSPoint(x: back.x - normal.x * 2.4, y: back.y - normal.y * 2.4))
            stroke(loop, color, width: 1.7)
        }
    }

    private func mic(_ color: NSColor) {
        let capsule = NSBezierPath(roundedRect: NSRect(x: 9, y: 10, width: 6, height: 11), xRadius: 3, yRadius: 3)
        stroke(capsule, color, width: 1.6)
        let cradle = NSBezierPath()
        cradle.move(to: NSPoint(x: 6, y: 12.5))
        cradle.appendArc(withCenter: NSPoint(x: 12, y: 12.5), radius: 6, startAngle: 180, endAngle: 360, clockwise: false)
        stroke(cradle, color, width: 1.6)
        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: 12, y: 6.5))
        stem.line(to: NSPoint(x: 12, y: 3.5))
        stroke(stem, color, width: 1.6)
    }
}

enum DirectRunEnd { case done, failed, cancelled, superseded }

/// How the newest superwhisper run since `since` ended, polled from the moment its recording stopped.
@MainActor func awaitDirectRun(in recordings: String, since: Int, current: () -> Bool) async -> DirectRunEnd {
    for tick in 0 ..< 300 {
        guard current() else { return .superseded }
        let runs = superwhisperRuns(in: recordings, since: since)
        if let newest = runs.first, !newest.run.inFlight(meta: newest.meta) { return newest.run == .heardNothing ? .failed : .done }
        // superwhisper writes meta.json within 0.2 s of the mic closing; Esc instead deletes the run folder or leaves it
        // empty (measured 2026-10-17). 1.5 s also covers the 0.5 s mic poll.
        if tick >= 15 && runs.isEmpty { return .cancelled }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return current() ? .failed : .superseded
}

/// Floating label at the top of the screen while a dictation is open; the menu bar may be hidden.
final class HUD {
    private let glyphView = HUDGlyphView()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 64, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.animationBehavior = .none
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.ignoresMouseEvents = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        // The glyph palette assumes a dark pill, so pin the appearance instead of following the system theme.
        bg.appearance = NSAppearance(named: .darkAqua)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        glyphView.wantsLayer = true
        let history = MainActor.assumeIsolated { HistoryPanel.shared }
        bg.addGestureRecognizer(NSClickGestureRecognizer(target: history, action: #selector(HistoryPanel.show)))
        bg.addSubview(glyphView)
        NSLayoutConstraint.activate([
            glyphView.centerXAnchor.constraint(equalTo: bg.centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            glyphView.widthAnchor.constraint(equalToConstant: 22),
            glyphView.heightAnchor.constraint(equalToConstant: 22),
        ])
        p.contentView = bg
        bg.layoutSubtreeIfNeeded()
        return p
    }()

    // Why: build the panel now so the first dictation shows it without setup delay.
    init() { _ = panel }

    private var shown = 0
    private var phase = Listener.Phase.idle
    private var delivery: DeliveryState?
    private var notice: HUDLabel?
    private var loggedLabel: HUDLabel?

    /// The glyph currently on screen, or nil when the HUD is hidden. `--hud-labels` reads it.
    var visibleGlyph: HUDLabel? { panel.isVisible ? glyphView.glyph : nil }

    /// Pause/resume confirmation for 1 s, over whatever the HUD shows; the hotkey otherwise gives no feedback.
    func notify(_ label: HUDLabel) {
        notice = label
        render()
    }

    func historyAvailable() {
        guard phase == .idle || phase == .ended,
              DictationHistory.shared.snapshot().first?.showsSavedIndicator == true else { return }
        deliver(.saved)
    }

    /// icon: the waking action's `icon`, or a sticky dictation's target app, drawn in place of the mic while .waiting;
    /// nil keeps the mic.
    func show(_ phase: Listener.Phase, icon: String? = nil) {
        self.phase = phase
        // Cleared on every other phase, so an icon left from the last action never shows on a later dictation.
        glyphView.actionImage = phase == .waiting || phase == .recording ? icon.flatMap(Self.image) : nil
        render()
    }

    private static var images: [String: NSImage?] = [:]

    /// An .app gives its own icon; anything else is read as an image. A file that fails to load keeps the mic.
    private static func image(_ path: String) -> NSImage? {
        let full = (path as NSString).expandingTildeInPath
        if let cached = images[full] { return cached }
        let image = full.hasSuffix(".app") ? (FileManager.default.fileExists(atPath: full) ? NSWorkspace.shared.icon(forFile: full) : nil)
            : NSImage(contentsOfFile: full)
        if image == nil { log("hud: action icon \(full) could not be loaded") }
        images[full] = image
        return image
    }

    /// .done leaves the saved glyph up, since the automatic path saves to history before its handoff returns.
    func deliver(_ state: DeliveryState?) {
        // The handoff that .ended was waiting for has begun or finished, so .ended no longer holds the HUD.
        if phase == .ended { phase = .idle }
        if delivery != .saved || (state != nil && state != .done) { delivery = state }
        render()
    }

    /// hideNow: an expiry ends the pill on time; only a state change waits for the next state before hiding.
    private func render(hideNow: Bool = false) {
        shown += 1
        let view = hudView(phase: phase, delivery: delivery, notice: notice)
        let changed = view?.label != loggedLabel
        let began = ProcessInfo.processInfo.systemUptime
        // A HUD the user reported missing leaves no other trace, so each visible change is logged.
        if changed {
            loggedLabel = view?.label
            log("hud: \(view.map { "\($0.label)" } ?? "hidden") phase=\(phase) delivery=\(delivery.map { "\($0)" } ?? "-")")
        }
        // Animation must stop with the pill: a hidden HUD that keeps a 30 fps timer burns CPU for nothing.
        // The next state often arrives a moment later (recording → processing), so the pill waits briefly before hiding
        // instead of vanishing and reappearing.
        guard let view else {
            if hideNow { glyphView.stop(); panel.orderOut(nil); return }
            let mine = shown
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                guard shown == mine else { return }
                glyphView.stop(); panel.orderOut(nil)
            }
            return
        }
        glyphView.show(view.label)
        if let expiry = view.expiry {
            let mine = shown
            DispatchQueue.main.asyncAfter(deadline: .now() + expiry) { [self] in
                guard shown == mine else { return }
                notice = nil
                if phase == .ended { phase = .idle }
                if delivery == .failed || delivery == .saved || delivery == .done { delivery = nil }
                render(hideNow: true)
            }
        }
        // Follow the focused window even when the pointer remains on another display.
        let screen = NSScreen.main ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        guard let area = screen?.visibleFrame else { log("hud: not shown, no screen"); return }
        let size = NSSize(width: 64, height: 40)
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 12, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        // Why: the log line above is written before drawing; this one says the pill really reached the screen.
        if changed {
            log("hud: shown \(view.label) renderMs=\(Int((ProcessInfo.processInfo.systemUptime - began) * 1000))")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let configPath: String
    var listener: Listener!
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let toggle = NSMenuItem(title: "一時停止", action: #selector(togglePause), keyEquivalent: "p")
    let login = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLogin), keyEquivalent: "")
    let sound = NSMenuItem(title: "効果音", action: #selector(toggleSound), keyEquivalent: "")
    let sticky = NSMenuItem(title: "スティッキー貼り付け", action: #selector(toggleSticky), keyEquivalent: "")
    let requests = NSMenuItem(title: "依頼", action: #selector(showRequests), keyEquivalent: "")
    let micMenu = NSMenu()
    let hud = HUD()
    private var listeningPolicy = ListeningPolicy(paused: Listener.userPaused.withLock { $0 })
    private var captureReady = false
    private var pauseMicrophoneName: String?
    private var triageReviewCount = 0
    private var triagePanel: TriagePanel?
    private var retryExpiry: DispatchWorkItem?

    init(configPath: String) { self.configPath = configPath }

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu()
        MacWakeShortcuts.install()
        menu.addItem(toggle)
        menu.addItem(NSMenuItem(title: "文字起こし履歴", action: #selector(showHistory), keyEquivalent: ""))
        requests.isHidden = true
        menu.addItem(requests)
        menu.addItem(.separator())
        let mic = NSMenuItem(title: "マイク", action: nil, keyEquivalent: "")
        micMenu.delegate = self
        mic.submenu = micMenu
        menu.addItem(mic)
        menu.addItem(NSMenuItem(title: "設定ファイルを開く", action: #selector(openConfig), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "ログを開く", action: #selector(openLog), keyEquivalent: "l"))
        menu.addItem(sound)
        menu.addItem(sticky)
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for i in menu.items where i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.menu = menu
        refresh()

        let config: ConfigFile
        do { config = try ConfigFile(path: configPath) } catch {
            fail("設定ファイルを読めません: \(configPath)\n\(error)"); return
        }
        pauseMicrophoneName = config.cfg.pauseWhenMicrophoneConnected
        DictationJournal.bind(config.cfg.dictation?.journalDir, journalTaskFile: config.cfg.dictation?.journalTaskFile)
        if let settings = config.cfg.dictation?.triage, settings.enabled == true {
            let triage = TriageService(settings: settings, journalDir: config.cfg.dictation?.journalDir,
                                       stopWords: config.cfg.stopWords ?? [])
            triagePanel = TriagePanel(service: triage)
            triage.onChange = { [weak self, weak triage] in
                guard let self else { return }
                self.triageReviewCount = triage?.review.count ?? 0
                self.refresh()
                self.triagePanel?.refresh()
            }
            requests.isHidden = false
            triage.start()
        }
        listener = Listener(config: config)
        listener.onPhase = { [hud] in hud.show($0, icon: $1) }
        listener.onDelivery = { [hud] in hud.deliver($0) }
        listener.onHandoffBusy = { [weak self] in self?.showRetryNotice() }
        DictationHistory.shared.onChange = { [hud] in DispatchQueue.main.async { hud.historyAvailable() } }
        listener.onRestart = { [weak self] in self?.refresh() }
        listener.onInputDevicesChanged = { [weak self] in self?.followPauseMicrophone() }
        listener.deviceUID = UserDefaults.standard.string(forKey: deviceKey)
        listener.fallbackUIDs = UserDefaults.standard.stringArray(forKey: fallbackKey) ?? []
        listener.configuredMicrophones = config.cfg.microphones.flatMap { $0.isEmpty ? nil : $0 }
        listener.ignoredMicrophones = config.cfg.ignoredMicrophones ?? []
        MacWakeShortcuts.registerPause(config.cfg.pauseShortcut)
        MacWakeShortcuts.registerActions(config.cfg.macOS?.actions ?? [])
        let recordings = Platform.expandPath(config.cfg.dictation?.recordingsDir ?? Platform.defaultRecordingsDir)
        // ponytail: 0.5 s CoreAudio poll; a kAudioProcessPropertyIsRunningInput listener if it shows up in CPU.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.followDirectSuperwhisper(recordings: recordings) }
        meetEnabled = config.cfg.pauseDuringMeet == true
        if meetEnabled { Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.followMeet() } }
        Task { @MainActor in
            do {
                if let ownership = try? MacModeRestoreStore.acquire() {
                    let pending = (try? MacModeRestoreStore.read()) != nil
                    let settled = pending ? await awaitRunsSettled(in: recordings) : true
                    if settled {
                        _ = await recoverSuperwhisperMode(target: nil)
                        if let wanted = config.cfg.dictation?.pasteMode { await selectPasteMode(wanted) }
                    } else {
                        log("superwhisper mode: an earlier run is still in flight; the next handoff restores the mode")
                    }
                    withExtendedLifetime(ownership) {}
                }
                let locale = Locale(identifier: config.cfg.locale ?? "ja_JP")
                try await ensureModel(locale)
                _ = try await transcribe([Float](repeating: 0, count: Int(rate)), locale: locale) // warm up
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    fail("マイクへのアクセスが許可されていません。システム設定 > プライバシーとセキュリティ > マイク で許可してください。")
                    return
                }
                captureReady = true
                updatePauseMicrophone()
                let browser = activeMeetBrowser()
                listeningPolicy.configureMeet(inCall: browser != nil)
                if let browser { log("meet: \(browser) holds the microphone, pausing") }
                reconcileListening(startError: "起動に失敗しました", notify: false)
            } catch {
                fail("起動に失敗しました: \(error)")
            }
            refresh()
        }
    }

    private var directSince: Int?
    private var directGeneration = 0
    private var directPolling = false

    /// superwhisper started with its own key; the user turns its HUD off, so ours shows the recording and the run after it.
    private func followDirectSuperwhisper(recordings: String) {
        guard !directPolling else { return }
        directPolling = true
        pollMicInUse(by: ["com.superduper.superwhisper"]) { [weak self] holder in
            self?.directPolling = false
            self?.showDirectSuperwhisper(recording: holder != nil, recordings: recordings)
        }
    }

    private func showDirectSuperwhisper(recording: Bool, recordings: String) {
        if recording, directSince == nil {
            // superwhisper names the run folder after the second recording began and creates it then, so a folder
            // snapshot here already holds this run (2026-10-17: run 1792208408 was excluded and ⏳ never ended).
            // The 0.5 s poll sees the mic at most a second late.
            directSince = Int(Date().timeIntervalSince1970) - 1
            directGeneration += 1
            log("superwhisper direct: recording")
            hud.deliver(.recording)
        } else if !recording, let since = directSince {
            directSince = nil
            let generation = directGeneration
            log("superwhisper direct: processing")
            hud.deliver(.processing)
            Task { @MainActor [weak self, hud] in
                // A later recording owns the HUD; this run's outcome must not overwrite it.
                let end = await awaitDirectRun(in: recordings, since: since, current: { self?.directGeneration == generation })
                guard end != .superseded else { return }
                log("superwhisper direct: \(end)")
                hud.deliver(end == .done ? .done : end == .failed ? .failed : nil)
            }
        }
    }

    @MainActor private func showRetryNotice() {
        retryExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            self?.retryExpiry = nil
            self?.refresh()
        }
        retryExpiry = expiry
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: expiry)
    }

    func refresh() {
        let status = menuBarStatus(listening: listener?.running ?? false, reviewCount: triageReviewCount, retry: retryExpiry != nil)
        item.length = triageReviewCount == 0 && retryExpiry == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        MainActor.assumeIsolated { [button = item.button] in
            button?.title = status.title
            button?.setAccessibilityLabel(status.accessibility)
        }
        if listeningPolicy.microphoneConnected {
            toggle.title = listeningPolicy.offersPause ? "切断後の自動再開を停止" : "切断後の自動再開を有効にする"
        } else {
            toggle.title = captureReady && listeningPolicy.offersPause ? "一時停止" : "再開"
        }
        toggle.isEnabled = captureReady
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sound.state = UserDefaults.standard.bool(forKey: soundKey) ? .on : .off
        let override = stickyTargetOverride()
        let configFlag = listener?.config.cfg.macOS?.stickyTarget
        sticky.state = stickyEnabled(configFlag: configFlag, override: override) ? .on : .off
    }

    @objc func toggleSticky() {
        let override = stickyTargetOverride()
        let configFlag = listener?.config.cfg.macOS?.stickyTarget
        let current = stickyEnabled(configFlag: configFlag, override: override)
        UserDefaults.standard.set(!current, forKey: stickyTargetKey)
        refresh()
    }

    @MainActor @objc func showHistory() { HistoryPanel.shared.show() }
    @objc func showRequests() { Task { @MainActor in triagePanel?.show() } }

    @objc func toggleSound() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: soundKey), forKey: soundKey)
        refresh()
    }

    func fail(_ message: String) {
        log(message)
        let a = NSAlert()
        a.messageText = "voice-switch"
        a.informativeText = message
        a.runModal()
    }

    /// Browsers whose microphone input means a Google Meet call (Chrome and Edge only).
    // ponytail: any mic use by these browsers counts, not only Meet; matching the Meet tab needs Screen Recording permission.
    static let meetBrowsers = ["com.google.Chrome", "com.google.Chrome.helper", "com.microsoft.edgemac", "com.microsoft.edgemac.helper"]
    private var meetEnabled = false
    private var meetPolling = false
    private var meetReads = 0

    private func activeMeetBrowser() -> String? {
        meetReads += 1
        return meetEnabled ? micInUse(by: Self.meetBrowsers) : nil
    }

    private func followMeet() {
        guard captureReady, !meetPolling else { return }
        meetPolling = true
        let reads = meetReads
        pollMicInUse(by: Self.meetBrowsers) { [weak self] browser in
            guard let self else { return }
            meetPolling = false
            // A pause or resume read the call state meanwhile; this older answer would undo the user's override.
            if reads == meetReads { applyMeet(browser) }
        }
    }

    private func applyMeet(_ browser: String?) {
        listeningPolicy.configureMeet(inCall: browser != nil)
        guard listener.wanted != listeningPolicy.shouldListen else { return }
        if let browser {
            log("meet: \(browser) holds the microphone, pausing")
        } else {
            log("meet: the browser released the microphone, resuming")
        }
        reconcileListening()
    }

    private func updatePauseMicrophone() {
        guard let pauseMicrophoneName, !pauseMicrophoneName.isEmpty else { return }
        let connected = inputDeviceIDs().contains { audioDeviceName($0) == pauseMicrophoneName }
        guard listeningPolicy.microphoneConnected != connected else { return }
        listeningPolicy.microphoneConnected = connected
        log("mic pause: \(pauseMicrophoneName) \(connected ? "connected" : "disconnected")")
    }

    private func followPauseMicrophone() {
        let wasConnected = listeningPolicy.microphoneConnected
        updatePauseMicrophone()
        guard wasConnected != listeningPolicy.microphoneConnected else { return }
        if wasConnected { listeningPolicy.configureMeet(inCall: activeMeetBrowser() != nil) }
        reconcileListening()
    }

    private func reconcileListening(startError: String? = nil, notify: Bool = true) {
        defer { refresh() }
        guard captureReady, listener.wanted != listeningPolicy.shouldListen else { return }
        if !listeningPolicy.shouldListen {
            listener.stop()
        } else if let startError {
            do { try listener.start() } catch {
                listeningPolicy.pause()
                fail("\(startError): \(error)")
            }
        } else {
            listener.startRetrying()
        }
        if notify { hud.notify(listener.wanted ? .resumed : .paused) }
    }

    @objc func togglePause() {
        guard captureReady else { return }
        // Before any CoreAudio call: each one below can hang until the watchdog relaunches.
        let pausing = listeningPolicy.offersPause
        Listener.userPaused.withLock { $0 = pausing }
        updatePauseMicrophone()
        let inCall = listeningPolicy.offersPause ? nil : activeMeetBrowser() != nil
        listeningPolicy.toggle(inCall: inCall)
        // A start that fails below is not the user's pause.
        let paused = listeningPolicy.userPaused
        Listener.userPaused.withLock { $0 = paused }
        reconcileListening(startError: "再開に失敗しました")
    }

    // Rebuilt on every open so plugged/unplugged devices show up.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let selected = UserDefaults.standard.string(forKey: deviceKey)
        let devices = inputDeviceIDs().compactMap { id in audioDeviceUID(id).map { (audioDeviceName(id), $0) } }
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: "使用中: \(listener?.activeDeviceName ?? "なし")", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        // config.json decides the order, so the menu only shows it; picking here would be ignored.
        if let configured = listener?.configuredMicrophones {
            for (n, name) in configured.enumerated() { menu.addItem(NSMenuItem(title: "\(n + 1). \(name)", action: nil, keyEquivalent: "")) }
            menu.addItem(NSMenuItem(title: "（設定ファイルの microphones で指定）", action: nil, keyEquivalent: ""))
            return
        }
        for (title, uid) in [("システムのデフォルト", nil)] + devices.map({ ($0.0, Optional($0.1)) }) {
            let i = NSMenuItem(title: title, action: #selector(selectDevice), keyEquivalent: "")
            i.target = self
            i.representedObject = uid
            i.state = uid == selected ? .on : .off
            menu.addItem(i)
        }
        // Listed mics first, numbered in the order they are tried; then the plugged-in mics not listed yet.
        // Clicking adds a mic to the end of the list or removes it; reordering is remove and add again.
        let listed = listener?.fallbackUIDs ?? []
        let fallbacks = NSMenu()
        let names = Dictionary(devices.map { ($0.1, $0.0) }, uniquingKeysWith: { a, _ in a })
        for (n, uid) in listed.enumerated() {
            fallbacks.addItem(fallbackItem("\(n + 1). \(names[uid] ?? "未接続 (\(uid))")", uid: uid, on: true))
        }
        for (title, uid) in devices where uid != selected && !listed.contains(uid) {
            fallbacks.addItem(fallbackItem(title, uid: uid, on: false))
        }
        let fb = NSMenuItem(title: "予備マイク（保存したマイクが無いとき）", action: nil, keyEquivalent: "")
        fb.submenu = fallbacks
        menu.addItem(.separator())
        menu.addItem(fb)
    }

    private func fallbackItem(_ title: String, uid: String, on: Bool) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(toggleFallback), keyEquivalent: "")
        i.target = self
        i.representedObject = uid
        i.state = on ? .on : .off
        return i
    }

    @objc func toggleFallback(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String, let listener else { return }
        var list = listener.fallbackUIDs
        if let at = list.firstIndex(of: uid) { list.remove(at: at) } else { list.append(uid) }
        UserDefaults.standard.set(list, forKey: fallbackKey)
        listener.fallbackUIDs = list
        // Same path as a plug event, so an edit takes effect now rather than at the next plug.
        listener.reroute("fallback mics changed")
        refresh()
    }

    @objc func selectDevice(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        UserDefaults.standard.set(uid, forKey: deviceKey)
        guard let listener else { return }
        if listener.wanted { listener.stop() }
        listener.deviceUID = uid
        updatePauseMicrophone()
        listeningPolicy.configureMeet(inCall: activeMeetBrowser() != nil)
        reconcileListening(startError: "マイクの切り替えに失敗しました", notify: false)
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { fail("ログイン項目の変更に失敗しました: \(error)") }
        refresh()
    }

    @objc func openConfig() { NSWorkspace.shared.open(URL(fileURLWithPath: configPath)) }
    @objc func openLog() { NSWorkspace.shared.open(logURL) }
}

#endif
