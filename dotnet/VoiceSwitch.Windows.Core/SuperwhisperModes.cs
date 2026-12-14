using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace VoiceSwitch.Windows.Core;

public enum DictationDelivery
{
    Pane,
    Paste,
    Superwhisper
}

// How the pane router disposed of a dictation. SkippedNoBody is not "unrouted":
// a pane was chosen but had no extractable body, so paste must not fall back to the full text.
// SendFailed: pane and body were known but send-keys failed; Superwhisper's auto-paste delivers the full text.
public enum RouteDisposition
{
    Sent,
    SkippedNoBody,
    SendFailed,
    NotRouted
}

// What the router did.
public readonly record struct RouteResult(RouteDisposition Disposition)
{
    public static RouteResult Sent => new(RouteDisposition.Sent);
    public static RouteResult SkippedNoBody => new(RouteDisposition.SkippedNoBody);
    public static RouteResult NotRouted => new(RouteDisposition.NotRouted);
    public static RouteResult SendFailed => new(RouteDisposition.SendFailed);
}

public enum SuperwhisperRun
{
    Unjudged,
    HeardNothing,
    Transcribed,
    Polished
}

// One superwhisper run as its meta.json shows it. Superwhisper first writes a placeholder with duration and
// processingTime 0 and an empty result; only a filled duration says it has judged the audio.
public static class SuperwhisperRuns
{
    // Why: a size or similarity threshold misses one changed digit. Keep decimal points and signs significant.
    public static bool ChangedTranscript(string original, string polished, IReadOnlyDictionary<string, string>? replacements)
    {
        static string Content(string text)
        {
            // Why: joining 十、五 changes the number, but a kanji numeral can also belong to an approved name.
            static bool IsNumber(char c) => char.IsNumber(c) || "零一二三四五六七八九十百千万億兆京壱弐参拾".Contains(c);
            var result = new StringBuilder();
            foreach (var part in text.Split(['、', '。'], StringSplitOptions.RemoveEmptyEntries))
            {
                if (result.Length > 0 && IsNumber(result[^1]) && IsNumber(part[0])) result.Append('、');
                result.Append(part);
            }
            return result.ToString().Trim();
        }
        static IEnumerable<string> NumericParts(string text) =>
            Regex.Matches(text, @"[\d+\-−.％%＋－．]+").Select(match => match.Value);
        var before = Content(original);
        var after = Content(polished);
        if (before.Length == 0) return false;
        if (!NumericParts(original).SequenceEqual(NumericParts(polished))) return true;
        if (before == after) return false;
        var rules = replacements?.Where(pair => !string.IsNullOrWhiteSpace(pair.Key) && !string.IsNullOrWhiteSpace(pair.Value))
            .OrderByDescending(pair => pair.Key.Length).ToLookup(pair => pair.Key[0]);

        // Consume each match once. Replacing in an intermediate string would allow chained rewrites.
        bool Matches(string source)
        {
            var i = 0;
            var j = 0;
            while (i < source.Length && j < after.Length)
            {
                if (rules?[source[i]].FirstOrDefault(pair => source.AsSpan(i).StartsWith(pair.Key, StringComparison.Ordinal)
                    && after.AsSpan(j).StartsWith(pair.Value, StringComparison.Ordinal)) is { Key: not null } rule)
                {
                    i += rule.Key.Length;
                    j += rule.Value.Length;
                }
                else if (source[i++] != after[j++]) return false;
            }
            return i == source.Length && j == after.Length;
        }
        if (Matches(before)) return false;
        foreach (var filler in new[] { "えーと", "ええと" })
            if (before.StartsWith(filler, StringComparison.Ordinal)) return !Matches(before[filler.Length..].TrimStart());
        return true;
    }

    public static SuperwhisperRun Classify(JsonElement meta)
    {
        var judged = (meta.TryGetProperty("duration", out var time) || meta.TryGetProperty("processingTime", out time))
            && time.ValueKind == JsonValueKind.Number && time.GetDouble() > 0;
        var result = Text(meta, "result");
        if (!judged) return SuperwhisperRun.Unjudged;
        if (Text(meta, "llmResult").Length > 0 || (meta.TryGetProperty("languageModelProcessingTime", out _) && result.Length > 0))
            return SuperwhisperRun.Polished;
        return result.Length == 0 ? SuperwhisperRun.HeardNothing : SuperwhisperRun.Transcribed;
    }

    // Still able to paste: unjudged, or transcribed by a mode that has a language model still to run.
    public static bool InFlight(JsonElement meta) => Classify(meta) switch
    {
        SuperwhisperRun.Unjudged => true,
        SuperwhisperRun.Transcribed => meta.TryGetProperty("languageModelKey", out _),
        _ => false
    };

    public static string Text(JsonElement meta, string name) =>
        meta.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";
}

// Superwhisper keeps one modes\<file>.json per mode ({"key", "name", ...}) and the current one in preferences.json "activeMode".
public static class SuperwhisperModes
{
    // A key match anywhere wins over a name match, so a mode named like another mode's key cannot shadow it.
    public static string? ResolveKey(string wanted, IEnumerable<string> modeJsons)
    {
        var modes = modeJsons.Select(json => (Key: Field(json, "key"), Name: Field(json, "name")))
            .Where(mode => mode.Key is not null)
            .ToList();
        return modes.FirstOrDefault(mode => string.Equals(mode.Key, wanted, StringComparison.OrdinalIgnoreCase)).Key
            ?? modes.FirstOrDefault(mode => string.Equals(mode.Name, wanted, StringComparison.OrdinalIgnoreCase)).Key;
    }

    public static bool HasAutoPasteDisabled(string? wanted, IEnumerable<string> modeJsons)
    {
        if (string.IsNullOrWhiteSpace(wanted)) return false;
        var jsons = modeJsons.ToArray();
        var key = ResolveKey(wanted, jsons);
        if (key is null) return false;
        var matches = jsons.Where(json => Field(json, "key") == key).ToArray();
        if (matches.Length != 1) return false;
        try
        {
            using var document = JsonDocument.Parse(matches[0]);
            return document.RootElement.TryGetProperty("autoPaste", out var value) && value.ValueKind == JsonValueKind.False;
        }
        catch (JsonException) { return false; }
    }

    public static bool UsesLanguageModel(string? wanted, IEnumerable<string> modeJsons, string? activeMode = null)
    {
        var jsons = modeJsons.ToArray();
        return new[] { wanted, activeMode }.Any(mode =>
        {
            if (string.IsNullOrWhiteSpace(mode)) return false;
            var key = ResolveKey(mode, jsons);
            return key is not null && jsons.Any(json => Field(json, "key") == key && !string.IsNullOrEmpty(Field(json, "languageModelID")));
        });
    }

    public static string? ActiveMode(string? preferencesJson) =>
        preferencesJson is null ? null : Field(preferencesJson, "activeMode");

    // With a no-auto-paste mode in use, a dictation no pane took would otherwise land nowhere.
    // SkippedNoBody must not Paste: that would be a full-text fallback after extract failure.
    // SendFailed decides Paste only when a mode was requested; no handoff pastes on Paste (a18e184, 223e91a).
    public static DictationDelivery Decide(bool modeRequested, RouteDisposition route) =>
        route is RouteDisposition.Sent or RouteDisposition.SkippedNoBody ? DictationDelivery.Pane
        : modeRequested ? DictationDelivery.Paste
        : DictationDelivery.Superwhisper;

    private static string? Field(string json, string name)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            return document.RootElement.ValueKind == JsonValueKind.Object
                && document.RootElement.TryGetProperty(name, out var value)
                && value.ValueKind == JsonValueKind.String
                && value.GetString() is { Length: > 0 } text
                    ? text
                    : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
