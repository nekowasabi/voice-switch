// python3 tests/triage_muse_cases.py
import Foundation

@MainActor
func checkRoutes() throws {
    let muse = #"{"name":"Muse（依頼）","command":"assistant","heavy":false}"#
    let search = #"{"name":"Search Bot（調査）","command":"search","heavy":false}"#
    let common = #""self_task":{"command":"task","heavy":false},"write_text":{"command":"draft","heavy":false}"#
    let routes = #""look_up":[\#(search),\#(muse)],"delegate":[\#(muse),\#(search)],\#(common)"#
    let lookup = ["kind_look_up": 0.95]
    var checked = 0, failures = 0

    func check(_ text: String, _ scores: [String: Double], _ stage: TriageExecution.Stage, _ sends: [String],
               candidate: String? = nil, using custom: String? = nil, automatic: Bool = false,
               verification: Double? = nil, memo: Bool = true, traceCall: String? = nil) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("triage-muse-\(UUID())")
        let note = memo ? #""memo":{"command":"memo"},"# : ""
        let json = #"{"enabled":true,"graceSeconds":0,\#(note)"routes":{\#(custom ?? routes)}}"#
        let settings = try JSONDecoder().decode(TriageSettings.self, from: Data(json.utf8))
        var answers = Dictionary(uniqueKeysWithValues: TriageClassifier.requestIDs.map { ($0, 0.02) })
        answers["wants_action"] = 0.95
        answers.merge(scores) { _, score in score }
        let fixture = TriageService.Simulation(answers: answers, verification: verification, action: nil,
                                               routeIndex: nil, dictations: nil, seconds: nil)
        var commands: [String] = []
        let files = TriageFiles(journalDir: nil, home: home)
        func start() -> TriageService {
            let service = TriageService(settings: settings, journalDir: nil, home: home, simulation: fixture,
                questionsURL: { URL(fileURLWithPath: "Resources/triage_questions.json") },
                runAction: { action, _, _, _ in
                    if case .command(let command) = action.delivery { commands.append(command) }
                    return true
                })
            service.start()
            return service
        }
        let service = start()
        let uuid = UUID(), id = uuid.uuidString.lowercased()
        DictationHistory.shared.add(id: uuid, text: text, origin: WakeOrigin(rule: automatic ? .autoB : .strict, inputIdleSeconds: nil))
        let end = Date().addingTimeInterval(3)
        while Date() < end, ![.done, .listed, .hidden, .review, stage].contains(service.stage(of: id)) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        let row = try files.loadProposals()[id]
        checked += 1
        func trace(_ label: String, _ row: TriageProposal?) {
            let output = commands.isEmpty ? "-" : commands.joined(separator: ",")
            print("J1 \(label) \(row?.stage.rawValue ?? "-") \(row?.kind?.rawValue ?? "-") \(row?.routeIndex.map(String.init) ?? "-") \(output)")
        }
        if let traceCall { trace(traceCall, row) }
        if row?.stage != stage || commands != sends || row?.routeName != candidate || (stage == .review && row?.deadline != nil) {
            failures += 1
            print("FAIL \(checked) \(text) stage=\(row?.stage.rawValue ?? "-") route=\(row?.routeName ?? "-") sent=\(commands) reasons=\(row?.reasons ?? [])")
            return
        }
        if stage == .pending, let row {
            service.togglePause()
            let old = TriageProposal(id: "old", text: "天気を調べて。送らないで", createdAt: Date(), updatedAt: Date(),
                stage: .pending, kind: row.kind, routeID: row.routeID, routeIndex: row.routeIndex, routeName: row.routeName,
                deadline: .distantPast, destinations: row.destinations, answers: row.answers, context: true)
            try files.append(old)
            let oldDefault = TriageProposal(id: "default", text: text, createdAt: Date(), updatedAt: Date(),
                stage: .pending, kind: row.kind, routeID: TriageFiles.hash(try JSONEncoder().encode(["command", "search"])),
                routeIndex: 0, routeName: "Search Bot（調査）", deadline: .distantPast,
                destinations: row.destinations, answers: row.answers, context: true)
            try files.append(oldDefault)
            let restored = start()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            trace("oldDefault", try files.loadProposals()[oldDefault.id])
            guard restored.pending.first?.id == id, restored.pending.first?.routeIndex == 1,
                  Set(restored.review.map(\.id)) == [old.id, oldDefault.id],
                  restored.review.allSatisfy({ $0.deadline == nil }), commands.isEmpty else {
                failures += 1
                print("FAIL restore: preserve pending Muse, hold withdrawn and old defaults, sent \(commands)")
                return
            }
            restored.switchDestination(id, to: 0)
            restored.togglePause()
            let switched = start()
            trace("switched", try files.loadProposals()[id])
            guard switched.pending.first?.id == id, switched.pending.first?.routeIndex == 0, commands.isEmpty else {
                failures += 1
                print("FAIL restore: honor a manual destination change")
                return
            }
            switched.dismiss(id)
            let again = start()
            if again.stage(of: id) != .dismissed || again.stage(of: old.id) != .review || !commands.isEmpty {
                failures += 1
                print("FAIL restore: dismissal or review lost")
            }
        }
    }

    try check("今日は改善できた、メモ", ["wants_action": 0.05, "keep_note": 0.7], .listed, ["memo"])
    try check("会議の話", ["wants_action": 0.05, "keep_note": 0.79], .listed, [], automatic: true)
    try check("明日の天気を調べて", lookup, .done, ["assistant"], candidate: "Muse（依頼）", traceCall: "none")
    try check("明日の予定を登録して", ["kind_delegate": 0.95], .done, ["assistant"], candidate: "Muse（依頼）")
    try check("予定をお願い", ["keep_note": 0.72], .review, [], candidate: "Muse（依頼）")
    try check("お願いしたいことがある", [:], .review, [], candidate: "Muse（依頼）")
    try check("予定を確認して", ["kind_look_up": 0.8, "kind_delegate": 0.8], .review, [], candidate: "Muse（依頼）")
    try check("明日の用事をどうしよう", ["wants_action": 0.5, "keep_note": 0.85], .review, [])
    try check("自分で牛乳を買う", ["kind_self_task": 0.95, "keep_note": 0.85], .done, ["task"], candidate: "task")
    try check("下書きを考えて", ["kind_write_text": 0.95], .review, [], candidate: "Muse（依頼）")
    try check("Search Bot、天気を調べて", lookup, .done, ["search"], candidate: "Search Bot（調査）", traceCall: "named")
    try check("検索君、天気を調べて", lookup, .done, ["search"], candidate: "Search Bot（調査）",
              using: routes.replacingOccurrences(of: #""command":"search""#, with: #""callNames":["検索君"],"command":"search""#))
    try check("天気を調べて。送らないで", lookup, .review, [])
    try check("MuseとSearch Bot、天気を調べて", lookup, .review, [])
    try check("この画面の内容を調べて", ["kind_look_up": 0.95, "needs_local": 0.7], .listed, [])
    try check("アレクサ、天気を調べて", lookup, .listed, [])
    try check("えーっと", ["is_filler": 0.95, "kind_look_up": 0.95], .hidden, [])
    try check("そうなんですね", ["wants_action": 0.05], .listed, [])
    try check("明日の予定を確認して", ["kind_look_up": 1.01], .review, [])
    try check("明日の天気を調べて", lookup, .review, [], candidate: "Muse（依頼）", automatic: true)
    try check("明日の天気を調べて", lookup, .done, ["assistant"], candidate: "Muse（依頼）", automatic: true, verification: 0.5)
    try check("明日の天気を調べて", lookup, .done, ["search"], candidate: "Search Bot（調査）",
              using: #""look_up":[\#(search),{"name":"Museum","command":"other","heavy":false}]"#)
    try check("画面を明るくして。送らないで", ["kind_computer_change": 0.95], .review, [],
              using: #""computer_change":{"command":"display","heavy":false}"#)
    try check("画面を明るくして。送信はしません", ["kind_computer_change": 0.95], .review, [],
              using: #""computer_change":{"command":"display","heavy":false}"#)
    for withdrawal in ["送信保留", "保留にして", "保留してください", "転送は見送ります", "送りません", "送信をいたしません",
                       "送信するのは保留", "転送するのは保留", "送信することは保留", "送信は一旦保留", "送るのはまだ保留"] {
        try check("天気を調べて。" + withdrawal, lookup, .review, [])
    }
    for topic in ["「送信保留」と表示される理由を調べて", "「送信はしません」の英訳を調べて", "送信保留の解除方法を調べて"] {
        try check(topic, lookup, .done, ["assistant"], candidate: "Muse（依頼）")
    }
    try check("「送信保留」の意味を調べて。でも送信は一旦保留", lookup, .review, [])
    try check("「送信保留の意味を調べて", lookup, .review, [])
    try check("いいえ、総務に天気を調べて", lookup, .review, [])
    let searchOnly = #""look_up":\#(search)"#
    let both = ["kind_look_up": 0.95, "keep_note": 0.8]
    try check("明日の予定", both, .done, ["search"], candidate: "Search Bot（調査）", using: searchOnly)
    try check("Search Bot、明日の予定", both, .done, ["search"], candidate: "Search Bot（調査）", using: searchOnly)
    try check("明日の用事をどうしよう", ["wants_action": 0.5, "keep_note": 0.85], .review, [], using: searchOnly)
    try check("明日の天気を調べて", both, .done, ["assistant"], candidate: "Muse（依頼）")
    try check("今日は改善できた、メモ", ["wants_action": 0.05, "keep_note": 0.8], .listed, ["memo"], automatic: true)
    try check("牛乳を買う", ["kind_self_task": 0.95, "keep_note": 0.79], .review, [], candidate: "Muse（依頼）", automatic: true)
    try check("下書きを残す", ["kind_write_text": 0.95, "keep_note": 0.8], .done, ["draft"], candidate: "draft")
    try check("予定を確認して", ["kind_look_up": 0.8, "kind_delegate": 0.58], .review, [], candidate: "Muse（依頼）")
    try check("予定を確認して", ["kind_look_up": 0.9, "needs_local": 0.49], .done, ["assistant"], candidate: "Muse（依頼）", verification: 0.8)
    try check("予定を確認して", ["kind_look_up": 0.9, "needs_local": 0.50], .review, [], candidate: "Muse（依頼）", verification: 0.95)
    try check("会議中の相づち", ["kind_look_up": 0.95, "is_filler": 0.5], .review, [])
    try check("確認して。キャンセル", lookup, .review, [])
    try check("明日の予定を確認。送信しない", lookup, .review, [])
    for denial in ["送信はやめる", "送信を中止", "転送は禁止", "送るのをやめる", "送信はキャンセル", "送信を取り消して",
                   "送信の方は保留", "転送のほうは一旦保留", "送らないことにした", "送信は止めて", "送信をお待ちください",
                   "送信しなくていい。本文だけ残す", "送信を中止してください", "送信を取り消す", "送信は保留で"] {
        try check("明日の予定を確認して。" + denial, lookup, .review, [])
    }
    for query in ["送信を中止する方法を調べて", "登録しなくていい店を調べて", "送信しない方法を教えて", "送信保留の解除方法を調べて"] {
        try check(query, lookup, .done, ["assistant"], candidate: "Muse（依頼）")
    }
    let heavy = routes.replacingOccurrences(of: muse, with: muse.replacingOccurrences(of: "false", with: "true"))
    for probability in [0.69, 0.95] {
        try check("予定を確認して", lookup, .review, [], candidate: "Muse（依頼）", using: heavy, verification: probability)
    }
    try check("予定を確認して", lookup, .review, [], using: #""look_up":[\#(muse),\#(muse)]"#)
    try check("Search Bot、確認をお願い", [:], .review, [], candidate: "Search Bot（調査）")
    try check("ミューズ、明日の天気は", lookup, .done, ["assistant"], candidate: "Muse（依頼）")
    try check("Search Botに明日の天気を調べてもらって", lookup, .done, ["search"], candidate: "Search Bot（調査）")
    for request in ["Search Botに天気を調べてほしい", "Search Botへ、明日の天気を調べて", "Search Botに、週末の情報を探して",
                    "Search Botに「明日の予定を調べて」と送って", "Search Botへ明日の予定を調べて",
                    "Search Botに明日の予定を調べて", "Search Botに『見積もりをください』と伝えて"] {
        try check(request, lookup, .done, ["search"], candidate: "Search Bot（調査）")
        try check(request, lookup, .done, ["search"], candidate: "Search Bot（調査）", automatic: true, verification: 0.95)
    }
    try check("Search Botにログインする方法を調べて", lookup, .done, ["assistant"], candidate: "Muse（依頼）")
    for topic in ["Search Botにログインする方法を調べてください", "Search Botにログインする方法を調べてほしい",
                  "Search Botに登録する方法を探してください", "Search Botに詳しい人を探してください",
                  "Search Botに保管した資料を探してください", "田中さんについて教えて", "送信を止める方法を調べて"] {
        try check(topic, lookup, .done, ["assistant"], candidate: "Muse（依頼）", automatic: true, verification: 0.95)
    }
    try check("Search Botへ、やっぱり送信は保留", lookup, .review, [])
    try check("Search Botの料金を調べて", lookup, .done, ["assistant"], candidate: "Muse（依頼）")
    try check("後で決める", ["keep_note": 0.9], .listed, ["memo"], using: searchOnly, automatic: true)
    try check("天気を調べて", lookup, .pending, [], candidate: "Muse（依頼）",
              using: routes.replacingOccurrences(of: "false", with: #"false,"graceSeconds":60"#))
    try check("今日は改善できた、メモ", ["wants_action": 0.05, "keep_note": 0.9], .listed, [], memo: false)
    try check("今週の予報は", lookup, .done, ["assistant"], candidate: "Muse（依頼）", memo: false)
    try check("田中さん、予定を調べて", lookup, .review, [], automatic: true, verification: 0.95)
    try check("Other Bot、予定を調べて", lookup, .review, [])
    for called in ["田中さんへ、明日の天気を調べて", "Other Botに、今日の予定を調べて", "田中さんに明日の予定を調べてもらって",
                   "田中さん 明日の予定を調べて", "総務部へ、明日の予定を調べて", "開発用のチャットに、明日の予定を調べてと入れて",
                   "佐藤さんに「明日の予定を調べて」と送って", "開発チームに「変更を確認しました」と伝えて",
                   "Other Botに明日の予定を調べてもらって"] {
        try check(called, lookup, .review, [], automatic: true, verification: 0.95)
    }
    let onlyBots = #""look_up":[\#(search),\#(muse)]"#
    for phrase in ["明日の天気を調べて", "Muse、明日の天気を調べて", "ミューズ、今日の天気を調べて"] {
        try check(phrase, lookup, .done, ["assistant"], candidate: "Muse（依頼）", using: onlyBots, memo: false)
    }
    try check("Search Botへ、週末の天気を調べて", lookup, .done, ["search"], candidate: "Search Bot（調査）", using: onlyBots, memo: false)
    try check("何時に開くか調べて", lookup, .done, ["search"], candidate: "Search Bot（調査）", using: searchOnly, memo: false)
    print("J1: \(checked) cases, \(failures) failures")
    if failures != 0 { exit(1) }
}

try MainActor.assumeIsolated { try checkRoutes() }
