using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace VoiceSwitch.Windows.Core;

[JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Disallow)]
public sealed record VoiceTarget(string ExecutablePath, string WindowTitle, string FieldIdentifier, string? SendButtonIdentifier = null)
{
    internal void Validate(string field)
    {
        static bool Invalid(string? value) => string.IsNullOrWhiteSpace(value) || value.Any(char.IsControl);
        if (Invalid(ExecutablePath) || ExecutablePath is not [var drive, ':', '\\', ..] || !char.IsAsciiLetter(drive)
            || !ExecutablePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            || ExecutablePath[3..].Split('\\').Any(part => part is "" or "." or ".." || part.IndexOfAny(['/', ':', '*', '?', '"', '<', '>', '|']) >= 0))
            throw new InvalidDataException($"{field}.target.executablePath needs an absolute Windows executable path.");
        if (Invalid(WindowTitle) || Invalid(FieldIdentifier)
            || SendButtonIdentifier is not null && (Invalid(SendButtonIdentifier) || SendButtonIdentifier == FieldIdentifier))
            throw new InvalidDataException($"{field}.target needs an exact window title and distinct nonempty control identifiers.");
    }
}

public sealed record VoiceTargetCommand(string Body, bool Send)
{
    private static readonly Regex Verb = new(@"[とを][\s、,]*(?:入れて|入力して)");
    private static readonly string[] Denials = ["送らないで", "送信しないで", "送信はしないで"];
    private static bool Separator(char c) => char.IsWhiteSpace(c) || "、。,.！!".Contains(c);

    // Why: a near match at the start may be a misheard correction. Never use it to choose a destination.
    private static bool PossibleAddress(string word, string text)
    {
        var address = TextMatching.Normalize(word);
        if (text.Contains(address, StringComparison.Ordinal)) return true;
        return address.Length >= 3 && text.Length >= address.Length && text[address.Length - 1] == address[^1]
            && address.Zip(text).Where(pair => pair.First != pair.Second).Take(2).Count() == 1;
    }

    // Why: a recognizer can drop the question mark. A pitch rise can veto a send, never authorize one.
    internal static bool RisingEnding(ReadOnlySpan<short> samples)
    {
        // Why: the pause before a stop word may occupy the entire analysis window.
        var last = samples.Length;
        while (last >= 160)
        {
            double power = 0;
            foreach (var x in samples[(last - 160)..last]) power += (double)x * x;
            if (power >= 160 * 0.003 * 0.003 * 32768 * 32768) break;
            last -= 160;
        }
        last = Math.Min(samples.Length, last + 960);
        var count = Math.Min(last, 16000) / 4;
        if (count < 200) return false;
        var tail = samples[(last - count * 4)..last];
        var audio = new double[count];
        for (var i = 0; i < tail.Length; i += 4)
            audio[i / 4] = (tail[i] + tail[i + 1] + tail[i + 2] + tail[i + 3]) / (4.0 * 32768);
        // At 4 kHz, use 50 ms windows every 10 ms, as on macOS.
        var voiced = new List<(int Frame, double Hz)>();
        for (int end = count, frame = 0; end >= 200; end -= 40, frame++)
        {
            if (voiced.Count >= 6 && frame >= voiced[5].Frame + 18) break;
            if (Pitch(audio.AsSpan(end - 200, 200)) is { } hz) voiced.Add((frame, hz));
        }
        var semitone = Math.Pow(2, 1.0 / 12);
        for (var i = 0; i <= Math.Min(5, voiced.Count - 5); i++)
        {
            var recent = voiced.Skip(i).Take(5).Select(p => p.Hz).Order().ElementAt(2);
            var earlier = voiced.Where(p => p.Frame - voiced[i].Frame is >= 7 and < 18 && p.Hz * 1.7 > recent)
                .Select(p => p.Hz).Order().ToArray();
            if (earlier.Length == 0) continue;
            if (recent > semitone * earlier[(earlier.Length - 1) / 3]) return true;
        }
        return false;
    }

    private static double? Pitch(ReadOnlySpan<double> window)
    {
        Span<double> x = stackalloc double[200];
        double mean = 0, power = 0;
        foreach (var value in window) mean += value;
        mean /= window.Length;
        for (var i = 0; i < x.Length; i++)
        {
            x[i] = window[i] - mean;
            power += x[i] * x[i];
        }
        if (power < x.Length * 0.003 * 0.003) return null;
        Span<double> correlation = stackalloc double[97];
        double peak = 0;
        for (var lag = 9; lag <= 96; lag++)
        {
            double dot = 0, a = 0, b = 0;
            for (var j = lag; j < x.Length; j++)
            {
                dot += x[j] * x[j - lag];
                a += x[j] * x[j];
                b += x[j - lag] * x[j - lag];
            }
            correlation[lag] = a * b > 0 ? dot / Math.Sqrt(a * b) : 0;
            peak = Math.Max(peak, correlation[lag]);
        }
        for (var lag = 10; lag < 96; lag++)
        {
            double a = correlation[lag - 1], b = correlation[lag], c = correlation[lag + 1];
            if (b <= a || b < c || b <= peak * 0.85) continue;
            var hz = 4000 / (lag + 0.5 * (a - c) / (a - 2 * b + c));
            return b >= 0.55 && hz >= 45 ? hz : null;
        }
        return null;
    }

    public static VoiceTargetCommand? Parse(string text, string[]? targetWords = null)
    {
        text = text.Trim().TrimStart('、', ',').TrimStart();
        if (text.Length == 0) return null;
        var close = text[0] switch { '「' => '」', '『' => '』', _ => '\0' };
        var end = close == '\0' ? 0 : text.IndexOf(close);
        if (end < 0) return null;
        var verb = Verb.Match(text, end);
        if (!verb.Success || end > 0 && !text[(end + 1)..verb.Index].All(Separator)) return null;
        var body = end > 0 ? text[1..end] : text[..verb.Index].Trim();
        if (string.IsNullOrWhiteSpace(body)) return null;
        if (end == 0)
        {
            var plain = TextMatching.Normalize(body);
            if (body.IndexOfAny(['「', '」', '『', '』', '"']) >= 0 || TextMatching.WithdrawsDelivery(plain)
                || targetWords?.Any(word => PossibleAddress(word, plain)) == true) return null;
        }

        var suffix = string.Concat(text[(verb.Index + verb.Length)..].Where(c => !Separator(c)));
        if (suffix == "ください" || suffix.EndsWith("てください", StringComparison.Ordinal) || suffix.EndsWith("でください", StringComparison.Ordinal))
            suffix = suffix[..^"ください".Length];
        if (suffix is "送信" or "送信して" or "送って") return new(body, true);
        if (suffix.Length == 0) return new(body, false);
        foreach (var denial in Denials)
        {
            if (!suffix.EndsWith(denial, StringComparison.Ordinal)) continue;
            var prefix = suffix[..^denial.Length];
            if (prefix.EndsWith("やっぱり", StringComparison.Ordinal)) prefix = prefix[..^"やっぱり".Length];
            if (prefix is "" or "送信" or "送信して" or "送って") return new(body, false);
        }
        return null;
    }
}

public sealed record VoiceTargetField((int Process, nint Window, string Field, string? Button, uint Input) Identity,
    bool Focused, string Value, Action Focus, Action<string> Write, Action? Send)
{
    public static bool CanWrite(bool? password, bool enabled, bool focusable, bool offscreen, bool readOnly) =>
        password == false && enabled && focusable && !offscreen && !readOnly;
}

public sealed class VoiceTargetHandoff(
    IDictationHandoff standard,
    Func<DictationAudio, CancellationToken, Task<RecognizedUtterance>> recognize,
    Func<VoiceTarget, Func<bool>, VoiceTargetField?> resolve,
    DictationHistory? history = null) : IDictationHandoff
{
    private readonly DictationHistory history = history ?? DictationHistory.Shared;
    private readonly HashSet<Guid> attempted = [];

    public async Task<HandoffResult> SubmitAsync(DictationAudio audio, CancellationToken cancellation)
    {
        if (audio.Action?.Target is not { } target) return await standard.SubmitAsync(audio, cancellation);
        var id = audio.SessionId;
        if (audio.Wake.IsAutomatic || !audio.TargetSpeakerAccepted || audio.Reason == FinishReason.CancelCommand)
            return new HandoffResult(HandoffStatus.NoResult, id, null, "target action not authorized");
        var retained = new HandoffResult(HandoffStatus.RecordedLocally, id, null, "target action skipped");
        // Why: the user can clear history while an invocation has an unknown outcome.
        lock (attempted) if (!attempted.Add(id)) return retained;
        var generation = history.Generation;
        var speech = await recognize(audio, cancellation);
        cancellation.ThrowIfCancellationRequested();
        var command = VoiceTargetCommand.Parse(speech.Text, audio.TargetWords);
        JournalNotes.Note(id, delivery: JournalDelivery.Action);
        if (!history.Add(id, command?.Body ?? speech.Text, audio.Wake, generation, audio.TranscriptPolicy)
            || command is null || speech.HadRejectedSpeech || speech.RejectedText is not null || speech.FromStopGrammar
            || audio.Reason is not (FinishReason.Silence or FinishReason.StandaloneStop or FinishReason.FinishCommand)
            || command.Send && (target.SendButtonIdentifier is null || VoiceTargetCommand.RisingEnding(audio.Samples.AsSpan()))) return retained;

        bool Current() => !cancellation.IsCancellationRequested && history.Generation == generation && history.Select(id) == command.Body;
        if (!command.Send) target = target with { SendButtonIdentifier = null };
        try
        {
            if (!Current() || audio.TargetInputTick is not { } tick || resolve(target, Current) is not { Value.Length: 0 } first
                || first.Identity.Input != tick || !Current()) return retained;
            if (command.Send && !first.Focused) first.Focus();
            if (resolve(target, Current) is not { Value.Length: 0 } ready || ready.Identity != first.Identity
                || ready.Focused != (command.Send || first.Focused) || !Current()) return retained;
            ready.Write(command.Body);
            if (!Current() || resolve(target, Current) is not { } written || written.Identity != first.Identity
                || written.Focused != ready.Focused || written.Value != command.Body || !Current()) return retained;
            if (command.Send)
            {
                if (written.Send is null) return retained;
                written.Send();
            }
            return new HandoffResult(HandoffStatus.Transcribed, id, null, command.Send ? "target send invoked" : "target text entered");
        }
        catch (Exception ex)
        {
            // Why: a provider can fail after dispatch. Keep the text without retrying or logging the provider's contents.
            return retained with { Message = $"target action stopped: {ex.GetType().Name}" };
        }
    }
}
