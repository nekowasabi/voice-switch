func check(_ ok: Bool, _ what: String) {
  if ok {
    print("PASS \(what)")
  } else {
    print("FAIL \(what)")
    fatalError(what)
  }
}

func run(_ s: StickyState, _ events: StickyEvent...) -> StickyState {
  events.reduce(s) { stickyStep($0, $1) }
}

let off = StickyState.initial(on: false)
let on = StickyState.initial(on: true)

func field(_ role: String, app: String = "com.meta.endo", title: String? = "メッセージ ファイルを添付 メッセージを音声入力",
           classes: [String] = ["flex", "cursor-text"], enabled: Bool = true) -> StickyField? {
  stickyField(bundleID: app) { key in
    switch key {
    case "AXRole": return role
    case "AXTitle": return title
    case "AXDOMClassList": return classes
    case "AXEnabled": return enabled
    default: return nil
    }
  }
}

check(field("AXButton") == .museEmpty, "Muse voice input is not a draft")
check(field("AXButton", title: "メッセージ ファイルを添付") == .museEmpty, "no send after an ignored paste")
check(field("AXButton", title: "メッセージ ファイルを添付\n送信") == .museDraft, "Muse switched to send")
check(field("AXButton", title: "メッセージ ファイルを添付 メッセージを音声入力 送信") == .museDraft, "Muse while voice input fades into send")
check(field("AXButton", title: "メッセージ ファイルを添付 停止") == .museBusy
  && field("AXButton", title: "メッセージ ファイルを添付 メッセージを音声入力 停止") == .museBusy, "Muse answering is neither empty nor a draft")
check(field("AXButton", title: "メッセージ ファイルを添付 停止 送信") == nil, "an unknown button beside send")
check(field("AXButton", app: "other") == nil, "another app's button")
check(field("AXButton", title: "送信") == nil, "Muse send button")
check(field("AXButton", title: nil) == nil, "missing Muse title")
check(field("AXButton", classes: []) == nil, "missing Muse text cursor")
check(field("AXButton", enabled: false) == nil, "disabled Muse composer")
check(field("AXGroup") == nil, "Muse container")
check(field("AXTextField", app: "other") == .text && field("AXTextArea") == .text, "standard fields")

@MainActor
func checkDelivery(_ name: String, captured: StickyField = .museEmpty, enter: Bool = true,
                   afterPaste: StickyField?, afterEnter: StickyField? = .museEmpty,
                   keys expected: [StickyKey], phase: StickyPhase) async {
  let ready = run(.initial(on: true), .start(.field), .speech, .stop(true))
  var keys: [StickyKey] = []
  var observed: StickyField? = captured
  let result = await stickyDeliverField(ready, captured: captured, enter: enter, read: { observed }) { key in
    keys.append(key)
    observed = key == .paste ? afterPaste : afterEnter
    return true
  }
  check(keys == expected && result.phase == phase, name)
}

await checkDelivery("ignored paste never sends", afterPaste: .museEmpty, keys: [.paste], phase: .fellBack)
await checkDelivery("ignored Return never reports sent", afterPaste: .museDraft, afterEnter: .museDraft,
                    keys: [.paste, .enter], phase: .fellBack)
await checkDelivery("lost target never sends", afterPaste: nil, keys: [.paste], phase: .fellBack)
await checkDelivery("existing draft stays untouched", captured: .museDraft, afterPaste: nil, keys: [], phase: .fellBack)
await checkDelivery("confirmed paste only", enter: false, afterPaste: .museDraft, keys: [.paste], phase: .delivered)
await checkDelivery("confirmed send", afterPaste: .museDraft, keys: [.paste, .enter], phase: .delivered)
await checkDelivery("Muse answering right after Return is sent", afterPaste: .museDraft, afterEnter: .museBusy,
                    keys: [.paste, .enter], phase: .delivered)
await checkDelivery("busy after paste never sends", afterPaste: .museBusy, keys: [.paste], phase: .fellBack)
await checkDelivery("busy composer stays untouched", captured: .museBusy, afterPaste: nil, keys: [], phase: .fellBack)
await checkDelivery("native field", captured: .text, afterPaste: .text, keys: [.paste, .enter], phase: .delivered)

for bundle in ["com.mitchellh.ghostty", "com.github.wez.wezterm", "com.googlecode.iterm2", "com.apple.Terminal"] {
  let miss = stickyCaptureKind(.field, bundleID: bundle, panes: [], windows: 1)
  let stopped = run(on, .start(miss), .speech, .stop(true))
  check(miss == .noField && !stickyMayPaste(stopped) && !stickyMayEnter(stopped), "missing tmux client: \(bundle)")
  check(stickyCaptureKind(.field, bundleID: bundle, panes: ["%1"], windows: 1) == .tmux, "one pane: \(bundle)")
}
check(stickyCaptureKind(.field, bundleID: "notes", panes: [], windows: 2) == .field, "ordinary text area")
check(stickyCaptureKind(.field, bundleID: nil, panes: ["%1", "%2"], windows: 1) == .noField, "multiple clients")
check(stickyCaptureKind(.field, bundleID: nil, panes: ["%1"], windows: 2) == .noField, "ambiguous window")
check(stickyCaptureKind(.noField, bundleID: nil, panes: ["%1"], windows: 0) == .noField, "unknown window")
check(stickyCaptureKind(.secure, bundleID: nil, panes: ["%1"], windows: 1) == .secure, "secure before tmux")

check(stickyEnabled(configFlag: nil, override: nil) == false, "absent config is off")
check(stickyEnabled(configFlag: false, override: nil) == false, "false config is off")
check(stickyEnabled(configFlag: true, override: nil) == true, "config turns sticky on")
check(stickyEnabled(configFlag: true, override: false) == false, "menu override turns sticky off")
check(stickyEnabled(configFlag: false, override: true) == true, "menu override turns sticky on")

let ignored = stickyStep(off, .start(.field))
check(ignored == off, "off ignores dictation start")

let armed = stickyStep(on, .start(.field))
check(
  armed.phase == .armed && armed.kind == .field && armed.alive && armed.age == 0,
  "a text field arms")

let recording = stickyStep(armed, .speech)
check(
  recording.phase == .recording && recording.kind == .field, "speech records with the field kept")

let away = stickyStep(recording, .switchApp)
check(
  away.switched && away.phase == .recording && away.kind == .field, "switching apps keeps the field"
)

let delivering = stickyStep(away, .stop(true))
check(
  delivering.phase == .delivering && stickyMayPaste(delivering) && !stickyMayEnter(delivering),
  "text goes to the captured field")

let pasted = stickyStep(delivering, .pasteOk)
check(
  pasted.deliveries == 1 && pasted.focus == .target && stickyMayEnter(pasted)
    && !stickyMayPaste(pasted),
  "one paste, then Enter is allowed")

let again = stickyStep(pasted, .pasteOk)
check(again == pasted, "a second paste is ignored")

let delivered = stickyStep(pasted, .enterOk)
check(
  delivered.phase == .delivered && delivered.entered && delivered.focus == .user,
  "after a switch, focus returns to the app in front at delivery")

let stayed = run(on, .start(.tmux), .speech, .stop(true), .pasteOk, .enterOk)
check(
  stayed.phase == .delivered && stayed.focus == .target && stayed.kind == .tmux,
  "without a switch, focus stays on the target")

check(run(on, .start(.field), .speech, .stop(false)).phase == .idle, "empty text does not deliver")

let secure = run(on, .start(.secure), .stop(true))
check(
  secure.phase == .fellBack && secure.deliveries == 0 && !secure.entered && !stickyMayPaste(secure),
  "a secure field never pastes")

let missing = run(on, .start(.noField), .stop(true))
check(missing.phase == .fellBack && !stickyMayPaste(missing), "no field never pastes")

let gone = run(on, .start(.field), .speech, .targetGone, .stop(true))
check(gone.phase == .fellBack && !gone.alive, "a dead target falls back")

let stale = stickyAdvanceAge(run(on, .start(.field), .speech), 180)
check(stale.phase == .fellBack && stale.age == 3, "three minutes drops the target")

let fresh = stickyAdvanceAge(run(on, .start(.field), .speech), 179)
check(fresh.phase == .recording && fresh.age == 2, "just under three minutes still records")

let failedPaste = run(on, .start(.field), .speech, .stop(true), .pasteFail)
check(
  failedPaste.phase == .fellBack && failedPaste.deliveries == 0 && !failedPaste.entered,
  "a failed paste does not press Enter")

let failedEnter = run(on, .start(.field), .stop(true), .pasteOk, .enterFail)
check(
  failedEnter.phase == .fellBack && failedEnter.deliveries == 1 && !failedEnter.entered,
  "a failed Enter is not a delivery")

let earlyEnter = stickyStep(run(on, .start(.field), .stop(true)), .enterOk)
check(earlyEnter.phase == .delivering && !earlyEnter.entered, "Enter before paste is ignored")

let cancelled = stickyStep(run(on, .start(.field), .speech), .toggleOff)
check(
  !cancelled.on && cancelled.phase == .fellBack && !cancelled.entered,
  "turning sticky off drops the target")

var secureDelivering = StickyState.initial(on: true)
secureDelivering.phase = .delivering
secureDelivering.kind = .secure
secureDelivering.alive = true
check(!stickyMayPaste(secureDelivering), "paste refuses a secure kind even if asked")

var offDelivering = secureDelivering
offDelivering.kind = .field
offDelivering.on = false
check(
  !stickyMayPaste(offDelivering) && !stickyMayEnter(offDelivering), "off refuses paste and Enter")

let events: [StickyEvent] = [
  .toggleOn, .toggleOff,
  .start(.field), .start(.tmux), .start(.secure), .start(.noField), .start(.none),
  .speech, .switchApp, .targetGone, .tick,
  .stop(false), .stop(true),
  .pasteOk, .pasteFail, .enterOk, .enterFail, .reset,
]

var seen: Set<StickyState> = [off, on]
var queue = [off, on]
var q = 0
while q < queue.count {
  let current = queue[q]
  q += 1
  if current.bad { fatalError("good steps set bad") }
  if current.entered,
    !(current.deliveries == 1 && stickyCapturable(current.kind) && current.phase == .delivered)
  {
    fatalError("Enter only after one paste into the target")
  }
  if current.kind == .secure, current.deliveries != 0 || current.entered {
    fatalError("secure kind is never delivered")
  }
  if current.phase == .armed || current.phase == .recording || current.phase == .delivering,
    !current.on
  {
    fatalError("sticky phases require the flag")
  }
  if current.deliveries > 1 { fatalError("more than one delivery") }
  if current.phase == .delivered, current.entered {
    let focusOK = current.switched ? current.focus == .user : current.focus == .target
    if !focusOK { fatalError("focus matches whether the user had switched") }
  }
  for event in events {
    let next = stickyStep(current, event)
    if seen.insert(next).inserted { queue.append(next) }
  }
}

print("states \(seen.count)")
print("PASS sticky logic \(seen.count) states")
