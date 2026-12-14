#if os(macOS)
import AppKit
import Carbon
import VoiceSwitchCore

struct TargetCommand: Equatable {
    let body: String
    let send: Bool

    // Why: a long leading pause made both readings of 3時半 agree on 短時半. Keep a frame before the first sound in the body check.
    static func verificationAudio(_ samples: [Float], whisperRMS: Float?) -> [Float] {
        let threshold = min(whisperRMS ?? 0.005, 0.005)
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              first >= frames(ms: 150) * frameLen else { return samples }
        return Array(samples.dropFirst((first / frameLen - 1) * frameLen))
    }

    func matches(_ full: Transcript, target: VoiceTarget, sets: [WakeSet], targetWords: [String]) -> Bool {
        guard let verdict = wakeVerdict(full, sets: sets, tailSilentFrames: 0, closed: true),
              verdict.action?.target == target, let cut = verdict.start?.cutAt,
              let first = full.runs.firstIndex(where: { $0.start == cut }) else { return false }
        // Why: normalize drops decimal points and question marks. Compare the parsed commands with punctuation intact.
        return self == TargetCommand(full.runs[first...].map(\.text).joined(), targetWords: targetWords)
    }

    init?(_ transcript: String, targetWords: [String]) {
        let text = transcript.drop(while: { $0.isWhitespace || "、,".contains($0) })
        let quotes: [Character: Character] = ["「": "」", "『": "』"]
        let negatives = ["送らないで", "送信しないで", "送信はしないで"]
        let rest: Substring
        if let first = text.first, let close = quotes[first] {
            guard let end = text.firstIndex(of: close) else { return nil }
            body = String(text.dropFirst()[..<end])
            rest = text[text.index(after: end)...]
        } else {
            guard let split = text.range(of: #"[とを][\s、,]*(?:入れて|入力して)"#, options: .regularExpression),
                  !text[..<split.lowerBound].contains(where: { "「」『』\"".contains($0) }) else { return nil }
            body = text[..<split.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            // Why: an unquoted second destination or denial may be a correction.
            let plain = normalize(body)
            guard !withdrawsDelivery(plain), !targetWords.contains(where: { Self.possibleAddress($0, in: plain) }) else { return nil }
            rest = text[split.lowerBound...]
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var command = String(rest.filter { !$0.isWhitespace && !"、。,.！!".contains($0) })
        if command.hasSuffix("てください") || command.hasSuffix("でください") { command.removeLast("ください".count) }
        guard let verb = ["と入れて", "を入れて", "と入力して", "を入力して"].first(where: command.hasPrefix) else { return nil }
        let suffix = String(command.dropFirst(verb.count))
        let positive = ["送信", "送信して", "送って"]
        // Why: a question, a retraction or another instruction after the verb must never grant permission.
        send = positive.contains(suffix)
        guard !send, !suffix.isEmpty else { return }
        guard let denial = negatives.first(where: suffix.hasSuffix) else { return nil }
        var previous = String(suffix.dropLast(denial.count))
        if previous.hasSuffix("やっぱり") { previous.removeLast("やっぱり".count) }
        guard previous.isEmpty || positive.contains(previous) else { return nil }
    }

    // Why: both passes heard 別室に as 列室に. A one-character mismatch can veto a send, never select a destination.
    private static func possibleAddress(_ word: String, in text: String) -> Bool {
        let address = normalize(word)
        if text.contains(address) { return true }
        let prefix = text.prefix(address.count)
        guard address.count >= 3, prefix.count == address.count, prefix.last == address.last else { return false }
        return zip(address, prefix).lazy.filter { $0 != $1 }.prefix(2).count == 1
    }

    // Why: Speech wrote both 送信？ and 送信 as 送信。 A rise can veto an explicit send, never authorize one.
    static func risingEnding(_ samples: [Float]) -> Bool {
        // Why: cutting the stop word can leave more than a second of silence after the instruction.
        var end = samples.count
        while end >= 160 {
            let power = samples[(end - 160)..<end].reduce(0.0) { $0 + Double($1) * Double($1) }
            if power >= 160 * 0.003 * 0.003 { break }
            end -= 160
        }
        end = min(samples.count, end + 960)
        let count = min(end, 16000) / 4
        guard count >= 200 else { return false }
        let audio = stride(from: end - count * 4, to: end, by: 4).map { (i: Int) -> Double in
            let sum: Float = samples[i] + samples[i + 1] + samples[i + 2] + samples[i + 3]
            return Double(sum) / 4
        }
        // At 4 kHz, use 50 ms windows every 10 ms. Skip unvoiced endings and trailing silence.
        var voiced: [(frame: Int, hz: Double)] = []
        for (frame, end) in stride(from: count, through: 200, by: -40).enumerated() {
            if voiced.count >= 6 && frame >= voiced[5].frame + 18 { break }
            if let hz = pitch(audio[(end - 200)..<end]) { voiced.append((frame, hz)) }
        }
        guard voiced.count >= 5 else { return false }
        // Why: the final vowel can trail off. Compare nearby medians to an earlier low pitch and ignore octave jumps.
        let semitone = pow(2.0, 1.0 / 12.0)
        for i in 0...min(5, voiced.count - 5) {
            let recent = voiced[i..<(i + 5)].map(\.hz).sorted()[2]
            let earlier = voiced.filter { (7..<18).contains($0.frame - voiced[i].frame) && $0.hz * 1.7 > recent }
                .map(\.hz).sorted()
            guard !earlier.isEmpty else { continue }
            if recent > semitone * earlier[(earlier.count - 1) / 3] { return true }
        }
        return false
    }

    private static func pitch(_ window: ArraySlice<Double>) -> Double? {
        let mean = window.reduce(0, +) / Double(window.count)
        let x = window.map { $0 - mean }
        guard x.reduce(0, { $0 + $1 * $1 }) >= Double(x.count) * 0.003 * 0.003 else { return nil }
        var correlation = [Double](repeating: 0, count: 97)
        for lag in 9...96 {
            var dot = 0.0, a = 0.0, b = 0.0
            for j in lag..<x.count {
                dot += x[j] * x[j - lag]
                a += x[j] * x[j]
                b += x[j - lag] * x[j - lag]
            }
            if a * b > 0 { correlation[lag] = dot / sqrt(a * b) }
        }
        let cutoff = 0.85 * (correlation.max() ?? 0)
        for lag in 10..<96 {
            let a = correlation[lag - 1], b = correlation[lag], c = correlation[lag + 1]
            guard b > a, b >= c, b > cutoff else { continue }
            let hz = 4000 / (Double(lag) + 0.5 * (a - c) / (a - 2 * b + c))
            return b >= 0.55 && hz >= 45 ? hz : nil
        }
        return nil
    }
}

@MainActor
protocol VoiceTargetUI {
    associatedtype Field: Equatable
    func resolve(_ target: VoiceTarget) -> Field?
    func focus(_ field: Field) async -> Bool
    func focused(_ field: Field) -> Bool
    func read(_ field: Field) -> String?
    func write(_ text: String, to field: Field) -> Bool
    func press(_ key: VoiceTarget.SendKey, in field: Field) -> Bool
}

@MainActor
func deliverVoiceTarget(_ target: VoiceTarget, transcript: String, samples: [Float], sessionID: UUID, origin: WakeOrigin,
                        expectedGeneration: Int, speakerVerified: Bool, complete: Bool = true,
                        targetWords: [String] = [], stillCurrent: () -> Bool,
                        ui: some VoiceTargetUI = MacTargetUI()) async -> Bool {
    let history = DictationHistory.shared
    func current() -> Bool { !Task.isCancelled && stillCurrent() && history.generation == expectedGeneration }
    guard !origin.isAutomatic, speakerVerified, current(), history.select(sessionID) == nil else { return false }
    let command = TargetCommand(transcript, targetWords: targetWords)
    // Why: reserve the id before touching the UI. Even an uncertain key delivery must stay out of triage.
    DictationJournal.note(sessionID, delivery: .action)
    guard history.add(id: sessionID, text: command?.body ?? transcript, origin: origin, expectedGeneration: expectedGeneration),
          complete, let command, !command.send || (target.sendKey != nil && !TargetCommand.risingEnding(samples)),
          let field = ui.resolve(target), ui.read(field) == "", current() else { return false }
    func matches(_ text: String) -> Bool {
        ui.resolve(target) == field && ui.read(field) == text && (!command.send || ui.focused(field)) && current()
    }
    if command.send, !(await ui.focus(field)) { return false }
    guard matches(""), ui.write(command.body, to: field), matches(command.body) else { return false }
    guard command.send, let key = target.sendKey else { return true }
    return ui.press(key, in: field)
}

func selectVoiceField<Node: Equatable>(_ target: VoiceTarget, windows: [Node],
                                       attribute: (Node, String) throws -> Any?) rethrows -> (window: Node, control: Node)? {
    let matches = try windows.filter { try attribute($0, kAXTitleAttribute) as? String == target.windowTitle }
    guard matches.count == 1, let window = matches.first,
          try attribute(window, kAXRoleAttribute) as? String == kAXWindowRole else { return nil }
    var pending = [window]
    var found: Node?
    var nodes = 1
    while let node = pending.popLast() {
        if try attribute(node, kAXIdentifierAttribute) as? String == target.fieldIdentifier {
            guard found == nil else { return nil }
            found = node
        }
        if let children = try attribute(node, kAXChildrenAttribute) {
            // Why: a partial traversal cannot prove that the identifier is unique.
            guard let list = children as? [Node], nodes + list.count <= 1024 else { return nil }
            nodes += list.count
            pending += list
        }
    }
    guard let field = found else { return nil }
    if let subrole = try attribute(field, kAXSubroleAttribute) {
        guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return nil }
    }
    guard try attribute(field, kAXWindowAttribute) as? Node == window,
          let role = try attribute(field, kAXRoleAttribute) as? String, [kAXTextFieldRole, kAXTextAreaRole].contains(role),
          try attribute(field, kAXEnabledAttribute) as? Bool == true,
          try attribute(window, kAXTitleAttribute) as? String == target.windowTitle,
          try attribute(field, kAXIdentifierAttribute) as? String == target.fieldIdentifier else { return nil }
    return (window, field)
}

@MainActor
struct MacTargetUI: VoiceTargetUI {
    private let input: [UInt32]
    nonisolated init() { input = Self.inputCounts() }

    // Why: a shortcut can end the recording itself. Only new input during recognition or delivery should interrupt it.
    nonisolated private static func inputCounts() -> [UInt32] {
        let events: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return events.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
    }
    private var uninterrupted: Bool {
        guard input == Self.inputCounts(), !IsSecureEventInputEnabled(),
              let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != "com.apple.loginwindow",
              let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    struct Field: Equatable {
        let app: NSRunningApplication
        let window: AXUIElement
        let control: AXUIElement
    }

    enum Unavailable: Error { case attribute }

    private func attribute(_ element: AXUIElement, _ key: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(element, 0.3) == .success else { throw Unavailable.attribute }
        switch AXUIElementCopyAttributeValue(element, key as CFString, &value) {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw Unavailable.attribute
        }
    }

    func resolve(_ target: VoiceTarget) -> Field? {
        guard AXIsProcessTrusted(), uninterrupted else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID)
        guard apps.count == 1, let app = apps.first, app.bundleIdentifier == target.bundleID, !app.isTerminated else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        do {
            var writable = DarwinBoolean(false)
            var pid: pid_t = 0
            guard let windows = try attribute(root, kAXWindowsAttribute) as? [AXUIElement],
                  let (window, field) = try selectVoiceField(target, windows: windows, attribute: attribute),
                  AXUIElementGetPid(field, &pid) == .success, pid == app.processIdentifier,
                  AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success, writable.boolValue
            else { return nil }
            return Field(app: app, window: window, control: field)
        } catch { return nil }
    }

    func focus(_ field: Field) async -> Bool {
        guard uninterrupted else { return false }
        if focused(field) { return true }
        guard field.app.isActive || field.app.activate() else { return false }
        for _ in 0..<10 where !field.app.isActive {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        guard field.app.isActive, uninterrupted,
              AXUIElementPerformAction(field.window, kAXRaiseAction as CFString) == .success,
              AXUIElementSetAttributeValue(field.control, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        else { return false }
        return focused(field)
    }

    func focused(_ field: Field) -> Bool {
        let root = AXUIElementCreateApplication(field.app.processIdentifier)
        guard let window = try? attribute(root, kAXFocusedWindowAttribute), CFEqual(window, field.window),
              let control = try? attribute(root, kAXFocusedUIElementAttribute), CFEqual(control, field.control)
        else { return false }
        return NSWorkspace.shared.frontmostApplication == field.app && uninterrupted
    }

    func read(_ field: Field) -> String? {
        try? attribute(field.control, kAXValueAttribute) as? String
    }

    func write(_ text: String, to field: Field) -> Bool {
        uninterrupted && AXUIElementSetAttributeValue(field.control, kAXValueAttribute as CFString, text as CFString) == .success
    }

    func press(_ key: VoiceTarget.SendKey, in field: Field) -> Bool {
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false),
              focused(field) else { return false }
        let flags: CGEventFlags = switch key {
        case .enter: []
        case .commandEnter: .maskCommand
        case .controlEnter: .maskControl
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(field.app.processIdentifier)
        up.postToPid(field.app.processIdentifier)
        return true
    }
}
#endif
