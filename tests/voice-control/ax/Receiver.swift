import AppKit

// Why: AppKit exposes the cell, not its NSTextField, as the AXTextField.
final class CountingCell: NSTextFieldCell {
    var writes = 0
    override func setAccessibilityValue(_ value: Any?) {
        writes += 1
        super.setAccessibilityValue(value)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let windows = [
    ("開発控え", ["draft", "send"]),
    ("同名", ["draft"]),
    ("同名", ["draft"]),
    ("開発", ["duplicate", "duplicate", "secure", "existing", "disabled", "draft", "send"]),
]
let body = "修正を確認しました"
var fields: [(String, String, NSTextField)] = []
for (title, identifiers) in windows {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.title = title
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    for (index, id) in identifiers.enumerated() {
        let field = id == "secure" ? NSSecureTextField() : NSTextField()
        if id != "secure" { field.cell = CountingCell(textCell: "") }
        field.frame = NSRect(x: 10, y: 10 + 34 * index, width: 300, height: 28)
        field.isEditable = true
        field.isEnabled = id != "disabled"
        field.cell?.setAccessibilityIdentifier(id)
        window.contentView?.addSubview(field)
        guard let cell = field.cell as? NSTextFieldCell, cell.accessibilityIdentifier() == id,
              cell.accessibilityRole() == .textField,
              (cell.accessibilitySubrole() == .secureTextField) == (id == "secure") else { exit(1) }
        if id == "existing", let existing = cell as? CountingCell {
            existing.setAccessibilityValue("既存の下書き")
            guard existing.writes == 1, field.stringValue == "既存の下書き" else { exit(1) }
            existing.writes = 0
        }
        fields.append((title, id, field))
    }
    window.orderBack(nil)
}

var keys: [NSEvent.EventType] = []
guard let (_, _, send) = fields.first(where: { $0.0 == "開発" && $0.1 == "send" }) else { exit(1) }
let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
    guard event.keyCode == 36, event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
          send.window?.isKeyWindow == true, let editor = send.currentEditor(),
          editor === send.window?.firstResponder, editor.string == body else { exit(1) }
    keys.append(event.type)
    return nil
}

@MainActor
func verify(_ mode: String) {
    for (title, id, field) in fields {
        let inserted = title == "開発" && ((id == "draft" && mode != "blocked") || (id == "send" && mode == "send"))
        let expected = inserted ? body : (id == "existing" ? "既存の下書き" : "")
        let writes = (field.cell as? CountingCell)?.writes ?? 0
        guard field.stringValue == expected, writes == (inserted ? 1 : 0) else {
            print("FAIL \(title)/\(id) 内容一致=\(field.stringValue == expected) 書き込み=\(writes)")
            exit(1)
        }
    }
    guard keys == (mode == "send" ? [.keyDown, .keyUp] : []), mode == "send" || !app.isActive else {
        print("FAIL キーイベント=\(keys) 前面化=\(app.isActive)")
        exit(1)
    }
    let writes = fields.compactMap { ($0.2.cell as? CountingCell)?.writes }.reduce(0, +)
    print("PASS 窓=\(windows.count) 欄=\(fields.count) 本文入力=\(writes) 送信キー=\(keys.count / 2)")
    exit(0)
}

DispatchQueue.main.async {
    guard !app.isActive, app.accessibilityWindows()?.count == windows.count else { exit(1) }
    FileHandle.standardOutput.write(Data([1]))
    DispatchQueue.global().async {
        guard let mode = readLine() else { exit(1) }
        // Why: postToPid queues events asynchronously. Include late duplicates in the count.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { verify(mode) }
    }
}
app.run()
