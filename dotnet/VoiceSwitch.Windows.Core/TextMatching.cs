using System.Text;
using System.Text.RegularExpressions;

namespace VoiceSwitch.Windows.Core;

public static class TextMatching
{
    private static readonly HashSet<char> Punctuation = new("、。,.!?！？「」");
    internal const string TrailingPunctuation = " 、。,.!?！？\t\n\r　";

    internal static bool WithdrawsDelivery(string instruction) =>
        Regex.IsMatch(Normalize(instruction),
            "^いいえ|保留(?:に)?して(?!いた|いる|います)|(?:送り|貼り|入れ)ません|"
            + "(?:(?:送信|転送|送付|入力|貼り付け)(?:する)?|送る)(?:こと|の(?:方|ほう)?)?(?:だけ)?[はをも]?(?:一旦|いったん|まだ|しばらく)?"
            + "(?:(?:いた)?しません|保留(?!中|の|解除)|見送(?:ります|って|る)|止めて|とめて|待って|お待ち(?:ください|下さい))") ||
        Regex.IsMatch(Regex.Replace(instruction, @"\s+", ""),
            "(?:送ら|貼ら|入れ|貼り付け)(?:な[いく]|ず)|(?:送信|転送|入力|貼り付け)(?:は|を)?(?:しな[いく]|せず|するな|禁止|不要)"
            + "|送るな|貼るな|入れるな|キャンセル|取り?消|やめ[てる]|中止|やっぱり|(?:じゃ|では)な[いく]|訂正");

    public static string Normalize(string value)
    {
        // Recognizers capitalize Latin words ("ST") while configs are typed in lowercase.
        var chars = value.Where(c => !char.IsWhiteSpace(c) && !Punctuation.Contains(c)).Select(char.ToLowerInvariant);
        return new string(chars.ToArray());
    }

    // Why: Normalization removes Japanese quotation marks, so inspect the original command boundary first.
    internal static bool StartsQuoted(string text) =>
        "「『“\"".Contains(text.TrimStart().FirstOrDefault());

    internal static bool EndsQuoted(string text)
    {
        var trimmed = text.AsSpan().TrimEnd(TrailingPunctuation);
        return !trimmed.IsEmpty && ("」』”\"".Contains(trimmed[^1])
            || trimmed.LastIndexOfAny("「『“") > trimmed.LastIndexOfAny("」』”")
            || trimmed.Count("\"".AsSpan()) % 2 != 0);
    }

    // ー (U+30FC) is outside the folded range on purpose: MS-IME and SAPI both keep it in readings.
    public static string NormalizeReading(string value) =>
        Normalize(new string(value.Normalize(NormalizationForm.FormKC)
            .Select(c => c is >= 'ァ' and <= 'ヶ' ? (char)(c - 0x60) : c)
            .ToArray()));

    public static int EditDistance(string a, string b)
    {
        var previous = Enumerable.Range(0, b.Length + 1).ToArray();
        for (var i = 1; i <= a.Length; i++)
        {
            var current = new int[b.Length + 1];
            current[0] = i;
            for (var j = 1; j <= b.Length; j++)
            {
                current[j] = Math.Min(Math.Min(current[j - 1], previous[j]) + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
            }

            previous = current;
        }

        return previous[b.Length];
    }

    public static RuntimeDecision Decide(string recognizedText, VoiceSwitchConfig config)
    {
        var text = Normalize(recognizedText);
        if (text.Length == 0 || StartsQuoted(recognizedText) || EndsQuoted(recognizedText))
        {
            return RuntimeDecision.Ignore(text);
        }

        if (config.WakeWords.Select(Normalize).Contains(text))
        {
            return RuntimeDecision.RunCommand(text, config.Command, "wake");
        }

        if ((config.StopWords ?? []).Select(Normalize).Contains(text))
        {
            if (string.IsNullOrWhiteSpace(config.StopCommand)
                || string.Equals(config.StopCommand.Trim(), PlatformDefaults.SuperwhisperToggle, StringComparison.OrdinalIgnoreCase))
            {
                return RuntimeDecision.Ignore(text, "stop command disabled");
            }

            return RuntimeDecision.RunCommand(text, config.StopCommand, "stop");
        }

        return RuntimeDecision.Ignore(text);
    }
}

public sealed record RuntimeDecision(string Kind, string Text, string? Command, string Reason)
{
    public static RuntimeDecision RunCommand(string text, string command, string reason) =>
        new("run-command", text, command, reason);

    public static RuntimeDecision Ignore(string text, string reason = "not a configured word") =>
        new("ignore", text, null, reason);
}

public static class PlatformDefaults
{
    public const string SuperwhisperToggle = "rundll32 url.dll,FileProtocolHandler superwhisper://record";
}
