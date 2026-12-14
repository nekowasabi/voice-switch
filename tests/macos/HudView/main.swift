import Foundation

// Drives hudView over every (phase, delivery, notice) and checks what the user sees: the glyph and when it hides.
var failures: [String] = []

func check(_ ok: Bool, _ message: @autoclosure () -> String) {
    if !ok { failures.append(message()) }
}

func shown(_ view: (label: HUDLabel, expiry: Double?)?) -> String {
    view.map { "\($0.label) \($0.expiry.map { "\($0)s" } ?? "held")" } ?? "hidden"
}

// The menubar warning stays independent of the earlier recording's completion glyph.
let regular = menuBarStatus(listening: true, reviewCount: 2, retry: false)
let busy = menuBarStatus(listening: true, reviewCount: 2, retry: true)
check(regular.title == "🔔 2" && !regular.accessibility.contains("未送信"), "no retry notice on normal input")
check(busy.title.hasPrefix(regular.title) && busy.title.contains("未送信") && busy.title.contains("処理後にもう一度")
      && busy.accessibility.contains("未送信"), "busy input asks for a retry without dropping the count")
let paused = menuBarStatus(listening: false, reviewCount: 0, retry: true)
check(paused.title.hasPrefix("🔕") && paused.accessibility.contains("停止中") && paused.title.contains("再開後"),
      "a retry notice must not show an active mic")

// The HUD table, one row per (phase, delivery) with no notice. "held" stays until the next state.
let table: [String: String] = [
    "idle -": "hidden",
    "idle recording": "recording held", "idle processing": "processing held", "idle failed": "failed 3.0s",
    "idle done": "done 1.0s", "idle saved": "saved 1.5s",
    "listening -": "listening held",
    "listening recording": "listening held", "listening processing": "listening held", "listening failed": "listening held",
    "listening done": "listening held", "listening saved": "listening held",
    "waiting -": "waiting held",
    "waiting recording": "waiting held", "waiting processing": "waiting held", "waiting failed": "waiting held",
    "waiting done": "waiting held", "waiting saved": "waiting held",
    "recording -": "recording held",
    "recording recording": "recording held", "recording processing": "recording held", "recording failed": "recording held",
    "recording done": "recording held", "recording saved": "recording held",
    "autoRecording -": "autoRecording held",
    "autoRecording recording": "autoRecording held", "autoRecording processing": "autoRecording held",
    "autoRecording failed": "autoRecording held", "autoRecording done": "autoRecording held", "autoRecording saved": "autoRecording held",
    "stopping -": "stopping held",
    "stopping recording": "stopping held", "stopping processing": "stopping held", "stopping failed": "stopping held",
    "stopping done": "stopping held", "stopping saved": "stopping held",
    "ended -": "processing 1.5s",
    "ended recording": "recording held", "ended processing": "processing held", "ended failed": "failed 3.0s",
    "ended done": "done 1.0s", "ended saved": "saved 1.5s",
    "followup -": "followup held",
    "followup recording": "recording held", "followup processing": "processing held", "followup failed": "failed 3.0s",
    "followup done": "done 1.0s", "followup saved": "saved 1.5s",
]

let deliveries: [DeliveryState?] = [nil] + DeliveryState.allCases.map { $0 }
let notices: [HUDLabel?] = [nil] + HUDLabel.allCases.map { $0 }
var cases = 0
for phase in DictationPhase.allCases {
    for delivery in deliveries {
        let key = "\(phase) \(delivery.map { "\($0)" } ?? "-")"
        guard let expected = table[key] else {
            failures.append("\(key): no row in the HUD table")
            continue
        }
        for notice in notices {
            cases += 1
            let got = shown(hudView(phase: phase, delivery: delivery, notice: notice))
            // A pause/resume notice shows for 1 s over whatever the phase and delivery would show.
            let want = notice.map { "\($0) 1.0s" } ?? expected
            check(got == want, "\(key) notice=\(notice.map { "\($0)" } ?? "-"): shows \(got), want \(want)")
        }
    }
}
check(table.count == DictationPhase.allCases.count * deliveries.count, "the HUD table has rows for cases that no longer exist")

// What verify-hud-blip and verify-hud-noise assume (HudVisible): with no delivery and no notice, an open dictation
// (waiting, recording, stopping) shows until the next state and an idle listener shows nothing.
for phase in [DictationPhase.waiting, .recording, .autoRecording, .stopping] {
    let view = hudView(phase: phase, delivery: nil, notice: nil)
    check(view != nil && view?.expiry == nil, "models: \(phase) must show the HUD until the next state, got \(shown(view))")
}
check(hudView(phase: .idle, delivery: nil, notice: nil) == nil, "models: idle with nothing to deliver must hide the HUD")

if failures.isEmpty {
    print("HudView: ok (\(cases) cases)")
} else {
    for failure in failures { print("FAIL \(failure)") }
    exit(1)
}
