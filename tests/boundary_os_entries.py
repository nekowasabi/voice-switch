"""Lock the OS and external-process boundary (boundaries 5 and 7): every call site is listed here.

Site = (family, file, enclosing declaration, line). The registry OS_SITES maps "<family> <file>:<declaration>"
to what that declaration launches or reads, so a new call site anywhere else fails until it is listed with a
reason, and an entry whose declaration no longer makes that call fails until it is deleted. The family is part
of the key: a declaration listed for an AX read that starts launching processes fails too.
Swift: Sources/ with boundary_entries' scanner (strings and comments blanked, braces tracked), keyed by the
dotted declaration as boundary_entries keys JSON decodes. C#: the production projects dotnet/VoiceSwitch.Windows
and dotnet/VoiceSwitch.Windows.Core (bin/ and obj/ skipped), keyed by the enclosing type only.
Locked, not merged: the sites stay where they are; this only stops new ones from appearing unannounced.
Not seen: callers of a listed runner (a new caller of a listed function that starts a Process passes),
NSWorkspace reads other than launches (frontmostApplication, icon), Windows APIs reached through .NET
classes rather than P/Invoke (Process.GetProcessesByName, NamedPipe, Registry), and C# test or tool projects.
Top-level code in main.swift has no declaration, so it is keyed as <top level>.
"""

from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import swift_scopes  # the Swift scanner is shared, not copied
from boundary_list import csharp_code

ROOT = Path(__file__).resolve().parents[1]

# Matched on code with strings and comments blanked; calls, not type names.
SWIFT_FAMILIES = {
    "process": r"\bProcess\s*\(|\bProcess\s*\.\s*(?:run|launchedProcess)\b|\bNSTask\b|\bposix_spawnp?\s*\(|\bNSAppleScript\s*\(",
    "coreaudio": r"\bAudio(?:Object|Device|Hardware)(?!(?:PropertyAddress|ID)\s*\()\w*\s*\(",
    "ax": r"\bAX(?:UIElement|IsProcessTrusted|Observer)\w*\s*\(",
    "cgevent": r"\bCGEvent\s*\(|\bCGEvent\s*\.\s*tap\w*|\bCGEventSource\s*(?:\(|\.\s*\w+\s*\()",
    "workspace": r"\bNSWorkspace\s*\.\s*shared\s*\.\s*(?:open|openApplication|launchApplication)\w*\b",
}
CSHARP_FAMILIES = {
    "process": r"\bProcess\s*\.\s*Start\b|\bnew\s+Process(?:StartInfo)?\s*[({]",
    "pinvoke": r"\[\s*(?:DllImport|LibraryImport)\b",
}
CSHARP_PROJECTS = ("VoiceSwitch.Windows", "VoiceSwitch.Windows.Core")

# "<family> <file>:<declaration>" -> what it launches or reads. Swift first, then C#.
OS_SITES = {
    "process Sources/voice-switch/MacApp.swift:openSuperwhisperURL": "/usr/bin/open -g a superwhisper:// URL",
    "ax Sources/voice-switch/MacApp.swift:pasteDictation": "AXIsProcessTrusted before pasting",
    "cgevent Sources/voice-switch/MacApp.swift:pasteDictation": "posts the Cmd+V key events",
    "ax Sources/voice-switch/MacApp.swift:macPasteSafety": "reads the focused element (role, secure field) before a paste",
    "process Sources/voice-switch/MacApp.swift:runProcessCapped": "runs one executable with a time cap (tmux list-clients for sticky mode)",
    "process Sources/voice-switch/MacApp.swift:stickyTmux": "tmux for the sticky pane",
    "ax Sources/voice-switch/MacApp.swift:stickyFocusIs": "reads the focused element to compare it with the sticky target",
    "ax Sources/voice-switch/MacApp.swift:stickyAttribute": "reads attributes of the sticky field and its window",
    "ax Sources/voice-switch/MacApp.swift:focusMuseComposer": "checks that the captured Muse window is focused",
    "cgevent Sources/voice-switch/MacApp.swift:focusMuseComposer": "clicks the center of the captured Muse composer in the target process",
    "ax Sources/voice-switch/MacApp.swift:captureStickyTarget": "reads the focused app and element when the sticky wake word fired",
    "ax Sources/voice-switch/MacApp.swift:deliverSticky": "reads and refocuses the sticky target field",
    "cgevent Sources/voice-switch/MacApp.swift:deliverSticky.postKey": "posts the Cmd+V and Return key events for sticky delivery",
    "process Sources/voice-switch/MacApp.swift:handoff": "/usr/bin/open -g -a superwhisper with the handoff WAV",
    "ax Sources/voice-switch/MacApp.swift:Hotkeys.installTap": "AXIsProcessTrusted before creating the hotkey tap",
    "cgevent Sources/voice-switch/MacApp.swift:Hotkeys.installTap": "CGEvent.tapCreate for the hotkeys",
    "ax Sources/voice-switch/MacApp.swift:Hotkeys.handle": "AXIsProcessTrusted on every tapped event",
    "cgevent Sources/voice-switch/MacApp.swift:Hotkeys.handle": "CGEvent.tapEnable after a timeout",
    "coreaudio Sources/voice-switch/MacApp.swift:audioDeviceID": "reads one AudioDeviceID property",
    "coreaudio Sources/voice-switch/MacApp.swift:audioProperty": "reads one scalar CoreAudio property",
    "coreaudio Sources/voice-switch/MacApp.swift:audioObjectIDs": "reads a CoreAudio object list (devices, processes)",
    "coreaudio Sources/voice-switch/MacApp.swift:InputRoute.steerDefault": "sets the default input device away from an ignored mic",
    "coreaudio Sources/voice-switch/MacApp.swift:Listener.init": "device list and default input listeners",
    "coreaudio Sources/voice-switch/MacApp.swift:Listener.watchSilent": "IOProcs on demoted devices to see when they send again",
    "process Sources/voice-switch/MacApp.swift:Listener.watchStart": "/usr/bin/open -n the app when input start hangs inside CoreAudio",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:VoiceActivitySubscriptions.watch": "voice activity detection state listener",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.startTap": "creates CoreAudio process tap and private aggregate device for playback reference",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.stopTap": "stops and destroys CoreAudio process tap and aggregate device",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.makeTapConverter": "reads stream format of process tap aggregate device",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.defaultOutputDeviceID": "reads system default output device ID",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.deviceUID": "reads output device UID for drift reference",
    "coreaudio Sources/voice-switch/SystemAudioTap.swift:SystemAudioTap.watchDefaultOutputDevice": "listens for default output device changes to recreate tap",
    "coreaudio Sources/voice-switch/MacApp.swift:Listener.setVoiceActivityDetection": "turns voice activity detection on or off",
    "coreaudio Sources/voice-switch/MacApp.swift:micInUse": "reads the CoreAudio process list (Meet holding the mic)",
    "workspace Sources/voice-switch/MacApp.swift:AppDelegate.openConfig": "opens config.json from the menu",
    "workspace Sources/voice-switch/MacApp.swift:AppDelegate.openLog": "opens the log from the menu",
    "cgevent Sources/voice-switch/MacWakeUI.swift:MacInputActivity.idleSeconds": "CGEventSource seconds since the last input event",
    "cgevent Sources/voice-switch/VoiceTarget.swift:MacTargetUI.inputCounts": "reads only input event counts to cancel a target operation after user interaction",
    "ax Sources/voice-switch/VoiceTarget.swift:MacTargetUI.attribute": "reads attributes from the configured window and its descendants",
    "ax Sources/voice-switch/VoiceTarget.swift:MacTargetUI.resolve": "locates the unique writable control owned by the configured app",
    "ax Sources/voice-switch/VoiceTarget.swift:MacTargetUI.focus": "raises the configured window and focuses the field for a send",
    "ax Sources/voice-switch/VoiceTarget.swift:MacTargetUI.focused": "checks the focused window and field before sending",
    "ax Sources/voice-switch/VoiceTarget.swift:MacTargetUI.write": "writes AXValue directly to the verified empty field",
    "cgevent Sources/voice-switch/VoiceTarget.swift:MacTargetUI.press": "posts a single configured Return chord to the verified process",
    "process Sources/voice-switch/Macrowhisper.swift:Macrowhisper.run": "/usr/bin/env macrowhisper CLI",
    "process Sources/voice-switch/Macrowhisper.swift:Macrowhisper.prepare": "/usr/bin/open -g a superwhisper://mode URL",
    "process Sources/voice-switch/PaneRoute.swift:tmuxSocketPath": "tmux display-message for the socket path",
    "process Sources/voice-switch/PaneRoute.swift:fetchPanes": "tmux list-panes",
    "process Sources/voice-switch/PaneRoute.swift:sendKeysToPane": "tmux send-keys into the routed pane",
    "process Sources/voice-switch/Platform.swift:Platform.runCommand": "/bin/sh -c for a configured action command",
    "process Sources/voice-switch/Platform.swift:Platform.urlProcess": "/usr/bin/open for a URL action",
    "process Sources/voice-switch/WhisperGate.swift:WhisperGate.SpeechWorker.startModel": "speech.cpp worker for the word check",
    "process Sources/voice-switch/main.swift:<top level>": "/usr/sbin/screencapture of the HUD in the --hud-labels run",
    "process dotnet/VoiceSwitch.Windows/ChildProcessJob.cs:PowerShellScript": "powershell.exe start info for the recognizer scripts",
    "process dotnet/VoiceSwitch.Windows/ChildProcessJob.cs:ChildProcessJob": "Process.Start of a child tied to the kill-on-close job",
    "pinvoke dotnet/VoiceSwitch.Windows/ChildProcessJob.cs:ChildProcessJob": "kernel32 job objects",
    "pinvoke dotnet/VoiceSwitch.Windows/DictationRuntime.cs:WindowsDictationRuntime": "user32 GetWindowThreadProcessId",
    "pinvoke dotnet/VoiceSwitch.Windows/EchoCancelledCapture.cs:EchoCancelledCapture": "winmm waveInMessage",
    "pinvoke dotnet/VoiceSwitch.Windows/InputActivity.cs:InputActivity": "user32 GetLastInputInfo for the idle time",
    "process dotnet/VoiceSwitch.Windows/Program.cs:CommandRunner": "cmd.exe /c for a wake action command",
    "process dotnet/VoiceSwitch.Windows/SuperwhisperHandoff.cs:RegisteredSuperwhisperHandoff": "Process.Start as the handoff launcher seam",
    "pinvoke dotnet/VoiceSwitch.Windows/SuperwhisperHandoff.cs:RegisteredSuperwhisperHandoff": "kernel32 GetShortPathName",
    "process dotnet/VoiceSwitch.Windows/TmuxPaneRouter.cs:TmuxPaneRouter": "Process.Start as the wsl.exe tmux seam",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/DictationHud.cs:DictationHud": "gdi32 and user32 for the HUD window",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/KeyboardHook.cs:KeyboardHook": "user32 low-level keyboard hook",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/TrayHost.cs:TrayHost": "kernel32 console attach",
    "process dotnet/VoiceSwitch.Windows/Tray/VoiceSwitchTrayContext.cs:VoiceSwitchTrayContext": "shell-opens a file from the tray menu",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/VoiceSwitchTrayContext.cs:VoiceSwitchTrayContext": "shell32 Shell_NotifyIconGetRect",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/WakeLabelHotkey.cs:WakeLabelHotkey": "user32 RegisterHotKey",
    "pinvoke dotnet/VoiceSwitch.Windows/Tray/WindowFocus.cs:WindowFocus": "user32, imm32 and kernel32 for focus, IME and clipboard state",
    "pinvoke dotnet/VoiceSwitch.Windows/WinMmCapture.cs:WinMmCapture": "winmm device count, caps and messages",
    "pinvoke dotnet/VoiceSwitch.Windows/WinMmCapture.cs:WinMmCapture.PInvokeWaveInNative": "winmm waveIn capture",
    "process dotnet/VoiceSwitch.Windows/WordAgreement.cs:WordAgreement.SpeechWorker": "speech.cpp worker for the word check",
}

CSHARP_TOKEN = re.compile(
    r"(?P<type>\b(?:class|struct|record|interface|enum)\s+(?P<tname>\w+))|(?P<open>\{)|(?P<close>\})|(?P<end>;)"
    + "".join(f"|(?P<{f}>{p})" for f, p in CSHARP_FAMILIES.items())
)


def swift_sites(src):
    """Yield (family, enclosing declaration, line) for each OS call in one Swift file."""
    families = "|".join(f"(?P<{f}>{p})" for f, p in SWIFT_FAMILIES.items())
    return [(next(f for f in SWIFT_FAMILIES if m[f]), scope, line) for m, scope, line in swift_scopes.scan(src, families)[1]]


def csharp_sites(src):
    """Yield (family, enclosing type, line) for each process start or P/Invoke declaration in one C# file."""
    code, stack, pending, sites = csharp_code(src), [], None, []
    for m in CSHARP_TOKEN.finditer(code):
        if m["type"]:
            pending = m["tname"]
        elif m["open"]:
            stack.append(pending)
            pending = None
        elif m["close"]:
            if stack:
                stack.pop()
        elif m["end"]:
            pending = None  # a positional record or a field of a type named like one
        elif family := next((f for f in CSHARP_FAMILIES if m[f]), None):
            sites.append((family, ".".join(n for n in stack if n) or "<top level>", code.count("\n", 0, m.start()) + 1))
    return sites


def found_sites(root):
    """{"<family> <file>:<declaration>": "<file>:<first line>"} for the tree under root."""
    found = {}
    scans = [(p, swift_sites) for p in sorted((root / "Sources").rglob("*.swift"))]
    for project in CSHARP_PROJECTS:
        scans += [(p, csharp_sites) for p in sorted((root / "dotnet" / project).rglob("*.cs"))
                  if not {"bin", "obj"} & set(p.relative_to(root / "dotnet" / project).parts[:-1])]
    for path, scan in scans:
        rel = path.relative_to(root).as_posix()
        for family, scope, line in scan(path.read_text(encoding="utf-8")):
            found.setdefault(f"{family} {rel}:{scope}", f"{rel}:{line}")
    return found


def check(root=ROOT, registry=None):
    registry = OS_SITES if registry is None else registry
    found = found_sites(root)
    errors = [f"{where}: {key.split()[0]} call in {key.split(':', 1)[1]}; call it through a listed declaration, or add {key!r} to OS_SITES with what it launches or reads"
              for key, where in found.items() if key not in registry]
    errors += [f"{key}: no longer makes this call; delete it from OS_SITES" for key in registry.keys() - found.keys()]
    if errors:
        for error in errors:
            print(f"FAIL {error}", file=sys.stderr)
        return 1
    print(f"PASS OS boundary entries ({len(registry)} listed declarations)")
    return 0


if __name__ == "__main__":
    raise SystemExit(check())
