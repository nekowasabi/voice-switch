// A typing place that shows no text role, like a web page or a custom-drawn editor: Accessibility sees a group.
// It appends whatever is pasted to the file given as the first argument. Used by verify.py opaque.
// A second argument "button" makes it show a button instead: a place that takes no typing, where nothing may be pasted.
import AppKit

final class Pad: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { CommandLine.arguments.dropFirst(2).first == "button" ? .button : .group }
    @objc func paste(_ sender: Any?) {
        let old = (try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)) ?? ""
        try? (old + (NSPasteboard.general.string(forType: .string) ?? "")).write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let menu = NSMenu()
let edit = NSMenuItem()
edit.submenu = NSMenu(title: "Edit")
edit.submenu?.addItem(withTitle: "Paste", action: #selector(Pad.paste(_:)), keyEquivalent: "v")
menu.addItem(edit)
app.mainMenu = menu
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "vs-opaque"
let pad = Pad(frame: window.contentLayoutRect)
window.contentView = pad
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(pad)
app.activate(ignoringOtherApps: true)
app.run()
