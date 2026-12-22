#if os(macOS)
import Foundation

private extension TriageSettings.Route {
    var destinationNames: [String] {
        let label = Self.callForm(String((name ?? "").prefix { !"（(".contains($0) }))
        var names = callNames
        if !label.isEmpty { names.append(label) }
        if names.contains("muse") || names.contains("ミューズ") { names += ["muse", "ミューズ"] }
        return names
    }
}

@MainActor
public final class TriageService {
    public struct Simulation: Decodable {
        enum Action: String, Decodable { case send, cancel, `switch` }
        let answers: [String: Double]
        let verification: Double?
        let action: Action?
        /// The candidate the simulated user picks: [<name> に送る] for send, 送り先を変更 for switch (default 1).
        let routeIndex: Int?
        public let dictations: [String]?
        public let seconds: Double?
    }

    private let settings: TriageSettings
    private let files: TriageFiles
    private let simulation: Simulation?
    private let routes: [TriageKind: [TriageSettings.Route]]
    private let routeIDs: [TriageKind: [String]]
    private let routeDisplayNames: [TriageKind: [String]]
    private let rules: TriageExecution.Rules
    private var state = TriageExecution.State(alive: false)
    private var proposals: [String: TriageProposal] = [:]
    private var classificationTail: Task<Void, Never>?
    private var timer: Timer?
    private var applyDepth = 0
    public private(set) var paused = false
    public private(set) var storeError = false
    public var onChange: (() -> Void)?

    public typealias ActionExecutor = (WakeAction, String, String?, @escaping (String) -> Void) async -> Bool

    private let stopWords: [String]
    private let questionsURL: () -> URL?
    private let runAction: ActionExecutor

    public init(settings: TriageSettings, journalDir: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                simulation: Simulation? = nil, stopWords: [String] = [], questionsURL: @escaping () -> URL?,
                runAction: @escaping ActionExecutor) {
        self.questionsURL = questionsURL
        self.runAction = runAction
        self.settings = settings
        self.stopWords = stopWords
        self.simulation = simulation
        files = TriageFiles(journalDir: journalDir, home: home)
        let builtRoutes = Dictionary(uniqueKeysWithValues: settings.routes.compactMap { name, route in
            TriageKind(rawValue: name).map { ($0, route) }
        })
        routes = builtRoutes
        routeIDs = builtRoutes.mapValues { candidates in
            candidates.map(Self.identity)
        }
        routeDisplayNames = Dictionary(uniqueKeysWithValues: builtRoutes.map { kind, candidates in
            (kind, candidates.map { Self.displayName($0) ?? kind.rawValue })
        })
        rules = TriageExecution.Rules(routes: builtRoutes.mapValues(\.count), heavy: builtRoutes.mapValues { candidates in
            Set(candidates.indices.filter { candidates[$0].heavy })
        })
    }

    public func start() {
        do {
            proposals = try files.loadProposals()
            let bands = try? TriageClassifier.readThresholds(files.directory.appendingPathComponent("thresholds.json"))
            proposals = try proposals.mapValues { saved in
                var proposal = saved
                if saved.stage == .pending, !TriageClassifier.complete(saved.answers) {
                    // Left pending without every asked answer (the #109 build read a gate it could not read as missing):
                    // back to review with the reason a failed read gives.
                    proposal.reasons = [reason(for: "unjudged:error")]
                } else if saved.stage == .pending, saved.context != true {
                    // Left pending by a build before the context marker, whose answers may not have been asked with
                    // context: back to review instead of going out without the user.
                    proposal.reasons = ["更新前の判定"]
                } else if saved.stage == .pending, bands == nil {
                    proposal.reasons = ["しきい値を読めません"]
                } else if saved.stage == .pending, let bands, requiresReview(saved, thresholds: bands) {
                    proposal.reasons = ["送り先の確認が必要"]
                } else if saved.stage == .pending, let kind = saved.kind, let route = savedRoute(saved),
                          let answers = saved.answers, let bands,
                          TriageClassifier.hasCompetingUnsureAnswer(answers, chosen: kind, thresholds: bands, heavy: route.heavy) {
                    proposal.kind = nil
                    proposal.routeID = nil
                    proposal.routeIndex = nil
                    proposal.routeName = nil
                    proposal.verified = nil
                    proposal.reasons = ["判定に迷い"]
                }
                if proposal.routeIndex == nil, let kind = proposal.kind, let destination = savedRoute(proposal) {
                    select(destination, kind: kind, index: 0, for: &proposal)
                }
                if saved.stage == .pending, !proposal.reasons.isEmpty || !canAutoSend(proposal) {
                    // Why: restoring an earlier configuration must not revive a deadline after review was requested.
                    if proposal.reasons.isEmpty { proposal.reasons = ["送り先の設定が変わりました"] }
                    proposal.stage = .review
                    proposal.deadline = nil
                    proposal.updatedAt = Date()
                    try files.append(proposal)
                }
                return proposal
            }
            state.rows = proposals.mapValues { proposal in
                var row = TriageExecution.Row()
                row.persisted = proposal.stage
                row.verdict = proposal.kind.map(TriageExecution.Verdict.kind) ?? .unjudged
                row.routeIndex = proposal.routeIndex ?? (proposal.routeID == nil ? nil : 0)
                row.verified = proposal.verified == true
                return row
            }
        } catch {
            storeError = true
            log("triage: proposals restore failed")
        }
        _ = apply(.restart)
        DictationHistory.shared.onTriageEntry = { [weak self] entry, note, task, history in
            Task { @MainActor [weak self] in self?.enqueue(entry, note: note, task: task, history: history) }
        }
    }

    public var review: [TriageProposal] {
        proposals.values.filter {
            let stage = state.rows[$0.id]?.stage
            return [.review, .unknown, .failed].contains(stage) || (stage == .pending && !canAutoSend($0))
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public var pending: [TriageProposal] {
        proposals.values.filter { state.rows[$0.id]?.stage == .pending && canAutoSend($0) }
            .sorted {
                let lhs = $0.deadline ?? .distantFuture
                let rhs = $1.deadline ?? .distantFuture
                return lhs == rhs ? $0.createdAt > $1.createdAt : lhs < rhs
            }
    }

    public var today: [TriageProposal] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? Date.distantFuture
        return proposals.values.filter {
            state.rows[$0.id]?.stage == .done && $0.updatedAt >= startOfToday && $0.updatedAt < endOfToday
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public func stage(of id: String) -> TriageExecution.Stage? { state.rows[id]?.stage }

    public func routeNames(_ kind: TriageKind) -> [String] {
        routeDisplayNames[kind] ?? []
    }

    public struct SendChoice: Equatable {
        public let kind: TriageKind
        public let route: Int
        public let name: String
    }

    /// Put 自分の作業 last so 下書き keeps key 1. A reordered 自分の作業 route must still match the saved destination.
    public func sendChoices(for proposal: TriageProposal) -> [SendChoice] {
        var kinds = [TriageKind.writeText] + TriageKind.allCases.filter { $0 != .writeText && $0 != .selfTask }
        let savedOnly = proposal.stage == .pending || (proposal.routeID != nil
            && (proposal.context != true || !TriageClassifier.complete(proposal.answers) || savedRoute(proposal) == nil))
        if proposal.stage == .review, !savedOnly,
           proposal.destinations.contains("action:self_task") || proposal.destinations == ["unjudged:kind"] {
            kinds.append(.selfTask)
        }
        var choices = kinds.flatMap { kind in
            routeNames(kind).enumerated().map { SendChoice(kind: kind, route: $0.offset, name: $0.element) }
        }
        if savedOnly, let kind = proposal.kind, !kinds.contains(kind), let index = savedIndex(proposal) {
            choices.append(SendChoice(kind: kind, route: index, name: routeNames(kind)[index]))
        }
        return choices
    }

    public func routeName(_ proposal: TriageProposal) -> String? {
        if let saved = proposal.routeName { return saved }
        guard let kind = proposal.kind, let names = routeDisplayNames[kind] else { return nil }
        let index = proposal.routeIndex ?? 0
        return names.indices.contains(index) ? names[index] : nil
    }

    private func route(_ kind: TriageKind, at index: Int) -> TriageSettings.Route? {
        guard let candidates = routes[kind], candidates.indices.contains(index) else { return nil }
        return candidates[index]
    }

    private lazy var museKinds: [TriageKind] = [TriageKind.delegate, .lookUp].filter {
        routes[$0]?.contains { $0.destinationNames.contains("muse") } == true
    }

    private func names(_ route: TriageSettings.Route) -> [String] {
        museKinds.isEmpty ? route.callNames : route.destinationNames
    }

    private enum Address: Equatable { case unspecified, named(String), blocked }

    private func requiresReview(_ saved: TriageProposal, thresholds: [String: TriageClassifier.Band]) -> Bool {
        let recipient = address(saved.text)
        if recipient == .blocked { return true }
        guard !museKinds.isEmpty, let kind = saved.kind, let answers = saved.answers else { return false }
        let targets = TriageClassifier.decide(answers, thresholds: thresholds, requireClearContent: true)
        guard targets.contains("action:\(kind.rawValue)"), !TriageClassifier.sessionTalk(answers, text: saved.text),
              let index = initialRouteIndex(kind, address: recipient, text: saved.text) else { return true }
        if kind == .selfTask || kind == .writeText {
            // Why: old pending rows do not say how recording started. Use the stricter threshold on restore.
            return recipient != .unspecified || !TriageClassifier.worthKeeping(answers, automatic: true)
        }
        // Why: the old default can still be a valid route. Only an explicit switch warrants keeping that override.
        if saved.userSelectedRoute == true { return false }
        if index != (saved.routeIndex ?? 0) { return true }
        if case .named = recipient { return false }
        return !museKinds.contains(kind)
    }

    private func initialKind(_ kinds: [TriageKind], address: Address, keep: Bool,
                             proposal: inout TriageProposal) -> TriageKind? {
        let kind = kinds.count == 1 ? kinds[0] : nil
        guard let preferred = museKinds.first, proposal.answers != nil,
              !kinds.isEmpty || proposal.destinations == ["unjudged:kind"] else { return kind }
        if let kind {
            if kind == .selfTask || kind == .writeText {
                if keep { return kind }
                proposal.reasons = ["メモか依頼か確認が必要"]
            } else if address != .unspecified || museKinds.contains(kind) {
                return kind
            } else {
                proposal.reasons = ["送り先の確認が必要"]
            }
        } else {
            proposal.reasons = [kinds.isEmpty ? reason(for: proposal.destinations.first) : "種類が複数"]
        }
        // Why: a suggested destination does not grant permission to send an uncertain request.
        if case .named = address {
            return [TriageKind.delegate, .lookUp].first { initialRouteIndex($0, address: address, text: proposal.text) != nil } ?? preferred
        }
        return preferred
    }

    private func address(_ text: String) -> Address {
        // Why: a name registered only for another kind must not silently select this kind's default.
        let phrase = TriageSettings.Route.callForm(text)
        guard !Self.withdrawn(phrase[...]) else { return .blocked }
        let names = Set(routes.values.flatMap { $0.flatMap(self.names) }).sorted { $0.count > $1.count }
        guard let name = names.first(where: phrase.hasPrefix) else {
            // Why: Jev can recognize an instruction to someone else as an action even when its kind is clear.
            let other = #"^(?:[^、,。.:!?「」『』]+\#(Self.someoneElse)|\p{Han}{2,}[部課])"#
                + #"(?:[、,。.:!? ]|へ|に(?!ついて|関[しす]|よる|詳し|似[たて]))"#
            if !museKinds.isEmpty, phrase.range(of: other, options: .regularExpression) != nil { return .blocked }
            return .unspecified
        }
        let punctuation = "、,。.:!?"
        let tail = phrase.dropFirst(name.count)
        let gap = tail.prefix { $0.isWhitespace || punctuation.contains($0) }
        let body = tail[gap.endIndex...]
        guard !body.isEmpty else { return .blocked }
        let punctuated = gap.contains(where: punctuation.contains)
        let topics = ["の", "を", "について", "に関", "とは", "って"]
        // Why: a topic can precede a different addressee. Check the remaining request before choosing a default.
        let topic = punctuated ? nil : topics.first(where: body.hasPrefix)
        let indirect = !punctuated && topic == nil && (body.hasPrefix("に") || body.hasPrefix("へ"))
        let afterName = body.dropFirst(topic?.count ?? (indirect ? 1 : 0)).drop(while: \.isWhitespace)
        let request = afterName.drop { $0.isWhitespace || punctuation.contains($0) }
        if body.range(of: #"^(?:じゃな|ではな|でなく|以外)"#, options: .regularExpression) != nil {
            return .blocked
        }
        for clause in request.split(whereSeparator: punctuation.contains) {
            let words = clause.drop(while: \.isWhitespace)
            let join = names.contains(where: words.hasPrefix) ? nil
                : ["と", "か", "や", "または", "or ", "and "].first(where: words.hasPrefix)
            let next = words.dropFirst(join?.count ?? 0).drop(while: \.isWhitespace)
            guard let other = names.first(where: next.hasPrefix) else { continue }
            let after = next.dropFirst(other.count)
            if topics.contains(where: after.drop(while: \.isWhitespace).hasPrefix) {
                if !punctuated, join != nil { return .unspecified }
                continue
            }
            if after.isEmpty || after.first?.isWhitespace == true || after.hasPrefix("に") || after.hasPrefix("へ") { return .blocked }
        }
        if topic != nil { return .unspecified }
        guard indirect || !gap.isEmpty else {
            // Why: polishing can drop the comma after a call name. Never redirect that request to Muse.
            let longerWord = name.last?.isASCII == true && body.first?.isASCII == true && body.first?.isLetter == true
            return museKinds.isEmpty || longerWord ? .unspecified : .blocked
        }
        guard !request.isEmpty, !Self.withdrawn(request) else { return .blocked }
        if indirect, request.startIndex == afterName.startIndex {
            // Why: the polite ending of a query about a service does not make that service its recipient.
            if request.range(of: "^" + Self.usesProduct, options: .regularExpression) != nil { return .unspecified }
            if !body.hasPrefix("へ"), !Self.requestsAction(request) {
                if !museKinds.isEmpty { return .blocked }
                return request.range(of: #"^は?(?:送|頼|依頼|お願い)"#, options: .regularExpression) == nil ? .unspecified : .blocked
            }
        }
        return .named(name)
    }

    /// Every default to Muse passes here, so the whole request is checked for another recipient once, whatever address() saw.
    private func initialRouteIndex(_ kind: TriageKind, address: Address, text: String) -> Int? {
        let name: String
        switch address {
        case .blocked: return nil
        case .named(let called): name = called
        case .unspecified:
            guard museKinds.contains(kind) else { return 0 }
            guard !asksAnotherRecipient(text) else { return nil }
            name = "muse"
        }
        let candidates = routes[kind] ?? []
        let matches = candidates.indices.filter { names(candidates[$0]).contains(name) }
        return matches.count == 1 ? matches[0] : nil
    }

    private static let someoneElse = #"(?:さん|様|くん|君|ちゃん|先生|ボット|bot|チーム|チャット)"#
    private static let usesProduct = #"(?:(?:ログイン|サインイン|アクセス|接続|登録|参加|保存|保管|投稿|追加|送信)(?:する|した|された|してある|でき)|詳しい|似た)"#

    /// Someone other than Muse followed by に or へ anywhere outside quotes ("Museの料金をGrok Botに調べてもらって").
    private func asksAnotherRecipient(_ text: String) -> Bool {
        guard let request = unquotedInstruction(TriageSettings.Route.callForm(text)) else { return true }
        let others = Set(routes.values.joined().filter { !names($0).contains("muse") }.flatMap(names))
            .map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let delegates = ".*(?:させて|[てで]もら|頼|お願い|依頼|聞いて|訊いて|伝えて|送って|渡して)"
        let to = " ?(?:へ|に(?!ついて|関[しす]|よる))"
        // Why: an unregistered name is only a guess, so it needs the delegating verb. A registered one is held unless
        // the request is plainly about using that product.
        var asked = [#"(?:\#(Self.someoneElse)|\p{Han}{2,}[部課])\#(to)\#(delegates)"#]
        if !others.isEmpty { asked.append("(?:\(others))\(to)(?! ?\(Self.usesProduct)(?!\(delegates)))") }
        return asked.contains { request.range(of: $0, options: .regularExpression) != nil }
    }

    // Why: に alone also marks a product in a search, e.g. ミューズにログインする方法を調べて.
    private static func requestsAction(_ body: Substring) -> Bool {
        let ending = #"(?:させて|[てで](?:ほしい|欲しい|ください|下さい|もら(?:う|って|いたい|える|えますか|えませんか))"#
            + #"|聞いて|訊いて|頼んで|お願いして|依頼して|送って|伝えて|渡して|調べて|探して|教えて|確認して|まとめて)"#
            + #"(?:ください|下さい|くれる|くれますか|ほしい|欲しい|おいて|ね)?[。.!? ]*$"#
        return body.range(of: ending, options: .regularExpression) != nil
    }

    private static func withdrawn(_ phrase: Substring) -> Bool {
        guard let body = unquotedInstruction(String(phrase)) else { return true }
        if explicitDeliveryHold(body) { return true }
        let correction = #"じゃなく|ではなく|訂正|やっぱり|取り消し|^(?:やめて|いや[、, ]|do not\b|don['’]t\b)"#
        let noSend = #"(?:送ら|送信せ|転送せ)ず|(?:送ら|送信し|転送し)ない(?:で|ことに(?:した|する|します))"#
        // Why: a negative inside a search term can be part of the request, e.g. 登録しなくていい店.
        let withdrawal = #"(?:(?:^|[、,。.!?] *)(?:キャンセル|中止)(?:して)?|(?:ないで|やめて)(?:ください|下さい|ほしい)?|なくても?(?:いい|良い|結構|大丈夫)"#
            + #"|(?:送信|転送|送る)(?:する)?(?:の|こと)? *(?:だけ)?[はをも]? *(?:(?:キャンセル|禁止|中止)(?:して(?:ください)?|で)?|やめる|取り?消す)"#
            + #"|[い要]らない|不要|ないこと|(?:送ら|送信し|転送し|頼ま|依頼し|お願いし|聞か|させ)ない|送るな|送信するな)"#
            + #"(?:ですか?|よね?|ね)? *(?:[、,。.!?]|$)"#
        return [correction, noSend, withdrawal].contains { body.range(of: $0, options: .regularExpression) != nil }
    }

    private static func displayName(_ route: TriageSettings.Route) -> String? {
        if let name = route.name { return name }
        switch route.action.delivery {
        case .target: return nil
        case .command(let command):
            let executable = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let name = (executable as NSString).lastPathComponent
            if name == "memo-inbox-add" { return "changelogmemo（取り込み待ち）" }
            return name.range(of: #"^[A-Za-z0-9_.-]{1,64}$"#, options: .regularExpression) == nil ? "コマンド" : name
        case .open(let url), .post(let url):
            let parts = URLComponents(string: url.rawValue)
            return parts?.host ?? parts?.scheme
        }
    }

    public func togglePause() {
        paused.toggle()
        armTimer()
        onChange?()
    }

    public func dismiss(_ id: String) {
        guard let proposal = proposals[id], apply(.dismiss(id)) else { return }
        saveLabel(proposal, kind: nil)  // 送らない: the commonest label, "this was not a request to carry out"
    }

    public func confirmDone(_ id: String) {
        guard var proposal = proposals[id] else { return }
        proposal.outcome = .sent
        proposal.failureReason = nil
        _ = apply(.confirmDone(id), updated: proposal)
    }

    public func canRetry(_ proposal: TriageProposal) -> Bool { savedRoute(proposal) != nil }

    public func retry(_ id: String) {
        guard let proposal = proposals[id], let kind = proposal.kind, canRetry(proposal) else { return }
        _ = apply(.retry(id, kind))
    }

    public func send(_ id: String, as chosen: TriageKind? = nil, routeIndex: Int? = nil) {
        guard var proposal = proposals[id], let kind = chosen ?? proposal.kind,
              let index = routeIndex ?? (kind == proposal.kind ? savedIndex(proposal) : 0),
              let destination = route(kind, at: index) else { return }
        let event: TriageExecution.Event = proposal.kind == kind
            ? .sendNow(id, kind, routeIndex: index) : .fix(id, kind, routeIndex: index)
        select(destination, kind: kind, index: index, for: &proposal)
        // Every press is a label: a chosen kind corrects the classifier, the shown one confirms it.
        if apply(event, updated: proposal) { saveLabel(proposal, kind: kind) }
    }

    public func switchDestination(_ id: String, to index: Int) {
        guard var proposal = proposals[id], let kind = proposal.kind, let destination = route(kind, at: index),
              canAutoSend(proposal), let deadline = proposal.deadline, deadline > Date() else { return }
        select(destination, kind: kind, index: index, for: &proposal)
        proposal.userSelectedRoute = true
        proposal.reasons = proposal.routeExceptions(in: proposals.values, warmUp: destination.heavy)
        if destination.heavy { proposal.reasons.append("重い送り先は確認が必要") }
        proposal.deadline = proposal.reasons.isEmpty
            ? Date().addingTimeInterval(destination.graceSeconds ?? settings.graceSeconds) : nil
        _ = apply(.switchDestination(id, index, verified: false, flagged: !proposal.reasons.isEmpty), updated: proposal)
    }

    public func correct(_ id: String, to kind: TriageKind) {
        guard let proposal = proposals[id], state.rows[id]?.stage == .done else { return }
        saveLabel(proposal, kind: kind)
    }

    private func saveLabel(_ proposal: TriageProposal, kind: TriageKind?) {
        do { try files.label(proposal, kind: kind) }
        catch { log("triage: \(proposal.id) label write failed") }
    }

    private func enqueue(_ entry: DictationHistoryEntry, note: JournalNote, task: String?, history: [DictationHistoryEntry]) {
        guard settings.enabled == true, !storeError else { return }
        let tail = classificationTail
        classificationTail = Task { [weak self] in
            await tail?.value
            await self?.classify(entry, note: note, task: task, history: history)
        }
    }

    private lazy var questions: [String: TriageClassifier.Question]? = {
        guard let path = questionsURL(),
              let bytes = try? Data(contentsOf: path) else { return nil }
        return try? JSONDecoder().decode([String: TriageClassifier.Question].self, from: bytes)
    }()

    private func ask(_ request: TriageRequest) async -> JevReply {
        if let simulation {
            // A --triage-fixture lists a gate only when it tests it; a gate it leaves out answers 0, as it read before.
            let gates = Dictionary(uniqueKeysWithValues: TriageClassifier.gateIDs.map { ($0, 0.0) })
            let values = request.questions["verify_route"] == nil ? simulation.answers.merging(gates) { given, _ in given }
                : simulation.verification.map { ["verify_route": $0] } ?? [:]
            return .answers(values.mapValues(JevAnswer.noul))
        }
        return await requestJev(try? request.body(), logPrefix: "triage jev", strict: true)
    }

    private func classify(_ entry: DictationHistoryEntry, note: JournalNote, task: String?, history: [DictationHistoryEntry]) async {
        let id = entry.id.uuidString.lowercased()
        guard !storeError, state.rows[id] == nil else { return }
        let context = TriageRequest.State(
            entry: entry, note: note, task: task, device: files.device,
            history: history.map { TriageRequest.HistoryRow(device: files.device, entry: $0) }, timeZone: .current
        )
        var proposal = TriageProposal(id: id, text: entry.text, createdAt: entry.createdAt, updatedAt: Date(),
                                      focusBundleID: note.focus?.bundleId, context: true)
        let verdict: TriageExecution.Verdict
        var keep = false
        var verified = false
        do {
            let bands = try TriageClassifier.readThresholds(files.directory.appendingPathComponent("thresholds.json"))
            let result = await probabilities(for: proposal, context: context)
            proposal.answers = result.answers
            proposal.questionHash = result.hash
            proposal.destinations = TriageClassifier.decide(result.answers, thresholds: bands,
                requireClearContent: settings.memo != nil || !museKinds.isEmpty)
            if result.off { proposal.destinations = [TriageClassifier.localDestination(entry.text)] }
            var kinds = proposal.destinations.compactMap { destination in
                destination.hasPrefix("action:") ? TriageKind(rawValue: String(destination.dropFirst("action:".count))) : nil
            }
            let configuredRoutes = Set(routes.keys.filter { !(routes[$0] ?? []).isEmpty })
            if kinds.count > 1,
               let dominant = TriageClassifier.resolveDominantKind(kinds: kinds, answers: result.answers, configuredRoutes: configuredRoutes) {
                kinds = [dominant]
            } else if museKinds.isEmpty, proposal.destinations == ["unjudged:kind"],
                      let best = TriageClassifier.resolveBestKindWhenUnjudged(answers: result.answers, thresholds: bands, configuredRoutes: configuredRoutes) {
                kinds = [best]
            }
            let session = proposal.destinations != ["filler"]
                && TriageClassifier.sessionTalk(result.answers, text: entry.text)
            // Said to the session on screen but clearly meant as a note too ("…いったん使ってみて、メモ…"): kept at 0.8,
            // still never sent to a bot. On 491 labeled utterances this added 1 right memo and no wrong one.
            let isAutomatic = DictationJournal.originLabel(entry.origin, manual: note.manual) == "自動"
            let recipient = address(entry.text)
            let memoKind = kinds == [.selfTask] || kinds == [.writeText]
            let unroutedNote = museKinds.isEmpty && proposal.destinations == ["unjudged:kind"]
            keep = recipient == .unspecified && TriageClassifier.worthKeeping(result.answers, automatic: session || isAutomatic)
                && (proposal.destinations == ["thought"] || (!session && (memoKind || unroutedNote)))
            if session {
                verdict = .thought  // already heard by the session on screen: kept in the journal only
                log("triage: \(id) session")
            } else if proposal.destinations == ["thought"] { verdict = .thought }
            else if proposal.destinations == ["filler"] { verdict = .filler }
            else if unroutedNote && keep { verdict = .thought }
            else if let kind = initialKind(kinds, address: recipient, keep: keep, proposal: &proposal) {
                let index = initialRouteIndex(kind, address: recipient, text: entry.text)
                let destination = index.flatMap { route(kind, at: $0) }
                if index == nil {
                    verdict = .unjudged
                    proposal.reasons = ["送り先の確認が必要"]
                } else if proposal.reasons.isEmpty, let destination, let answers = result.answers,
                   TriageClassifier.hasCompetingUnsureAnswer(answers, chosen: kind, thresholds: bands, heavy: destination.heavy) {
                    proposal.reasons = ["判定に迷い"]
                    if museKinds.contains(kind), let index {
                        select(destination, kind: kind, index: index, for: &proposal)
                        verdict = .kind(kind)
                    } else { verdict = .unjudged }
                } else if let route = destination, let index {
                    verdict = .kind(kind)
                    if result.off { proposal.reasons.append("Jev のキーなし") }
                    select(route, kind: kind, index: index, for: &proposal)
                    let maybeSession = (kind == .lookUp || kind == .delegate) && TriageClassifier.maybeSessionTalk(result.answers)
                    let needsVerify = route.heavy || ((kind == .lookUp || kind == .delegate) && (isAutomatic || maybeSession))
                    var verifyProb: Double?
                    if needsVerify {
                        verifyProb = await verify(kind, destination: proposal.routeName ?? kind.rawValue, context: context)
                        log("triage: \(id) verify \(kind.rawValue) \(verifyProb.map { String($0) } ?? "unavailable")")
                    }
                    if maybeSession {
                        let needsLocal = result.answers?["needs_local"] ?? 0
                        if !(needsLocal < 0.50 && (verifyProb ?? 0) >= 0.80) {
                            proposal.reasons.append("画面の作業への話かも")
                        }
                    }
                    if route.heavy {
                        verified = (verifyProb ?? 0) >= 0.7
                        proposal.verified = verified
                        if !verified { proposal.reasons.append("重い送り先の確認不足") }
                    } else if (kind == .lookUp || kind == .delegate) && isAutomatic {
                        // An automatic recording also hears fragments that read like a bot request ("検索して調査。"):
                        // on 17 such labeled requests the extra check put all 5 wrong ones at 0.37 or less.
                        if (verifyProb ?? 0) < 0.5 { proposal.reasons.append("自動録音の依頼で確認不足") }
                    }
                    proposal.reasons += proposal.routeExceptions(in: proposals.values, warmUp: route.heavy)
                    if proposal.reasons.isEmpty {
                        proposal.deadline = Date().addingTimeInterval(route.graceSeconds ?? settings.graceSeconds)
                    }
                } else if settings.memo != nil && keep {
                    verdict = .thought
                } else {
                    verdict = .kind(kind)
                    proposal.kind = kind
                    if result.off { proposal.reasons.append("Jev のキーなし") }
                    if (kind == .lookUp || kind == .delegate) && TriageClassifier.maybeSessionTalk(result.answers) {
                        proposal.reasons.append("画面の作業への話かも")
                    }
                    proposal.reasons.append("送り先なし")
                }
            } else {
                verdict = .unjudged
                proposal.reasons = [kinds.isEmpty ? reason(for: proposal.destinations.first) : "種類が複数"]
            }
        } catch {
            verdict = .unjudged
            proposal.destinations = ["unjudged:error"]
            proposal.reasons = ["しきい値を読めません"]
        }
        state.rows[id] = TriageExecution.Row()
        guard apply(.classify(id, verdict, routeIndex: proposal.routeIndex ?? 0, verified: verified,
                              flagged: !proposal.reasons.isEmpty), updated: proposal) else { return }
        if keep, verdict == .thought { memo(proposal) }
        if let action = simulation?.action {
            switch action {
            case .send: send(id, routeIndex: simulation?.routeIndex)
            case .cancel: dismiss(id)
            case .switch: switchDestination(id, to: simulation?.routeIndex ?? 1)
            }
        }
    }

    private func probabilities(for proposal: TriageProposal, context: TriageRequest.State) async -> (answers: [String: Double]?, hash: String?, off: Bool) {
        guard let questions, let request = TriageRequest.classification(questions, state: context),
              let hash = try? TriageFiles.questionHash(request.questions) else {
            return (nil, nil, false)
        }
        if simulation == nil,
           let cached = files.cached(proposal.id, at: proposal.createdAt, questionHash: hash) {
            return (cached.answers, hash, false)
        }
        switch await ask(request) {
        case .off: return (nil, nil, true)
        case .error: return (nil, nil, false)
        case .answers(let reply):
            guard let answers = TriageClassifier.probabilities(reply) else { return (nil, nil, false) }
            if simulation == nil {
                do { try files.cache(answers, id: proposal.id, at: proposal.createdAt, questionHash: hash) }
                catch { log("triage: \(proposal.id) cache write failed") }
            }
            return (answers, hash, false)
        }
    }

    private func verify(_ kind: TriageKind, destination: String, context: TriageRequest.State) async -> Double? {
        let route = TriageRequest.Route(kind: kind, destination: destination)
        guard let questions, let request = TriageRequest.verification(questions, state: context, route: route),
              case .answers(let answers) = await ask(request),
              let probability = answers["verify_route"]?.noul, (0...1).contains(probability) else { return nil }
        return probability
    }

    private func reason(for destination: String?) -> String {
        switch destination {
        case "unjudged:intent": return "依頼かどうか迷い"
        case "unjudged:content": return "内容の判定に迷い"
        case "unjudged:kind": return "種類が迷い"
        case "unjudged:no-jev": return "Jev のキーなし"
        default: return "振り分けに失敗"
        }
    }

    private static func identity(_ route: TriageSettings.Route) -> String {
        let action = route.action
        let values: [String]
        switch action.delivery {
        case .target: return ""
        case .open(let url): values = ["open", url.rawValue, action.inputParam ?? "input"]
        case .post(let url):
            let fields = (action.fields ?? WakeAction.defaultPostFields).sorted { $0.key < $1.key }
            values = ["post", url.rawValue, action.tokenEnv ?? ""] + fields.flatMap { [$0.key, $0.value] }
        case .command(let command): values = ["command", command]
        }
        return TriageFiles.hash((try? JSONEncoder().encode(values)) ?? Data())
    }

    private func select(_ route: TriageSettings.Route, kind: TriageKind, index: Int, for proposal: inout TriageProposal) {
        let id = routeIDs[kind].flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? Self.identity(route)
        let name = routeDisplayNames[kind].flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? (Self.displayName(route) ?? kind.rawValue)
        if proposal.kind != kind || proposal.routeID != id || (proposal.routeIndex ?? 0) != index {
            proposal.verified = nil
            proposal.userSelectedRoute = nil
        }
        proposal.kind = kind
        proposal.routeIndex = index
        proposal.routeID = id
        proposal.routeName = name
    }

    private func savedRoute(_ proposal: TriageProposal) -> TriageSettings.Route? {
        let index = proposal.routeIndex ?? 0
        guard let kind = proposal.kind, let route = route(kind, at: index),
              isSaved(index: index, kind: kind, of: proposal) else { return nil }
        return route
    }

    /// Where the saved destination sits now: the config may have reordered its candidates since the row was saved.
    private func savedIndex(_ proposal: TriageProposal) -> Int? {
        if savedRoute(proposal) != nil { return proposal.routeIndex ?? 0 }
        guard let kind = proposal.kind, let candidates = routes[kind] else { return nil }
        return candidates.indices.first { isSaved(index: $0, kind: kind, of: proposal) }
    }

    private func isSaved(index: Int, kind: TriageKind, of proposal: TriageProposal) -> Bool {
        guard let ids = routeIDs[kind], ids.indices.contains(index),
              let names = routeDisplayNames[kind], names.indices.contains(index) else { return false }
        return proposal.routeID == ids[index]
            && (proposal.routeName == nil || proposal.routeName == names[index])
    }

    private func canAutoSend(_ proposal: TriageProposal) -> Bool {
        guard let route = savedRoute(proposal), proposal.deadline != nil else { return false }
        return !route.heavy || proposal.verified == true
    }

    @discardableResult
    private func apply(_ event: TriageExecution.Event, updated: TriageProposal? = nil,
                       trigger: TriageProposal.SendTrigger? = nil) -> Bool {
        guard !storeError, let transition = TriageExecution.reduce(state, event, rules: rules) else { return false }
        applyDepth += 1
        defer { applyDepth -= 1 }
        for effect in transition.effects {
            guard case .persist(let id, let stage) = effect, var proposal = updated ?? proposals[id] else { continue }
            proposal.stage = stage
            proposal.sendTrigger = trigger
            proposal.updatedAt = Date()
            if stage == .executing {
                proposal.outcome = nil
                proposal.failureReason = nil
            }
            do { try files.append(proposal) }
            catch {
                storeError = true
                log("triage: \(id) proposals write failed")
                onChange?()
                return false
            }
            proposals[id] = proposal
            switch stage {
            case .pending:
                if let kind = proposal.kind, let deadline = proposal.deadline {
                    log("triage: \(id) pending \(kind.rawValue) until \(deadline.formatted(.iso8601))")
                }
            case .review:
                log("triage: \(id) exception \(proposal.reasons.joined(separator: ", "))")
            case .failed:
                if let kind = proposal.kind, let reason = proposal.failureReason {
                    log("triage: \(id) failed \(kind.rawValue) \(reason)")
                }
            default: break
            }
        }
        if let updated, !transition.effects.contains(where: { if case .persist = $0 { return true }; return false }) {
            proposals[updated.id] = updated
        }
        state = transition.state
        for effect in transition.effects {
            switch effect {
            case .persist, .schedule: break
            case .start(let id):
                let cause: TriageProposal.SendTrigger = if case .graceExpire = event { .timer } else { .manual }
                _ = apply(.start(id), trigger: cause)
            case .execute(let id, let kind, let index): execute(id, kind: kind, routeIndex: index)
            case .record(let id): _ = apply(.record(id))
            case .restoredUnknown(let id): log("triage: \(id) restored unknown")
            }
        }
        // Why: Nested transitions (.sendNow/.fix -> .start, .run -> .record) should notify the UI once instead of redrawing twice per send.
        if applyDepth == 1 {
            armTimer()
            onChange?()
        }
        return true
    }

    private func execute(_ id: String, kind: TriageKind, routeIndex: Int) {
        guard let proposal = proposals[id], (proposal.routeIndex ?? 0) == routeIndex,
              let route = savedRoute(proposal) else { return }
        log("triage: \(id) sending \(kind.rawValue)")
        Task {
            var finished = proposal
            let text = TriageClassifier.withoutStopWords(proposal.text, stopWords: stopWords)
            let sent = await runAction(route.action, text, proposal.focusBundleID) { finished.failureReason = $0 }
            finished.outcome = sent ? .sent : .failed
            _ = apply(sent ? .run(id) : .fail(id), updated: finished)
        }
    }

    /// Appends the text to the memo route at once. No proposal row: a memo is a record, not a send to review.
    private func memo(_ proposal: TriageProposal) {
        guard let route = settings.memo else { return }
        Task {
            var reason: String?
            let ok = await runAction(route.action, TriageClassifier.withoutStopWords(proposal.text, stopWords: stopWords),
                                     proposal.focusBundleID) { reason = $0 }
            log(ok ? "triage: \(proposal.id) memo" : "triage: \(proposal.id) memo failed \(reason ?? "unknown")")
        }
    }

    private func armTimer() {
        timer?.invalidate()
        guard !paused, !storeError, let proposal = pending.first, let deadline = proposal.deadline else { return }
        let delay = max(0.001, min(deadline.timeIntervalSinceNow, 3600))
        let id = proposal.id
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.paused else { return }
                if deadline <= Date(), self.pending.contains(where: { $0.id == id && $0.deadline == deadline }) {
                    _ = self.apply(.graceExpire(id))
                } else { self.armTimer() }
            }
        }
    }
}
#endif
