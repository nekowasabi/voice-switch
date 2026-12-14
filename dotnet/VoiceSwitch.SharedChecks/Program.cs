using VoiceSwitch.Windows.Core;

var failed = 0;
void Check(string name, bool ok)
{
    Console.WriteLine(ok ? "PASS " + name : "FAIL " + name);
    if (!ok) failed++;
}

var lookup = new Dictionary<string, string>(StringComparer.Ordinal)
{
    ["TOKEN"] = "abcdefghij",
    ["LOCALAPPDATA"] = @"C:\Users\me\AppData\Local",
};
string? Get(string name) => lookup.TryGetValue(name, out var value) ? value : null;

string Redact(string text) => SecretLog.Redact(text, Get, lookup);

var missingDefault = Redact("curl ${API_TOKEN:-s3cret-value}");
Check("missing env default is not logged",
    missingDefault == "curl $API_TOKEN" && !missingDefault.Contains("s3cret-value", StringComparison.Ordinal));

var missingPercent = Redact("echo %PASSWORD%");
Check("missing percent env is the name",
    missingPercent == "echo $PASSWORD" && !missingPercent.Contains("hunter2", StringComparison.Ordinal));

var setSecret = Redact("bearer abcdefghij");
Check("set secret value is the name", setSecret == "bearer $TOKEN");

var ordinary = Redact("heard: 今日は晴れ");
Check("ordinary log is unchanged", ordinary == "heard: 今日は晴れ");

var path = Redact(@"path %LOCALAPPDATA%\voice-switch");
Check("set non-secret percent stays", path == @"path %LOCALAPPDATA%\voice-switch");

var root = RepoRoot();
var swiftLog = File.ReadAllText(Path.Combine(root, "Sources/voice-switch/Config.swift"));
var windowsLog = File.ReadAllText(Path.Combine(root, "dotnet/VoiceSwitch.Windows/Program.cs"));
Check("Mac log redacts", swiftLog.Contains("SecretLog.redact", StringComparison.Ordinal));
Check("Windows log redacts", windowsLog.Contains("SecretLog.Redact", StringComparison.Ordinal));

var name = "VOICE_SWITCH_TEST_SMTP_" + Guid.NewGuid().ToString("N");
Environment.SetEnvironmentVariable(name, null);
try
{
    MailAction.SendAsync(new SmtpSettings("127.0.0.1", "me@example.com", PasswordEnv: name), "a@b.example", "s", "body", CancellationToken.None)
        .GetAwaiter().GetResult();
    Check("missing smtp env throws", false);
}
catch (InvalidOperationException ex)
{
    Check("missing smtp env names the variable only",
        ex.Message.Contains(name, StringComparison.Ordinal) && !ex.Message.Contains("s3cret-value", StringComparison.Ordinal));
}

var hotkeys = new DictationHotkeys();
hotkeys.RequestAction("grokbot");
Check("action hotkey is a start", hotkeys.Take(out var recipient) == DictationCommand.Start);
Check("action hotkey keeps the action name", recipient == "grokbot");
hotkeys.RequestStart();
Check("manual start has no action", hotkeys.Take(out var manual) == DictationCommand.Start && manual is null);
hotkeys.RequestAction("target");
hotkeys.Begin(DictationHotkeys.Load(null), finishOnly: true);
Check("automatic start preserves pending explicit intent", hotkeys.Take(out var target) == DictationCommand.Start && target == "target");
Check("shortcut chord parses", DictationHotkeys.Parse("Control+Shift+F6") == new KeyChord(0x75, KeyMods.Control | KeyMods.Shift));
var macConfig = File.ReadAllText(Path.Combine(root, "Sources/voice-switch/Config.swift"));
var winConfig = File.ReadAllText(Path.Combine(root, "dotnet/VoiceSwitch.Windows.Core/VoiceSwitchConfig.cs"));
Check("Mac action shortcut field", macConfig.Contains("let shortcut: String?", StringComparison.Ordinal) && macConfig.Contains("registerActions", StringComparison.Ordinal) == false);
Check("Mac registers action shortcuts", File.ReadAllText(Path.Combine(root, "Sources/voice-switch/MacWakeUI.swift")).Contains("registerActions", StringComparison.Ordinal)
    && File.ReadAllText(Path.Combine(root, "Sources/voice-switch/MacApp.swift")).Contains("registerActions", StringComparison.Ordinal)
    && File.ReadAllText(Path.Combine(root, "Sources/voice-switch/MacApp.swift")).Contains("action-hotkey", StringComparison.Ordinal));
Check("Windows action shortcut field", winConfig.Contains("string? Shortcut", StringComparison.Ordinal)
    && File.ReadAllText(Path.Combine(root, "dotnet/VoiceSwitch.Windows/DictationRuntime.cs")).Contains("action-hotkey", StringComparison.Ordinal)
    && File.ReadAllText(Path.Combine(root, "dotnet/VoiceSwitch.Windows/Tray/WakeLabelHotkey.cs")).Contains("action hotkey:", StringComparison.Ordinal));

return failed == 0 ? 0 : 1;

static string RepoRoot()
{
    var dir = new DirectoryInfo(AppContext.BaseDirectory);
    while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Makefile")))
    {
        dir = dir.Parent;
    }

    return dir?.FullName ?? throw new InvalidOperationException("repo root not found");
}
