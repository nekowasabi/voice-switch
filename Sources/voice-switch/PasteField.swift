import Foundation

/// What the focused element shows through Accessibility. Every field is nil or false when the app shows nothing.
public struct PasteField: Equatable {
    public var role: String?
    public var subrole: String?
    public var valueSettable: Bool
    /// Length of the text an input method is still composing in this element; 0 when none or unreadable.
    public var markedTextLength: Int

    public init(role: String?, subrole: String?, valueSettable: Bool, markedTextLength: Int = 0) {
        self.role = role
        self.subrole = subrole
        self.valueSettable = valueSettable
        self.markedTextLength = markedTextLength
    }

    /// Roles that are known not to take typing. Pasting there does nothing, and the HUD would still show success.
    static let nonTyping: Set<String> = ["AXButton", "AXList", "AXOutline", "AXTable", "AXMenuItem", "AXCheckBox",
                                         "AXRadioButton", "AXPopUpButton", "AXSlider", "AXImage"]

    /// Why: the rule used to pass only elements that proved they were text fields. Web pages, Electron apps and
    /// custom-drawn apps show a group, a window or nothing for a field the user is typing in, so Muse, Helium and
    /// others lost every paste (2026-12-20). Superwhisper itself pastes wherever the user is. The rule now refuses
    /// only what is known to be a secret or known not to take typing.
    public var acceptsText: Bool { subrole != "AXSecureTextField" && !Self.nonTyping.contains(role ?? "") }

    /// Why: every paste was refused while a Japanese input method was selected, even with nothing being composed.
    /// A paste only harms text that is still being composed, so refuse on that and not on the selected source.
    public func compositionClear(keyboardLayout: Bool) -> Bool { keyboardLayout || markedTextLength == 0 }

    /// Why: a newline pasted into a terminal runs the line as a command, and a terminal can show a read-only text area
    /// (Ghostty), a bare window (Herdr) or nothing. Only a field that says its value can be written keeps the lines;
    /// everywhere else the text goes in as one line, so it still arrives and can run nothing.
    public func textToPaste(_ text: String) -> String { valueSettable ? text : Self.oneLine(text) }

    public static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .controlCharacters).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Why: a paste was refused when any input arrived in the second before it: a mouse move while the result was on its
/// way, or the finish key Hammerspoon sends 0.5 s after Cmd+J (04:15:53, idle=0.12). The text then stayed in the history.
public enum PasteWait: Equatable {
    case paste
    case wait(Double)
    case giveUp

    static let quietSeconds = 1.0, limitSeconds = 5.0

    /// idleSeconds: time since the last key or pointer event; waited: how long this paste has already been held back.
    public static func next(idleSeconds: Double?, waited: Double) -> PasteWait {
        guard let idleSeconds, idleSeconds < quietSeconds else { return .paste }
        return waited >= limitSeconds ? .giveUp : .wait(quietSeconds - idleSeconds)
    }
}

/// What happens to the text voice-switch heard itself when Superwhisper returned nothing to merge it with.
public enum MergeFallback: Equatable {
    case paste, history

    /// explicitFinish: the user ended the recording with the finish key or the stop word, which asks for a paste.
    public static func afterFailedMerge(explicitFinish: Bool) -> MergeFallback { explicitFinish ? .paste : .history }
}
