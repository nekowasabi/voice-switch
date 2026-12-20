#!/usr/bin/env swift
import AppKit
import Carbon
import CoreGraphics
if CommandLine.arguments.count >= 2, CommandLine.arguments.last != "doctor" {
    let key = CommandLine.arguments[1]
    let list = TISCreateInputSourceList([kTISPropertyInputSourceID:key] as CFDictionary, false).takeRetainedValue() as! [TISInputSource]
    guard let source = list.first else { exit(2) }
    if CommandLine.arguments.last == "--check" {
        let type = unsafeBitCast(TISGetInputSourceProperty(source,kTISPropertyInputSourceType),to:CFString.self)
        print(type)
        exit(0)
    }
    exit(TISSelectInputSource(source))
}
if CommandLine.arguments.last == "doctor" {
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let id = unsafeBitCast(TISGetInputSourceProperty(source, kTISPropertyInputSourceID), to: CFString.self)
    print("layout", id, "screen", CGPreflightScreenCaptureAccess(), "accessibility", AXIsProcessTrusted())
    // Why: a selected Japanese input method no longer blocks a paste (2026-12-20), so the layout is printed, not required.
    exit(CGPreflightScreenCaptureAccess() && AXIsProcessTrusted() ? 0 : 1)
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String:Any]]
for w in windows {
    guard let pid = w["kCGWindowOwnerPID"] as? Int32, let app = NSRunningApplication(processIdentifier: pid),
          let bundle = app.bundleIdentifier, ["com.apple.TextEdit", "com.superduper.superwhisper", "local.voice-switch"].contains(bundle),
          let id = w["kCGWindowNumber"] as? Int, let rect = w["kCGWindowBounds"] as? [String:Double],
          (rect["Width"] ?? 0) >= 60, (rect["Height"] ?? 0) >= 25 else { continue }
    print(bundle, id, Int(rect["Width"]!), Int(rect["Height"]!))
}
