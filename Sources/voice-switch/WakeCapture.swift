#if os(macOS)
import AppKit
import VoiceSwitchCore

final class WakeCapture {
    private let recording: DirectRecording
    private let locale: Locale
    private let lead: [Float]
    private let words: [String]
    private let sessionID: UUID
    private var micAt: Int?
    private var prefix: (count: Int, text: Task<String?, Never>)?

    init(config: Config, cfg: DictationConfig, target: NSRunningApplication?, sessionID: UUID, lead: [Float]) {
        recording = DirectRecording(cfg: cfg, target: target, sessionID: sessionID,
                                    selectDedicated: config.macOS?.autoWakeMerge == true && cfg.pasteMode == cfg.superwhisperMode)
        locale = Locale(identifier: config.locale ?? "ja_JP")
        words = config.wakeWords
        self.sessionID = sessionID
        self.lead = lead
    }

    deinit { prefix?.text.cancel() }

    /// Why: the local prefix is raw Apple Speech text. A mode that rewrites text (anonymize, translate, script, untrusted LLM)
    /// would get raw words merged back into its output, so wake merging is refused and the normal handoff runs instead.
    static func supports(_ cfg: DictationConfig) -> Bool {
        DirectMode(cfg.superwhisperMode, modeJsons: readSuperwhisperModeJsons(), preserveTranscriptModeNames: cfg.preserveTranscriptModeNames) != nil
    }

    func observe(_ samples: [Float], heardSpeech: Bool, capturedAt: ContinuousClock.Instant) {
        // Why: queued silence from before mic activation must not suppress the prefix.
        guard prefix == nil, recording.recordingBegan(by: capturedAt) else { return }
        if micAt == nil { micAt = heardSpeech ? samples.count : 0 }
        guard let micAt, micAt > 0, samples.count >= micAt + 2 * Int(rate) else { return }
        prefix = (samples.count, Self.start(lead: lead, body: samples, words: words, locale: locale))
    }

    // Why: Swift 6.3 region isolation cannot check a capture list in a Task built inside this non-Sendable class.
    private static func start(lead: [Float], body: [Float], words: [String], locale: Locale) -> Task<String?, Never> {
        Task { await recognize(lead: lead, body: body, words: words, locale: locale) }
    }

    private static func recognize(lead: [Float], body: [Float], words: [String], locale: Locale) async -> String? {
        // Why: cutting just after 音声入力 changed 明日 to クラス. Keep the context until recognition finishes.
        async let bare = try? transcribe(body, locale: locale)
        if !lead.isEmpty, let full = try? await transcribe(lead + body, locale: locale),
           let text = WakeMerge.afterWake(full, words: words), !text.isEmpty {
            // Why: the wake biases homophones (今日 → 強). Only prefer the isolated spelling if the reading agrees.
            if let reading = macReading(text), let isolated = await bare?.runs.map(\.text).joined(),
               macReading(isolated) == reading { return isolated }
            return text
        }
        return await bare?.runs.map(\.text).joined()
    }

    func finish(_ samples: [Float], stopWords: [String]) async -> String? {
        let direct = recording
        async let result = direct.finishDetailed()
        let complete = micAt != 0 && ((prefix?.count ?? samples.count) >= samples.count)
        let local: String?
        if micAt == 0 {
            local = ""
        } else if let prefix, prefix.count <= samples.count {
            local = await prefix.text.value
        } else {
            local = await Self.recognize(lead: lead, body: samples, words: words, locale: locale)
        }
        guard let directResult = await result else { return nil }
        var body = directResult.text
        if !stopWords.isEmpty, let micAt {
            let bodyDuration = Double(max(0, samples.count - micAt)) / rate
            body = WakeMerge.trimStopTail(body, segments: directResult.segments, bodyDuration: bodyDuration)
        }
        if body.allSatisfy(\.isWhitespace) {
            if complete { return local }
            return await Self.recognize(lead: lead, body: samples, words: words, locale: locale)
        }
        if !stopWords.isEmpty { body = WakeMerge.withoutStop(body, words: stopWords) }
        guard !body.allSatisfy(\.isWhitespace) else { return nil }
        if micAt == 0 { return body }
        // Why: an empty first recognition still needs the full-audio retry when the mic started mid-sentence.
        let left = local ?? ""
        let merged = WakeMerge.merge(prefix: left, transcript: body, complete: complete)
        let finalResult: String
        if !complete, merged == left + body,
           let full = await Self.recognize(lead: lead, body: samples, words: words, locale: locale), !full.isEmpty {
            finalResult = WakeMerge.retry(prefix: left, transcript: body, full: full)
        } else {
            finalResult = merged
        }
        if !left.isEmpty, !body.isEmpty, finalResult == left + body {
            log("wake merge: no overlap found, concatenated prefix=\(left.count) transcript=\(body.count) \(sidField(sessionID))")
        }
        return finalResult
    }
}
#endif
