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

// PT2: no pane matches, Superwhisper pasted it into the field.
let pasted = UUID()
let pastedRoute = await deliver(pasted, "今日はいい天気ですね")
expect(!triaged.contains(pasted) && journalDelivery(pasted) == "paste", "field paste is not listed",
       "route=\(String(describing: pastedRoute?.disposition)) triage=\(triaged.contains(pasted)) journal=\(journalDelivery(pasted))")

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

if failures > 0 {
    print("FAIL DeliveredNotListed: \(failures) check(s) failed")
    exit(1)
}
print("PASS DeliveredNotListed")
