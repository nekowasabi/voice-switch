// Pure Superwhisper mode helpers shared with Windows SuperwhisperModes.cs.
// Resolve / Decide need no AppKit; MacApp wires switch + paste around them.
import Foundation
import CoreFoundation

/// How the pane router disposed of a dictation. Same semantics as Windows `RouteDisposition`.
/// SkippedNoBody: pane chosen but no extractable body — must not paste the full text.
/// SendFailed: pane+body known but send-keys failed; Superwhisper's auto-paste delivers the full text, voice-switch pastes nothing.
public enum RouteDisposition: Equatable, Sendable {
    case sent
    case skippedNoBody
    case sendFailed
    case notRouted
}

/// What the router did (Windows `RouteResult`).
public struct RouteResult: Equatable, Sendable {
    public let disposition: RouteDisposition

    static let sent = RouteResult(disposition: .sent)
    static let skippedNoBody = RouteResult(disposition: .skippedNoBody)
    static let notRouted = RouteResult(disposition: .notRouted)
    static let sendFailed = RouteResult(disposition: .sendFailed)
}

public enum DictationDelivery: Equatable {
    case pane
    case paste
    case superwhisper
}

/// A key match anywhere wins over a name match (Windows SuperwhisperModes.ResolveKey).
public func resolveSuperwhisperModeKey(_ wanted: String, modeJsons: [String]) -> String? {
    let modes: [(key: String, name: String?)] = modeJsons.compactMap { json in
        guard let key = jsonStringField(json, "key"), !key.isEmpty else { return nil }
        return (key, jsonStringField(json, "name"))
    }
    if let hit = modes.first(where: { $0.key.caseInsensitiveCompare(wanted) == .orderedSame }) {
        return hit.key
    }
    return modes.first(where: { ($0.name ?? "").caseInsensitiveCompare(wanted) == .orderedSame })?.key
}

public func activeSuperwhisperMode(_ preferencesJson: String?) -> String? {
    guard let preferencesJson else { return nil }
    guard let value = jsonStringField(preferencesJson, "activeMode"), !value.isEmpty else { return nil }
    return value
}

/// With a no-auto-paste mode in use, a dictation no pane took would otherwise land nowhere.
/// SkippedNoBody must not Paste (that would be a full-text fallback after extract failure).
/// SendFailed decides `.paste` only when a mode was requested; no handoff pastes on `.paste` (a18e184, 223e91a).
public func decideDictationDelivery(modeRequested: Bool, route: RouteDisposition) -> DictationDelivery {
    switch route {
    case .sent, .skippedNoBody:
        return .pane
    case .sendFailed, .notRouted:
        return modeRequested ? .paste : .superwhisper
    }
}

func jsonStringField(_ json: String, _ name: String) -> String? {
    guard let data = json.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let value = root[name] as? String else { return nil }
    return value
}

public func superwhisperModeUsesLLM(_ wanted: String?, activeMode: String? = nil, modeJsons: [String]) -> Bool {
    [wanted, activeMode].contains { mode in
        guard let mode, let key = resolveSuperwhisperModeKey(mode, modeJsons: modeJsons) else { return false }
        return modeJsons.contains { json in
            jsonStringField(json, "key") == key && !(jsonStringField(json, "languageModelID") ?? "").isEmpty
        }
    }
}

public func superwhisperAutoPasteDisabled(_ wanted: String?, modeJsons: [String], rejectRewrites: Bool = false) -> Bool {
    guard let wanted, let key = resolveSuperwhisperModeKey(wanted, modeJsons: modeJsons) else { return false }
    let matching = modeJsons.compactMap { json -> [String: Any]? in
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              object["key"] as? String == key else { return nil }
        return object
    }
    guard matching.count == 1, let value = matching[0]["autoPaste"] as? NSNumber,
          CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
    if rejectRewrites, matching[0]["translateToEnglish"] as? Bool == true || matching[0]["scriptEnabled"] as? Bool == true { return false }
    return !value.boolValue
}

public struct DirectMode: Equatable {
    public let key: String
    public let name: String
    public let waitForLLM: Bool

    public init?(_ wanted: String?, modeJsons: [String], preserveTranscriptModeNames: [String]? = nil) {
        // Why: a recording identifies its mode by display name, which need not equal its key.
        guard let wanted, let key = resolveSuperwhisperModeKey(wanted.trimmingCharacters(in: .whitespacesAndNewlines), modeJsons: modeJsons),
              superwhisperAutoPasteDisabled(key, modeJsons: modeJsons, rejectRewrites: true),
              let json = modeJsons.first(where: { jsonStringField($0, "key") == key }),
              let name = jsonStringField(json, "name"), !name.allSatisfy(\.isWhitespace),
              modeJsons.filter({ jsonStringField($0, "name") == name }).count == 1 else { return nil }
        // Why: only explicitly trusted cleanup modes may rewrite text.
        let usesLLM = superwhisperModeUsesLLM(key, modeJsons: modeJsons)
        guard !usesLLM || protectedTranscriptModes(preserveTranscriptModeNames).contains(name) else { return nil }
        self.key = key
        self.name = name
        waitForLLM = usesLLM
    }
}

/// The usable `transcriptReplacements` entries, longest spoken form first, so まるかっことじ wins over まるかっこ.
private func approvedReplacements(_ replacements: [String: String]?) -> [(key: String, value: String)] {
    (replacements ?? [:]).filter { key, value in
        !key.allSatisfy(\.isWhitespace) && !value.allSatisfy(\.isWhitespace)
    }.sorted { $0.key.count > $1.key.count }
}

/// The `dictation` settings that shape a paste.
public struct PasteRules {
    var replacements: [String: String]?
    var trimBracketPunctuation: Bool?
    var trimSymbolPunctuation: Bool?
    var spokenSymbols: Bool?

    public init(replacements: [String: String]? = nil, trimBracketPunctuation: Bool? = nil, trimSymbolPunctuation: Bool? = nil,
                spokenSymbols: Bool? = nil) {
        self.replacements = replacements
        self.trimBracketPunctuation = trimBracketPunctuation
        self.trimSymbolPunctuation = trimSymbolPunctuation
        self.spokenSymbols = spokenSymbols
    }
}

/// The text a paste writes. Only the paste uses it: routing, the sticky Return, actions and history read the spoken text,
/// since a rule such as かぎかっこ → 「 changes which words count as quoted. One pass; a replacement is not replaced again.
/// `spokenSymbols` finds the names of symbols by their reading, and the name of an open bracket said again closes it: a
/// recognizer hears かぎかっこ reliably and the short 閉じ after it not (7 of 29 recordings, 2026-12-23).
/// `trimBracketPunctuation` then drops the 、 and 。 a recognizer writes for the pauses around a spoken bracket: after an
/// opening one, before a closing one, and 。 after a closing one. 、 after a closing one stays, as in 「A」、「B」.
/// `trimSymbolPunctuation` drops them on both sides of any other symbol a rule wrote, such as ダッシュ → ——.
public func replaceForPaste(_ spoken: String, _ rules: PasteRules) -> String {
    let words = approvedReplacements(rules.replacements)
    let symbols = rules.spokenSymbols == true ? SpokenSymbols(words) : nil
    var rest = spoken[...]
    var pasted = ""
    var open: [Character] = []
    while let next = rest.first {
        var found = words.first { rest.hasPrefix($0.key) }.map { (count: $0.key.count, value: $0.value) }
        if let heard = symbols?.match(rest), heard.count > found?.count ?? 0 { found = heard }
        guard let found else {
            pasted.append(next)
            rest = rest.dropFirst()
            continue
        }
        rest = rest.dropFirst(found.count)
        if rules.trimSymbolPunctuation == true, isSymbol(found.value), !found.value.contains(where: isBracket) {
            while let last = pasted.last, "、。".contains(last) { pasted.removeLast() }
            rest = rest.drop { "、。".contains($0) }
        }
        guard symbols != nil, found.value.count == 1, let mark = found.value.first else {
            pasted += found.value
            continue
        }
        if let closing = closingBracket(mark) {
            if let start = open.lastIndex(of: mark) {
                open.removeSubrange(start...)
                pasted.append(closing)
                continue
            }
            open.append(mark)
        } else if let start = open.lastIndex(where: { closingBracket($0) == mark }) {
            open.removeSubrange(start...)
        }
        pasted.append(mark)
    }
    guard rules.trimBracketPunctuation == true else { return pasted }
    // Ps and Pe are Unicode's opening and closing brackets, so a newly registered bracket needs no rule of its own.
    return pasted.replacingOccurrences(of: #"(?<=\p{Ps})[、。]+|[、。]+(?=\p{Pe})|(?<=\p{Pe})。+"#, with: "", options: .regularExpression)
}

private func isSymbol(_ value: String) -> Bool { !value.contains { $0.isLetter || $0.isNumber } }

private func isBracket(_ mark: Character) -> Bool {
    mark.unicodeScalars.contains { [.openPunctuation, .closePunctuation].contains($0.properties.generalCategory) }
}

/// The partner of an opening bracket, or nil for anything else. Unicode puts it one code point later, or two for [ and {.
private func closingBracket(_ mark: Character) -> Character? {
    guard mark.unicodeScalars.count == 1, let scalar = mark.unicodeScalars.first, scalar.properties.generalCategory == .openPunctuation else { return nil }
    return [1, 2].compactMap { Unicode.Scalar(scalar.value + $0) }.first { $0.properties.generalCategory == .closePunctuation }.map(Character.init)
}

/// How a Japanese text is read, in hiragana: 丸括弧, 丸カッコ and まるかっこ are all まるかっこ, and 鍵かっこと字 is かぎかっことじ.
private func japaneseReading(_ text: Substring) -> String {
    let source = String(text)
    let tokens = CFStringTokenizerCreate(nil, source as CFString, CFRange(location: 0, length: source.utf16.count), kCFStringTokenizerUnitWord,
                                         Locale(identifier: "ja_JP") as CFLocale)
    var latin = ""
    while !CFStringTokenizerAdvanceToNextToken(tokens).isEmpty {
        latin += CFStringTokenizerCopyCurrentTokenAttribute(tokens, kCFStringTokenizerAttributeLatinTranscription) as? String ?? ""
    }
    return latin.applyingTransform(.latinToHiragana, reverse: false) ?? ""
}

/// The registered names whose spelling is a symbol, by reading. An opening bracket also gets its name + 閉じ.
private struct SpokenSymbols {
    private var values: [String: String] = [:]
    private var kana: Set<Character> = []
    private var longest = 0

    init(_ words: [(key: String, value: String)]) {
        for (name, value) in words where !name.isEmpty && name.allSatisfy(\.isLetter) && isSymbol(value) {
            let reading = japaneseReading(name[...])
            if let mark = value.first, value.count == 1, let closing = closingBracket(mark) { add(reading + "とじ", String(closing)) }
            add(reading, value)
        }
    }

    // Why: a short name has homophones (てん is 点, 店 and 天), so it is only found as it is registered.
    private mutating func add(_ reading: String, _ value: String) {
        guard reading.count >= 4 else { return }
        values[reading] = value
        kana.formUnion(reading)
        longest = max(longest, reading.count)
    }

    /// The longest name `text` starts with. A kana reads as itself, so one no name has ends the search before the slow reading.
    func match(_ text: Substring) -> (count: Int, value: String)? {
        let near = text.prefix(longest).prefix { character in
            guard character.isLetter, !character.isASCII else { return false }
            let hiragana = String(character).applyingTransform(.hiraganaToKatakana, reverse: true) ?? ""
            return !("ぁ"..."ゖ").contains(hiragana) || kana.contains(Character(hiragana))
        }
        for count in stride(from: near.count, to: 1, by: -1) {
            if let value = values[japaneseReading(near.prefix(count))] { return (count, value) }
        }
        return nil
    }
}

// Why: a size or similarity threshold misses one changed digit. Keep decimal points and signs significant.
private func changedTranscript(_ original: String, _ polished: String, replacements: [String: String]?) -> Bool {
    func content(_ text: String) -> String {
        // Why: joining 十、五 changes the number, but a kanji numeral can also belong to an approved name.
        var result = ""
        for part in text.split(whereSeparator: { $0 == "、" || $0 == "。" }) {
            if result.last?.isNumber == true && part.first?.isNumber == true { result.append("、") }
            result.append(contentsOf: part)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func numericParts(_ text: String) -> [String] {
        let characters = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "+-−.％%＋－．"))
        return text.unicodeScalars.split { !characters.contains($0) }.map(String.init)
    }
    let before = content(original)
    let after = content(polished)
    if before.isEmpty { return false }
    if numericParts(original) != numericParts(polished) { return true }
    if before == after { return false }
    let rules = Dictionary(grouping: approvedReplacements(replacements), by: { $0.key.first })

    // Consume each match once. Replacing in an intermediate string would allow chained rewrites.
    func matches(_ input: Substring) -> Bool {
        var source = input
        var output = after[...]
        while !source.isEmpty && !output.isEmpty {
            if let rule = rules[source.first]?.first(where: { source.hasPrefix($0.key) && output.hasPrefix($0.value) }) {
                source = source.dropFirst(rule.key.count)
                output = output.dropFirst(rule.value.count)
            } else if source.removeFirst() != output.removeFirst() {
                return false
            }
        }
        return source.isEmpty && output.isEmpty
    }
    if matches(before[...]) { return false }
    for filler in ["えーと", "ええと"] where before.hasPrefix(filler) {
        return !matches(before.dropFirst(filler.count).drop(while: \.isWhitespace))
    }
    return true
}

public func protectedTranscriptModes(_ names: [String]?) -> Set<String> {
    Set((names ?? []).filter { !$0.allSatisfy(\.isWhitespace) })
}

/// Polls superwhisper's recordings folder for the run that started at or after `since` (unix seconds).
/// "" means there is no deliverable text. nil means a timeout or ambiguous recording.
/// waitForLLM: superwhisper writes `result` first and `llmResult` after its language model; it pastes per the mode active
/// at that second write, so a temporary mode must stay until then (restoring at the first write pasted automatic recordings).
/// onRun hears "started id=<run>" once per new run folder and "result id=<run> kind=<case>" when one is read, never the text.
public func awaitResult(in dir: String, since: Int, excluding previousRuns: Set<String> = [], waitForLLM: Bool = false,
                        preserveTranscriptModeNames: [String]? = nil, transcriptReplacements: [String: String]? = nil,
                        requireSingleRecording: Bool = false, expectedModeName: String? = nil, restoreFocus: () async -> Void = {},
                        onRetained: () -> Void = {},
                        onRun: (String) -> Void = { _ in }) async -> String? {
    let protected = protectedTranscriptModes(preserveTranscriptModeNames)
    var early: (id: String, text: String)?
    var seen: Set<String> = []
    var observedFolders: Set<String> = []
    let exclusive = requireSingleRecording || expectedModeName != nil || !protected.isEmpty
    for poll in 0 ..< 300 {
        // Why: checking focus and the result together avoids a fixed two-second delay for a ready recording.
        if poll < 20 { await restoreFocus() }
        // Count folders across polls. A second writer may not have finished meta.json or may disappear.
        let folders = recordingFolders(in: dir, since: since, excluding: previousRuns)
        if exclusive { observedFolders.formUnion(folders) }
        if observedFolders.count > 1 {
            onRun("multiple new recordings, result withheld")
            return nil
        }
        runs: for (name, meta, run) in superwhisperRuns(in: dir, folders: folders) {
            if seen.insert(name).inserted { onRun("started id=\(name)") }
            if let expectedModeName, run != .unjudged, meta["modeName"] as? String != expectedModeName {
                onRun("recording mode not confirmed, result withheld")
                return nil
            }
            // Only trust this recording's mode. The active preference can change while processing.
            let matches = protected.contains(meta["modeName"] as? String ?? "")
            switch run {
            case .unjudged: continue
            case .heardNothing:
                onRun("result id=\(name) kind=heardNothing")
                return ""
            case let .polished(text):
                if !protected.isEmpty, let original = meta["result"] as? String {
                    // Why: .polished already substituted the original for an empty rewrite.
                    let emptyRewrite = meta["llmResult"] as? String == ""
                        && (meta["languageModelProcessingTime"] as? NSNumber).map {
                            CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite && $0.doubleValue > 0
                        } == true
                    if matches, emptyRewrite || changedTranscript(original, text, replacements: transcriptReplacements) {
                        onRetained()
                        onRun("result id=\(name) kind=retained")
                        return original
                    }
                    if !matches, (meta["llmResult"] as? String ?? "").isEmpty {
                        onRun("result id=\(name) kind=withheld")
                        return ""
                    }
                }
                onRun("result id=\(name) kind=polished")
                return text
            case let .transcribed(text):
                // Superwhisper pastes only at the language model's write; a run that can still paste is not
                // done, whichever mode the dictation ran in. (Waiting used to need a temporary mode switch.)
                let needsTransformation = !protected.isEmpty && !matches
                guard needsTransformation || waitForLLM || run.inFlight(meta: meta) else {
                    onRun("result id=\(name) kind=transcribed")
                    return text
                }
                // The newest judged run is ours; an older finished run must not stand in while it waits.
                if !exclusive { early = (name, text) }
                break runs
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
    }
    if let early {
        onRun("result id=\(early.id) kind=transcribed (language model did not finish)")
    }
    return early?.text
}

/// One superwhisper run as its meta.json shows it. Superwhisper first writes a placeholder with duration and
/// processingTime 0 and an empty result; only a filled duration says it has judged the audio.
public enum SuperwhisperRun: Equatable {
    case unjudged
    case heardNothing
    case transcribed(String)
    case polished(String)

    init(meta: [String: Any]) {
        let judged = ((meta["duration"] ?? meta["processingTime"]) as? NSNumber)?.doubleValue ?? 0 > 0
        let result = meta["result"] as? String ?? ""
        let llm = meta["llmResult"] as? String ?? ""
        if !judged { self = .unjudged }
        else if !llm.isEmpty || (meta["languageModelProcessingTime"] != nil && !result.isEmpty) { self = .polished(llm.isEmpty ? result : llm) }
        else if result.isEmpty { self = .heardNothing }
        else { self = .transcribed(result) }
    }

    /// Still able to paste: unjudged, or transcribed by a mode that has a language model still to run.
    public func inFlight(meta: [String: Any]) -> Bool {
        switch self {
        case .unjudged: true
        // Why: Superwhisper 3.9 writes an empty key for a mode without a language model.
        case .transcribed: (meta["languageModelKey"] as? String)?.isEmpty == false
        case .heardNothing, .polished: false
        }
    }
}

public func recordingFolders(in dir: String, since: Int, excluding previousRuns: Set<String>) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return names.filter { name in
        guard !previousRuns.contains(name), let t = Int(name), t >= since else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: "\(dir)/\(name)", isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// Newest first.
public func superwhisperRuns(in dir: String, since: Int, excluding previousRuns: Set<String> = []) -> [(name: String, meta: [String: Any], run: SuperwhisperRun)] {
    superwhisperRuns(in: dir, folders: recordingFolders(in: dir, since: since, excluding: previousRuns))
}

private func superwhisperRuns(in dir: String, folders: [String]) -> [(name: String, meta: [String: Any], run: SuperwhisperRun)] {
    folders.sorted().reversed().compactMap { name in
        guard let data = FileManager.default.contents(atPath: "\(dir)/\(name)/meta.json"),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (name, meta, SuperwhisperRun(meta: meta))
    }
}

/// A handoff that timed out kept its temporary mode; restoring it while that run still works lets the run paste.
/// Waits up to 30 s for runs of the last `window` seconds to finish; true when none is left in flight.
public func awaitRunsSettled(in dir: String, now: Int = Int(Date().timeIntervalSince1970), window: Int = 180) async -> Bool {
    for _ in 0 ..< 300 {
        if !superwhisperRuns(in: dir, since: now - window).contains(where: { $0.run.inFlight(meta: $0.meta) }) { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return false
}
