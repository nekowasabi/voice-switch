using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace VoiceSwitch.Windows.Core;

public sealed record DictationConfig(
    string? RecordingsDir = null,
    int? EndSilenceMs = null,
    double? MaxSeconds = null,
    string[]? ExcludeBundleIDs = null,
    int? StartTimeoutMs = null,
    // Windows twin of excludeBundleIDs: executable names (with or without .exe) whose window in front stops a wake.
    string[]? ExcludeProcessNames = null,
    // Superwhisper mode key or name used for voice-switch dictations; meant to be a mode with auto-paste off.
    string? SuperwhisperMode = null,
    // macOS only. Superwhisper mode that wake-word dictations paste in; Windows decodes it and does not use it.
    string? PasteMode = null,
    NoWakeWordConfig? NoWakeWord = null,
    // Windows only. Second SAPI engine for a stop word after body text. Default false until human voice is measured. macOS ignores it.
    bool DedicatedStopRecognizer = false,
    // Cancel what the speakers play before the VAD so playback never starts a recording. Absent means on; false keeps the raw input.
    bool? EchoCancellation = null,
    string? JournalDir = null,
    string? JournalTaskFile = null,
    string[]? PreserveTranscriptModeNames = null,
    // {"before": "after"}, or [{"before": ["one", "two"], "after": "x"}] when several spoken forms share a spelling.
    [property: JsonConverter(typeof(TranscriptReplacementsConverter))]
    IReadOnlyDictionary<string, string>? TranscriptReplacements = null,
    // macOS only. Drops the punctuation around brackets in pasted text; Windows decodes it and does not use it.
    bool? TrimBracketPunctuation = null,
    // macOS only. The same around other symbols; Windows decodes it and does not use it.
    bool? TrimSymbolPunctuation = null,
    // macOS only. Finds spoken names of symbols by reading in pasted text; Windows decodes it and does not use it.
    bool? SpokenSymbols = null);

/// <summary>Reads both ways to write transcriptReplacements, as macOS does. A spoken form listed twice keeps its last entry.</summary>
public sealed class TranscriptReplacementsConverter : JsonConverter<IReadOnlyDictionary<string, string>>
{
    public override IReadOnlyDictionary<string, string>? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartArray)
        {
            return JsonSerializer.Deserialize<Dictionary<string, string>>(ref reader, options);
        }

        using var list = JsonDocument.ParseValue(ref reader);
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var entry in list.RootElement.EnumerateArray())
        {
            if (entry.ValueKind != JsonValueKind.Object
                || !entry.TryGetProperty("before", out var before)
                || !entry.TryGetProperty("after", out var after) || after.ValueKind != JsonValueKind.String)
            {
                throw Invalid();
            }

            JsonElement[] forms = before.ValueKind == JsonValueKind.Array ? [.. before.EnumerateArray()] : [before];
            foreach (var form in forms)
            {
                map[form.ValueKind == JsonValueKind.String ? form.GetString()! : throw Invalid()] = after.GetString()!;
            }
        }

        return map;

        static JsonException Invalid() =>
            new("dictation.transcriptReplacements entries need \"before\" (a string or strings) and \"after\" (a string).");
    }

    public override void Write(Utf8JsonWriter writer, IReadOnlyDictionary<string, string> value, JsonSerializerOptions options) =>
        JsonSerializer.Serialize(writer, new Dictionary<string, string>(value), options);
}

/// <summary>Load-time guardrails for timing fields that are easy to mistype 10x. No clamp — warn only.</summary>
public static class DictationTimingGuard
{
    // example.windows.json uses 2400; values above 10s are almost always a typo (e.g. 24000).
    public static bool ShouldWarnHighEndSilence(int? ms) => ms is > 10000;

    // example.windows.json uses 3000; values above 15s are almost always a typo (e.g. 30000).
    public static bool ShouldWarnHighStartTimeout(int? ms) => ms is > 15000;
}

public enum NoiseReductionMode
{
    Off,
    ConservativeWiener
}

public sealed record NoiseReductionOptions(
    NoiseReductionMode Mode = NoiseReductionMode.Off,
    double MaxAttenuationDb = 6);

public sealed record VoiceSwitchConfig(
    string[] WakeWords,
    string? Locale,
    string Command,
    double? MaxSeconds = null,
    int? HangoverMs = null,
    int? PrerollMs = null,
    int? MinSpeechMs = null,
    // Mac earlyWakeMs: recognize the still-open utterance before the hangover closes it. Null keeps it off,
    // except the gap probes, which still run when windows.actions is set.
    int? EarlyWakeMs = null,
    float? VadRatio = null,
    float? VadMinRMS = null,
    bool? WhisperMode = null,
    string[]? SkipWhileMicInUseBy = null,
    string[]? StopWords = null,
    string? StopCommand = null,
    DictationConfig? Dictation = null,
    // Parsed for cross-platform config compatibility; Windows does not run macrowhisper (macOS-only CLI hooks).
    System.Text.Json.JsonElement? Macrowhisper = null,
    NoiseReductionOptions? NoiseReduction = null,
    string? SpeakerEnrollment = null,
    double? SpeakerThreshold = null,
    // Global key that toggles pause/resume, in DictationHotkeys.Parse names ("Control+Shift+F7"). Null registers none.
    string? PauseShortcut = null,
    // Mac pauseDuringMeet: the tray stops listening while chrome / msedge holds the mic. Read once at launch; null is off.
    bool? PauseDuringMeet = null,
    // Twin of Mac `macOS`: Windows-only settings.
    WindowsActions? Windows = null)
{
    // Parallel to WakeWords by index. The Windows runtime fills it from MS-IME; config files never carry it.
    [JsonIgnore]
    public string?[]? WakeReadings { get; init; }

    public WakeWord[] Wakes() => WakeWord.All(WakeWords, WakeReadings);

    public string EffectiveLocale => string.IsNullOrWhiteSpace(Locale) ? "ja-JP" : Locale.Replace('_', '-');

    public RecognitionKey RecognitionKey() =>
        new(EffectiveLocale, Signature(WakeWords), Signature(StopWords ?? []));

    public IEnumerable<string> UnsupportedWarnings()
    {
        if (Dictation?.ExcludeBundleIDs is { Length: > 0 })
        {
            yield return "dictation.excludeBundleIDs is macOS bundle-id based and ignored on Windows; list executable names in dictation.excludeProcessNames instead.";
        }

        if ((StopWords ?? []).Length > 0 && string.IsNullOrWhiteSpace(StopCommand))
        {
            yield return "stopCommand is empty; Windows command-mode stop words are disabled. Configure a custom idempotent stop command only if it is safe to run while idle.";
        }

        if (!string.IsNullOrWhiteSpace(StopCommand)
            && string.Equals(StopCommand.Trim(), PlatformDefaults.SuperwhisperToggle, StringComparison.OrdinalIgnoreCase))
        {
            yield return "stopCommand uses the Superwhisper record toggle from older Windows samples; Windows suppresses it because it can start recording while idle. Use a custom idempotent stop command instead.";
        }
    }

    private static string Signature(IEnumerable<string> words) =>
        string.Join('\u001f', words.Select(TextMatching.Normalize).Order());
}

public sealed record WakeWord(string Text, string Reading)
{
    // Without a computed reading the built-in table fills in the example vocabulary, so a surface-only
    // caller still compares readings. An explicit non-empty reading still wins, and unknown words stand in.
    public static WakeWord From(string word, string? reading = null) =>
        new(TextMatching.Normalize(word), TextMatching.NormalizeReading(string.IsNullOrEmpty(reading) ? WakeReadingFallback.For(TextMatching.Normalize(word)) ?? word : reading));

    public static WakeWord[] All(string[] words, string?[]? readings) =>
        words.Select((word, i) => From(word, readings is { } r && i < r.Length ? r[i] : null)).ToArray();
}

public sealed record WindowsActions(WakeAction[]? Actions = null);

/// <summary>A wake phrase whose dictation goes to its own URL or configured window.</summary>
public sealed record WakeAction(string Name, string[] WakeWords, string? Url = null, string? SuperwhisperMode = null, string? InputParam = null, string? TokenEnv = null, string? Icon = null, IReadOnlyDictionary<string, string>? Fields = null, string? Shortcut = null, VoiceTarget? Target = null)
{
    [JsonIgnore]
    public string?[]? WakeReadings { get; init; }

    public WakeWord[] Wakes() => WakeWord.All(WakeWords, WakeReadings);

    // Mac WakeAction.openArguments: every `input` item is replaced by one percent-encoded item; other items stay as written.
    public string InputUrl(string input)
    {
        if (Url is null) throw new InvalidOperationException("This action has no URL.");
        var param = InputParam ?? "input";
        var text = GrokBotPrompt.IsPrompt(Url) ? GrokBotPrompt.Fit(input).Fitted : input;
        var hash = Url.IndexOf('#');
        var head = hash < 0 ? Url : Url[..hash];
        var fragment = hash < 0 ? "" : Url[hash..];
        var question = head.IndexOf('?');
        var query = question < 0 ? "" : head[(question + 1)..];
        var items = query.Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Where(item => item.Split('=', 2)[0] != param)
            .Append(param + "=" + EncodeUnreserved(text));
        return (question < 0 ? head : head[..question]) + "?" + string.Join('&', items) + fragment;
    }

    private static string EncodeUnreserved(string value)
    {
        var builder = new StringBuilder();
        foreach (var b in Encoding.UTF8.GetBytes(value))
        {
            if (char.IsAsciiLetterOrDigit((char)b) || b is (byte)'-' or (byte)'.' or (byte)'_' or (byte)'~')
            {
                builder.Append((char)b);
            }
            else
            {
                builder.Append('%').Append(b.ToString("X2", CultureInfo.InvariantCulture));
            }
        }

        return builder.ToString();
    }
}

public sealed record RecognitionKey(string Locale, string WakeWords, string StopWords);

public static class ConfigLoader
{
    private static readonly JsonSerializerOptions Options = new()
    {
        // Why: TrayHost checks keys before the first Deserialize would supply a resolver.
        TypeInfoResolver = new DefaultJsonTypeInfoResolver(),
        PropertyNameCaseInsensitive = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
        Converters = { new JsonStringEnumConverter(allowIntegerValues: false) }
    };

    public static VoiceSwitchConfig Load(string path)
    {
        using var stream = File.OpenRead(path);
        VoiceSwitchConfig config;
        try
        {
            config = JsonSerializer.Deserialize<VoiceSwitchConfig>(stream, Options)
                ?? throw new InvalidDataException($"Config is empty: {path}");
        }
        catch (JsonException ex)
        {
            throw new InvalidDataException($"Config JSON is invalid: {ex.Message}", ex);
        }

        config = WithDefaultStopWords(config);
        Validate(config);
        return config;
    }

    // Per-locale defaults, used only when stopWords is absent. An explicit value (even []) is never replaced.
    private static readonly Dictionary<string, string[]> DefaultStopWords = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ja-JP"] = ["入力ストップ"],
        ["en-US"] = ["stop dictation"],
    };

    public static VoiceSwitchConfig WithDefaultStopWords(VoiceSwitchConfig config) =>
        config.StopWords is null && DefaultStopWords.TryGetValue(config.EffectiveLocale, out var words)
            ? config with { StopWords = [.. words] }
            : config;

    // Key paths in the file that no config record reads (a typo, a removed setting). The file is walked against the
    // serializer's own contract for VoiceSwitchConfig, so the known keys are the records' properties, matched the way
    // Load matches them. `ignored` holds dotted paths, without array indexes, that macOS reads and this port
    // intentionally does not; their values are not looked into. macOS reads names in their exact case, so each matches
    // key by key, ordinally, never as joined text: a literal key "microphones[1]" or "dictation.triage" is not one.
    public static IReadOnlyList<string> UnknownKeys(string path, IReadOnlySet<string> ignored)
    {
        var ignoredKeys = ignored.Select(dotted => dotted.Split('.')).ToArray();
        using var document = JsonDocument.Parse(File.ReadAllText(path), new JsonDocumentOptions
        {
            CommentHandling = Options.ReadCommentHandling,
            AllowTrailingCommas = Options.AllowTrailingCommas,
        });
        var unknown = new List<string>();
        Walk(document.RootElement, Options.GetTypeInfo(typeof(VoiceSwitchConfig)), "", []);
        return unknown;

        // `keys` is the object keys on the way to `json`, array indexes left out; `at` is the same path for display.
        void Walk(JsonElement json, JsonTypeInfo type, string at, string[] keys)
        {
            if (type.Kind == JsonTypeInfoKind.Object && json.ValueKind == JsonValueKind.Object)
            {
                foreach (var member in json.EnumerateObject())
                {
                    // A key holding ".", "[" or "]" is quoted so the path does not read as the nested one it spells.
                    var name = member.Name.IndexOfAny(['.', '[', ']']) >= 0 ? $"\"{member.Name}\"" : member.Name;
                    var key = at.Length == 0 ? name : $"{at}.{name}";
                    string[] memberKeys = [.. keys, member.Name];
                    // Set is null for a get-only member (EffectiveLocale, NoWakeWordConfig.Enabled): written, never read.
                    var property = type.Properties.FirstOrDefault(p => p.Set is not null && string.Equals(p.Name, member.Name, StringComparison.OrdinalIgnoreCase));
                    if (property is not null)
                    {
                        Walk(member.Value, Options.GetTypeInfo(property.PropertyType), key, memberKeys);
                    }
                    // Why: JsonDocument keeps a key written twice; report its path once.
                    else if (!ignoredKeys.Any(ignoredPath => ignoredPath.SequenceEqual(memberKeys, StringComparer.Ordinal)) && !unknown.Contains(key))
                    {
                        unknown.Add(key);
                    }
                }
            }
            else if (type.Kind == JsonTypeInfoKind.Enumerable && json.ValueKind == JsonValueKind.Array && ElementOf(type.Type) is { } element)
            {
                var index = 0;
                foreach (var item in json.EnumerateArray())
                {
                    Walk(item, Options.GetTypeInfo(element), $"{at}[{index++}]", keys);
                }
            }
        }

        // JsonTypeInfo.ElementType is .NET 9; on .NET 8 the element comes from the array or IEnumerable<T> itself.
        static Type? ElementOf(Type type) => type.IsArray
            ? type.GetElementType()
            : type.GetInterfaces().Append(type)
                .FirstOrDefault(i => i.IsGenericType && i.GetGenericTypeDefinition() == typeof(IEnumerable<>))?.GetGenericArguments()[0];
    }

    public static string ToJsonArray(IEnumerable<string> values) =>
        JsonSerializer.Serialize(values.ToArray(), Options);

    private static void Validate(VoiceSwitchConfig config)
    {
        if (config.WakeWords is null || config.WakeWords.Length == 0)
        {
            throw new InvalidDataException("wakeWords must contain at least one word.");
        }

        for (var i = 0; i < config.WakeWords.Length; i++)
        {
            if (string.IsNullOrWhiteSpace(config.WakeWords[i]) || TextMatching.Normalize(config.WakeWords[i]).Length == 0)
            {
                throw new InvalidDataException($"wakeWords[{i}] must contain at least one word character.");
            }
        }

        if (config.Dictation?.PreserveTranscriptModeNames?.Any(name => name is null) == true)
            throw new InvalidDataException("dictation.preserveTranscriptModeNames must contain only strings.");

        if (config.StopWords is not null)
        {
            for (var i = 0; i < config.StopWords.Length; i++)
            {
                if (string.IsNullOrWhiteSpace(config.StopWords[i]) || TextMatching.Normalize(config.StopWords[i]).Length == 0)
                {
                    throw new InvalidDataException($"stopWords[{i}] must contain at least one word character.");
                }
            }
        }

        if (string.IsNullOrWhiteSpace(config.Command))
        {
            throw new InvalidDataException("command must not be empty.");
        }

        var actions = config.Windows?.Actions ?? [];
        for (var i = 0; i < actions.Length; i++)
        {
            var field = $"windows.actions[{i}]";
            if (actions[i] is not { } action || string.IsNullOrWhiteSpace(action.Name))
            {
                throw new InvalidDataException($"{field}.name must not be empty.");
            }

            if (action.WakeWords is not { Length: > 0 } || action.WakeWords.Any(word => string.IsNullOrWhiteSpace(word) || TextMatching.Normalize(word).Length == 0))
            {
                throw new InvalidDataException($"{field}.wakeWords must contain at least one word, each with a word character.");
            }

            if (action.InputParam is not null && !IsValidInputParam(action.InputParam))
            {
                throw new InvalidDataException($"{field}.inputParam must be a non-empty RFC 3986 unreserved query name (A-Z a-z 0-9 - . _ ~).");
            }

            if (action.Target is { } target)
            {
                if (action.Url is not null || action.TokenEnv is not null || action.Fields is not null
                    || action.InputParam is not null || action.SuperwhisperMode is not null)
                    throw new InvalidDataException($"{field}.target uses local recognition and cannot have URL or Superwhisper options.");
                target.Validate(field);
                continue;
            }

            if (action.Url is null || !IsActionUrl(action.Url))
            {
                throw new InvalidDataException($"{field}.url must be an absolute application URL (for example superwhisper://record); encode spaces as %20, use valid percent escapes, and do not use file/data/javascript URLs.");
            }

            if (action.TokenEnv is { } tokenEnv && (string.IsNullOrWhiteSpace(tokenEnv) || !PostAction.IsHttps(action.Url)))
            {
                throw new InvalidDataException($"{field}.tokenEnv needs an https:// url and a non-empty environment variable name.");
            }

            if (action.TokenEnv is not null && action.InputParam is not null)
            {
                throw new InvalidDataException($"{field}.inputParam does not apply to a tokenEnv action; name the multipart fields in fields instead.");
            }

            if (action.Fields is { } fields)
            {
                if (action.TokenEnv is null)
                {
                    throw new InvalidDataException($"{field}.fields needs tokenEnv; only a POST action sends multipart fields.");
                }

                // A quote or line break in a name would end the Content-Disposition header early.
                if (fields.Any(pair => string.IsNullOrEmpty(pair.Key) || pair.Key.IndexOfAny(['"', '\r', '\n']) >= 0 || pair.Value is null))
                {
                    throw new InvalidDataException($"{field}.fields must not have an empty field name, a name with a quote or line break, or a null value.");
                }
            }
        }

        foreach (var action in actions.Where(item => item.Target is not null))
        {
            var others = actions.Where(item => item != action);
            var shortcut = action.Shortcut is { } key ? DictationHotkeys.Parse(key) : null;
            var reserved = config.WakeWords.Concat(config.StopWords ?? []).Concat(others.SelectMany(item => item.WakeWords));
            if (action.Shortcut is not null && (shortcut is null || config.PauseShortcut is { } pause && DictationHotkeys.Parse(pause) == shortcut)
                || others.Any(item => item.Name == action.Name || shortcut is not null && item.Shortcut is { } other && DictationHotkeys.Parse(other) == shortcut)
                || action.WakeWords.Select(TextMatching.Normalize).Intersect(reserved.Select(TextMatching.Normalize)).Any())
                throw new InvalidDataException("windows.actions with a target need a unique name, wake words and shortcut.");
        }

        if (config.Dictation?.NoWakeWord is { } noWake && (noWake.FollowupMs is < 1000 or > 30000))
            throw new InvalidDataException("dictation.noWakeWord requires followupMs 1000..30000.");

        if (config.NoiseReduction is { MaxAttenuationDb: < 0 or > 6 })
        {
            throw new InvalidDataException("noiseReduction.maxAttenuationDb must be between 0 and 6.");
        }

        if (!string.IsNullOrWhiteSpace(config.Locale))
        {
            var known = CultureInfo.GetCultures(CultureTypes.NeutralCultures | CultureTypes.SpecificCultures)
                .Any(culture => string.Equals(culture.Name, config.EffectiveLocale, StringComparison.OrdinalIgnoreCase));
            if (!known)
            {
                throw new InvalidDataException($"locale is not valid: {config.Locale}");
            }
        }
    }

    // Mac ActionURL. The explicit RFC 3986 character set stands in for Swift URLComponents' strict parse, which .NET Uri
    // lacks; it also keeps the URL free of anything a command line would need to quote.
    private static bool IsValidInputParam(string value) =>
        value.Length > 0 && value.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '.' or '_' or '~');

    private static bool IsActionUrl(string? raw)
    {
        const string allowed = "-._~:/?#[]@!$&'()*+,;=%";
        if (string.IsNullOrEmpty(raw) || !raw.All(c => char.IsAsciiLetterOrDigit(c) || allowed.Contains(c)))
        {
            return false;
        }

        var colon = raw.IndexOf(':');
        if (colon < 0)
        {
            return false;
        }

        var scheme = raw[..colon];
        var destination = raw[(colon + 1)..];
        if (!Regex.IsMatch(scheme, "^[A-Za-z][A-Za-z0-9+.-]*$")
            || scheme.ToLowerInvariant() is "file" or "data" or "javascript"
            || destination.Length == 0
            || destination == "//")
        {
            return false;
        }

        for (var i = 0; i < raw.Length; i++)
        {
            if (raw[i] == '%' && !(i + 2 < raw.Length && char.IsAsciiHexDigit(raw[i + 1]) && char.IsAsciiHexDigit(raw[i + 2])))
            {
                return false;
            }
        }

        return Uri.TryCreate(raw, UriKind.Absolute, out _);
    }
}
