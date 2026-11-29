using System.Text.Json;
using System.Text.Json.Nodes;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

// Unknown keys in config.json on Windows: launch logs one warning per key path and still loads; --check exits
// non-zero with a message naming the path. Known keys come from the config records, so these tests name no key list.
public static class UnknownConfigKeyTests
{
    // Every committed example Windows loads has no unknown key; the Windows examples must load.
    public static bool ExamplesHaveNoUnknownKeys()
    {
        var ok = true;
        foreach (var path in Directory.GetFiles(Root(), "config.example*.json").Order(StringComparer.Ordinal))
        {
            var name = Path.GetFileName(path);
            if (!Loads(path))
            {
                ok &= Report(!name.Contains(".windows", StringComparison.Ordinal), $"{name} loads on Windows");
                continue;
            }

            ok &= Report(Warnings(path).Count == 0, $"{name} logs no unknown key at launch: {string.Join(" | ", Warnings(path))}");
            ok &= Report(UnknownConfigKeys.In(path).Count == 0, $"{name} passes the --check key gate");
        }

        return ok;
    }

    // One typo key: launch loads and warns once naming its path; --check exits non-zero naming it.
    public static bool TypoWarnsAtLaunchAndFailsCheck()
    {
        var config = Example();
        // Misspelled, not only miscased: Load matches names case-insensitively, so endSilenceMS is endSilenceMs here.
        Set(config, "dictation.endSilenseMs", 1200);
        var path = Write(config);
        var warnings = Warnings(path);
        var (code, output) = RunCheck(path);
        return Report(Loads(path), "a config with a typo key still loads at launch")
            & Report(warnings is [var only] && only.Contains("unknown key dictation.endSilenseMs", StringComparison.Ordinal),
                $"launch logs exactly one warning naming dictation.endSilenseMs: {string.Join(" | ", warnings)}")
            & Report(code != 0 && output.Contains("dictation.endSilenseMs", StringComparison.Ordinal),
                $"--check exits non-zero naming dictation.endSilenseMs (exit {code}): {output}");
    }

    // A typo inside an array element is named with its index.
    public static bool NestedTypoIsNamedWithItsIndex()
    {
        var config = Example();
        config["windows"] = new JsonObject
        {
            ["actions"] = new JsonArray(new JsonObject
            {
                ["name"] = "progress",
                ["wakeWords"] = new JsonArray("progress"),
                ["url"] = "alter://action/x",
                ["urll"] = "x",
            }),
        };
        var keys = UnknownConfigKeys.In(Write(config));
        return Report(keys is ["windows.actions[0].urll"], $"unknown keys are [windows.actions[0].urll]: [{string.Join(", ", keys)}]");
    }

    // Members the records only compute (get-only) or never read ([JsonIgnore]) are not settings, so they are unknown.
    public static bool ComputedMembersAreUnknown()
    {
        var config = Example();
        config["effectiveLocale"] = "ja-JP";
        config["wakeReadings"] = new JsonArray("おんせいにゅうりょく");
        Set(config, "dictation.noWakeWord.enabled", true);
        config["windows"] = new JsonObject
        {
            ["actions"] = new JsonArray(new JsonObject
            {
                ["name"] = "progress",
                ["wakeWords"] = new JsonArray("progress"),
                ["url"] = "alter://action/x",
                ["wakeReadings"] = new JsonArray("ぷろぐれす"),
            }),
        };
        var keys = UnknownConfigKeys.In(Write(config)).Order(StringComparer.Ordinal).ToArray();
        string[] expected = ["dictation.noWakeWord.enabled", "effectiveLocale", "wakeReadings", "windows.actions[0].wakeReadings"];
        return Report(keys.SequenceEqual(expected), $"unknown keys are [{string.Join(", ", expected)}]: [{string.Join(", ", keys)}]");
    }

    // Keys the macOS app reads and Windows intentionally does not (platform_parity.json gaps for windows, and the
    // macOS twin of windows) never warn.
    public static bool MacOnlyKeysDoNotWarn()
    {
        var config = Example();
        var gaps = JsonDocument.Parse(File.ReadAllText(Path.Combine(Root(), "tests", "parity", "contracts", "platform_parity.json")))
            .RootElement.GetProperty("allowed_config_field_gaps").EnumerateArray()
            .Where(gap => gap.GetProperty("platform").GetString() == "windows")
            .Select(gap => gap.GetProperty("key").GetString() ?? "")
            .ToArray();
        foreach (var key in gaps)
        {
            Set(config, key, null);
        }

        config["macOS"] = new JsonObject { ["actions"] = new JsonArray(), ["stickyTarget"] = true };
        var path = Write(config);
        return Report(gaps.Length > 0, "platform_parity.json lists keys Windows ignores")
            & Report(Warnings(path).Count == 0, $"macOS-only keys {string.Join(", ", gaps)} and macOS log no warning: {string.Join(" | ", Warnings(path))}");
    }

    // A literal key holding "." or "[n]" is not the setting it spells, nor a macOS-only key it collides with.
    public static bool LiteralDottedKeysAreNamed()
    {
        var config = Example();
        string[] literals = ["dictation.endSilenceMs", "dictation.triage", "microphones[123]", "macOS.actions[0].url"];
        foreach (var literal in literals)
        {
            config[literal] = null;
        }

        var keys = UnknownConfigKeys.In(Write(config));
        var ok = Report(keys.Count == literals.Length, $"{literals.Length} unknown keys: [{string.Join(", ", keys)}]");
        foreach (var literal in literals)
        {
            ok &= Report(keys.Any(key => key.Contains(literal, StringComparison.Ordinal)), $"{literal} is named: [{string.Join(", ", keys)}]");
        }

        return ok;
    }

    // macOS reads its keys with their exact case, so only that spelling is excused on Windows.
    public static bool MacOnlyKeysFollowTheMacCase()
    {
        var config = Example();
        config["macos"] = new JsonObject { ["stickyTarget"] = true };
        config["Microphones"] = null;
        config["macOS"] = new JsonObject { ["stickyTarget"] = true };
        var keys = UnknownConfigKeys.In(Write(config)).Order(StringComparer.Ordinal).ToArray();
        return Report(keys is ["Microphones", "macos"], $"unknown keys are [Microphones, macos]: [{string.Join(", ", keys)}]");
    }

    // A key written twice is reported once, at launch and by --check.
    public static bool DuplicateKeyIsReportedOnce()
    {
        var json = Example().ToJsonString();
        var path = Path.Combine(Path.GetTempPath(), $"voice-switch-unknown-keys-{Guid.NewGuid():N}.json");
        File.WriteAllText(path, "{\"typo\":1,\"typo\":2," + json[1..]);
        var keys = UnknownConfigKeys.In(path);
        var warnings = Warnings(path);
        return Report(keys is ["typo"], $"unknown keys are [typo]: [{string.Join(", ", keys)}]")
            & Report(warnings.Count == 1, $"launch warns once: {string.Join(" | ", warnings)}");
    }

    // Program.Run without --check logs the warning before it starts: --input-wav with no dictation section stops right
    // after it, so nothing listens or launches. The tray's own call (TrayHost) needs a Windows desktop and is not run here.
    public static bool LaunchLogsTheWarning()
    {
        var config = Example();
        config.Remove("dictation");
        config["typoKey"] = 1;
        var configPath = Write(config);
        var previousOut = Console.Out;
        var previousError = Console.Error;
        using var output = new StringWriter();
        Console.SetOut(output);
        Console.SetError(output);
        int code;
        try
        {
            code = VoiceSwitch.Windows.Program.Run(["--input-wav", Path.Combine(Path.GetTempPath(), "voice-switch-unknown-keys-absent.wav"), "--config", configPath]);
        }
        finally
        {
            Console.SetOut(previousOut);
            Console.SetError(previousError);
        }

        var text = output.ToString();
        return Report(text.Contains("config warning: unknown key typoKey", StringComparison.Ordinal),
            $"launch logs the unknown key typoKey (exit {code}): {text}");
    }

    private static List<string> Warnings(string path)
    {
        var lines = new List<string>();
        UnknownConfigKeys.Warn(path, lines.Add);
        return lines;
    }

    private static (int Code, string Output) RunCheck(string configPath)
    {
        var previousOut = Console.Out;
        var previousError = Console.Error;
        using var output = new StringWriter();
        Console.SetOut(output);
        Console.SetError(output);
        try
        {
            var code = VoiceSwitch.Windows.Program.Run(["--check", Path.Combine(Path.GetTempPath(), "voice-switch-unknown-keys-absent.wav"), "--config", configPath]);
            return (code, output.ToString());
        }
        finally
        {
            Console.SetOut(previousOut);
            Console.SetError(previousError);
        }
    }

    private static bool Loads(string path)
    {
        try
        {
            ConfigLoader.Load(path);
            return true;
        }
        catch (InvalidDataException)
        {
            return false;
        }
    }

    private static JsonObject Example() =>
        JsonNode.Parse(File.ReadAllText(Path.Combine(Root(), "config.example.windows.json")), documentOptions: new JsonDocumentOptions
        {
            CommentHandling = JsonCommentHandling.Skip,
        })!.AsObject();

    private static void Set(JsonObject config, string dotted, JsonNode? value)
    {
        var parts = dotted.Split('.');
        var at = config;
        foreach (var part in parts[..^1])
        {
            if (at[part] is not JsonObject next)
            {
                next = new JsonObject();
                at[part] = next;
            }

            at = next;
        }

        at[parts[^1]] = value;
    }

    private static string Write(JsonObject config)
    {
        var path = Path.Combine(Path.GetTempPath(), $"voice-switch-unknown-keys-{Guid.NewGuid():N}.json");
        File.WriteAllText(path, config.ToJsonString());
        return path;
    }

    private static string Root()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "config.example.windows.json")))
        {
            dir = dir.Parent;
        }

        return dir?.FullName ?? throw new FileNotFoundException($"config.example.windows.json above {AppContext.BaseDirectory}");
    }

    private static bool Report(bool ok, string what)
    {
        if (!ok)
        {
            Console.WriteLine($"  FAIL {what}");
        }

        return ok;
    }
}
