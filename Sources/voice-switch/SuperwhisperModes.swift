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

public func superwhisperAutoPasteDisabled(_ wanted: String?, modeJsons: [String], forWakeMerge: Bool = false) -> Bool {
    guard let wanted, let key = resolveSuperwhisperModeKey(wanted, modeJsons: modeJsons) else { return false }
    let matching = modeJsons.compactMap { json -> [String: Any]? in
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              object["key"] as? String == key else { return nil }
        return object
    }
    guard matching.count == 1, let value = matching[0]["autoPaste"] as? NSNumber,
          CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
    if forWakeMerge, matching[0]["translateToEnglish"] as? Bool == true || matching[0]["scriptEnabled"] as? Bool == true { return false }
    return !value.boolValue
}

public struct DirectMode: Equatable {
    public let key: String
    public let name: String
    public let waitForLLM: Bool

    public init?(_ wanted: String?, modeJsons: [String], preserveTranscriptModeNames: [String]? = nil) {
        // Why: a recording identifies its mode by display name, which need not equal its key.
        guard let wanted, let key = resolveSuperwhisperModeKey(wanted.trimmingCharacters(in: .whitespacesAndNewlines), modeJsons: modeJsons),
              superwhisperAutoPasteDisabled(key, modeJsons: modeJsons, forWakeMerge: true),
              let json = modeJsons.first(where: { jsonStringField($0, "key") == key }),
              let name = jsonStringField(json, "name"), !name.allSatisfy(\.isWhitespace),
              modeJsons.filter({ jsonStringField($0, "name") == name }).count == 1 else { return nil }
        // Why: a raw prefix can undo redaction. Only explicitly trusted cleanup modes may rewrite text.
        let usesLLM = superwhisperModeUsesLLM(key, modeJsons: modeJsons)
        guard !usesLLM || protectedTranscriptModes(preserveTranscriptModeNames).contains(name) else { return nil }
        self.key = key
        self.name = name
        waitForLLM = usesLLM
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
    let approved = (replacements ?? [:]).filter { key, value in
        !key.allSatisfy(\.isWhitespace) && !value.allSatisfy(\.isWhitespace)
    }.sorted { $0.key.count > $1.key.count }
    let rules = Dictionary(grouping: approved, by: { $0.key.first })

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

public struct SuperwhisperSegment: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public func superwhisperSegments(in meta: [String: Any]) -> [SuperwhisperSegment] {
    guard let raw = meta["segments"] as? [[String: Any]] else { return [] }
    var segments: [SuperwhisperSegment] = []
    for entry in raw {
        guard let startNum = entry["start"] as? NSNumber,
              let endNum = entry["end"] as? NSNumber,
              CFGetTypeID(startNum) != CFBooleanGetTypeID(), CFGetTypeID(endNum) != CFBooleanGetTypeID(),
              let text = entry["text"] as? String, !text.isEmpty else { return [] }
        let start = startNum.doubleValue
        let end = endNum.doubleValue
        guard start.isFinite, end.isFinite, start >= (segments.last?.start ?? 0), end >= start else { return [] }
        segments.append(SuperwhisperSegment(start: start, end: end, text: text))
    }
    return segments
}

/// Polls superwhisper's recordings folder for the run that started at or after `since` (unix seconds).
/// "" means there is no deliverable text. nil means a timeout or ambiguous recording.
/// waitForLLM: superwhisper writes `result` first and `llmResult` after its language model; it pastes per the mode active
/// at that second write, so a temporary mode must stay until then (restoring at the first write pasted automatic recordings).
/// onRun hears "started id=<run>" once per new run folder and "result id=<run> kind=<case>" when one is read, never the text.
public func awaitResult(in dir: String, since: Int, excluding previousRuns: Set<String> = [], waitForLLM: Bool = false,
                        preserveTranscriptModeNames: [String]? = nil, transcriptReplacements: [String: String]? = nil,
                        requireSingleRecording: Bool = false, direct: (id: String, modeName: String)? = nil,
                        expectedModeName: String? = nil, restoreFocus: () async -> Void = {},
                        onRetained: () -> Void = {},
                        onSegments: ([SuperwhisperSegment]) -> Void = { _ in },
                        onRun: (String) -> Void = { _ in }) async -> String? {
    let protected = protectedTranscriptModes(preserveTranscriptModeNames)
    var early: (id: String, text: String, segments: [SuperwhisperSegment])?
    var seen: Set<String> = []
    var observedFolders: Set<String> = []
    if let direct { observedFolders.insert(direct.id) }
    let expectedMode = direct?.modeName ?? expectedModeName
    let exclusive = requireSingleRecording || expectedMode != nil || !protected.isEmpty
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
            if let expectedMode, run != .unjudged, meta["modeName"] as? String != expectedMode {
                onRun("recording mode not confirmed, result withheld")
                return nil
            }
            // Why: current Superwhisper writes a positive duration with an empty result before transcription finishes.
            if direct != nil, meta["appVersion"] != nil, meta["roundTripTime"] == nil { continue }
            // Only trust this recording's mode. The active preference can change while processing.
            let matches = protected.contains(meta["modeName"] as? String ?? "")
            switch run {
            case .unjudged: continue
            case .heardNothing:
                if direct != nil, meta["result"] as? String != "" { return nil }
                onRun("result id=\(name) kind=heardNothing")
                return ""
            case let .polished(text):
                if direct != nil, !matches, (meta["llmResult"] as? String ?? "").isEmpty,
                   waitForLLM || (meta["languageModelProcessingTime"] as? NSNumber)?.doubleValue ?? 0 > 0 { return nil }
                if !protected.isEmpty, let original = meta["result"] as? String {
                    // Why: .polished already substituted the original for an empty rewrite.
                    let emptyRewrite = meta["llmResult"] as? String == ""
                        && (meta["languageModelProcessingTime"] as? NSNumber).map {
                            CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite && $0.doubleValue > 0
                        } == true
                    if matches, emptyRewrite || changedTranscript(original, text, replacements: transcriptReplacements) {
                        onRetained()
                        onSegments(superwhisperSegments(in: meta))
                        onRun("result id=\(name) kind=retained")
                        return original
                    }
                    if !matches, (meta["llmResult"] as? String ?? "").isEmpty {
                        onRun("result id=\(name) kind=withheld")
                        return direct == nil ? "" : nil
                    }
                }
                onSegments(superwhisperSegments(in: meta))
                onRun("result id=\(name) kind=polished")
                return text
            case let .transcribed(text):
                // Why: a completed direct run may have no rewrite. Only trusted cleanup modes can release raw text.
                if direct != nil, matches, let elapsed = meta["roundTripTime"] as? NSNumber,
                   CFGetTypeID(elapsed) != CFBooleanGetTypeID(), elapsed.doubleValue > 0 {
                    onRetained()
                    onSegments(superwhisperSegments(in: meta))
                    onRun("result id=\(name) kind=retained")
                    return text
                }
                // Superwhisper pastes only at the language model's write; a run that can still paste is not
                // done, whichever mode the dictation ran in. (Waiting used to need a temporary mode switch.)
                let needsTransformation = !protected.isEmpty && !matches
                guard needsTransformation || waitForLLM || run.inFlight(meta: meta) else {
                    onSegments(superwhisperSegments(in: meta))
                    onRun("result id=\(name) kind=transcribed")
                    return text
                }
                // The newest judged run is ours; an older finished run must not stand in while it waits.
                if !exclusive { early = (name, text, superwhisperSegments(in: meta)) }
                break runs
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
    }
    if let early {
        onSegments(early.segments)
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
