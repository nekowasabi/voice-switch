// Wake-word sticky delivery. Transitions match .claude/skills/verify-sticky-mode/StickyMode.tla.
// One tick is 60 seconds. At maxAge the armed or recording dictation is dropped.

public enum StickyPhase: Hashable {
  case idle
  case armed
  case recording
  case delivering
  case delivered
  case fellBack
}

public enum StickyKind: Hashable {
  case none
  case field
  case tmux
  case secure
  case noField
}

public enum StickyField {
  case text
  case museEmpty
  case museDraft
  /// The composer while Muse answers: no send button, and a button other than voice input.
  case museBusy
}

public func stickyField(bundleID: String?, attribute: (String) -> Any?) -> StickyField? {
  guard let role = attribute("AXRole") as? String else { return nil }
  if role == "AXTextField" || role == "AXTextArea" { return .text }
  // Why: Muse exposes the whole composer as a button. Its final action changes when a draft exists.
  guard bundleID == "com.meta.endo", role == "AXButton", attribute("AXEnabled") as? Bool == true,
        (attribute("AXDOMClassList") as? [String])?.contains("cursor-text") == true,
        let title = attribute("AXTitle") as? String else { return nil }
  switch title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") {
  case "メッセージ ファイルを添付", "メッセージ ファイルを添付 メッセージを音声入力": return .museEmpty
  // Why: Muse shows both buttons for about 150 ms while voice input fades into send.
  case "メッセージ ファイルを添付 送信", "メッセージ ファイルを添付 メッセージを音声入力 送信": return .museDraft
  case let other where other.hasPrefix("メッセージ ファイルを添付 ") && !other.contains("送信"): return .museBusy
  default: return nil
  }
}

public enum StickyKey { case paste, enter }

// Why: posting a key only queues an event. Muse must change from empty to draft before Return is safe.
@MainActor public func stickyDeliverField(
  _ state: StickyState, captured: StickyField, enter: Bool,
  read: () -> StickyField?, post: (StickyKey) -> Bool
) async -> StickyState {
  func confirmed(_ expected: StickyField...) async -> Bool {
    for _ in 0..<12 {
      guard let field = read() else { return false }
      if expected.contains(field) { return true }
      try? await Task.sleep(nanoseconds: 40_000_000)
    }
    return false
  }

  guard state.kind == .field, stickyMayPaste(state), captured == .text || captured == .museEmpty,
        read() == captured, post(.paste) else { return stickyStep(state, .pasteFail) }
  try? await Task.sleep(nanoseconds: 80_000_000)
  if captured == .museEmpty, !(await confirmed(.museDraft)) { return stickyStep(state, .pasteFail) }
  let pasted = stickyStep(state, .pasteOk)
  guard enter else { return stickyStep(pasted, .enterOk) }
  guard stickyMayEnter(pasted), read() == (captured == .text ? .text : .museDraft), post(.enter)
  else { return stickyStep(pasted, .enterFail) }
  // Why: Muse starts answering at once, so the composer can stay busy for seconds before it looks empty again.
  if captured == .museEmpty, !(await confirmed(.museEmpty, .museBusy)) { return stickyStep(pasted, .enterFail) }
  return stickyStep(pasted, .enterOk)
}

public func stickyCaptureKind(_ field: StickyKind, bundleID: String?, panes: Set<String>, windows: Int) -> StickyKind {
  if field == .secure { return .secure }
  // Why: all tmux panes share a terminal's AX element. Its identity cannot confirm a pane after a switch.
  if !panes.isEmpty { return panes.count == 1 && windows == 1 ? .tmux : .noField }
  switch bundleID {
  case "com.mitchellh.ghostty", "com.github.wez.wezterm", "com.googlecode.iterm2", "com.apple.Terminal":
    return .noField
  default: return field
  }
}

public enum StickyFocus: Hashable {
  case user
  case target
}

public enum StickyEvent: Hashable {
  case toggleOn
  case toggleOff
  case start(StickyKind)
  case speech
  case switchApp
  case targetGone
  case tick
  case stop(Bool)
  case pasteOk
  case pasteFail
  case enterOk
  case enterFail
  case reset
}

public struct StickyState: Hashable {
  var on: Bool
  public var phase: StickyPhase
  public var kind: StickyKind
  var alive: Bool
  var switched: Bool
  public internal(set) var deliveries: Int
  var entered: Bool
  var age: Int
  public var focus: StickyFocus
  var bad: Bool

  static let maxAge = 3

  public static func initial(on: Bool) -> StickyState {
    StickyState(
      on: on, phase: .idle, kind: .none, alive: false, switched: false,
      deliveries: 0, entered: false, age: 0, focus: .user, bad: false)
  }
}

func stickyCapturable(_ kind: StickyKind) -> Bool {
  kind == .field || kind == .tmux
}

public func stickyEnabled(configFlag: Bool?, override: Bool?) -> Bool {
  if let override { return override }
  return configFlag == true
}

public func stickyMayPaste(_ s: StickyState) -> Bool {
  s.on && s.phase == .delivering && s.deliveries == 0 && !s.entered && s.alive
    && stickyCapturable(s.kind) && s.age < StickyState.maxAge && !s.bad
}

public func stickyMayEnter(_ s: StickyState) -> Bool {
  s.on && s.phase == .delivering && s.deliveries == 1 && !s.entered && s.alive
    && stickyCapturable(s.kind)
}

private func stickyActive(_ phase: StickyPhase) -> Bool {
  phase == .armed || phase == .recording || phase == .delivering
}

private func stickyOpen(_ phase: StickyPhase) -> Bool {
  phase == .armed || phase == .recording
}

private func stickyBegin(_ s: StickyState, _ kind: StickyKind) -> StickyState {
  var next = s
  next.kind = kind
  next.alive = kind == .field || kind == .tmux || kind == .secure
  next.switched = false
  next.deliveries = 0
  next.entered = false
  next.age = 0
  next.focus = .user
  return next
}

public func stickyStep(_ s: StickyState, _ event: StickyEvent) -> StickyState {
  switch event {
  case .toggleOn:
    guard !s.on, s.phase == .idle || s.phase == .delivered || s.phase == .fellBack else { return s }
    var next = s
    next.on = true
    return next
  case .toggleOff:
    guard s.on else { return s }
    var next = s
    next.on = false
    if stickyActive(s.phase) {
      next.phase = .fellBack
      next.entered = false
    }
    return next
  case .start(let kind):
    guard s.on, s.phase == .idle else { return s }
    guard kind == .field || kind == .tmux || kind == .secure || kind == .noField else { return s }
    var next = stickyBegin(s, kind)
    next.phase = stickyCapturable(kind) ? .armed : .recording
    return next
  case .speech:
    guard s.on, s.phase == .armed else { return s }
    var next = s
    next.phase = .recording
    return next
  case .switchApp:
    guard s.on, stickyActive(s.phase) else { return s }
    var next = s
    next.switched = true
    return next
  case .targetGone:
    guard s.on, s.alive, stickyActive(s.phase) else { return s }
    var next = s
    next.alive = false
    return next
  case .tick:
    guard s.on, stickyOpen(s.phase), s.age < StickyState.maxAge else { return s }
    var next = s
    next.age += 1
    if next.age == StickyState.maxAge { next.phase = .fellBack }
    return next
  case .stop(let hasText):
    guard s.on, stickyOpen(s.phase) else { return s }
    if !hasText {
      var next = StickyState.initial(on: s.on)
      next.bad = s.bad
      return next
    }
    var next = s
    let can = s.alive && stickyCapturable(s.kind) && s.age < StickyState.maxAge
    next.phase = can ? .delivering : .fellBack
    return next
  case .pasteOk:
    guard stickyMayPaste(s) else { return s }
    var next = s
    next.deliveries = 1
    next.focus = .target
    return next
  case .pasteFail:
    guard s.on, s.phase == .delivering, s.deliveries == 0, !s.entered else { return s }
    var next = s
    next.phase = .fellBack
    return next
  case .enterOk:
    guard stickyMayEnter(s) else { return s }
    var next = s
    next.entered = true
    next.phase = .delivered
    next.focus = s.switched ? .user : .target
    return next
  case .enterFail:
    guard s.on, s.phase == .delivering, s.deliveries == 1, !s.entered else { return s }
    var next = s
    next.phase = .fellBack
    return next
  case .reset:
    guard s.phase == .delivered || s.phase == .fellBack else { return s }
    var next = StickyState.initial(on: s.on)
    next.bad = s.bad
    return next
  }
}

public func stickyAdvanceAge(_ s: StickyState, _ seconds: Int) -> StickyState {
  let steps = min(StickyState.maxAge, max(0, seconds) / 60)
  var next = s
  for _ in 0..<steps { next = stickyStep(next, .tick) }
  return next
}
