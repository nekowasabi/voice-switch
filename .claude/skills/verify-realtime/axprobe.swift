#!/usr/bin/env swift
// Read-only: prints what the focused element of each running app exposes. It changes and pastes nothing.
// The rule that reads these facts is PasteField (Sources/voice-switch/PasteField.swift); tests/macos/PasteField has a row per kind.
// usage: swift axprobe.swift [--front SECONDS] [bundle-id ...]
import AppKit
import ApplicationServices

guard AXIsProcessTrusted() else {
    FileHandle.standardError.write("accessibility permission is missing for this terminal\n".data(using: .utf8)!)
    exit(2)
}
var args = Array(CommandLine.arguments.dropFirst())
var apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
if let i = args.firstIndex(of: "--front") {
    // Why: an app in the background can report a stale focus; this waits so the user can click into the field.
    guard i + 1 < args.count, let wait = Double(args[i + 1]) else { exit(2) }
    Thread.sleep(forTimeInterval: wait)
    apps = [NSWorkspace.shared.frontmostApplication].compactMap { $0 }
    args.removeSubrange(i ... i + 1)
}
func text(_ element: AXUIElement, _ name: String) -> (AXError, String?) {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return (status, value as? String)
}
print("bundle\trole\tsubrole\twritable")
for app in apps {
    guard let id = app.bundleIdentifier, args.isEmpty || args.contains(id) else { continue }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
        print("\(id)\t-\t-\t-")
        continue
    }
    let element = focused as! AXUIElement
    let (roleStatus, role) = text(element, kAXRoleAttribute)
    let (subStatus, subrole) = text(element, kAXSubroleAttribute)
    var settable = DarwinBoolean(false)
    let writable = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    _ = roleStatus
    print("\(id)\t\(role ?? "-")\t\(subrole ?? "(\(subStatus.rawValue))")\t\(writable)")
}
