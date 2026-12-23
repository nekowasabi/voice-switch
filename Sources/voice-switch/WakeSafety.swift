import Foundation

public enum WakeRule: String, Codable, Sendable { case strict, relaxedD2 = "relaxed_d2", followup, autoB = "auto_b" }

public struct WakeOrigin: Equatable, Sendable {
    public let rule: WakeRule
    public let inputIdleSeconds: Double?
    public init(rule: WakeRule, inputIdleSeconds: Double?) {
        self.rule = rule
        self.inputIdleSeconds = inputIdleSeconds
    }

    public var isAutomatic: Bool { rule != .strict }
    public var fields: String {
        let value = inputIdleSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let idle = value.map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "-1"
        return "rule=\(rule.rawValue) inputIdleSeconds=\(idle)"
    }
}

public func sidField(_ id: UUID?) -> String {
    guard let id else { return "sid=-" }
    return "sid=\(id.uuidString.lowercased())"
}

/// `pauseShortcut` names, the same KeyboardEvent.code form Windows DictationHotkeys.Parse reads ("Control+Shift+F7").
/// Returns a Carbon virtual key code and Carbon modifier mask. Meta/Super/Win is Command. Pure Foundation for the parity harness.
public enum PauseShortcut {
    private static let modifiers: [String: UInt32] = ["control": 0x1000, "ctrl": 0x1000, "shift": 0x200, "alt": 0x800,
                                                      "meta": 0x100, "super": 0x100, "win": 0x100]
    // kVK_* values; letters, digits and F-keys are not sequential on Mac.
    private static let keys: [String: UInt32] = {
        var keys: [String: UInt32] = ["Space": 0x31, "Escape": 0x35, "Enter": 0x24, "Tab": 0x30, "Backspace": 0x33]
        let letters: [UInt32] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                                 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        for (i, code) in letters.enumerated() { keys["Key\(Character(UnicodeScalar(65 + i)!))"] = code }
        for (i, code) in [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19].enumerated() { keys["Digit\(i)"] = UInt32(code) }
        for (i, code) in [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F].enumerated() { keys["F\(i + 1)"] = UInt32(code) }
        return keys
    }()

    public static func parse(_ name: String) -> (keyCode: UInt32, modifiers: UInt32)? {
        let parts = name.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var mask: UInt32 = 0
        for part in parts.dropLast() {
            guard let bit = modifiers[part.lowercased()] else { return nil }
            mask |= bit
        }
        return keys[parts.last ?? ""].map { ($0, mask) }
    }
}

/// One MISS label per observed recognition, pressed via Ctrl+Shift+F8 within 10 s.
/// Pure Foundation so the Linux parity harness can test it; the hotkey itself stays
/// a RegisterEventHotKey (no CGEventTap, no new permissions).
public final class WakeMissLabel {
    public static let shared = WakeMissLabel()
    private let lock = NSLock()
    private var latest: (id: Int, origin: WakeOrigin, at: Date)?

    public func observe(id: Int, origin: WakeOrigin, at: Date = Date()) {
        lock.lock()
        latest = (id, origin, at)
        lock.unlock()
    }

    public func record(now: Date = Date()) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = latest else { return nil }
        let elapsed = now.timeIntervalSince(value.at)
        guard elapsed >= 0, elapsed <= 10 else { return nil }
        latest = nil
        return "wake label: MISS id=\(value.id) \(value.origin.fields)"
    }
}

/// Maps Mac end-of-dictation prose reasons to Windows FinishReason names for the log.
public func finishReasonToken(_ reason: String) -> String {
    switch reason {
    case "hotkey", "FinishCommand": return "FinishCommand"
    case "maxSeconds", "MaximumDuration": return "MaximumDuration"
    case "stop word", "StandaloneStop": return "StandaloneStop"
    case "Silence": return "Silence"
    default:
        if reason.contains("silence") { return "Silence" }
        return reason.replacingOccurrences(of: " ", with: "_")
    }
}

public struct AutomaticTranscriptPolicy: Equatable, Sendable {
    /// Whole transcripts an automatic recording is dropped for, after `token` trims it.
    var ignored: Set<String>
    var filterFillers: Bool

    public static let disabled = AutomaticTranscriptPolicy(ignored: [], filterFillers: false)
    static let filterInterjections = AutomaticTranscriptPolicy(ignored: ["あっ", "ああ"], filterFillers: false)

    init(ignored: Set<String>, filterFillers: Bool = false) {
        self.ignored = ignored
        self.filterFillers = filterFillers
    }

    public init(_ options: NoWakeWordConfig?) {
        let listed = Set((options?.ignoredTranscripts ?? []).map(Self.token))
        ignored = options?.filterInterjections == true ? listed.union(Self.filterInterjections.ignored) : listed
        filterFillers = options?.filterFillers == true
    }

    /// Outer whitespace and trailing 。.!！?？ only; anything inside the text means it said more than the word.
    static func token(_ text: String) -> String {
        var candidate = text.unicodeScalars.drop(while: { $0.properties.isWhitespace })
        while let last = candidate.last, last.properties.isWhitespace || "。.!！?？".unicodeScalars.contains(last) {
            candidate.removeLast()
        }
        return String(String.UnicodeScalarView(candidate))
    }

    func rejects(_ text: String, origin: WakeOrigin) -> Bool {
        guard origin.isAutomatic else { return false }
        if filterFillers && NoWakePolicy.isPureFiller(text) { return true }
        return !ignored.isEmpty && ignored.contains(Self.token(text))
    }
}

public struct DictationHistoryEntry {
    public let id: UUID
    public let text: String
    public let origin: WakeOrigin
    let createdAt: Date
    public var originalRetained = false
    public var showsSavedIndicator: Bool { origin.isAutomatic || originalRetained }
    var delivery: JournalDelivery? = nil
    /// The journal context add recorded, so reopenForTriage writes the same origin label, focus and end reason.
    var note: JournalNote? = nil

    var eligibleForTriage: Bool { delivery == nil || delivery == .history }
}

public final class DictationHistory {
    public static let shared = DictationHistory()
    private let lock = NSLock()
    private var entries: [DictationHistoryEntry] = []
    private var deliveriesInFlight: Set<UUID> = []
    private var currentGeneration = 0
    public var generation: Int { lock.lock(); defer { lock.unlock() }; return currentGeneration }
    private let now: () -> Date
    private let capacity: Int
    private let retention: TimeInterval
    public var onChange: (() -> Void)?
    var onTriageEntry: ((DictationHistoryEntry, JournalNote, String?, [DictationHistoryEntry]) -> Void)?

    init(now: @escaping () -> Date = Date.init, capacity: Int = 50, retention: TimeInterval = 1800) {
        precondition(capacity > 0 && retention > 0)
        self.now = now
        self.capacity = capacity
        self.retention = retention
    }

    var journal: DictationJournal?
    /// attempted: the delivery already ran (deliverThenJournal), so a clear since expectedGeneration keeps the entry out of
    /// the list but still journals it and hands a history row to triage; without it a clear drops the text.
    @discardableResult
    public func add(id: UUID, text: String, origin: WakeOrigin, expectedGeneration: Int? = nil, policy: AutomaticTranscriptPolicy = .disabled, endReason: String? = nil, recordingSeconds: Double? = nil, manual: Bool = false, focus: FocusApp? = nil, attempted: Bool = false, originalRetained: Bool = false) -> Bool {
        guard Self.acceptsText(text, origin: origin, policy: policy) else { return false }
        lock.lock()
        prune()
        if attempted {
            deliveriesInFlight.remove(id)
        } else if deliveriesInFlight.contains(id) {
            lock.unlock()
            return false
        }
        let cleared = expectedGeneration != nil && expectedGeneration != currentGeneration
        guard !cleared || attempted else { lock.unlock(); return false }
        guard !entries.contains(where: { $0.id == id }) else { lock.unlock(); return false }
        let created = now()
        let noted = DictationJournal.take(id)
        var context = noted
        context.manual = manual || noted.manual
        context.focus = focus ?? noted.focus
        let entry = DictationHistoryEntry(id: id, text: text, origin: origin, createdAt: created, originalRetained: originalRetained,
                                          delivery: noted.delivery, note: context)
        let triage = entry.eligibleForTriage ? onTriageEntry : nil
        let priorEntries = triage == nil ? [] : entries
        if !cleared {
            entries.append(entry)
            if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        }
        lock.unlock()
        let sink = journal ?? (self === DictationHistory.shared ? DictationJournal.active : nil)
        let task = sink?.record(id: id, at: created, text: text, origin: origin, endReason: endReason ?? noted.endReason, recordingSeconds: recordingSeconds ?? noted.recordingSeconds, manual: context.manual, focus: context.focus, delivery: noted.delivery)
        onChange?()
        triage?(entry, context, task, priorEntries)
        return true
    }

    /// A wake action that failed before anything left the machine: append a second journal row for the id with delivery
    /// history and hand it to triage once. Journal readers list a row by its own delivery (journal_triage.py journal_rows),
    /// so the earlier action row stays unlisted and the id is listed once. A failure after a send must not call this.
    public func reopenForTriage(_ id: UUID) {
        lock.lock()
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].delivery == .action else { lock.unlock(); return }
        entries[index].delivery = .history
        let entry = entries[index]
        let priorEntries = Array(entries[..<index])
        let triage = onTriageEntry
        lock.unlock()
        var context = entry.note ?? JournalNote(endReason: nil, recordingSeconds: nil, manual: false)
        context.delivery = .history
        let sink = journal ?? (self === DictationHistory.shared ? DictationJournal.active : nil)
        let task = sink?.record(id: id, at: entry.createdAt, text: entry.text, origin: entry.origin, endReason: context.endReason,
                                recordingSeconds: context.recordingSeconds, manual: context.manual, focus: context.focus, delivery: .history)
        onChange?()
        triage?(entry, context, task, priorEntries)
    }

    // Why: reserve before awaiting the paste, since rejecting a duplicate journal entry comes too late.
    func beginDelivery(id: UUID, text: String, origin: WakeOrigin, expectedGeneration: Int?, policy: AutomaticTranscriptPolicy) -> Bool {
        guard Self.acceptsText(text, origin: origin, policy: policy) else { return false }
        lock.lock()
        defer { lock.unlock() }
        prune()
        guard expectedGeneration == nil || expectedGeneration == currentGeneration,
              !entries.contains(where: { $0.id == id }) else { return false }
        return deliveriesInFlight.insert(id).inserted
    }

    func cancelDelivery(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if deliveriesInFlight.remove(id) != nil { _ = DictationJournal.take(id) }
    }

    private static func acceptsText(_ text: String, origin: WakeOrigin, policy: AutomaticTranscriptPolicy) -> Bool {
        text.utf16.count <= 100_000 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !policy.rejects(text, origin: origin)
    }

    public func snapshot() -> [DictationHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        prune()
        return entries.reversed()
    }

    public func select(_ id: UUID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        prune()
        return entries.first(where: { $0.id == id })?.text
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        currentGeneration += 1
        lock.unlock()
        onChange?()
    }

    private func prune() {
        let instant = now()
        entries.removeAll { instant < $0.createdAt || instant.timeIntervalSince($0.createdAt) >= retention }
    }
}

public struct PasteSafety {
    let targetFocused: Bool
    let plainTextField: Bool
    let compositionClear: Bool
    let clipboardRestorable: Bool
    let inputUnchanged: Bool
    public init(targetFocused: Bool, plainTextField: Bool, compositionClear: Bool, clipboardRestorable: Bool, inputUnchanged: Bool) {
        self.targetFocused = targetFocused
        self.plainTextField = plainTextField
        self.compositionClear = compositionClear
        self.clipboardRestorable = clipboardRestorable
        self.inputUnchanged = inputUnchanged
    }

    public var allowsPaste: Bool { targetFocused && plainTextField && compositionClear && clipboardRestorable && inputUnchanged }
    /// Names of the failed conditions, for the log line of a refused paste.
    public var refusal: String {
        [targetFocused ? nil : "targetFocused", plainTextField ? nil : "plainTextField", compositionClear ? nil : "compositionClear",
         clipboardRestorable ? nil : "clipboardRestorable", inputUnchanged ? nil : "inputUnchanged"].compactMap { $0 }.joined(separator: ",")
    }
}

public struct NoWakeWordConfig: Decodable {
    public var followup: Bool?
    var autoIdle: Bool?
    public var relaxedReadingDistance2: Bool?
    public var followupMs: Int?
    var filterInterjections: Bool?
    var filterFillers: Bool?
    /// Transcripts that are never kept from an automatic recording when they are all it said, e.g. "うん".
    var ignoredTranscripts: [String]?
    /// Automatic recordings shorter than this are a cough or a click, not speech; they never reach Superwhisper (Windows MinHandoffMs).
    var minHandoffMs: Int?
    /// Silence that ends an automatic recording; `dictation.endSilenceMs` when absent. Wake-word dictation keeps
    /// `dictation.endSilenceMs`, so it can wait longer for someone thinking mid-sentence.
    public var endSilenceMs: Int?
    public var enabled: Bool { followup == true || autoIdle == true || relaxedReadingDistance2 == true }
    public var valid: Bool { (1000...30000).contains(followupMs ?? 8000) }
}

public enum NoWakePolicy {
    /// Default active-speech minimum (500 ms) for automatic recordings so sub-0.5 s breaths/clicks drop while >=0.5 s soliloquies stay.
    public static let defaultMinHandoffMs = 500
    /// Fewest characters Apple Speech and Whisper must share before an automatic recording reaches Superwhisper.
    /// Noise and coughs make each recognizer invent its own words (Whisper "ご視聴ありがとうございました", Apple nothing),
    /// so they share none; spoken words come out the same from both. Measured 2026-10-14: coughs 0, speech 12 or more.
    public static let minAgreedCharacters = 3

    /// Length of the longest common subsequence of the two transcripts after `normalize` and width folding (３ and 3 match).
    public static func agreedCharacters(_ a: String, _ b: String) -> Int {
        let x = Array(normalize(a.precomposedStringWithCompatibilityMapping))
        let y = Array(normalize(b.precomposedStringWithCompatibilityMapping))
        var row = [Int](repeating: 0, count: y.count + 1)
        for c in x {
            var diagonal = 0
            for (j, d) in y.enumerated() {
                let above = row[j + 1]
                row[j + 1] = c == d ? diagonal + 1 : max(above, row[j])
                diagonal = above
            }
        }
        return row[y.count]
    }

    /// Whisper text with known filler phrases removed, so the rest still counts toward agreement.
    /// Observed on box whisper.cpp v1.7.5 (app uses b5454): ご視聴ありがとうございました, 音楽. The rest are known whisper fillers, not observed here.
    static func whisperTextForAgreement(_ text: String) -> String {
        let t = stripNonSpeechTags(text)
        let punctuation = Set("。、！!？?.")
        let bare = t.filter { !$0.isWhitespace && !punctuation.contains($0) }
        if ["ご視聴ありがとうございました", "ご視聴ありがとうございます", "音楽", "字幕"].contains(bare) { return "" }
        for tail in ["ご視聴ありがとうございました", "ご視聴ありがとうございます"] {
            var trimmed = t
            while let last = trimmed.last, last.isWhitespace || punctuation.contains(last) { trimmed.removeLast() }
            if trimmed.hasSuffix(tail) { return String(trimmed.dropLast(tail.count)) }
        }
        return t
    }

    private static func stripNonSpeechTags(_ text: String) -> String {
        var t = text
        for tag in ["(音楽)", "（音楽）", "[音楽]", "【音楽】", "(字幕)", "（字幕）", "[字幕]", "【字幕】", "♪",
                    "(拍手)", "（拍手）", "[拍手]", "【拍手】", "(笑)", "（笑）", "[笑]", "(BGM)", "（BGM）", "[BGM]",
                    "(咳)", "（咳）", "[咳]", "(息)", "（息）", "(ため息)", "（ため息）"] {
            t = t.replacingOccurrences(of: tag, with: "")
        }
        return t
    }

    private static let exactPureFillers: Set<String> = [
        "うん", "うんー", "ううん", "うーん", "うむ", "はい", "ええ", "ええー",
        "えっと", "えーと", "えーっと", "あの", "あのー", "そのー", "まあ", "まぁ",
        "はあ", "はあー", "はぁ", "はぁー", "ふう", "ふうー", "ふぅ", "ふぅー",
        "へえ", "へえー", "へぇ", "へぇー", "ほお", "ほおー", "ほぉ", "ほぉー",
        "ふーん", "ふん", "えへん", "ごほん", "こほん", "咳", "笑"
    ]
    private static let singleKanaFillerBases: Set<Character> = ["あ", "い", "う", "え", "お", "ん", "は", "ふ", "へ", "ほ"]

    private static func isPureFillerClause(_ clause: String) -> Bool {
        var collapsed = ""
        for ch in clause {
            if ch == "ー" && collapsed.last == "ー" { continue }
            collapsed.append(ch)
        }
        if exactPureFillers.contains(collapsed) { return true }
        if let first = collapsed.first, singleKanaFillerBases.contains(first) {
            var chars = Array(collapsed)
            if chars.last == "ー" { chars.removeLast() }
            if chars.last == "っ" { chars.removeLast() }
            if !chars.isEmpty && chars.allSatisfy({ $0 == first }) { return true }
        }
        for prefix in ["うん", "あっ", "ふっ"] {
            var rest = collapsed[...]
            while rest.hasPrefix(prefix) { rest = rest.dropFirst(prefix.count) }
            if rest.isEmpty { return true }
        }
        // Laugh patterns: はは, あはは, あっはっは, はっはっ
        var laugh = collapsed[...]
        if laugh.hasPrefix("あっは") {
            while laugh.hasPrefix("あっは") { laugh = laugh.dropFirst(3) }
            if laugh.isEmpty || laugh == "っ" { return true }
        }
        laugh = collapsed[...]
        if laugh.hasPrefix("あ") && laugh.dropFirst().hasPrefix("は") { laugh = laugh.dropFirst() }
        if !laugh.isEmpty {
            var r1 = laugh
            while r1.hasPrefix("はっ") { r1 = r1.dropFirst(2) }
            if r1.isEmpty { return true }
            var r2 = laugh
            while r2.hasPrefix("は") { r2 = r2.dropFirst(1) }
            if r2.isEmpty { return true }
        }
        return false
    }

    /// True when the entire transcript (after stripping non-speech tags and punctuation) consists only of fillers, breaths, sighs, or coughs.
    public static func isPureFiller(_ text: String) -> Bool {
        let stripped = stripNonSpeechTags(text).precomposedStringWithCompatibilityMapping
        var folded = String.UnicodeScalarView()
        folded.reserveCapacity(stripped.unicodeScalars.count)
        for u in stripped.unicodeScalars {
            if (0x30A1...0x30F6).contains(u.value), let h = UnicodeScalar(u.value - 0x60) {
                folded.append(h)
            } else {
                folded.append(u)
            }
        }
        var clauses: [String] = []
        var current = ""
        for ch in String(folded) {
            if ch.isLetter || ch.isNumber || ch == "ー" {
                current.append(ch)
            } else if !current.isEmpty {
                clauses.append(current)
                current = ""
            }
        }
        if !current.isEmpty { clauses.append(current) }
        guard !clauses.isEmpty else { return false }
        return clauses.allSatisfy(isPureFillerClause)
    }

    /// Transcript normalized for the pre-handoff agreement gate: non-speech tags and pure-filler-only transcripts become empty.
    public static func agreementText(_ text: String) -> String {
        let cleaned = whisperTextForAgreement(text)
        return isPureFiller(cleaned) ? "" : cleaned
    }

    /// Characters Apple Speech and Whisper share, after filler phrases and pure-filler transcripts are removed.
    public static func agreedWithWhisper(apple: String, whisper: String) -> Int {
        agreedCharacters(agreementText(apple), agreementText(whisper))
    }

    // Why: Require two 10 ms windows above room noise and ignore each peak so an isolated click cannot extend speech.
    public static func whisperSamples(_ samples: [Float], rms: Float, padded: Bool = false) -> ArraySlice<Float> {
        let window = 160 // 16 kHz
        var first = samples.count, last = 0
        var previous = false
        for start in stride(from: 0, to: samples.count, by: window) {
            let end = min(start + window, samples.count)
            var energy: Float = 0, peak: Float = 0
            for sample in samples[start..<end] {
                let power = sample * sample
                energy += power
                peak = max(peak, power)
            }
            let above = energy - peak > rms * rms * Float(end - start - 1)
            if previous && above {
                first = min(first, start - window)
                last = end
            }
            previous = above
        }
        guard first < last else { return samples.prefix(0) }
        guard padded else { return samples[first..<last] }
        return samples[max(0, first - 12 * window)..<min(samples.count, last + 15 * window)]
    }

    // Why: Lower fixed amplitude threshold from 300/32768 so low-gain / low-SNR mics do not count real speech as 0 active samples.
    public static let activeAmplitudeThreshold: Float = 100 / 32768

    /// Active (non-quiet) span of samples between the first and last sample at or above the speech amplitude threshold.
    public static func activeSampleCount(_ samples: [Float], noiseFloor: Float = 0) -> Int {
        let speech = max(activeAmplitudeThreshold, noiseFloor * 1.15)
        guard let first = samples.firstIndex(where: { abs($0) >= speech }),
              let last = samples.lastIndex(where: { abs($0) >= speech }) else { return 0 }
        return last - first + 1
    }

    public static func belowMinHandoff(sampleCount: Int, rate: Double, options: NoWakeWordConfig?, endedByStopWord: Bool = false) -> Bool {
        let limit = options?.minHandoffMs ?? defaultMinHandoffMs
        // Why: a stop word marks the recording as meant, so a raised limit must not drop a short sentence ("確認しました。" is 0.9 s).
        return sampleCount < Int(rate) * (endedByStopWord ? min(limit, defaultMinHandoffMs) : limit) / 1000
    }

    public static func onSpeech(_ options: NoWakeWordConfig?, idleSeconds: Double?, inFollowupWindow: Bool) -> WakeOrigin? {
        guard let options, options.valid, let idleSeconds, idleSeconds.isFinite, idleSeconds >= 0 else { return nil }
        if options.followup == true && inFollowupWindow { return WakeOrigin(rule: .followup, inputIdleSeconds: idleSeconds) }
        if options.autoIdle == true { return WakeOrigin(rule: .autoB, inputIdleSeconds: idleSeconds) }
        return nil
    }

    public static func relaxedWake(_ text: String, readings: [String]) -> Bool {
        let heard = normalizedReading(text)
        func kanaOnly(_ value: String) -> Bool {
            !value.isEmpty && value.unicodeScalars.allSatisfy { (0x3041...0x3096).contains($0.value) || $0.value == 0x30FC }
        }
        guard kanaOnly(heard) else { return false }
        return readings.map(normalizedReading).contains { (5...9).contains($0.count) && kanaOnly($0) && editDistance(heard, $0) == 2 }
    }

    public static func normalizedReading(_ text: String) -> String {
        normalize(text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text)
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        var previous = Array(0...b.count)
        for (i, character) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, other) in b.enumerated() {
                current[j + 1] = min(current[j] + 1, previous[j + 1] + 1, previous[j] + (character == other ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

public struct ModeRestore: Codable {
    public let previous: String
    let temporary: String

    public init(previous: String, temporary: String) {
        self.previous = previous
        self.temporary = temporary
    }

    public var valid: Bool { !previous.isEmpty && !temporary.isEmpty && previous != temporary }
    public func decide(_ active: String?) -> ModeRecovery {
        guard valid, let active else { return .unknown }
        return active == temporary ? .restore : .clear
    }
}
public enum ModeRecovery { case unknown, restore, clear }
