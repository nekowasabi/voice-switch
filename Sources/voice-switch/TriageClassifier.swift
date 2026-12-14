import Foundation

enum TriageClassifier {
    struct Band: Decodable {
        let no: Double
        let yes: Double

        static let standard = Band(no: 0.3, yes: 0.7)

        init(no: Double, yes: Double) {
            self.no = no
            self.yes = yes
        }

        init(from decoder: Decoder) throws {
            let values = try [String: Double](from: decoder)
            guard values.count == 2, let no = values["no"], let yes = values["yes"],
                  (0...1).contains(no), (0...1).contains(yes), no < yes else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid triage band"))
            }
            self.init(no: no, yes: yes)
        }
    }

    struct Question: Codable {
        let type: String
        let instructions: String
        let criteria: [String: String]
    }

    static let questionIDs = ["wants_action", "is_filler"] + TriageKind.allCases.map { "kind_\($0.rawValue)" }
    /// Asked with the table's questions but not part of it: they decide what may leave the journal (2026-11-22,
    /// measured on 415 labeled utterances: 13% to 90% right, and no instruction to the AI on screen sent to a bot).
    static let gateIDs = ["needs_local", "keep_note"]
    static let requestIDs = questionIDs + gateIDs

    /// Said to the work session on screen (an AI assistant, the code, the app) or to another voice assistant:
    /// it already reached its listener, so it is neither sent to a bot nor kept as a memo.
    static func sessionTalk(_ answers: [String: Double]?, text: String) -> Bool {
        (answers?["needs_local"] ?? 0) >= 0.7
            || text.range(of: #"^\s*(?:アレクサ|alexa|ok[、,]?\s*(?:グーグル|google)|hey\s*siri|ヘイ\s*シリ)"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A bot request that may still lean on the session on screen waits for review instead of going out on its own.
    static func maybeSessionTalk(_ answers: [String: Double]?) -> Bool { (answers?["needs_local"] ?? 0) >= 0.3 }

    /// The text a route or the memo gets: a stop word the listener missed is cut from the end ("…してください。ストップ。"),
    /// but only after a sentence break or a て-form, so "自動送信をストップ。" keeps its meaning. 18 of 1413 journal rows ended so.
    static func withoutStopWords(_ text: String, stopWords: [String]) -> String {
        var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = stopWords.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        var cut = true
        while cut {
            cut = false
            for word in words {
                let pattern = "(?:(?<=[。、.,!?！？\\s])|(?<=て))" + NSRegularExpression.escapedPattern(for: word) + "[。.!！\\s]*$"
                guard let range = out.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { continue }
                let rest = String(out[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if rest.isEmpty { continue }
                out = rest; cut = true
            }
        }
        return out
    }

    /// Worth reading again later: only these become a memo in changelogmemo. An automatic recording (no wake word) also
    /// picks up meetings and talk in the room, so it needs 0.8: on 732 labeled utterances that cut wrong memos from 32
    /// to 7 and added 6 missed ones (they stay in the journal).
    static func worthKeeping(_ answers: [String: Double]?, automatic: Bool = false) -> Bool {
        (answers?["keep_note"] ?? 0) >= (automatic ? 0.8 : 0.7)
    }

    static func readThresholds(_ file: URL) throws -> [String: Band] {
        do {
            let bands = try JSONDecoder().decode([String: Band].self, from: Data(contentsOf: file))
            guard bands.keys.allSatisfy(questionIDs.contains) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unknown triage question"))
            }
            return bands
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        }
    }

    /// The table and its gates from Jev's typed reply, or nil unless every asked question came back as a Noul: a gate
    /// read as missing counts as 0 and would let a request go out on its own.
    static func probabilities(_ reply: [String: JevAnswer]) -> [String: Double]? {
        let answers = reply.filter { requestIDs.contains($0.key) }.compactMapValues(\.noul)
        return complete(answers) ? answers : nil
    }

    /// A reply, cache entry or pending row must have a probability for every question, including both gates.
    static func complete(_ answers: [String: Double]?) -> Bool {
        guard let answers else { return false }
        return valid(answers, ids: requestIDs)
    }

    static func valid(_ answers: [String: Double], ids: [String] = questionIDs) -> Bool {
        ids.allSatisfy { id in answers[id].map { (0...1).contains($0) } ?? false }
    }

    static func decide(_ answers: [String: Double]?, thresholds: [String: Band] = [:],
                       requireClearContent: Bool = false) -> [String] {
        guard let answers, valid(answers) else { return ["unjudged:error"] }
        let intent = bucket("wants_action", answers, thresholds)
        if requireClearContent || intent == .no {
            switch bucket("is_filler", answers, thresholds) {
            case .yes: return ["filler"]
            case .unsure: return ["unjudged:content"]
            case .no: break
            }
        }
        switch intent {
        case .yes:
            let kinds = TriageKind.allCases.filter { bucket("kind_\($0.rawValue)", answers, thresholds) == .yes }
            return kinds.isEmpty ? ["unjudged:kind"] : kinds.map { "action:\($0.rawValue)" }
        case .unsure:
            return ["unjudged:intent"]
        case .no:
            return ["thought"]
        }
    }

    static func hasUnsureAnswer(_ answers: [String: Double], thresholds: [String: Band]) -> Bool {
        valid(answers) && questionIDs.contains { bucket($0, answers, thresholds) == .unsure }
    }

    private static func lead(_ score: Double, over rival: Double) -> Double {
        // Why: decimal ties at a margin (0.58 - 0.28, 0.70 - 0.45) can round below it.
        score.nextUp - rival
    }

    private static func dominates(_ score: Double, _ rival: Double) -> Bool {
        score >= 0.85 && lead(score, over: rival) >= 0.15
    }

    /// True only when another kind genuinely competes with `chosen`, ignoring unrelated questions (like `is_filler`)
    /// or weak scores far below the chosen kind.
    static func hasCompetingUnsureAnswer(_ answers: [String: Double], chosen: TriageKind,
                                         thresholds: [String: Band], heavy: Bool = true) -> Bool {
        guard valid(answers) else { return true }
        let chosenScore = answers["kind_\(chosen.rawValue)"] ?? 0
        for kind in TriageKind.allCases where kind != chosen {
            let id = "kind_\(kind.rawValue)"
            let band = thresholds[id] ?? .standard
            let score = answers[id] ?? 0
            if !heavy && dominates(chosenScore, score) { continue }
            if score > band.no && (score >= 0.5 || lead(chosenScore, over: score) < 0.25) {
                return true
            }
        }
        return false
    }

    /// Picks a single dominant kind when multiple `kind_*` questions passed `band.yes`, leaving genuinely tied ones nil.
    static func resolveDominantKind(kinds: [TriageKind], answers: [String: Double]?, configuredRoutes: Set<TriageKind>) -> TriageKind? {
        if kinds.count == 1 { return kinds[0] }
        guard kinds.count > 1, let answers else { return nil }
        let ranked = kinds.map { ($0, answers["kind_\($0.rawValue)"] ?? 0) }.sorted { $0.1 > $1.1 }
        let top = ranked[0]
        let second = ranked[1]
        if dominates(top.1, second.1) { return top.0 }
        let routed = kinds.filter { configuredRoutes.contains($0) }
        if routed == [top.0], top.1 >= 0.80, top.1 > second.1 {
            return top.0
        }
        return nil
    }

    /// Rescues `unjudged:kind` when one configured kind clearly leads (>= 0.55) and all others are at or below `band.no`.
    static func resolveBestKindWhenUnjudged(answers: [String: Double]?, thresholds: [String: Band], configuredRoutes: Set<TriageKind>) -> TriageKind? {
        guard let answers, valid(answers) else { return nil }
        let ranked = TriageKind.allCases.map { ($0, answers["kind_\($0.rawValue)"] ?? 0) }.sorted { $0.1 > $1.1 }
        guard ranked.count >= 2 else { return nil }
        let top = ranked[0]
        let second = ranked[1]
        guard configuredRoutes.contains(top.0), top.1 >= 0.55, lead(top.1, over: second.1) >= 0.30 else { return nil }
        let othersQuiet = TriageKind.allCases.filter { $0 != top.0 }.allSatisfy { kind in
            let id = "kind_\(kind.rawValue)"
            let band = thresholds[id] ?? .standard
            return (answers[id] ?? 0) <= band.no
        }
        return othersQuiet ? top.0 : nil
    }

    static func localDestination(_ text: String) -> String {
        let markers: [(TriageKind, String)] = [
            (.selfTask, #"\b(?:task|todo)\s*[:：]|(?:タスク|やること)\s*[:：]|タスクに(?:追加|登録)"#),
            (.lookUp, #"\bresearch\s*[:：]|(?:調査|リサーチ)\s*[:：]|調べて"#),
            (.writeText, #"\bdraft\s*[:：]|(?:下書き|ドラフト)(?:\s*[:：]|を(?:書いて|作って))"#),
            (.computerChange, #"\bagent\s*[:：]|エージェント\s*[:：]|(?:エージェント|Claude|Codex|Grok|クロード)(?:に頼|に依頼)"#),
        ]
        let matches = markers.filter { text.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) != nil }
        return matches.count == 1 ? "action:\(matches[0].0.rawValue)" : "unjudged:no-jev"
    }

    private enum Bucket { case no, unsure, yes }

    private static func bucket(_ id: String, _ answers: [String: Double], _ thresholds: [String: Band]) -> Bucket {
        let band = thresholds[id] ?? .standard
        let value = answers[id]!
        if value >= band.yes { return .yes }
        if value <= band.no { return .no }
        return .unsure
    }
}
