// Pure Superwhisper mode helpers shared with Windows SuperwhisperModes.cs.
// Resolve / Decide need no AppKit; MacApp wires switch + paste around them.
import Foundation
import CoreFoundation

/// How the pane router disposed of a dictation. Same semantics as Windows `RouteDisposition`.
/// SkippedNoBody: pane chosen but no extractable body — must not paste the full text.
/// SendFailed: pane+body known but send-keys failed — paste `RouteResult.body` only when mode is set.
public enum RouteDisposition: Equatable {
    case sent
    case skippedNoBody
    case sendFailed
    case notRouted
}

/// What the router did, plus for SendFailed the exact body send-keys tried (Windows `RouteResult`).
/// The handoff pastes that body instead of re-extracting: an unquoted (body Jev) body would otherwise be lost.
public struct RouteResult: Equatable {
    public let disposition: RouteDisposition
    let body: String?

    static let sent = RouteResult(disposition: .sent, body: nil)
    static let skippedNoBody = RouteResult(disposition: .skippedNoBody, body: nil)
    static let notRouted = RouteResult(disposition: .notRouted, body: nil)
    static func sendFailed(_ body: String?) -> RouteResult { RouteResult(disposition: .sendFailed, body: body) }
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
/// SendFailed pastes via `.paste`; handoff uses `RouteResult.body` (the body send-keys tried), not the full text.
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

public func superwhisperModeUsesLLM(_ wanted: String?, modeJsons: [String]) -> Bool {
    guard let wanted, let key = resolveSuperwhisperModeKey(wanted, modeJsons: modeJsons) else { return false }
    return modeJsons.contains { json in
        jsonStringField(json, "key") == key && !(jsonStringField(json, "languageModelID") ?? "").isEmpty
    }
}

public func superwhisperAutoPasteDisabled(_ wanted: String?, modeJsons: [String]) -> Bool {
    superwhisperAutoPaste(wanted, modeJsons: modeJsons) == false
}

/// The mode's autoPaste flag; nil when the mode is missing or ambiguous or the flag is not a boolean (unknown either way).
public func superwhisperAutoPaste(_ wanted: String?, modeJsons: [String]) -> Bool? {
    guard let wanted, let key = resolveSuperwhisperModeKey(wanted, modeJsons: modeJsons) else { return nil }
    let matching = modeJsons.compactMap { json -> [String: Any]? in
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              object["key"] as? String == key else { return nil }
        return object
    }
    guard matching.count == 1, let value = matching[0]["autoPaste"] as? NSNumber,
          CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
}

/// Polls superwhisper's recordings folder for the run that started at or after `since` (unix seconds).
/// "" means the run finished without words; nil means no run finished within 30 s.
/// waitForLLM: superwhisper writes `result` first and `llmResult` after its language model; it pastes per the mode active
/// at that second write, so a temporary mode must stay until then (restoring at the first write pasted automatic recordings).
/// onRun hears "started id=<run>" once per new run folder and "result id=<run> kind=<case>" when one is read, never the text.
public func awaitResult(in dir: String, since: Int, excluding previousRuns: Set<String> = [], waitForLLM: Bool = false,
                 onRun: (String) -> Void = { _ in }) async -> String? {
    var early: (id: String, text: String)?
    var seen: Set<String> = []
    for _ in 0 ..< 300 {
        runs: for (name, meta, run) in superwhisperRuns(in: dir, since: since, excluding: previousRuns) {
            if seen.insert(name).inserted { onRun("started id=\(name)") }
            switch run {
            case .unjudged: continue
            case .heardNothing: onRun("result id=\(name) kind=heardNothing"); return ""
            case let .polished(text): onRun("result id=\(name) kind=polished"); return text
            case let .transcribed(text):
                // Superwhisper pastes only at the language model's write; a run that can still paste is not
                // done, whichever mode the dictation ran in. (Waiting used to need a temporary mode switch.)
                guard waitForLLM || run.inFlight(meta: meta) else { onRun("result id=\(name) kind=transcribed"); return text }
                // The newest judged run is ours; an older finished run must not stand in while it waits.
                early = (name, text)
                break runs
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
    }
    if let early { onRun("result id=\(early.id) kind=transcribed (language model did not finish)") }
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
        case .transcribed: meta["languageModelKey"] != nil
        case .heardNothing, .polished: false
        }
    }
}

/// Newest first.
public func superwhisperRuns(in dir: String, since: Int, excluding previousRuns: Set<String> = []) -> [(name: String, meta: [String: Any], run: SuperwhisperRun)] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return names.sorted().reversed().compactMap { name in
        guard !previousRuns.contains(name), let t = Int(name), t >= since,
              let data = FileManager.default.contents(atPath: "\(dir)/\(name)/meta.json"),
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
