namespace VoiceSwitch.Windows.Core;

public sealed record NoWakeWordConfig(bool Followup = false, bool AutoIdle = false, bool RelaxedReadingDistance2 = false,
    int FollowupMs = 8000, bool FilterInterjections = false, int MinHandoffMs = 500,
    IReadOnlyList<string>? IgnoredTranscripts = null, int? EndSilenceMs = null, bool FilterFillers = false)
{
    public bool Valid => FollowupMs is >= 1000 and <= 30000;
    public bool Enabled => Followup || AutoIdle || RelaxedReadingDistance2;
}

public readonly record struct AutomaticTranscriptPolicy(bool FilterInterjections = false, IReadOnlyList<string>? Ignored = null, bool FilterFillers = false)
{
    public static AutomaticTranscriptPolicy From(NoWakeWordConfig? options) =>
        new(options?.FilterInterjections == true, options?.IgnoredTranscripts?.Select(Token).ToArray(), options?.FilterFillers == true);

    public bool Rejects(string text, WakeOrigin origin)
    {
        if (!origin.IsAutomatic) return false;
        if (FilterFillers && NoWakePolicy.IsPureFiller(text)) return true;
        var token = Token(text);
        return (FilterInterjections && (token == "あっ" || token == "ああ")) || (Ignored?.Contains(token) ?? false);
    }

    // Outer whitespace and trailing 。.!！?？ only; anything inside the text means it said more than the word.
    private static string Token(string text)
    {
        var candidate = text.TrimStart();
        var end = candidate.Length;
        while (end > 0 && (char.IsWhiteSpace(candidate[end - 1]) || "。.!！?？".Contains(candidate[end - 1]))) end--;
        return candidate[..end];
    }
}

// Shape of a transcript for the log when the text itself stays private.
public static class TranscriptShape
{
    // Interjections SAPI returns for a breath, a cough or a laugh. Longest spelling first so the greedy match takes "あっ" before "あ".
    public static readonly string[] Fillers = ["あっ", "ああ", "あ", "うん", "はい", "ええ", "えー", "えっ", "え", "おお", "お", "んー", "ん", "はは", "は", "ふふ", "ふ", "笑"];

    // Letters and digits only: no punctuation, no spaces.
    public static int Length(string text) => text.Count(char.IsLetterOrDigit);

    // True when the letters of the text are nothing but a run of fillers.
    public static bool IsFiller(string text)
    {
        var core = string.Concat(text.Where(char.IsLetterOrDigit));
        var index = 0;
        while (index < core.Length)
        {
            var hit = Fillers.FirstOrDefault(filler => core.AsSpan(index).StartsWith(filler));
            if (hit is null) return false;
            index += hit.Length;
        }

        return core.Length > 0;
    }
}

public static class NoWakePolicy
{
    // Default active-speech minimum (500 ms) for automatic recordings so sub-0.5 s breaths/clicks drop while >=0.5 s soliloquies stay.
    public const int DefaultMinHandoffMs = 500;
    // Fewest characters both recognizers must share before an automatic recording reaches Superwhisper; macOS keeps the same
    // value in WakeSafety.swift. Coughs share 0 or 1, speech 12 or more (measured on macOS 2026-10-14).
    public const int MinAgreedCharacters = 3;

    private static readonly string[] NonSpeechTags =
    [
        "(音楽)", "（音楽）", "[音楽]", "【音楽】", "(字幕)", "（字幕）", "[字幕]", "【字幕】", "♪",
        "(拍手)", "（拍手）", "[拍手]", "【拍手】", "(笑)", "（笑）", "[笑]", "(BGM)", "（BGM）", "[BGM]",
        "(咳)", "（咳）", "[咳]", "(息)", "（息）", "(ため息)", "（ため息）",
    ];

    private static readonly HashSet<string> ExactPureFillers = new(StringComparer.Ordinal)
    {
        "うん", "うんー", "ううん", "うーん", "うむ", "はい", "ええ", "ええー",
        "えっと", "えーと", "えーっと", "あの", "あのー", "そのー", "まあ", "まぁ",
        "はあ", "はあー", "はぁ", "はぁー", "ふう", "ふうー", "ふぅ", "ふぅー",
        "へえ", "へえー", "へぇ", "へぇー", "ほお", "ほおー", "ほぉ", "ほぉー",
        "ふーん", "ふん", "えへん", "ごほん", "こほん", "咳", "笑",
    };

    private static readonly HashSet<char> SingleKanaFillerBases = ['あ', 'い', 'う', 'え', 'お', 'ん', 'は', 'ふ', 'へ', 'ほ'];

    private static string StripNonSpeechTags(string text)
    {
        var t = text;
        foreach (var tag in NonSpeechTags) t = t.Replace(tag, "", StringComparison.Ordinal);
        return t;
    }

    private static bool IsPureFillerClause(string clause)
    {
        var sb = new System.Text.StringBuilder(clause.Length);
        foreach (var ch in clause)
        {
            if (ch == 'ー' && sb.Length > 0 && sb[^1] == 'ー') continue;
            sb.Append(ch);
        }
        var collapsed = sb.ToString();
        if (ExactPureFillers.Contains(collapsed)) return true;
        if (collapsed.Length > 0 && SingleKanaFillerBases.Contains(collapsed[0]))
        {
            var end = collapsed.Length;
            if (end > 0 && collapsed[end - 1] == 'ー') end--;
            if (end > 0 && collapsed[end - 1] == 'っ') end--;
            if (end > 0)
            {
                var allSame = true;
                for (var i = 0; i < end; i++)
                {
                    if (collapsed[i] != collapsed[0]) { allSame = false; break; }
                }
                if (allSame) return true;
            }
        }
        foreach (var prefix in new[] { "うん", "あっ", "ふっ" })
        {
            var span = collapsed.AsSpan();
            while (span.StartsWith(prefix, StringComparison.Ordinal)) span = span[prefix.Length..];
            if (span.IsEmpty) return true;
        }
        var laugh = collapsed.AsSpan();
        if (laugh.StartsWith("あっは", StringComparison.Ordinal))
        {
            while (laugh.StartsWith("あっは", StringComparison.Ordinal)) laugh = laugh[3..];
            if (laugh.IsEmpty || laugh.SequenceEqual("っ")) return true;
        }
        laugh = collapsed.AsSpan();
        if (laugh.Length >= 2 && laugh[0] == 'あ' && laugh[1] == 'は') laugh = laugh[1..];
        if (!laugh.IsEmpty)
        {
            var r1 = laugh;
            while (r1.StartsWith("はっ", StringComparison.Ordinal)) r1 = r1[2..];
            if (r1.IsEmpty) return true;
            var r2 = laugh;
            while (r2.StartsWith("は", StringComparison.Ordinal)) r2 = r2[1..];
            if (r2.IsEmpty) return true;
        }
        return false;
    }

    // True when the entire transcript (after stripping non-speech tags and punctuation) consists only of fillers, breaths, sighs, or coughs.
    public static bool IsPureFiller(string text)
    {
        var stripped = StripNonSpeechTags(text).Normalize(System.Text.NormalizationForm.FormKC);
        var clauses = new List<string>();
        var current = new System.Text.StringBuilder();
        foreach (var ch in stripped)
        {
            var folded = ch is >= 'ァ' and <= 'ヶ' ? (char)(ch - 0x60) : ch;
            if (char.IsLetterOrDigit(folded) || folded == 'ー')
            {
                current.Append(folded);
            }
            else if (current.Length > 0)
            {
                clauses.Add(current.ToString());
                current.Clear();
            }
        }
        if (current.Length > 0) clauses.Add(current.ToString());
        return clauses.Count > 0 && clauses.All(IsPureFillerClause);
    }

    // Transcript normalized for the pre-handoff agreement gate: non-speech tags and pure-filler-only transcripts become empty.
    public static string AgreementText(string text)
    {
        var cleaned = StripNonSpeechTags(text);
        return IsPureFiller(cleaned) ? "" : cleaned;
    }

    // Characters both recognizers share after non-speech tags and pure-filler-only transcripts are removed.
    public static int AgreedForGate(string a, string b) =>
        AgreedCharacters(AgreementText(a), AgreementText(b));

    // Why: Require two 10 ms windows above room noise and ignore each peak so an isolated click cannot extend speech.
    public static ReadOnlySpan<short> WhisperSamples(ReadOnlySpan<short> samples, float rms, bool padded = false)
    {
        const int window = 160; // 16 kHz
        var first = samples.Length;
        var last = 0;
        var previous = false;
        for (var start = 0; start < samples.Length; start += window)
        {
            var end = Math.Min(start + window, samples.Length);
            float energy = 0, peak = 0;
            foreach (var sample in samples[start..end])
            {
                var level = sample / 32768f;
                var power = level * level;
                energy += power;
                peak = Math.Max(peak, power);
            }
            var above = energy - peak > rms * rms * (end - start - 1);
            if (previous && above)
            {
                first = Math.Min(first, start - window);
                last = end;
            }
            previous = above;
        }
        if (first >= last) return [];
        return padded ? samples[Math.Max(0, first - 12 * window)..Math.Min(samples.Length, last + 15 * window)] : samples[first..last];
    }

    // Active (non-quiet) span of samples between the first and last sample at or above the speech amplitude threshold.
    public static int ActiveSampleCount(ReadOnlySpan<short> samples)
    {
        const short speech = 300;
        var first = -1;
        var last = -1;
        for (var i = 0; i < samples.Length; i++)
        {
            if (Math.Abs((int)samples[i]) >= speech)
            {
                if (first < 0) first = i;
                last = i;
            }
        }
        return first < 0 ? 0 : last - first + 1;
    }

    // Longest common subsequence of the two transcripts after FormKC width folding and Normalize (３ and 3 match), counted in
    // text elements as Swift counts Characters.
    public static int AgreedCharacters(string a, string b)
    {
        static string[] Elements(string text)
        {
            var normalized = TextMatching.Normalize(text.Normalize(System.Text.NormalizationForm.FormKC));
            var elements = new List<string>();
            var enumerator = System.Globalization.StringInfo.GetTextElementEnumerator(normalized);
            while (enumerator.MoveNext()) elements.Add(enumerator.GetTextElement());
            return elements.ToArray();
        }
        var x = Elements(a);
        var y = Elements(b);
        var row = new int[y.Length + 1];
        foreach (var c in x)
        {
            var diagonal = 0;
            for (var j = 0; j < y.Length; j++)
            {
                var above = row[j + 1];
                row[j + 1] = c == y[j] ? diagonal + 1 : Math.Max(above, row[j]);
                diagonal = above;
            }
        }
        return row[y.Length];
    }

    public static WakeOrigin? OnSpeech(NoWakeWordConfig? options, double? idleSeconds, bool inFollowupWindow)
    {
        if (options is null || !options.Valid || idleSeconds is null or < 0 || !double.IsFinite(idleSeconds.Value)) return null;
        if (options.Followup && inFollowupWindow) return new(WakeRule.Followup, idleSeconds);
        return options.AutoIdle ? new(WakeRule.AutoB, idleSeconds) : null;
    }

    public static WakePrefix? RelaxedWake(RecognizedUtterance recognition, IReadOnlyList<WakeWord> wakes)
    {
        if (recognition.Extent != RecognitionExtent.ClosedUtterance || recognition.HadRejectedSpeech
            || recognition.FromStopGrammar || string.IsNullOrWhiteSpace(recognition.Text)
            || TextMatching.StartsQuoted(recognition.Text)) return null;
        var reading = string.Concat(recognition.Lexemes.Select(run =>
            TextMatching.NormalizeReading(string.IsNullOrEmpty(run.Reading) ? run.Text : run.Reading)));
        if (!KanaOnly(reading)) return null;
        foreach (var wake in wakes.Where(wake => wake.Reading.Length is >= 5 and <= 9 && KanaOnly(wake.Reading)).OrderByDescending(wake => wake.Reading.Length))
        {
            if (TextMatching.EditDistance(reading, wake.Reading) == 2)
                return new WakePrefix(recognition.Source.End, null, wake, 2);
        }
        return null;
    }

    private static bool KanaOnly(string text) => text.Length > 0 && text.All(character => character is >= 'ぁ' and <= 'ゖ' or 'ー');
}
