// Shared config types (macOS + Windows).
import Foundation

// Milliseconds, so the wake-to-HUD delay (target 0.2 s) can be read from the log.
public func log(_ s: String) { print("\(Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) \(SecretLog.redact(s))") }

public struct Config: Decodable {
    public var wakeWords: [String]
    public var locale: String?
    var command: String
    /// macOS-only URL overrides; Windows continues to use command / stopCommand.
    public var macOS: MacOSActions?
    var maxSeconds: Double?
    public var hangoverMs: Int?
    public var prerollMs: Int?
    public var minSpeechMs: Int?
    var vadRatio: Float?
    var vadMinRMS: Float?
    var whisperMode: Bool?
    /// Experimental: probe the open utterance with STT every this many ms of speech (and at short internal gaps),
    /// firing a wake as soon as the transcript starts with a wake word, before hangoverMs. Absent turns it off,
    /// except the gap probes, which still run when macOS.actions is set.
    var earlyWakeMs: Int?
    /// Bundle IDs / process names whose microphone use blocks firing.
    public var skipWhileMicInUseBy: [String]?
    /// Said on their own, these end the current input.
    public var stopWords: [String]?
    /// Runs when a stop word is heard while a skipWhileMicInUseBy app is recording.
    var stopCommand: String?
    /// Absent turns one-breath dictation off.
    public var dictation: DictationConfig?
    /// Parsed for cross-platform config compatibility; macOS does not process this lane.
    var noiseReduction: NoiseReductionOptions?
    /// Absent disables macrowhisper CLI hooks.
    public var macrowhisper: MacrowhisperConfig?
    var speakerEnrollment: String?
    var speakerThreshold: Double?
    /// Global key that toggles pause/resume, e.g. "Control+Shift+F7". Absent registers none. Read once at launch.
    public var pauseShortcut: String?
    /// macOS: pause while Chrome or Edge holds the microphone (a Google Meet call) and resume when it lets go.
    /// Absent or false turns it off. Read once at launch.
    public var pauseDuringMeet: Bool?
    /// macOS: pause while an input device with this exact name is connected. Absent or empty disables it.
    /// Read once at launch.
    public var pauseWhenMicrophoneConnected: String?
    /// macOS: input devices to try in order, each an exact device name or UID; the first one plugged in is used,
    /// then the built-in mic. Set, it replaces the マイク menu choice and its 予備マイク list. Read once at launch.
    public var microphones: [String]?
    /// macOS: mics (exact name or UID) never used: while one is the system default input, the default moves to the
    /// first plugged-in microphones entry, else the built-in mic. Read once at launch.
    public var ignoredMicrophones: [String]?

    /// Per-locale defaults, used only when stopWords is absent. An explicit value (even []) is kept.
    private static let defaultStopWords = ["ja-JP": ["入力ストップ"], "en-US": ["stop dictation"]]

    /// Same locale rule as Windows: unset -> ja-JP, "_" -> "-".
    mutating func applyDefaultStopWords() {
        guard stopWords == nil else { return }
        let l = (locale?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "ja-JP"
        let key = l.replacingOccurrences(of: "_", with: "-").lowercased()
        stopWords = Self.defaultStopWords.first { $0.key.lowercased() == key }?.value
    }

    /// Sample arithmetic traps on a timing far outside 0...one day. Clamp, not reject: a config that starts today still starts.
    mutating func clampTimings() {
        func clamped<T: Comparable>(_ name: String, _ value: T?, _ range: ClosedRange<T>) -> T? {
            guard let value, !range.contains(value) else { return value }
            let used = min(max(value, range.lowerBound), range.upperBound)
            log("config warning: \(name) \(value) is out of range; using \(used)")
            return used
        }
        let seconds = 0...86_400.0, ms = 0...86_400_000
        maxSeconds = clamped("maxSeconds", maxSeconds, seconds)
        hangoverMs = clamped("hangoverMs", hangoverMs, ms)
        prerollMs = clamped("prerollMs", prerollMs, ms)
        minSpeechMs = clamped("minSpeechMs", minSpeechMs, ms)
        earlyWakeMs = clamped("earlyWakeMs", earlyWakeMs, ms)
        var spoken = dictation // a chain that writes dictation cannot also read it
        spoken?.maxSeconds = clamped("dictation.maxSeconds", dictation?.maxSeconds, seconds)
        spoken?.startTimeoutMs = clamped("dictation.startTimeoutMs", dictation?.startTimeoutMs, ms)
        spoken?.noWakeWord?.minHandoffMs = clamped("dictation.noWakeWord.minHandoffMs", dictation?.noWakeWord?.minHandoffMs, ms)
        dictation = spoken
    }

    public func action(named name: String) -> WakeAction? {
        macOS?.actions?.first { $0.name == name }
    }
}

extension Config {
    public init(speakerEnrollment: String) {
        self.init(wakeWords: [], command: "", speakerEnrollment: speakerEnrollment)
    }
}

struct NoiseReductionOptions: Decodable {
    var mode: String?
    var maxAttenuationDb: Double?
}

/// Optional hooks into the macrowhisper CLI (https://github.com/ognistik/macrowhisper).
/// Same surface the Alfred workflow uses: schedule / auto-return / set-active, then Superwhisper.
/// scheduleAction and autoReturn are mutually exclusive in macrowhisper (scheduling cancels auto-return and vice versa).
public struct MacrowhisperConfig: Decodable {
    /// Absolute path or bare name on PATH. Default: "macrowhisper".
    var bin: String?
    /// `macrowhisper --schedule-action <name>` before starting Superwhisper (one-shot for the next recording).
    var scheduleAction: String?
    /// `macrowhisper --auto-return true` before starting Superwhisper (one-shot Return after insert).
    var autoReturn: Bool?
    /// `macrowhisper --action <name>` — set the persistent fallback active action (not one-shot).
    var activeAction: String?
    /// Optional `superwhisper://mode?key=` before/with record (Alfred's dictateMode).
    var modeKey: String?
    /// Also run the same prepare step before one-breath dictation handoff to Superwhisper. Default true when any hook is set.
    var onDictationHandoff: Bool?
}

public struct DictationConfig: Decodable {
    public var recordingsDir: String?
    public var endSilenceMs: Int?
    public var maxSeconds: Double?
    public var excludeBundleIDs: [String]?
    /// How long a lone wake word waits for the text before giving up.
    public var startTimeoutMs: Int?
    /// Windows only (executable names); one config file can serve both platforms, and macOS ignores it.
    var excludeProcessNames: [String]?
    /// Superwhisper mode key or display name for voice-switch dictations (Mac + Windows).
    /// Unset keeps auto-paste behavior; set switches mode around handoff and pastes when not routed.
    public var superwhisperMode: String?
    /// Exact Superwhisper display names that may substitute the original transcript for a rewrite.
    public var preserveTranscriptModeNames: [String]?
    /// Literal spoken forms and their approved spelling. A protected mode's rewrite may contain them, and on macOS the
    /// text voice-switch itself pastes has them replaced (replaceForPaste); history keeps the spoken text.
    /// Written as {"before": "after"} or as [{"before": ["one", "two"], "after": "x"}].
    @TranscriptReplacements
    public var transcriptReplacements: [String: String]?
    /// macOS: also drop the 、 and 。 around brackets in the text voice-switch itself pastes (replaceForPaste). Absent stays off.
    public var trimBracketPunctuation: Bool?
    /// macOS: the same on both sides of any other symbol a replacement wrote, such as ダッシュ → ——. Absent stays off.
    public var trimSymbolPunctuation: Bool?
    /// macOS: in that text, also find the registered names of symbols by their reading, and close a bracket whose name is
    /// said again (replaceForPaste). Absent stays off.
    public var spokenSymbols: Bool?
    /// macOS: superwhisper mode key or display name that wake-word dictations paste in (auto-paste on). voice-switch
    /// selects it at launch and before each wake-word handoff, since superwhisper was seen running the first recording
    /// after a relaunch in another mode (2026-10-28). Unset keeps superwhisper's active mode.
    public var pasteMode: String?
    /// macOS: a stop word ends the recording at once, and words said after it take the stop back until the text is pasted.
    /// Works only where voice-switch pastes the text itself (`pasteMode` with auto-paste off). Absent stays off.
    public var stopHold: Bool?
    public var noWakeWord: NoWakeWordConfig?
    /// Windows only. A second SAPI engine hears a stop word after body text.
    /// macOS decodes the key and does not use it. Apple Speech is not covered. Absent stays off.
    var dedicatedStopRecognizer: Bool? = nil
    /// Keep speaker playback from starting an automatic recording (Mac + Windows). Windows cancels it before the VAD;
    /// macOS keeps the raw mic and requires HAL voice activity detection. Absent means on; false turns it off.
    public var echoCancellation: Bool? = nil
    /// Folder of daily `yyyy-MM-dd.jsonl` files, or one file when the path ends in `.jsonl`.
    /// Absent uses the platform default. An unusable path is logged and the default is used.
    public var journalDir: String? = nil
    /// Optional task file an external updater refreshes; the task read at append time, or null.
    public var journalTaskFile: String? = nil
    public var triage: TriageSettings? = nil
    /// macOS only. Folder that keeps the audio of short utterances that did not wake (newest 300) with `misses.jsonl`,
    /// so missed wake words can be replayed through the recognizer later. Absent keeps nothing.
    public var missCaptureDir: String? = nil

    public init() {}
}

/// Reads both ways to write `dictation.transcriptReplacements` into one before-to-after dictionary. A spoken form listed
/// twice keeps its last entry, as a key written twice does.
@propertyWrapper
public struct TranscriptReplacements: Decodable {
    private struct Entry: Decodable {
        let before: [String]
        let after: String

        private enum CodingKeys: String, CodingKey { case before, after }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let one = try? c.decode(String.self, forKey: .before) {
                before = [one]
            } else {
                before = try c.decode([String].self, forKey: .before)
            }
            after = try c.decode(String.self, forKey: .after)
        }
    }

    public var wrappedValue: [String: String]?

    public init(wrappedValue: [String: String]?) { self.wrappedValue = wrappedValue }

    public init(from decoder: Decoder) throws {
        if (try? decoder.unkeyedContainer()) != nil {
            let entries = try [Entry](from: decoder)
            wrappedValue = Dictionary(entries.flatMap { entry in entry.before.map { ($0, entry.after) } }, uniquingKeysWith: { $1 })
        } else {
            wrappedValue = try [String: String](from: decoder)
        }
    }
}

extension KeyedDecodingContainer {
    /// The synthesized DictationConfig decoder calls this, so a config without the key still loads.
    func decode(_ type: TranscriptReplacements.Type, forKey key: Key) throws -> TranscriptReplacements {
        try decodeIfPresent(type, forKey: key) ?? TranscriptReplacements(wrappedValue: nil)
    }
}

public struct TriageSettings: Decodable {
    struct Route: Decodable {
        let action: WakeAction
        let heavy: Bool
        let graceSeconds: Double?
        /// What the destination is, in words. Shown in the window and sent to Jev for the heavy-route check, which
        /// cannot judge a destination it only knows as "コマンド".
        let name: String?
        let callNames: [String]

        private enum CodingKeys: String, CodingKey { case heavy, graceSeconds, name, callNames }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind = decoder.codingPath.last(where: { $0.intValue == nil })?.stringValue ?? ""
            action = try WakeAction(from: decoder, routeName: kind)
            heavy = try c.decodeIfPresent(Bool.self, forKey: .heavy) ?? true
            graceSeconds = try TriageSettings.grace(c)
            name = try c.decodeIfPresent(String.self, forKey: .name)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            callNames = try c.contains(.callNames) ? c.decode([String].self, forKey: .callNames).map(Self.callForm) : []
            guard !callNames.contains("") else {
                throw DecodingError.dataCorruptedError(forKey: .callNames, in: c,
                    debugDescription: "callNames must not contain a blank name.")
            }
        }

        static func callForm(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    public let enabled: Bool?
    let graceSeconds: Double
    let routes: [String: [Route]]

    private struct Candidates: Decodable {
        let routes: [Route]

        init(from decoder: Decoder) throws {
            if var array = try? decoder.unkeyedContainer() {
                var routes: [Route] = []
                while !array.isAtEnd { routes.append(try array.decode(Route.self)) }
                self.routes = routes
            } else {
                routes = [try Route(from: decoder)]
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case enabled, graceSeconds, routes, memo }

    /// Where every utterance with content goes at once, besides any request route: a thought, an unsure intent, an
    /// unsure kind. A memo is cheap to take back, so it never waits for review (2026-11-22).
    let memo: Route?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled)
        memo = try c.decodeIfPresent(Route.self, forKey: .memo)
        graceSeconds = try Self.grace(c) ?? 300
        routes = try c.decodeIfPresent([String: Candidates].self, forKey: .routes)?.mapValues(\.routes) ?? [:]
        let kinds = ["look_up", "self_task", "write_text", "computer_change", "delegate"]
        guard routes.keys.allSatisfy(kinds.contains) else {
            throw DecodingError.dataCorruptedError(forKey: .routes, in: c,
                debugDescription: "dictation.triage.routes contains an unknown kind.")
        }
    }

    private static func grace<Key: CodingKey>(_ c: KeyedDecodingContainer<Key>) throws -> Double? {
        guard let key = Key(stringValue: "graceSeconds"),
              let value = try c.decodeIfPresent(Double.self, forKey: key) else { return nil }
        guard value >= 0, value.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c,
                debugDescription: "graceSeconds must be a non-negative number.")
        }
        return value
    }
}


/// Load-time guardrails for timing fields that are easy to mistype 10x. Warn only; Config.clampTimings handles values that would trap.
/// Thresholds match Windows DictationTimingGuard (endSilenceMs > 10000, startTimeoutMs > 15000).
enum DictationTimingGuard {
    static func warnIfNeeded(_ cfg: Config) {
        if let ms = cfg.dictation?.endSilenceMs, ms > 10000 {
            log("dictation timing warn: endSilenceMs unusually high (\(ms)); example is 2400")
        }
        if let ms = cfg.dictation?.startTimeoutMs, ms > 15000 {
            log("dictation timing warn: startTimeoutMs unusually high (\(ms)); example is 3000")
        }
    }
}

public final class ConfigFile {
    let path: String
    private var mtime: Date?
    public private(set) var cfg: Config

    /// `strict` is `--check`: a key no setting reads fails the load. At launch each one is logged once and ignored,
    /// so a typo never keeps the app from starting.
    public init(path: String, strict: Bool = false) throws {
        self.path = path
        let loaded = try Self.load(path)
        cfg = loaded.config
        mtime = Self.modified(path)
        DictationTimingGuard.warnIfNeeded(cfg)
        do {
            let unknown = try loaded.unknownKeys.get()
            if strict, !unknown.isEmpty {
                throw NSError(domain: "voice-switch.config", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "unknown config keys, no setting reads them: \(unknown.joined(separator: ", "))"])
            }
            for key in unknown { log("config warning: unknown key \(key); no setting reads it, so it has no effect") }
        } catch let error where !strict {
            log("config warning: unknown keys not checked: \(error)")
        }
    }

    // Checked between utterances so wake words can be edited without a restart.
    public func reloadIfChanged() {
        let m = Self.modified(path)
        guard m != mtime else { return }
        mtime = m
        do {
            cfg = try Self.load(path).config
            log("config reloaded: \(cfg.wakeWords)")
            DictationTimingGuard.warnIfNeeded(cfg)
        } catch {
            log("config reload failed, keeping previous: \(error)")
        }
    }

    /// The config, and the keys in the file no setting reads; that second pass never fails the load itself.
    private static func load(_ path: String) throws -> (config: Config, unknownKeys: Result<[String], Error>) {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        var config = try JSONDecoder().decode(Config.self, from: data)
        if let options = config.dictation?.noWakeWord, !options.valid {
            throw NSError(domain: "voice-switch.config", code: 1, userInfo: [NSLocalizedDescriptionKey: "noWakeWord requires followupMs 1000...30000"])
        }
        config.applyDefaultStopWords()
        config.clampTimings()
        let actions = config.macOS?.actions ?? []
        for action in actions {
            guard let target = action.target else { continue }
            let others = actions.filter { $0.name != action.name }
            let reserved = config.wakeWords + (config.stopWords ?? []) + (config.macOS?.stickyWakeWords ?? [])
            guard others.count == actions.count - 1,
                  Set(action.wakeWords.map(normalize)).isDisjoint(with: (reserved + others.flatMap(\.wakeWords)).map(normalize)) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Target action needs a unique name and wake words."))
            }
            let shortcuts = ([config.pauseShortcut] + actions.map(\.shortcut)).compactMap { $0.flatMap(PauseShortcut.parse) }
            if let name = action.shortcut {
                guard let chord = PauseShortcut.parse(name), shortcuts.filter({ $0 == chord }).count == 1 else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Target shortcut is invalid or already assigned."))
                }
            }
            if let send = target.sendKey.flatMap({ PauseShortcut.parse($0.rawValue) }), shortcuts.contains(where: { $0 == send }) {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Target sendKey conflicts with a global shortcut."))
            }
        }
        return (config, Result { try UnknownConfigKeys.paths(in: data) })
    }

    private static func modified(_ path: String) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
    }
}

/// Key paths in a config file that no `Config` decoder reads: a typo or a removed setting. The known keys come from the
/// Decodable types themselves: `KeyReader` decodes the file once more and records every key a decoder asks for.
enum UnknownConfigKeys {
    /// One step of a key path: an object key taken literally (it may itself hold "." or "[0]"), or an array index.
    enum Segment: Hashable { case key(String), index(Int) }

    /// The root `windows` section, the Windows twin of `macOS`, which tests/parity/run_parity.py also sets aside.
    /// Windows matches names ignoring case (System.Text.Json PropertyNameCaseInsensitive), so every casing is its
    /// section; lowercased() agrees with its OrdinalIgnoreCase on this name. Every allowed_config_field_gaps key in
    /// tests/parity/contracts/platform_parity.json is a macOS key; tests/macos/ConfigUnknownKeys keeps it so.
    static func isOtherPlatform(_ path: [Segment]) -> Bool {
        guard path.count == 1, case .key(let name) = path[0] else { return false }
        return name.lowercased() == "windows"
    }

    static func paths(in data: Data) throws -> [String] {
        let json = try JSONDecoder().decode(JSONValue.self, from: data).value
        let reads = KeyReads()
        _ = try Config(from: KeyReader(value: json, path: [], codingPath: [], reads: reads))
        var unknown: [String] = []
        func walk(_ value: Any, _ path: [Segment]) {
            if let object = value as? [String: Any] {
                for (key, child) in object.sorted(by: { $0.key < $1.key }) {
                    let at = path + [.key(key)]
                    if reads.paths.contains(at) {
                        walk(child, at)
                    } else if !isOtherPlatform(at) {
                        unknown.append(display(at))
                    }
                }
            } else if let array = value as? [Any] {
                for (index, child) in array.enumerated() { walk(child, path + [.index(index)]) }
            }
        }
        walk(json, [])
        return unknown
    }

    /// "dictation.endSilenceMs", "macOS.actions[0].url"; a key holding ".", "[" or "]" is quoted so it does not read
    /// as the nested path it spells.
    static func display(_ path: [Segment]) -> String {
        path.enumerated().map { offset, segment in
            switch segment {
            case .index(let index):
                return "[\(index)]"
            case .key(let key):
                let name = key.contains(where: { ".[]".contains($0) }) ? "\"\(key)\"" : key
                return offset == 0 ? name : ".\(name)"
            }
        }.joined()
    }
}

private final class KeyReads { var paths: Set<[UnknownConfigKeys.Segment]> = [] }

/// The file as JSONSerialization-shaped values ([String: Any], [Any], String, NSNumber, NSNull), parsed by the
/// JSONDecoder that loads it: JSONSerialization rejects values JSONDecoder skips (1e9999), so their keys went
/// unnamed. A number no Swift type holds becomes `Unreadable`, which fails only a setting that reads it.
private struct JSONValue: Decodable {
    struct Unreadable {}
    let value: Any

    init(from decoder: Decoder) throws {
        if let object = try? decoder.container(keyedBy: NameKey.self) {
            value = try Dictionary(object.allKeys.map { ($0.stringValue, try object.decode(JSONValue.self, forKey: $0).value) },
                                   uniquingKeysWith: { _, last in last })
        } else if var array = try? decoder.unkeyedContainer() {
            var items: [Any] = []
            while !array.isAtEnd { items.append(try array.decode(JSONValue.self).value) }
            value = items
        } else {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() {
                value = NSNull()
            } else if let bool = try? single.decode(Bool.self) {
                value = NSNumber(value: bool)
            } else if let string = try? single.decode(String.self) {
                value = string
            } else if let int = try? single.decode(Int64.self) {
                value = NSNumber(value: int)
            } else if let uint = try? single.decode(UInt64.self) {
                value = NSNumber(value: uint)
            } else if let double = try? single.decode(Double.self) {
                value = NSNumber(value: double)
            } else {
                value = Unreadable()
            }
        }
    }
}

private struct NameKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private struct IndexKey: CodingKey {
    let intValue: Int?
    var stringValue: String { String(intValue ?? 0) }
    init(_ index: Int) { intValue = index }
    init?(intValue: Int) { self.intValue = intValue }
    init?(stringValue: String) { nil }
}

/// A Decoder over `JSONValue` output. It runs only after JSONDecoder accepted the same file, so values are
/// read leniently; what matters is that every container a type opens records the keys it asks for.
private struct KeyReader: Decoder {
    let value: Any
    let path: [UnknownConfigKeys.Segment]
    let codingPath: [CodingKey]
    let reads: KeyReads
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard let object = value as? [String: Any] else { throw mismatch([String: Any].self) }
        return KeyedDecodingContainer(KeyedReader<Key>(object: object, decoder: self))
    }
    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        guard let array = value as? [Any] else { throw mismatch([Any].self) }
        return UnkeyedReader(array: array, decoder: self)
    }
    func singleValueContainer() throws -> SingleValueDecodingContainer { SingleReader(decoder: self) }

    func child(_ value: Any, key: CodingKey, path: [UnknownConfigKeys.Segment]) -> KeyReader {
        KeyReader(value: value, path: path, codingPath: codingPath + [key], reads: reads)
    }
    func mismatch(_ type: Any.Type) -> DecodingError {
        .typeMismatch(type, DecodingError.Context(codingPath: codingPath, debugDescription: "config value has another type"))
    }
    func string() throws -> String {
        guard let s = value as? String else { throw mismatch(String.self) }
        return s
    }
    func number() throws -> NSNumber {
        guard let n = value as? NSNumber else { throw mismatch(NSNumber.self) }
        return n
    }
}

private struct KeyedReader<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let object: [String: Any]
    let decoder: KeyReader
    var codingPath: [CodingKey] { decoder.codingPath }
    var allKeys: [Key] { object.keys.compactMap { Key(stringValue: $0) } }

    func contains(_ key: Key) -> Bool {
        decoder.reads.paths.insert(path(key))
        return object[key.stringValue] != nil
    }
    func decodeNil(forKey key: Key) throws -> Bool { try child(key).value is NSNull }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try type.init(from: child(key)) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try type.init(from: child(key)) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try type.init(from: child(key)) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try type.init(from: child(key)) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try type.init(from: child(key)) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try type.init(from: child(key)) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try type.init(from: child(key)) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try type.init(from: child(key)) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try type.init(from: child(key)) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try type.init(from: child(key)) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try type.init(from: child(key)) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try type.init(from: child(key)) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try type.init(from: child(key)) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try type.init(from: child(key)) }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try type.init(from: child(key)) }
    func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) throws -> KeyedDecodingContainer<N> {
        try child(key).container(keyedBy: type)
    }
    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer { try child(key).unkeyedContainer() }
    func superDecoder() throws -> Decoder {
        guard let key = Key(stringValue: "super") else { throw decoder.mismatch(Key.self) }
        return try child(key)
    }
    func superDecoder(forKey key: Key) throws -> Decoder { try child(key) }

    private func path(_ key: Key) -> [UnknownConfigKeys.Segment] { decoder.path + [.key(key.stringValue)] }
    private func child(_ key: Key) throws -> KeyReader {
        decoder.reads.paths.insert(path(key))
        guard let value = object[key.stringValue] else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "no value"))
        }
        return decoder.child(value, key: key, path: path(key))
    }
}

private struct UnkeyedReader: UnkeyedDecodingContainer {
    let array: [Any]
    let decoder: KeyReader
    var currentIndex = 0
    var codingPath: [CodingKey] { decoder.codingPath }
    var count: Int? { array.count }
    var isAtEnd: Bool { currentIndex >= array.count }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd, array[currentIndex] is NSNull else { return false }
        currentIndex += 1
        return true
    }
    mutating func decode(_ type: Bool.Type) throws -> Bool { try type.init(from: next()) }
    mutating func decode(_ type: String.Type) throws -> String { try type.init(from: next()) }
    mutating func decode(_ type: Double.Type) throws -> Double { try type.init(from: next()) }
    mutating func decode(_ type: Float.Type) throws -> Float { try type.init(from: next()) }
    mutating func decode(_ type: Int.Type) throws -> Int { try type.init(from: next()) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try type.init(from: next()) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try type.init(from: next()) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try type.init(from: next()) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try type.init(from: next()) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try type.init(from: next()) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try type.init(from: next()) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try type.init(from: next()) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try type.init(from: next()) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try type.init(from: next()) }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { try type.init(from: next()) }
    mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type) throws -> KeyedDecodingContainer<N> {
        try next().container(keyedBy: type)
    }
    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer { try next().unkeyedContainer() }
    mutating func superDecoder() throws -> Decoder { try next() }

    private mutating func next() throws -> KeyReader {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(Any.self, DecodingError.Context(codingPath: codingPath, debugDescription: "array ended"))
        }
        defer { currentIndex += 1 }
        return decoder.child(array[currentIndex], key: IndexKey(currentIndex), path: decoder.path + [.index(currentIndex)])
    }
}

private struct SingleReader: SingleValueDecodingContainer {
    let decoder: KeyReader
    var codingPath: [CodingKey] { decoder.codingPath }

    func decodeNil() -> Bool { decoder.value is NSNull }
    func decode(_ type: Bool.Type) throws -> Bool { try decoder.number().boolValue }
    func decode(_ type: String.Type) throws -> String { try decoder.string() }
    func decode(_ type: Double.Type) throws -> Double { try decoder.number().doubleValue }
    func decode(_ type: Float.Type) throws -> Float { try decoder.number().floatValue }
    func decode(_ type: Int.Type) throws -> Int { try decoder.number().intValue }
    func decode(_ type: Int8.Type) throws -> Int8 { try decoder.number().int8Value }
    func decode(_ type: Int16.Type) throws -> Int16 { try decoder.number().int16Value }
    func decode(_ type: Int32.Type) throws -> Int32 { try decoder.number().int32Value }
    func decode(_ type: Int64.Type) throws -> Int64 { try decoder.number().int64Value }
    func decode(_ type: UInt.Type) throws -> UInt { try decoder.number().uintValue }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try decoder.number().uint8Value }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try decoder.number().uint16Value }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try decoder.number().uint32Value }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try decoder.number().uint64Value }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try type.init(from: decoder) }
}

/// URL actions are decoded at the config boundary; execution never repairs or shell-quotes them.
public struct MacOSActions: Decodable {
    var wakeURL: ActionURL?
    var stopURL: ActionURL?
    public var actions: [WakeAction]?
    public var stickyTarget: Bool?
    /// Wake words that start a sticky dictation. The default wake words keep pasting into the frontmost app.
    var stickyWakeWords: [String]?
    /// Bundle IDs that get Return after a sticky paste (a tmux pane uses its terminal's). Absent: paste only.
    public var stickyEnterApps: [String]?
}

public struct VoiceTarget: Decodable, Equatable, Sendable {
    public enum SendKey: String, Decodable, Sendable {
        case enter = "Enter", controlEnter = "Control+Enter", commandEnter = "Meta+Enter"
    }
    public let bundleID: String
    public let windowTitle: String
    public let fieldIdentifier: String
    public let sendKey: SendKey?
}

/// A wake phrase that sends the dictated text to a URL, a command or a specific macOS field.
public struct WakeAction: Decodable {
    public enum Delivery: Equatable { case open(ActionURL), post(ActionURL), command(String), target(VoiceTarget) }

    public let name: String
    public let wakeWords: [String]
    public let delivery: Delivery
    public var target: VoiceTarget? {
        guard case .target(let target) = delivery else { return nil }
        return target
    }
    /// nil for a command or field action.
    var url: ActionURL? {
        switch delivery {
        case .open(let u), .post(let u): return u
        case .command, .target: return nil
        }
    }
    /// Superwhisper mode (key or name) used for this action's dictation, typically one with auto-paste off
    /// so the text reaches only the action. Absent falls back to `dictation.superwhisperMode`.
    public let superwhisperMode: String?
    /// Query item carrying the dictation. JSON `inputParam`; defaults to `input` when omitted or null.
    let inputParam: String?
    /// Environment variable holding a bearer token. When set, the dictation is POSTed to the https `url` as
    /// multipart form fields rendered by `postFields` instead of being opened.
    public let tokenEnv: String?
    /// Multipart field name to value template for a tokenEnv action; `{text}` and `{recordedAtMs}` are replaced.
    /// Absent sends `defaultPostFields`.
    let fields: [String: String]?
    /// Shown in the HUD instead of the mic while this action waits for text: an .app gives its own icon,
    /// anything else is read as an image. Windows reads an .exe's icon the same way.
    public let icon: String?
    /// Global key that starts this action, same names as `pauseShortcut`. Absent registers none.
    public let shortcut: String?

    private enum CodingKeys: String, CodingKey { case name, wakeWords, url, command, target, superwhisperMode, inputParam, tokenEnv, icon, fields, shortcut }

    /// The Pebble Index webhook in transcription-only mode, so a receiver built for it accepts a config without fields.
    static let defaultPostFields = ["transcription": "{text}", "recordedAt": "{recordedAtMs}", "client": "ring"]

    public init(from decoder: Decoder) throws {
        try self.init(from: decoder, routeName: nil)
    }

    init(from decoder: Decoder, routeName: String?) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try routeName ?? c.decode(String.self, forKey: .name)
        wakeWords = try routeName == nil ? c.decode([String].self, forKey: .wakeWords) : []
        let url = try c.decodeIfPresent(ActionURL.self, forKey: .url)
        let command = try c.decodeIfPresent(String.self, forKey: .command)
        superwhisperMode = try c.decodeIfPresent(String.self, forKey: .superwhisperMode)
        let configuredInput = try c.decodeIfPresent(String.self, forKey: .inputParam)
        let routeTemplate = routeName == nil ? nil : url.flatMap { URLComponents(string: $0.rawValue) }?
            .queryItems?.first { $0.value == "{text}" }?.name
        inputParam = configuredInput ?? routeTemplate
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        shortcut = try c.decodeIfPresent(String.self, forKey: .shortcut)
        tokenEnv = try c.decodeIfPresent(String.self, forKey: .tokenEnv)
        fields = try c.decodeIfPresent([String: String].self, forKey: .fields)
        guard routeName != nil || !wakeWords.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .wakeWords, in: c,
                debugDescription: "Wake action needs at least one wake word.")
        }
        if let target = try c.decodeIfPresent(VoiceTarget.self, forKey: .target) {
            guard routeName == nil, url == nil, command == nil, tokenEnv == nil, fields == nil, inputParam == nil,
                  superwhisperMode == nil, !wakeWords.contains(where: { normalize($0).isEmpty }),
                  [name, target.bundleID, target.windowTitle, target.fieldIdentifier].allSatisfy({
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else {
                throw DecodingError.dataCorruptedError(forKey: .target, in: c,
                    debugDescription: "Target needs a named wake action and nonempty selectors. Other deliveries and Superwhisper modes are not allowed.")
            }
            delivery = .target(target)
            return
        }
        if let command {
            if url != nil {
                throw DecodingError.dataCorruptedError(forKey: .command, in: c,
                    debugDescription: "Wake action takes either url or command, not both.")
            }
            for (key, present) in [(CodingKeys.tokenEnv, tokenEnv != nil), (.fields, fields != nil), (.inputParam, inputParam != nil)] where present {
                throw DecodingError.dataCorruptedError(forKey: key, in: c,
                    debugDescription: "Wake action \(key.stringValue) needs url; a command action reads the dictation on stdin.")
            }
            if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw DecodingError.dataCorruptedError(forKey: .command, in: c,
                    debugDescription: "Wake action command must not be empty.")
            }
            delivery = .command(command)
            return
        }
        guard let url else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c,
                debugDescription: "Wake action needs a url or a command.")
        }
        delivery = tokenEnv == nil ? .open(url) : .post(url)
        if let p = inputParam, !GrokBotPrompt.isValidInputParam(p) {
            throw DecodingError.dataCorruptedError(forKey: .inputParam, in: c,
                debugDescription: "Wake action inputParam must be a non-empty RFC 3986 unreserved query name.")
        }
        if let t = tokenEnv, t.trimmingCharacters(in: .whitespaces).isEmpty || !url.rawValue.lowercased().hasPrefix("https://") {
            throw DecodingError.dataCorruptedError(forKey: .tokenEnv, in: c,
                debugDescription: "Wake action tokenEnv needs an https:// url and a non-empty environment variable name.")
        }
        if tokenEnv != nil, inputParam != nil {
            throw DecodingError.dataCorruptedError(forKey: .inputParam, in: c,
                debugDescription: "Wake action inputParam does not apply to a tokenEnv action; name the multipart fields in fields instead.")
        }
        if let f = fields {
            if tokenEnv == nil {
                throw DecodingError.dataCorruptedError(forKey: .fields, in: c,
                    debugDescription: "Wake action fields needs tokenEnv; only a POST action sends multipart fields.")
            }
            // A quote or line break in a name would end the Content-Disposition header early.
            if f.keys.contains(where: { name in name.isEmpty || name.contains(where: { "\"\r\n".contains($0) }) }) {
                throw DecodingError.dataCorruptedError(forKey: .fields, in: c,
                    debugDescription: "Wake action fields must not have an empty field name or a name with a quote or line break.")
            }
        }
    }

    /// Multipart name/value pairs sorted by name. `{text}` is replaced in one pass, so a dictation containing
    /// "{recordedAtMs}" stays literal.
    public func postFields(text: String, recordedAtMs: Int64) -> [(name: String, value: String)] {
        let ms = String(recordedAtMs)
        return (fields ?? WakeAction.defaultPostFields).sorted { $0.key < $1.key }.map { field in
            (field.key, field.value.components(separatedBy: "{text}")
                .map { $0.replacingOccurrences(of: "{recordedAtMs}", with: ms) }
                .joined(separator: text))
        }
    }

    /// `open` arguments with the URL's `input` query replaced by `input` (one item, percent-encoded).
    public func openArguments(input: String) -> [String] {
        guard case .open(let url) = delivery else { return [] }
        let param = inputParam ?? "input"
        let text: String
        if GrokBotPrompt.isPrompt(url.rawValue) {
            let (fitted, _) = GrokBotPrompt.fit(input)
            text = fitted
        } else {
            text = input
        }
        guard var parts = URLComponents(string: url.rawValue) else { return url.openArguments }
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let value = text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        var items = (parts.percentEncodedQueryItems ?? []).filter { $0.name != param }
        items.append(URLQueryItem(name: param, value: value))
        parts.percentEncodedQueryItems = items
        return ["-g", "--", parts.string ?? url.rawValue]
    }
}

/// Grok Bot prompt-link limits (documented, not live-tested; staff forum 2026-10-16).
/// Mirrors Core GrokBotPrompt line for line: CR LF and CR become LF, tab runs become one space, trim,
/// cap the percent-encoded value at 1000 characters on a whole UTF-8 scalar.
public enum GrokBotPrompt {
    public static func isPrompt(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url),
              parts.scheme?.lowercased() == "grokbot",
              parts.host?.lowercased() == "app",
              parts.path == "/v1/prompt" else { return false }
        return true
    }

    static func isValidInputParam(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_" || $0 == "~") }
    }

    public static func fit(_ text: String) -> (fitted: String, truncated: Bool) {
        let collapsed = text.replacingOccurrences(of: "\\r\\n?", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\\t+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        var fitted = ""
        var encodedLength = 0
        for scalar in collapsed.unicodeScalars {
            var chunk = ""
            for b in String(scalar).utf8 {
                if unreserved.contains(b) {
                    chunk.append(Character(UnicodeScalar(b)))
                } else {
                    chunk += String(format: "%%%02X", b)
                }
            }
            if encodedLength + chunk.count > 1000 {
                return (fitted, true)
            }
            fitted += String(scalar)
            encodedLength += chunk.count
        }
        return (fitted, false)
    }
}

public struct ActionURL: Decodable, Equatable, Sendable {
    public let rawValue: String
    var openArguments: [String] { ["-g", "--", rawValue] }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        func invalid() -> DecodingError {
            .dataCorruptedError(in: container, debugDescription:
                "URL action must be an absolute application URL (for example superwhisper://record); " +
                "encode spaces as %20, use valid percent escapes, and do not use file/data/javascript URLs.")
        }
        guard !raw.isEmpty,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let colon = raw.firstIndex(of: ":") else { throw invalid() }
        let scheme = String(raw[..<colon])
        guard scheme.range(of: "^[A-Za-z][A-Za-z0-9+.-]*$", options: .regularExpression) != nil,
              !["file", "data", "javascript"].contains(scheme.lowercased()) else { throw invalid() }
        let destination = raw[raw.index(after: colon)...]
        guard !destination.isEmpty, destination != "//" else { throw invalid() }
        let bytes = Array(raw.utf8)
        func hex(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
        for i in bytes.indices where bytes[i] == 37 {
            guard i + 2 < bytes.count, hex(bytes[i + 1]), hex(bytes[i + 2]) else { throw invalid() }
        }
        guard let parsed = URLComponents(string: raw), parsed.scheme != nil else { throw invalid() }
        rawValue = raw
    }
}
