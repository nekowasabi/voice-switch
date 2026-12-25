import Foundation

public enum StopWindowKind: String, Sendable, Codable {
    case window
    case utterance
    case tail
}

public struct StopDetectionInput: Sendable {
    public let samples: [Float]
    public let stopWords: [String]
    public let clipped: Bool
    public let kind: StopWindowKind
    public let existingTranscript: Transcript?

    public init(
        samples: [Float],
        stopWords: [String],
        clipped: Bool,
        kind: StopWindowKind,
        existingTranscript: Transcript? = nil
    ) {
        self.samples = samples
        self.stopWords = stopWords
        self.clipped = clipped
        self.kind = kind
        self.existingTranscript = existingTranscript
    }
}

public struct StopDetection: Sendable, Equatable {
    public let word: String
    public let startSample: Int
    public let endSample: Int?
    public let standalone: Bool
    public let confidence: Float
    public let source: String
    /// The text in front of the stop word.
    public let before: String
    /// Where its second letter starts. The first one also takes in the pause and the voice before the word.
    public let secondLetter: Int

    public init(
        word: String,
        startSample: Int,
        endSample: Int?,
        standalone: Bool,
        confidence: Float,
        source: String,
        before: String = "",
        secondLetter: Int? = nil
    ) {
        self.word = word
        self.startSample = startSample
        self.endSample = endSample
        self.standalone = standalone
        self.confidence = confidence
        self.source = source
        self.before = before
        self.secondLetter = secondLetter ?? startSample
    }
}

public protocol StopWordDetector: Sendable {
    var id: String { get }
    func detect(_ input: StopDetectionInput) async -> StopDetection?
}

public struct TranscriptStopWordDetector: StopWordDetector {
    public let id: String
    public let allowZeroDurationTail: Bool

    public init(id: String = "transcript", allowZeroDurationTail: Bool = false) {
        self.id = id
        self.allowZeroDurationTail = allowZeroDurationTail
    }

    public func detect(_ input: StopDetectionInput) async -> StopDetection? {
        guard let transcript = input.existingTranscript else { return nil }
        return Self.detect(
            transcript: transcript,
            words: input.stopWords,
            sampleCount: input.samples.count,
            window: input.kind == .window,
            clipped: input.clipped,
            source: id,
            confidence: 1.0,
            allowZeroDurationTail: allowZeroDurationTail
        )
    }

    public static func detect(
        transcript t: Transcript,
        words: [String],
        sampleCount: Int,
        window: Bool,
        clipped: Bool,
        source: String = "speech",
        confidence: Float = 1.0,
        allowZeroDurationTail: Bool = false
    ) -> StopDetection? {
        guard let idx = stopWordIndex(t, stopWords: words),
              var start = stopWordStart(t, stopWords: words) else { return nil }
        let word = normalize(t.runs[idx...].map(\.text).joined())
        if start == 0 && (window || clipped) {
            // Why: estimate a stretched first run only when the window starts mid-sentence.
            // Applying this to a whole "ストップ" left 180 ms of the command.
            if let first = t.runs.first?.start, first > 0 {
                start = first
            } else if clipped {
                guard t.runs.count > 1, !normalize(t.runs[1].text).isEmpty,
                      let second = t.runs[1].start, let end = t.runs[1].end, end > second else { return nil }
                start = max(0, second - (end - second))
            }
        }
        // Why: even a closed utterance can repeat the old stop after missing a spoken correction.
        let zeroDurationMinSilenceSamples = Int(rate) * 90 / 1000
        let endSample: Int?
        if let last = t.runs.last(where: { !normalize($0.text).isEmpty }), let end = last.end,
           end > start, end <= Double(sampleCount) / rate {
            let candidateEndSample = Int((end * rate).rounded())
            // Why: in a sentence, Speech predicted プ with zero duration in the gap after ッ (tail ~0 ms).
            // Once >= 90 ms of trailing silence follows, the speaker has stopped and an unvoiced final syllable is real.
            if !allowZeroDurationTail, window, start > 0, let onset = last.start, onset >= end,
               sampleCount - candidateEndSample < zeroDurationMinSilenceSamples {
                return nil
            }
            endSample = candidateEndSample
        } else {
            guard !window else { return nil }
            endSample = nil
        }
        guard start >= 0, start < Double(sampleCount) / rate else { return nil }
        let startSample = Int((start * rate).rounded())
        guard sampleCount - startSample > 0 else { return nil }
        let standalone = start == 0 && !clipped
        return StopDetection(
            word: word,
            startSample: startSample,
            endSample: endSample,
            standalone: standalone,
            confidence: confidence,
            source: source,
            before: normalize(t.runs[..<idx].map(\.text).joined()),
            secondLetter: t.runs[(idx + 1)...].first { !normalize($0.text).isEmpty }?.start
                .flatMap { $0 >= start && $0 < Double(sampleCount) / rate ? Int(($0 * rate).rounded()) : nil }
        )
    }
}

public struct CompositeStopDetector: StopWordDetector {
    public let id: String
    public let detectors: [any StopWordDetector]

    public init(id: String = "composite", detectors: [any StopWordDetector]) {
        self.id = id
        self.detectors = detectors
    }

    public func detect(_ input: StopDetectionInput) async -> StopDetection? {
        for detector in detectors {
            if let detection = await detector.detect(input) {
                return detection
            }
        }
        return nil
    }
}
