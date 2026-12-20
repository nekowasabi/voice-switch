import Foundation

// Where a dictation paste goes, what text it carries, and when it waits. Each row is what an app showed through
// Accessibility; the rows marked "measured" were read on 2026-12-20 with .claude/skills/verify-realtime/axprobe.swift.
var failures: [String] = []
var rows = 0

func field(_ role: String?, subrole: String? = nil, settable: Bool = false) -> PasteField {
    PasteField(role: role, subrole: subrole, valueSettable: settable)
}

let spoken = "一行目\n二行目\tです"

/// keepsLines: the field is known to take a newline as text, so the spoken lines stay as they are.
func check(_ name: String, _ field: PasteField, pastes: Bool, keepsLines: Bool = false) {
    rows += 1
    if field.acceptsText != pastes { failures.append("\(name): expected \(pastes ? "paste" : "refusal")") }
    guard pastes else { return }
    let want = keepsLines ? spoken : "一行目 二行目 です"
    if field.textToPaste(spoken) != want { failures.append("\(name): pasted \(field.textToPaste(spoken).debugDescription), expected \(want.debugDescription)") }
}

// A field that says its value can be written takes the text with its lines.
check("Muse editor (measured: text area, subrole error -25212, writable)", field("AXTextArea", settable: true), pastes: true, keepsLines: true)
check("TextEdit document (measured: writable text area)", field("AXTextArea", settable: true), pastes: true, keepsLines: true)
check("standard search field", field("AXTextField", subrole: "AXSearchField", settable: true), pastes: true, keepsLines: true)

// Anywhere else the user may be typing takes the text as one line: a newline in a terminal runs the line as a command,
// and a terminal can look like a read-only text area, a bare window or nothing at all.
check("Ghostty terminal (measured: read-only text area)", field("AXTextArea"), pastes: true)
check("Rex terminal (measured: read-only text area)", field("AXTextArea"), pastes: true)
check("Herdr terminal multiplexer (measured: shows only its window)", field("AXWindow", subrole: "AXStandardWindow"), pastes: true)
check("Helium page field (measured: group, nothing settable)", field("AXGroup"), pastes: true)
check("Firefox page (measured: web area)", field("AXWebArea"), pastes: true)
check("Electron app that shows no focused element (measured: Notion)", field(nil), pastes: true)

// A place that is known not to take typing refuses, so the HUD never shows success for text that went nowhere.
for role in ["AXButton", "AXList", "AXOutline", "AXTable", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXImage"] {
    check("\(role) in front", field(role), pastes: false)
}

// A secret never takes it.
check("password field", field("AXTextField", subrole: "AXSecureTextField", settable: true), pastes: false)

// A Japanese input method that is selected but idle does not block the paste; text still being composed does.
let composing = PasteField(role: "AXTextArea", subrole: nil, valueSettable: true, markedTextLength: 3)
rows += 3
if !field("AXTextArea", settable: true).compositionClear(keyboardLayout: false) { failures.append("ATOK selected, nothing composed: expected paste") }
if composing.compositionClear(keyboardLayout: false) { failures.append("ATOK composing three characters: expected refusal") }
if !composing.compositionClear(keyboardLayout: true) { failures.append("ABC layout: expected paste") }

// Input while the result was on its way (a mouse move, the finish key still held) delays the paste; it does not lose it.
func wait(_ name: String, idle: Double?, waited: Double, _ want: PasteWait) {
    rows += 1
    let got = PasteWait.next(idleSeconds: idle, waited: waited)
    if got != want { failures.append("\(name): got \(got), expected \(want)") }
}
wait("quiet for 1.2 s", idle: 1.2, waited: 0, .paste)
wait("mouse moved 0.12 s ago (measured 04:15:53: this paste was refused)", idle: 0.12, waited: 0, .wait(0.88))
wait("still moving after 3 s of waiting", idle: 0.5, waited: 3, .wait(0.5))
wait("never quiet for 5 s", idle: 0.2, waited: 5, .giveUp)
wait("idle time unreadable", idle: nil, waited: 0, .paste)

// The user ended the recording with Cmd+J or the stop word and Superwhisper returned nothing:
// the text voice-switch heard itself is pasted. One that ended on silence stays in the history.
rows += 2
if MergeFallback.afterFailedMerge(explicitFinish: true) != .paste { failures.append("merge failed after Cmd+J or the stop word: expected the local text to be pasted") }
if MergeFallback.afterFailedMerge(explicitFinish: false) != .history { failures.append("merge failed after silence: expected history only") }

if failures.isEmpty {
    print("PASS paste field: typing places take the text, uncertain places take one line, non-typing places and secrets refuse, input delays the paste (\(rows) rows)")
} else {
    failures.forEach { print("FAIL \($0)") }
    exit(1)
}
