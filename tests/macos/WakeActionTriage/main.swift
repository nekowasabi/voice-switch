import Foundation

// A wake action is journaled as action before it runs, so a failed one never reached triage. One that failed before
// anything left the machine (here: open could not be launched) now gets a second journal row for the same id with
// delivery history and reaches triage once; one that ran and failed stays an action row. Real DictationHistory,
// DictationJournal and Platform; nothing is sent.

let env = ProcessInfo.processInfo.environment
let journalPath = env["WAKE_ACTION_JOURNAL"] ?? ""
precondition(!journalPath.isEmpty, "WAKE_ACTION_JOURNAL must be set")
let wake = WakeOrigin(rule: .strict, inputIdleSeconds: nil)
let history = DictationHistory()
history.journal = DictationJournal.open(journalPath, log: { print("journal: \($0)") })
var triaged: [UUID: Int] = [:]
history.onTriageEntry = { entry, _, _, _ in triaged[entry.id, default: 0] += 1 }

func rows(_ id: UUID) -> [[String: Any]] {
    let text = (try? String(contentsOfFile: journalPath, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap { line in
        guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              (row["id"] as? String)?.lowercased() == id.uuidString.lowercased() else { return nil }
        return row
    }
}

func deliveries(_ id: UUID) -> [String] { rows(id).map { ($0["delivery"] as? String) ?? "null" } }

var failures = 0
func expect(_ ok: Bool, _ name: String, _ detail: String) {
    print("\(ok ? "PASS" : "FAIL") \(name): \(detail)")
    if !ok { failures += 1 }
}

// Not sent: the action row is written, then open cannot be launched.
let unsent = UUID()
DictationJournal.note(unsent, manual: true, delivery: .action)
history.add(id: unsent, text: "請求書を送って", origin: wake)
expect(triaged[unsent] == nil && deliveries(unsent) == ["action"], "action row is not listed before it runs",
       "triage=\(triaged[unsent] ?? 0) journal=\(deliveries(unsent))")
let missing = Process()
missing.executableURL = URL(fileURLWithPath: "/nonexistent/voice-switch-open")
let launched = Platform.runURLProcess(missing, wait: false, quiet: true, onNotLaunched: { history.reopenForTriage(unsent) })
expect(!launched && deliveries(unsent) == ["action", "history"] && triaged[unsent] == 1,
       "unlaunched action reaches triage once", "launched=\(launched) triage=\(triaged[unsent] ?? 0) journal=\(deliveries(unsent))")
let reopened = rows(unsent).last ?? [:]
expect(reopened["origin"] as? String == "手動" && reopened["text"] as? String == "請求書を送って"
       && reopened["timestamp"] as? String == rows(unsent).first?["timestamp"] as? String,
       "history row repeats the action row", "origin=\(reopened["origin"] ?? "nil") timestamp=\(reopened["timestamp"] ?? "nil")")
history.reopenForTriage(unsent)
expect(deliveries(unsent).count == 2 && triaged[unsent] == 1, "reopening twice adds nothing",
       "triage=\(triaged[unsent] ?? 0) journal=\(deliveries(unsent))")

// Ran: the command starts and fails, which may follow a send, so it stays an action row.
let ran = UUID()
DictationJournal.note(ran, delivery: .action)
history.add(id: ran, text: "メモを送って", origin: wake)
let ok = Platform.runCommand("exit 3", stdin: "x", wait: true, quiet: true, onNotLaunched: { history.reopenForTriage(ran) })
expect(!ok && deliveries(ran) == ["action"] && triaged[ran] == nil, "a command that ran and failed stays an action",
       "ok=\(ok) triage=\(triaged[ran] ?? 0) journal=\(deliveries(ran))")

// A row that was never an action (history, here) is not reopened.
let kept = UUID()
DictationJournal.note(kept, delivery: .history)
history.add(id: kept, text: "あとで確認する", origin: wake)
history.reopenForTriage(kept)
expect(deliveries(kept) == ["history"] && triaged[kept] == 1, "reopen ignores a row that was not an action",
       "triage=\(triaged[kept] ?? 0) journal=\(deliveries(kept))")

exit(failures == 0 ? 0 : 1)
