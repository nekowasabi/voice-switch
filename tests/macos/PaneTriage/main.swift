import Foundation

// DeliveredNotListed: an utterance already sent to a tmux pane or pasted into a field must never become a triage request.
// This drives the real deliverWakeDictation (PaneRoute.swift) with real DictationJournal / DictationHistory and a fake tmux on PATH.

let env = ProcessInfo.processInfo.environment
let fakebin = env["TMUX_FAKEBIN"] ?? ""
// Without the fake first on PATH, send-keys would type into the user's real panes.
precondition(!fakebin.isEmpty && tmuxExecutable == fakebin + "/tmux", "fake tmux must be first on PATH (tmuxExecutable=\(tmuxExecutable))")
precondition(env["TYPESAFE_API_KEY"] == nil && env["JEV_API_KEY"] == nil, "Jev keys must be unset so nothing leaves the machine")

let wake = WakeOrigin(rule: .strict, inputIdleSeconds: nil)
let journalPath = env["PANE_TRIAGE_JOURNAL"] ?? ""
let sentPath = env["TMUX_SENT"] ?? ""
precondition(!journalPath.isEmpty && !sentPath.isEmpty, "PANE_TRIAGE_JOURNAL and TMUX_SENT must be set")
let history = DictationHistory()
history.journal = DictationJournal.open(journalPath, log: { print("journal: \($0)") })
var triaged: Set<UUID> = []
history.onTriageEntry = { entry, _, _, _ in triaged.insert(entry.id) }

for denied in ["送信保留", "保留にして", "送信はしません", "送りません", "転送を見送ります", "送らないで", "「閉じていない"] {
    precondition(deliveryInstruction(denied) == nil)
}
precondition(deliveryInstruction("「送信は保留」と書いて") != nil)
precondition(deliveryInstruction("保留にしていた件を進めて") != nil)
precondition(deliveryInstruction("「保留にして」と書いて") != nil)
precondition(deliveryInstruction("「本文の『取り消し』は引用」と書いて") != nil)

let cancelled = UUID()
let withdrawn = await deliverThenJournal(id: cancelled, text: "取り消し済み", origin: wake,
                                         expectedGeneration: history.generation, policy: .disabled, history: history) { nil }
precondition(withdrawn == nil && history.select(cancelled) == nil && !triaged.contains(cancelled))
precondition(history.beginDelivery(id: cancelled, text: "再確認", origin: wake,
                                   expectedGeneration: history.generation, policy: .disabled))
history.cancelDelivery(cancelled)

@MainActor func deliver(_ id: UUID, _ text: String, generation: Int? = nil) async -> RouteResult? {
    await deliverWakeDictation(id: id, text: text, origin: wake, expectedGeneration: generation ?? history.generation,
                               policy: .disabled, history: history)
}

func journalDelivery(_ id: UUID) -> String {
    let text = (try? String(contentsOfFile: journalPath, encoding: .utf8)) ?? ""
    for line in text.split(separator: "\n") {
        guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              (row["id"] as? String)?.lowercased() == id.uuidString.lowercased() else { continue }
        return (row["delivery"] as? String) ?? "null"
    }
    return "missing"
}

func rowCount(_ id: UUID) -> Int {
    let text = (try? String(contentsOfFile: journalPath, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").filter { $0.lowercased().contains(id.uuidString.lowercased()) }.count
}

func sentKeys() -> String { (try? String(contentsOfFile: sentPath, encoding: .utf8)) ?? "" }

var failures = 0
func expect(_ ok: Bool, _ name: String, _ detail: String) {
    print("\(ok ? "PASS" : "FAIL") \(name): \(detail)")
    if !ok { failures += 1 }
}

// Positive control: a history-only row (the controlled path in MacApp.swift handoff, unchanged) must reach triage,
// so a green below is not vacuous.
let kept = UUID()
DictationJournal.note(kept, delivery: .history)
history.add(id: kept, text: "あとで請求書を確認する", origin: wake, expectedGeneration: history.generation)
expect(triaged.contains(kept), "history row is listed", "triage=\(triaged.contains(kept)) journal=\(journalDelivery(kept))")

// A matching pane appears only after the first snapshot.
let absent = UUID()
let absentRoute = await deliver(absent, "codexに「後から現れたペイン」と送って")
expect(absentRoute?.disposition == .notRouted && sentKeys().isEmpty && journalDelivery(absent) == "paste",
       "a late pane cannot receive a field paste", sentKeys())
for text in ["codexに「非公開」を送らないで", "「codex」を含むメモだけ保存して"] {
    let id = UUID()
    let before = sentKeys()
    _ = await deliver(id, text)
    expect(sentKeys() == before && history.select(id) == text, "not addressed to a pane", text)
}

// PT2: no pane matches, Superwhisper pasted it into the field.
let pasted = UUID()
let pastedRoute = await deliver(pasted, "今日はいい天気ですね")
expect(!triaged.contains(pasted) && journalDelivery(pasted) == "paste", "field paste is not listed",
       "route=\(String(describing: pastedRoute?.disposition)) triage=\(triaged.contains(pasted)) journal=\(journalDelivery(pasted))")
expect(history.snapshot().first?.showsSavedIndicator == false, "ordinary wake keeps the done glyph", "")

// An earlier auto-paste cannot be undone. Offer the selected original without another delivery.
for outcome in [RouteResult.notRouted, .sent, .sendFailed, .skippedNoBody] {
    let id = UUID()
    var routed: [String] = []
    _ = await deliverWakeDictation(id: id, text: "資料は15部", origin: wake, expectedGeneration: history.generation,
                                   policy: .disabled, originalRetained: true, history: history,
                                   route: { routed.append($0); return outcome })
    let entry = history.snapshot().first
    expect(entry?.id == id && entry?.originalRetained == true && entry?.showsSavedIndicator == true
           && !triaged.contains(id) && routed == ["資料は15部"], "retained wake offers the original once", "\(outcome)")
    history.add(id: UUID(), text: "別の発話", origin: wake)
    expect(history.select(id) == "資料は15部" && history.snapshot().first?.showsSavedIndicator == false,
           "the original is bound to the selected id", "")
    history.clear()
    expect(history.select(id) == nil, "a cleared original cannot be recovered", "")
}

// PT1: the pane named in the utterance takes the quoted body.
let paned = UUID()
let panedRoute = await deliver(paned, "codexに「テストを走らせて」と送って")
precondition(panedRoute?.disposition == .sent && sentKeys().contains("send-keys -t %7 -l -- テストを走らせて"),
             "setup: the pane must have taken the body (route=\(String(describing: panedRoute?.disposition)) sent=\(sentKeys()))")
expect(!triaged.contains(paned), "pane delivery is not handed to triage", "triage=\(triaged.contains(paned))")
expect(journalDelivery(paned) == "pane", "pane delivery is journaled as pane", "journal=\(journalDelivery(paned))")

// A pane may match but did not take it (Jev skipped, send failed): Superwhisper's auto-paste put it in the field.
let missed = UUID()
let missedRoute = await deliverWakeDictation(id: missed, text: "codexに「別の依頼」と送って", origin: wake, expectedGeneration: history.generation,
                                             policy: .disabled, history: history, route: { _ in .notRouted })
expect(missedRoute?.disposition == .notRouted && !triaged.contains(missed) && journalDelivery(missed) == "paste", "unsent pane match is journaled as paste",
       "route=\(String(describing: missedRoute?.disposition)) triage=\(triaged.contains(missed)) journal=\(journalDelivery(missed))")

// History cleared while Superwhisper ran: a pane-matching text is neither sent nor added.
let before = sentKeys()
let stale = UUID()
let staleRoute = await deliver(stale, "codexに「古い依頼」と送って", generation: history.generation + 1)
expect(staleRoute == nil && sentKeys() == before && journalDelivery(stale) == "missing", "stale generation is not sent",
       "route=\(String(describing: staleRoute?.disposition)) sent-changed=\(sentKeys() != before) journal=\(journalDelivery(stale))")

// Sticky paste and local-transcription paste (MacApp.swift) go through deliverThenJournal: the journal gets what the
// attempt says happened. An attempt that delivered nothing answers .history (StickySession.journalDelivery with no paste),
// so the utterance stays a row triage sees instead of a row marked delivered.
@MainActor func attemptSticky(_ id: UUID, _ text: String, generation: Int? = nil, answer: JournalDelivery) async -> (JournalDelivery?, Bool) {
    var ran = false
    let recorded = await deliverThenJournal(id: id, text: text, origin: wake, expectedGeneration: generation ?? history.generation,
                                            policy: .disabled, history: history) { ran = true; return answer }
    return (recorded, ran)
}

let stickyFailed = UUID()
let (stickyFailedDelivery, _) = await attemptSticky(stickyFailed, "請求書を確認するよう依頼して", answer: .history)
expect(stickyFailedDelivery == .history && triaged.contains(stickyFailed) && journalDelivery(stickyFailed) == "history",
       "failed sticky paste is listed", "triage=\(triaged.contains(stickyFailed)) journal=\(journalDelivery(stickyFailed))")

let stickyPasted = UUID()
_ = await attemptSticky(stickyPasted, "明日の会議の資料をまとめて", answer: .sticky)
expect(!triaged.contains(stickyPasted) && journalDelivery(stickyPasted) == "sticky", "sticky paste is not listed",
       "triage=\(triaged.contains(stickyPasted)) journal=\(journalDelivery(stickyPasted))")

let (_, repeated) = await attemptSticky(stickyPasted, "明日の会議の資料をまとめて", answer: .sticky)
expect(!repeated && rowCount(stickyPasted) == 1, "a completed paste is not repeated", "attempted=\(repeated)")

let concurrent = UUID()
var duplicateRan = false
let first = await deliverThenJournal(id: concurrent, text: "同じ録音", origin: wake, expectedGeneration: history.generation,
                                     policy: .disabled, history: history) {
    let (_, ran) = await attemptSticky(concurrent, "同じ録音", answer: .history)
    duplicateRan = ran
    return .sticky
}
expect(first == .sticky && !duplicateRan && !triaged.contains(concurrent) && journalDelivery(concurrent) == "sticky",
       "an overlapping attempt cannot steal a delivery", "duplicate=\(duplicateRan) journal=\(journalDelivery(concurrent))")

let stickyPaned = UUID()
_ = await attemptSticky(stickyPaned, "ビルドを走らせて", answer: .pane)
expect(!triaged.contains(stickyPaned) && journalDelivery(stickyPaned) == "pane", "sticky pane paste is not listed",
       "triage=\(triaged.contains(stickyPaned)) journal=\(journalDelivery(stickyPaned))")

// History cleared while Superwhisper ran: nothing is pasted and nothing is journaled.
let stickyStale = UUID()
let (stickyStaleDelivery, staleRan) = await attemptSticky(stickyStale, "古い口述", generation: history.generation + 1, answer: .sticky)
expect(stickyStaleDelivery == nil && !staleRan && journalDelivery(stickyStale) == "missing", "stale sticky is not attempted",
       "attempted=\(staleRan) journal=\(journalDelivery(stickyStale))")

// The table every path uses (JournalDelivery.reached): the target when it delivered, else Superwhisper's auto-paste, else
// history. Each row is driven through deliverThenJournal so the journal and triage show it, not just the value.
for (target, delivered, pasted, want) in [(JournalDelivery.sticky, true, false, "sticky"), (.pane, true, false, "pane"),
                                          (.paste, true, false, "paste"), (.pane, true, true, "pane"),
                                          (.sticky, false, false, "history"), (.paste, false, false, "history"),
                                          (.pane, false, true, "paste")] {
    let id = UUID()
    let (_, _) = await attemptSticky(id, "表の行 \(target) \(delivered) \(pasted)",
                                     answer: .reached(target, delivered: delivered, superwhisperPasted: pasted))
    expect(journalDelivery(id) == want && triaged.contains(id) == (want == "history"), "reached(\(target), delivered: \(delivered), superwhisperPasted: \(pasted))",
           "journal=\(journalDelivery(id)) want=\(want) triage=\(triaged.contains(id))")
}

// History cleared while the attempt ran: the attempt cannot be taken back, so the row is still journaled (and a row that
// delivered nothing still reaches triage), but the cleared list stays empty.
for (answer, want) in [(JournalDelivery.sticky, "sticky"), (.history, "history")] {
    let id = UUID()
    let recorded = await deliverThenJournal(id: id, text: "消去中の口述 \(want)", origin: wake, expectedGeneration: history.generation,
                                            policy: .disabled, history: history) { history.clear(); return answer }
    let listed = history.snapshot().contains { $0.id == id }
    expect(recorded == answer && journalDelivery(id) == want && rowCount(id) == 1 && !listed && triaged.contains(id) == (want == "history"),
           "clear during delivery keeps the \(want) row", "journal=\(journalDelivery(id)) rows=\(rowCount(id)) listed=\(listed) triage=\(triaged.contains(id))")
}

// Wake actions (MacApp.swift handoff) are journaled as action and enter history before they run, as before R1: the row is on
// disk even if the app quits while a POST waits, and an action row never reaches triage, so a POST the receiver already
// processed is never sent again from the list, whatever the action returns.
let actionRow = UUID()
DictationJournal.note(actionRow, delivery: .action)
let actionAdded = history.add(id: actionRow, text: "アクションの口述", origin: wake, expectedGeneration: history.generation, policy: .disabled)
expect(actionAdded && journalDelivery(actionRow) == "action" && rowCount(actionRow) == 1 && !triaged.contains(actionRow),
       "action row is journaled before it runs and not listed",
       "added=\(actionAdded) journal=\(journalDelivery(actionRow)) rows=\(rowCount(actionRow)) triage=\(triaged.contains(actionRow))")

if failures > 0 {
    print("FAIL DeliveredNotListed: \(failures) check(s) failed")
    exit(1)
}
print("PASS DeliveredNotListed")
