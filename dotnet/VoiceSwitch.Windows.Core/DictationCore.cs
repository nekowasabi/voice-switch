using System.Collections.Immutable;
using System.Security.Cryptography;
using System.Text;

namespace VoiceSwitch.Windows.Core;

public readonly record struct SampleRange
{
    public SampleRange(long start, long end)
    {
        if (start < 0 || end < start)
        {
            throw new ArgumentOutOfRangeException(nameof(end), "sample range must be half-open and non-negative.");
        }

        Start = start;
        End = end;
    }

    public long Start { get; }
    public long End { get; }
    public long Length => End - Start;
    public bool IsEmpty => Length == 0;
}

public enum RecognitionExtent
{
    // The head of an utterance at the segmenter cap, and while recording the stop window: the newest seconds of an
    // utterance that stays open past the cap (Mac stopWordCut "window"). One value, because the logs and WakeReplay read
    // extent=PrefixHead for both.
    PrefixHead,
    ClosedUtterance,
    // Audio of a still-open utterance taken before the hangover closed it (earlyWakeMs).
    Probe
}

public enum FinishReason
{
    StandaloneStop,
    Silence,
    MaximumDuration,
    FinishCommand,
    CancelCommand,
    StartTimeout,
    Empty,
    Discontinuity,
    Overflow,
    StaleRecognition,
    RecognitionFailed
}

public enum HandoffStatus
{
    Transcribed,
    NoResult,
    FailedBeforeDispatch,
    DryRunSuppressed,
    RecordedLocally
}

public enum DictationPhase
{
    Idle,
    Waiting,
    Recording,
    Ended,
    Followup,
    Stopping
}

public static class DictationPhases
{
    public static bool IsOpen(this DictationPhase phase) =>
        phase is DictationPhase.Waiting or DictationPhase.Recording or DictationPhase.Stopping;
}

public sealed record LexicalRun(string Text, SampleRange Range, string? Reading = null);

public sealed record RecognitionAlternate(string Text, string Reading);

public sealed record RecognitionRequest(long Id, RecognitionExtent Extent, SampleRange Range, ImmutableArray<short> Samples, long TailSilenceSamples = 0);

public sealed record RecognizedUtterance(
    long Id,
    RecognitionExtent Extent,
    SampleRange Source,
    string Text,
    ImmutableArray<LexicalRun> Lexemes,
    bool HadRejectedSpeech = false,
    double? Confidence = null,
    // What SAPI heard but rejected as too uncertain; diagnostics only, never part of Text or Lexemes.
    string? RejectedText = null,
    // Every accepted result came from the constrained stop-word grammar, none from free dictation.
    bool FromStopGrammar = false,
    // SAPI's runner-up readings of the same audio; diagnostics only.
    ImmutableArray<RecognitionAlternate> Alternates = default,
    // Silence at the end of a probe, or following a prefix window during recognition.
    long TailSilenceSamples = 0,
    // Dedicated stop recognizer (option C). False and null when that engine did not report a stop.
    bool TailStop = false,
    double? TailStopConfidence = null,
    string? TailStopWord = null,
    long? TailStopStart = null,
    long? TailStopEnd = null);

public sealed record DictationEvent(string Kind, FinishReason? Reason, SampleRange? Range, Guid? SessionId = null)
{
    public static DictationEvent Started(Guid sessionId, SampleRange body) => new("started", null, body, sessionId);
    public static DictationEvent Submitted(Guid sessionId, FinishReason reason, SampleRange body) => new("submitted", reason, body, sessionId);
    public static DictationEvent Cancelled(FinishReason reason) => new("cancelled", reason, null);
    public static DictationEvent Error(FinishReason reason) => new("error", reason, null);
}

public sealed record DictationAudio(Guid SessionId, SampleRange Range, ImmutableArray<short> Samples, FinishReason Reason = FinishReason.Silence, nint Target = 0, WakeAction? Action = null, WakeOrigin? Origin = null, AutomaticTranscriptPolicy TranscriptPolicy = default)
{
    public WakeOrigin Wake => Origin ?? new WakeOrigin(WakeRule.Strict, null);
    public float? WhisperRms { get; init; }
    public bool TargetSpeakerAccepted { get; init; }
    public uint? TargetInputTick { get; init; }
    public string[] TargetWords { get; init; } = [];
}

public sealed record HandoffResult(HandoffStatus Status, Guid Id, string? Path, string Message);

public interface IDictationRecognizer
{
    Task<RecognizedUtterance> RecognizeAsync(RecognitionRequest request, CancellationToken cancellation);
}

public interface IDictationHandoff
{
    Task<HandoffResult> SubmitAsync(DictationAudio audio, CancellationToken cancellation);
}

public sealed class SampleStore
{
    private readonly List<short> samples = new();
    private long maxRetainedSamples;
    private long start;
    private long next;

    public SampleStore(long maxRetainedSamples = 1_120_000)
    {
        this.maxRetainedSamples = maxRetainedSamples > 0
            ? maxRetainedSamples
            : throw new ArgumentOutOfRangeException(nameof(maxRetainedSamples));
    }

    public long Start => start;
    public long Next => next;

    // Grow only: a smaller budget could already be exceeded by audio a reload must not drop.
    public void EnsureCapacity(long samples) => maxRetainedSamples = Math.Max(maxRetainedSamples, samples);

    public void Append(long rangeStart, ReadOnlySpan<short> block)
    {
        if (rangeStart != next)
        {
            throw new InvalidOperationException($"PCM discontinuity at {rangeStart}; expected {next}.");
        }

        samples.AddRange(block.ToArray());
        next += block.Length;
        if (samples.Count > maxRetainedSamples)
        {
            throw new InvalidOperationException($"retained PCM budget exceeded: {samples.Count} samples.");
        }
    }

    public ImmutableArray<short> Copy(SampleRange range)
    {
        if (range.Start < start || range.End > next)
        {
            throw new InvalidOperationException($"sample range {range.Start}..{range.End} is outside retained PCM {start}..{next}.");
        }

        return samples.GetRange((int)(range.Start - start), (int)range.Length).ToImmutableArray();
    }

    public void RetainFrom(long firstRequired)
    {
        if (firstRequired <= start)
        {
            return;
        }

        if (firstRequired > next)
        {
            samples.Clear();
            start = next;
            return;
        }

        samples.RemoveRange(0, (int)(firstRequired - start));
        start = firstRequired;
    }
}

public static class DictationBoundaries
{
    // Mac prefixGapFrames: 150 ms is longer than the ~90 ms gaps inside 音声入力, so 音声 followed by this much silence
    // is the whole word, not the start of 音声入力 or the noun in 音声認識.
    // ponytail: fixed from synthetic speech on Mac; make it a config knob if real voices pause longer inside the word.
    public const int PrefixGapSamples = 2400;

    // The default set first, then each windows.actions entry in config order.
    public static WakeSet[] WakeSets(VoiceSwitchConfig config) =>
        (config.Windows?.Actions ?? []).Select(action => new WakeSet(action, action.Wakes())).Prepend(new WakeSet(null, config.Wakes())).ToArray();

    // Mac wakeVerdict(): the one wake judgment for probes and whole utterances. A probe never fires on a fuzzy reading;
    // anything that is not a probe keeps the reading and rejected-hypothesis fallbacks after the exact text layer.
    public static WakeVerdict? Verdict(RecognizedUtterance recognition, IReadOnlyList<WakeSet> sets)
    {
        if (TextMatching.StartsQuoted(recognition.Text)
            || recognition.Extent == RecognitionExtent.Probe && recognition.HadRejectedSpeech) return null;
        var all = sets.SelectMany(set => set.Wakes).ToArray();
        var text = TextMatching.Normalize(recognition.Text);
        var probe = recognition.Extent == RecognitionExtent.Probe;
        var bareSet = sets.FirstOrDefault(set => set.Wakes.Any(wake => wake.Text == text));
        var lastEnd = recognition.Lexemes.LastOrDefault(run => TextMatching.Normalize(run.Text).Length > 0)?.Range.End ?? recognition.Source.End;
        WakeVerdict? exact = null;
        // 音声入 or 音声 beside 音声入力 may be mid-word: only a bare wake word, after the prefix gap.
        if (all.Any(wake => wake.Text.Length > text.Length && wake.Text.StartsWith(text, StringComparison.Ordinal)))
        {
            if (bareSet is not null && (!probe || recognition.TailSilenceSamples >= PrefixGapSamples))
            {
                exact = new WakeVerdict(bareSet, new WakePrefix(lastEnd, null));
            }
        }
        // Checked before any leading match, so 音声メモ is the 音声メモ action and never 音声 with body メモ.
        else if (bareSet is not null)
        {
            if (!probe || recognition.TailSilenceSamples > 0)
            {
                exact = new WakeVerdict(bareSet, new WakePrefix(lastEnd, null));
            }
        }
        else
        {
            exact = sets
                .Select(set => LeadingWake(recognition, set.Wakes, all) is { Distance: 0 } hit
                    && (hit.BodyStart is not null || !probe || recognition.TailSilenceSamples > 0) ? new WakeVerdict(set, hit) : null)
                .FirstOrDefault(verdict => verdict is not null);
        }

        if (exact?.Set.Owner?.Target is not null && (recognition.HadRejectedSpeech || recognition.RejectedText is not null || exact.Prefix.ByReading is not null
            || !exact.Set.Wakes.Any(wake => text.StartsWith(wake.Text, StringComparison.Ordinal)))) return null;
        if (exact is not null || probe)
        {
            return exact;
        }

        if (LeadingWake(recognition, sets[0].Wakes, all) is { Distance: > 0 } fuzzy)
        {
            return new WakeVerdict(sets[0], fuzzy);
        }

        if (RejectedWake(recognition, sets[0].Wakes) is { } rejected)
        {
            return new WakeVerdict(sets[0], rejected);
        }

        return sets.Skip(1)
            .Where(set => set.Owner?.Target is null)
            .Select(set => LeadingWake(recognition, set.Wakes, all) is { Distance: > 0 } hit ? new WakeVerdict(set, hit) : null)
            .FirstOrDefault(verdict => verdict is not null);
    }

    public static WakePrefix? LeadingWake(RecognizedUtterance recognition, IEnumerable<string> wakeWords) =>
        LeadingWake(recognition, wakeWords.Select(word => WakeWord.From(word)).ToArray());

    public static WakePrefix? LeadingWake(RecognizedUtterance recognition, IReadOnlyList<WakeWord> wakes) =>
        LeadingWake(recognition, wakes, wakes);

    // longer: every configured wake word, so a wake that starts any of them needs a pause before the body.
    internal static WakePrefix? LeadingWake(RecognizedUtterance recognition, IReadOnlyList<WakeWord> wakes, IReadOnlyList<WakeWord> longer)
    {
        if (TextMatching.StartsQuoted(recognition.Text)) return null;
        var lexemes = recognition.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
        if (lexemes.Length == 0)
        {
            return null;
        }

        var normalizedWake = wakes
            .Select(wake => wake.Text)
            .Where(value => value.Length > 0)
            .Distinct()
            .OrderByDescending(value => value.Length)
            .ToArray();

        var guardWords = longer
            .Select(wake => wake.Text)
            .Where(value => value.Length > 0)
            .Distinct()
            .ToArray();

        bool StartsLongerWake(string wake) =>
            guardWords.Any(value => value.Length > wake.Length && value.StartsWith(wake, StringComparison.Ordinal));

        bool MentionsWake(int next, string body = "")
        {
            for (var i = next; i < lexemes.Length && body.Length < 4; i++)
                body += TextMatching.Normalize(lexemes[i].Text);
            return body.StartsWith("という", StringComparison.Ordinal) || body.StartsWith("について", StringComparison.Ordinal)
                || body.StartsWith('の') && (body.Length == 1 || body[1] is >= '\u3400' and <= '\u9fff');
        }

        // A probe that has ended in the prefix gap is read like a closed utterance, so an exact おんせい can fire early.
        var closed = recognition.Extent == RecognitionExtent.ClosedUtterance
            || (recognition.Extent == RecognitionExtent.Probe && recognition.TailSilenceSamples >= PrefixGapSamples);
        var index = 0;
        var consumedEnd = lexemes[0].Range.Start;
        var consumedAny = false;
        string? lastExact = null;
        WakeWord? byReading = null;
        while (index < lexemes.Length)
        {
            var matched = false;
            long? fusedSplit = null;
            foreach (var wake in normalizedWake)
            {
                var built = "";
                var end = index;
                while (end < lexemes.Length && built.Length < wake.Length)
                {
                    built += TextMatching.Normalize(lexemes[end].Text);
                    end++;
                }

                if (built == wake)
                {
                    consumedAny = true;
                    matched = true;
                    consumedEnd = lexemes[end - 1].Range.End;
                    index = end;
                    lastExact = wake;
                    break;
                }

                // SAPI sometimes fuses the wake word's tail with the first body characters into one word ("音声" + "入力今日").
                // That word's audio is split by character count, so the body starts inside it. A fused word cannot show the
                // pause a short wake (音声 beside 音声入力) needs, so 音声認識 never splits.
                if (fusedSplit is null && built.Length > wake.Length && built.StartsWith(wake, StringComparison.Ordinal) && !StartsLongerWake(wake))
                {
                    if (MentionsWake(end, built[wake.Length..])) return null;
                    var last = lexemes[end - 1];
                    var lastLength = TextMatching.Normalize(last.Text).Length;
                    var wakeCharsInLast = wake.Length - (built.Length - lastLength);
                    fusedSplit = last.Range.Start + last.Range.Length * wakeCharsInLast / lastLength;
                }
            }

            if (matched)
            {
                continue;
            }

            if (fusedSplit is long split)
            {
                return new WakePrefix(split, split);
            }

            // A fuzzy second wake must not turn "音声入力 温泉…" into a wait, so it is tried only before anything is consumed.
            if (ReadingWake(lexemes, index, wakes, allowFuzzy: !consumedAny, closed: closed) is not { } hit)
            {
                break;
            }

            if (hit.Distance > 0)
            {
                return new WakePrefix(hit.End, null, hit.Wake, hit.Distance);
            }

            if (hit.Next is not int next)
            {
                return new WakePrefix(hit.End, hit.End, hit.Wake);
            }

            consumedAny = true;
            consumedEnd = hit.End;
            index = next;
            lastExact = null;
            byReading = hit.Wake;
        }

        if (!consumedAny)
        {
            return MatchAlternate(recognition, wakes, lexemes);
        }

        var bodyStart = index < lexemes.Length ? lexemes[index].Range.Start : (long?)null;
        // Mac Transcript v3: 音声 is also an ordinary noun (音声認識の…), so as the start of a longer wake it is a wake only
        // when a pause follows it.
        if (bodyStart is long body && (lastExact is { } word && StartsLongerWake(word) || MentionsWake(index)))
        {
            var comma = recognition.Lexemes.FirstOrDefault(run => run.Range.Start >= consumedEnd
                && run.Range.End <= body && run.Text.Trim() is "、" or ",");
            if (comma is not null) bodyStart = comma.Range.Start;
            else if (body - consumedEnd < PrefixGapSamples
                && lexemes[index - 1].Text.TrimEnd().LastOrDefault() is not ('、' or ',')
                && lexemes[index].Text.TrimStart().FirstOrDefault() is not ('、' or ',')) return null;
        }

        return new WakePrefix(consumedEnd, bodyStart, byReading);
    }

    // Wake readings of this many kana or fewer (おんせい) match by reading only when they are the whole closed
    // utterance at distance ≤1. As an exact prefix, kana おんせい opened a body on 音声メモ… and 音声認識… in 5 of 54
    // non-wake TTS fixtures; as a 1-distance prefix it would take ordinary speech starting with 温泉 or 安静; distance 2
    // would widen that further (ほうせい). On the 2026-10-04 live log the rule keeps 温水 x5, 温泉 and 温泉に入る and gives
    // up 温泉は, 温泉入浴 x3 and 温泉有力を…. Distance 2 needs a wake reading of MinReadingDistance2 (=10) kana or more and a
    // whole-utterance match (縫製入力 / ほうせい vs おんせい), never a size±1 prefix of a longer body; len <10 wakes
    // such as いんぷっと(5) or おんせいにはいる(8) stay at distance ≤1 (H4/H2c ambient; H2d: whole ほうせいにはいる→音声に入る).
    public const int ShortWakeReading = 4;

    // Minimum wake reading length for distance-2 whole-closed matches. 10 = おんせいにゅうりょく; below this (いんぷっと=5,
    // おんせいにはいる=8, おんせいにはいるよ=9) d≤1 only.
    public const int MinReadingDistance2 = 10;

    private enum WakeSite
    {
        Reading,
        AlternateNear,
        RejectedReading,
    }

    private enum WakeRemainder
    {
        Any,
        Empty,
        Listed,
    }

    private readonly record struct WakeAllowance(
        WakeSite Site,
        int MinLength,
        int MaxLength,
        int MinDistance,
        int MaxDistance,
        WakeRemainder Remainder = WakeRemainder.Any,
        bool Closed = false,
        bool ExactLength = false,
        bool OneLexeme = false,
        string[]? Tail = null);

    private static readonly WakeAllowance[] WakeAllowances =
    [
        new(WakeSite.Reading, ShortWakeReading + 1, int.MaxValue, 0, 1),
        new(WakeSite.Reading, 1, ShortWakeReading, 0, 1, WakeRemainder.Empty, Closed: true),
        new(WakeSite.Reading, MinReadingDistance2, int.MaxValue, 2, 2, WakeRemainder.Empty, Closed: true),
        new(WakeSite.Reading, MinReadingDistance2, int.MaxValue, 2, 2, WakeRemainder.Listed, Closed: true, Tail: ["は", "よ", "ね", "な", "わ"]),
        new(WakeSite.Reading, 1, ShortWakeReading, 0, 0, WakeRemainder.Listed, Closed: true, ExactLength: true, OneLexeme: true, Tail: ["です", "ます"]),
        new(WakeSite.AlternateNear, MinReadingDistance2, int.MaxValue, 0, 3),
        new(WakeSite.RejectedReading, 0, int.MaxValue, 0, 0),
    ];

    private static bool ReadingRuleAllows(int size, int length, int distance, bool closed, int lexemeCount, string all)
    {
        foreach (var rule in WakeAllowances)
        {
            if (rule.Site != WakeSite.Reading
                || size < rule.MinLength
                || size > rule.MaxLength
                || distance < rule.MinDistance
                || distance > rule.MaxDistance
                || (rule.Closed && !closed)
                || (rule.ExactLength && length != size)
                || (rule.OneLexeme && lexemeCount != 1))
            {
                continue;
            }

            if (rule.Remainder == WakeRemainder.Empty && length != all.Length)
            {
                continue;
            }

            if (rule.Remainder == WakeRemainder.Listed && (rule.Tail is not { } tail || !tail.Contains(all[length..])))
            {
                continue;
            }

            return true;
        }

        return false;
    }

    private static WakePrefix? MatchAlternate(RecognizedUtterance recognition, IReadOnlyList<WakeWord> wakes, LexicalRun[] lexemes)
    {
        if (recognition.Extent != RecognitionExtent.ClosedUtterance || recognition.Alternates.IsDefaultOrEmpty)
        {
            return null;
        }

        var all = string.Concat(lexemes.Select(run => TextMatching.NormalizeReading(string.IsNullOrEmpty(run.Reading) ? run.Text : run.Reading)));
        foreach (var rule in WakeAllowances)
        {
            if (rule.Site != WakeSite.AlternateNear)
            {
                continue;
            }

            foreach (var wake in wakes.Where(wake => wake.Reading.Length >= rule.MinLength && wake.Reading.Length <= rule.MaxLength).DistinctBy(wake => wake.Reading).OrderByDescending(wake => wake.Reading.Length))
            {
                if (!recognition.Alternates.Any(alternate => TextMatching.NormalizeReading(alternate.Reading) == wake.Reading))
                {
                    continue;
                }

                var distance = TextMatching.EditDistance(all, wake.Reading);
                if (distance < rule.MinDistance || distance > rule.MaxDistance)
                {
                    continue;
                }

                return new WakePrefix(lexemes[^1].Range.End, null, wake, distance);
            }
        }

        return null;
    }

    private static bool RejectedReadingMatches(string rejected, IEnumerable<string> wakeReadings)
    {
        var heard = TextMatching.NormalizeReading(rejected);
        foreach (var rule in WakeAllowances)
        {
            if (rule.Site != WakeSite.RejectedReading)
            {
                continue;
            }

            foreach (var reading in wakeReadings)
            {
                var normalized = TextMatching.NormalizeReading(reading);
                if (normalized.Length < rule.MinLength || normalized.Length > rule.MaxLength)
                {
                    continue;
                }

                var distance = TextMatching.EditDistance(normalized, heard);
                if (distance >= rule.MinDistance && distance <= rule.MaxDistance)
                {
                    return true;
                }
            }
        }

        return false;
    }

    // Next is the lexeme after the wake, or null when the wake ends inside a lexeme (End is then a proportional split).
    private readonly record struct ReadingHit(WakeWord Wake, int Distance, long End, int? Next);

    // SAPI writes a slurred 音声 as 温泉 or 温水 (distance 1) or 縫製 (distance 2 on the long wake). Text equality misses
    // those while the kana differ. Longest wake reading first; the utterance prefix may be one kana shorter or longer
    // than the wake (size±1 only). Short wakes stay at distance ≤1 and whole-closed only. Distance 2 requires
    // wake.Reading.Length >= MinReadingDistance2, closed, and whole utterance (縫製入力 alone); d≤1 may still be a prefix.
    private static ReadingHit? ReadingWake(LexicalRun[] lexemes, int index, IReadOnlyList<WakeWord> wakes, bool allowFuzzy, bool closed)
    {
        var readings = lexemes.Skip(index)
            .Select(run => TextMatching.NormalizeReading(string.IsNullOrEmpty(run.Reading) ? run.Text : run.Reading))
            .ToArray();
        var all = string.Concat(readings);
        foreach (var wake in wakes.Where(wake => wake.Reading.Length > 0).DistinctBy(wake => wake.Reading).OrderByDescending(wake => wake.Reading.Length))
        {
            var size = wake.Reading.Length;
            (int Distance, int Length)? best = null;
            foreach (var length in new[] { size, size - 1, size + 1 })
            {
                if (length <= 0 || length > all.Length)
                {
                    continue;
                }

                var distance = TextMatching.EditDistance(all[..length], wake.Reading);
                if ((distance >= 1 && !allowFuzzy) || !ReadingRuleAllows(size, length, distance, closed, readings.Length, all))
                {
                    continue;
                }

                if (best is null || distance < best.Value.Distance)
                {
                    best = (distance, length);
                }
            }

            if (best is not { } match)
            {
                continue;
            }

            var offset = 0;
            for (var k = 0; k < readings.Length; k++)
            {
                var end = offset + readings[k].Length;
                if (match.Length <= end)
                {
                    var run = lexemes[index + k];
                    return match.Length == end
                        ? new ReadingHit(wake, match.Distance, run.Range.End, index + k + 1)
                        : new ReadingHit(wake, match.Distance, run.Range.Start + run.Range.Length * (match.Length - offset) / readings[k].Length, null);
                }

                offset = end;
            }
        }

        return null;
    }

    // ponytail: fixed floor with no field data behind it yet; tune from the conf= on "via=rejected" log lines.
    public const double RejectedWakeMinConfidence = 0.2;

    // SAPI rejected the whole utterance, but its best guess is exactly a wake word. Wake-only by construction:
    // a rejected result has no word timings, so it can open the wait for the body but never cut one.
    public static WakePrefix? RejectedWake(RecognizedUtterance recognition, IReadOnlyList<WakeWord> wakes)
    {
        if (recognition.Extent != RecognitionExtent.ClosedUtterance
            || TextMatching.Normalize(recognition.Text).Length > 0
            || recognition.RejectedText is not { } rejected
            || TextMatching.StartsQuoted(rejected)
            || !(recognition.Confidence >= RejectedWakeMinConfidence))
        {
            return null;
        }

        var heard = TextMatching.Normalize(rejected);
        return wakes.Any(wake => wake.Text == heard) || RejectedReadingMatches(rejected, wakes.Select(wake => wake.Reading))
            ? new WakePrefix(recognition.Source.End, null)
            : null;
    }

    // Real stop words said with a soft last mora scored 0.28-0.38 and were ignored at the old 0.4 floor (2026-10-05/07 logs).
    // With both grammars loaded, 20 stop-like TTS phrases (スタッフ, スタート, ストップしないで, ...) were never answered by the
    // stop grammar, so 0.25 adds no false stop there; it stays above the 0.24 the stop grammar alone gave "ストップしないで".
    // The dedicated tail-stop recognizer (option C) uses this same floor.
    public const double StopGrammarMinConfidence = 0.25;

    public static SampleRange? StandaloneStopRange(RecognizedUtterance recognition, IEnumerable<string> stopWords) =>
        recognition.Extent == RecognitionExtent.ClosedUtterance ? StandaloneStopMatch(recognition, stopWords) : null;

    // Mac stopWordCut: what a whole closed utterance would be read as, whatever the extent. Only the extent-gated callers
    // decide; a probe or a stop window matching here has only heard the stop word.
    public static SampleRange? HeardStop(RecognizedUtterance recognition, IEnumerable<string> stopWords) =>
        StandaloneStopMatch(recognition, stopWords) ?? TrailingStopMatch(recognition, stopWords);

    // Standalone, then trailing and window only while recording, then the dedicated tail; the order Apply finishes in.
    // A probe while recording that ends in a stop word yields Heard; neither recording nor its HUD ends yet.
    public static StopVerdict? FindStop(RecognizedUtterance recognition, IEnumerable<string> stopWords, bool dedicatedTail, bool recording)
    {
        if (StandaloneStopRange(recognition, stopWords) is { } standalone) return new(StopKind.Standalone, standalone);
        if (recording && TrailingStopRange(recognition, stopWords) is { } trailing) return new(StopKind.Trailing, trailing);
        if (recording && WindowStopRange(recognition, stopWords) is { } window) return new(StopKind.Window, window);
        if (TryDedicatedTailStop(recognition, stopWords, dedicatedTail) is { } tail) return new(StopKind.Tail, tail.Range, tail.Confidence);
        return recording && recognition.Extent == RecognitionExtent.Probe && HeardStop(recognition, stopWords) is { } heard
            ? new(StopKind.Heard, heard)
            : null;
    }

    private static SampleRange? StandaloneStopMatch(RecognizedUtterance recognition, IEnumerable<string> stopWords)
    {
        if (recognition.HadRejectedSpeech || TextMatching.EndsQuoted(recognition.Text))
        {
            return null;
        }

        // The stop grammar answers with a stop word verbatim even when it force-matched other speech, so only its
        // confidence separates a stop from a short body phrase. Free dictation text keeps the plain equality match.
        if (recognition.FromStopGrammar && !(recognition.Confidence >= StopGrammarMinConfidence))
        {
            return null;
        }

        var normalized = TextMatching.Normalize(recognition.Text);
        if (normalized.Length == 0 || !stopWords.Select(TextMatching.Normalize).Contains(normalized))
        {
            return null;
        }

        var lexemes = recognition.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
        if (lexemes.Length == 0)
        {
            return recognition.Source;
        }

        return new SampleRange(lexemes[0].Range.Start, lexemes[^1].Range.End);
    }

    // Mac stopWordStart: a stop word that ends the utterance on a word boundary, after other speech. Read from the end, so
    // "今日は入力ストップです" never matches. The stop grammar answers verbatim and stays with StandaloneStopRange's floor.
    public static SampleRange? TrailingStopRange(RecognizedUtterance recognition, IEnumerable<string> stopWords) =>
        recognition.Extent == RecognitionExtent.ClosedUtterance ? TrailingStopMatch(recognition, stopWords) : null;

    private static SampleRange? TrailingStopMatch(RecognizedUtterance recognition, IEnumerable<string> stopWords)
    {
        if (recognition.HadRejectedSpeech || recognition.FromStopGrammar || TextMatching.EndsQuoted(recognition.Text))
        {
            return null;
        }

        var words = stopWords.Select(TextMatching.Normalize).Where(word => word.Length > 0).ToHashSet();
        var runs = recognition.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
        var text = TextMatching.Normalize(recognition.Text);
        var raw = recognition.Text.AsSpan().TrimEnd(TextMatching.TrailingPunctuation);
        var suffix = "";
        SampleRange? longest = null;
        for (var i = runs.Length - 1; i >= 0; i--)
        {
            suffix = TextMatching.Normalize(runs[i].Text) + suffix;
            if (!text.EndsWith(suffix, StringComparison.Ordinal)
                || !words.Any(word => word.EndsWith(suffix, StringComparison.Ordinal)))
            {
                break;
            }

            // Why: SAPI can split "agreed" into "agre" + "ed", where "ed" alone is a configured stop.
            var joined = suffix.Length <= 2 && char.IsAsciiLetter(suffix[0]) && raw.Length > suffix.Length
                && char.IsAsciiLetterOrDigit(raw[^(suffix.Length + 1)]);
            if (words.Contains(suffix) && !joined)
            {
                longest = new SampleRange(runs[i].Range.Start, runs[^1].Range.End);
            }
        }

        return longest;
    }

    // Mac ce14722: speech going on past a stop word would be heard within half a second.
    // ponytail: fixed 0.5 s after the last recognized word; make it a knob if slow speakers pause longer mid-sentence.
    public const long WindowStopQuietSamples = 8000;

    // Mac stopWordCut kind "window": steady room noise above the threshold keeps one utterance open past the cap, so no
    // closed utterance or tail ever comes. Keep the longer quiet margin unless the VAD also observed silence.
    public static SampleRange? WindowStopRange(RecognizedUtterance recognition, IEnumerable<string> stopWords)
    {
        if (recognition.Extent != RecognitionExtent.PrefixHead)
        {
            return null;
        }

        if (HeardStop(recognition, stopWords) is not { } stop)
        {
            return null;
        }

        // A stop read from text without word timings cannot show where the speech ended, so it counts as heard until the end.
        var runs = recognition.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
        if (runs.Length == 0 || !QuietTail(recognition, runs[^1].Range.End))
        {
            return null;
        }

        // The window opens anywhere in the speech and its first word is stretched back over the sound before it, so a stop
        // word opening the window starts where its second word does, less the first word's length at the second's pace.
        if (stop.Start > recognition.Source.Start || runs.Length < 2)
        {
            return stop;
        }

        var first = TextMatching.Normalize(runs[0].Text).Length;
        var second = runs[1];
        var opening = second.Range.Start - second.Range.Length * first / TextMatching.Normalize(second.Text).Length;
        return new SampleRange(Math.Max(stop.Start, opening), stop.End);
    }

    // Dedicated recognizer (option C): wildcard + stop-word grammar on its own engine.
    // BodyText and BodyLexemes are the dictation hypothesis that ends before the stop.
    // A lexeme that runs into the stop (End > stop start) is the garbled tail and is dropped.
    public static TailStopDecision? TryDedicatedTailStop(RecognizedUtterance recognition, IEnumerable<string> stopWords, bool enabled)
    {
        if (!enabled
            || recognition.Extent is not (RecognitionExtent.ClosedUtterance or RecognitionExtent.PrefixHead)
            || !recognition.TailStop
            || !(recognition.TailStopConfidence >= StopGrammarMinConfidence)
            || recognition.TailStopStart is not long start
            || recognition.TailStopEnd is not long end
            || end <= start
            || start < recognition.Source.Start
            || end > recognition.Source.End
            || TextMatching.EndsQuoted(recognition.Text)
            || recognition.Lexemes.Any(run => run.Range.Start >= end && TextMatching.Normalize(run.Text).Length > 0))
        {
            return null;
        }

        var word = TextMatching.Normalize(recognition.TailStopWord ?? "");
        if (word.Length == 0 || !stopWords.Select(TextMatching.Normalize).Contains(word))
        {
            return null;
        }

        // Steady room noise keeps the utterance open, so only PrefixHead windows see the stop (Mac ce14722). A window cut
        // inside the stop word can report a span inside the body (exe: 30080..47840 at 0.89 while the body ran to 34560),
        // so what runs into the stop must run through it, and the window must be quiet after it.
        // The stop engine timed the stop itself, so a window with no dictation words is quiet from the stop's end.
        if (recognition.Extent == RecognitionExtent.PrefixHead)
        {
            var runs = recognition.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
            if (!QuietTail(recognition, runs.Length > 0 ? Math.Max(end, runs[^1].Range.End) : end)
                || (runs.LastOrDefault(run => run.Range.End > start) is { } into && into.Range.End < end - WindowStopQuietSamples))
            {
                return null;
            }
        }

        var lexemes = recognition.Lexemes.Where(run => run.Range.End <= start).ToImmutableArray();
        return new TailStopDecision(new SampleRange(start, end), recognition.TailStopWord ?? "", recognition.TailStopConfidence.Value, string.Concat(lexemes.Select(run => run.Text)), lexemes);
    }

    // Why: Like Mac's 250 ms fallback without streaming Silero, count uninterrupted quiet observed while decoding.
    private static bool QuietTail(RecognizedUtterance window, long heardUntil) =>
        heardUntil <= window.Source.End - WindowStopQuietSamples || window.TailSilenceSamples >= Segmenter.Rate / 4;
}

public enum StopKind { Standalone, Trailing, Window, Tail, Heard }

// Range: the stop word's samples. TailConfidence: the dedicated recognizer's score, set only for Tail.
public sealed record StopVerdict(StopKind Kind, SampleRange Range, double? TailConfidence = null)
{
    public bool Ends => Kind != StopKind.Heard;
}

// Accepted dedicated tail stop. BodyText is the dictation lexemes that end before Range.Start.
public sealed record TailStopDecision(SampleRange Range, string Word, double Confidence, string BodyText, ImmutableArray<LexicalRun> BodyLexemes);

// ByReading is set only when the reading pass matched; Distance is that match's edit distance.
public sealed record WakePrefix(long WakeEnd, long? BodyStart, WakeWord? ByReading = null, int Distance = 0);

// The words one owner answers to: the default wake words (Owner null) or one windows.actions entry.
public sealed record WakeSet(WakeAction? Owner, WakeWord[] Wakes);

public sealed record WakeVerdict(WakeSet Set, WakePrefix Prefix);

public sealed class DictationSession
{
    private readonly VoiceSwitchConfig config;
    private readonly AutomaticTranscriptPolicy transcriptPolicy;
    private readonly WakeSet[] wakeSets;
    private readonly WakeWord[] allWakes;
    // The set that opened this session; the awaiting branch strips a repeated wake of that same set.
    private WakeSet wakeSet;
    private readonly List<DictationEvent> events = new();
    private Guid sessionId;
    private long? bodyStart;
    private long lastSpeechEnd;
    // Where the end-silence window counts from: never before lastSpeechEnd, and at body start the clock when the body
    // was applied. Recognition completes 0.8-2 s after the audio, and Mac counts silence from the moment the dictation opens.
    private long silenceFrom;
    private long maxEnd;
    private long startTimeoutEnd;
    private long wakeEnd;
    private long wakeSourceEnd;
    private long? targetProbeEnd;
    private bool awaitingBody;
    private bool terminal;

    public DictationSession(VoiceSwitchConfig config)
    {
        this.config = config;
        transcriptPolicy = AutomaticTranscriptPolicy.From(config.Dictation?.NoWakeWord);
        wakeSets = DictationBoundaries.WakeSets(config);
        allWakes = wakeSets.SelectMany(set => set.Wakes).ToArray();
        wakeSet = wakeSets[0];
    }

    public IReadOnlyList<DictationEvent> Events => events;
    // The id DictationAudio and HandoffResult carry; Guid.Empty before a session opens. Sample indices restart with the capture,
    // so this is what joins a session's log lines.
    public Guid SessionId => sessionId;
    public WakeAction? Action => wakeSet.Owner;
    public WakeOrigin Origin { get; private set; } = new(WakeRule.Strict, null);
    public SampleRange? PendingBody => bodyStart is long start && !terminal ? new SampleRange(start, lastSpeechEnd) : null;
    public bool IsActive => bodyStart is not null && !terminal;
    public bool IsAwaitingBody => awaitingBody && !terminal;
    public bool IsTerminal => terminal;
    public long? RequiredAudioStart => bodyStart;
    public long? AwaitingWakeEnd => awaitingBody && !terminal ? wakeEnd : null;
    public long? AwaitingWakeSourceEnd => awaitingBody && !terminal ? wakeSourceEnd : null;
    public long? SilenceDeadline => bodyStart is not null && !terminal ? silenceFrom + MsToSamples((Origin.IsAutomatic ? config.Dictation?.NoWakeWord?.EndSilenceMs : null) ?? config.Dictation?.EndSilenceMs ?? 1200) : null;

    private bool DedicatedStopEnabled => config.Dictation?.DedicatedStopRecognizer == true;

    // The stop the last Apply judged, whether or not it finished the session.
    public StopVerdict? LastStop { get; private set; }

    // now: the capture clock (sample position) when this recognition is applied; it trails the audio by the recognizer's latency.
    public DictationAudio? Apply(RecognizedUtterance recognition, Func<SampleRange, ImmutableArray<short>> copyAudio,
        long now = 0, WakeOrigin? origin = null, long lastSpeechOnset = 0)
    {
        if (terminal)
        {
            events.Add(DictationEvent.Error(FinishReason.StaleRecognition));
            return null;
        }

        // Why: an early recognition can name a different conversation from the completed phrase.
        if (targetProbeEnd is { } end && recognition.Extent != RecognitionExtent.Probe)
        {
            if (recognition.Source.Start >= end || recognition.Source.End < end
                || DictationBoundaries.Verdict(recognition, wakeSets)?.Set != wakeSet)
            {
                Cancel(FinishReason.RecognitionFailed);
                return null;
            }
            targetProbeEnd = null;
        }

        var verdict = !IsActive && !awaitingBody ? DictationBoundaries.Verdict(recognition, wakeSets) : null;
        // Why: An open window cannot exclude a continuation heard during decoding. A closed stop may precede a new wake.
        var resumed = recognition.Extent == RecognitionExtent.PrefixHead && lastSpeechOnset >= recognition.Source.End;
        // Why: The first body may already end with a stop, even in the same utterance as the wake word.
        LastStop = resumed ? null : DictationBoundaries.FindStop(recognition, config.StopWords ?? [], DedicatedStopEnabled,
            recording: IsActive || awaitingBody || verdict?.Prefix.BodyStart is not null);
        if (awaitingBody)
        {
            if (LastStop is { Kind: StopKind.Standalone })
            {
                Cancel(FinishReason.Empty);
                return null;
            }

            if (recognition.Extent == RecognitionExtent.Probe)
            {
                if (DictationBoundaries.Verdict(recognition, wakeSets) is { Prefix.BodyStart: long earlyStart } early && early.Set == wakeSet && earlyStart > wakeEnd)
                {
                    StartBody(earlyStart, recognition.Source.End, now);
                }

                return null;
            }

            var wake = DictationBoundaries.LeadingWake(recognition, wakeSet.Wakes, allWakes) ?? DictationBoundaries.RejectedWake(recognition, wakeSet.Wakes);
            if (wake is { BodyStart: null })
            {
                wakeEnd = Math.Max(wakeEnd, wake.WakeEnd);
                wakeSourceEnd = Math.Max(wakeSourceEnd, recognition.Source.End);
                startTimeoutEnd = Math.Max(wakeEnd, now) + MsToSamples(config.Dictation?.StartTimeoutMs ?? 3000);
                return null;
            }

            // After a probe wake the closed utterance of the same audio still arrives; the wake audio stays out of the body.
            if (wake is null && recognition.Source.End <= wakeEnd)
            {
                return null;
            }

            var start = Math.Max(wake?.BodyStart ?? recognition.Source.Start, wakeEnd);
            return FirstBody(recognition, start, copyAudio, now);
        }

        if (bodyStart is null)
        {
            var wake = verdict?.Prefix;
            if (verdict is not null)
            {
                wakeSet = verdict.Set;
                if (Action?.Target is not null && recognition.Extent == RecognitionExtent.Probe)
                    targetProbeEnd = recognition.Source.End;
            }

            if (wake is null && config.Dictation?.NoWakeWord?.RelaxedReadingDistance2 == true
                && origin?.InputIdleSeconds is >= 0 && double.IsFinite(origin.InputIdleSeconds.Value))
            {
                wake = NoWakePolicy.RelaxedWake(recognition, wakeSets[0].Wakes);
                if (wake is not null) origin = new WakeOrigin(WakeRule.RelaxedD2, origin?.InputIdleSeconds);
            }
            if (wake is null)
            {
                return null;
            }

            Origin = origin ?? new WakeOrigin(WakeRule.Strict, null);
            sessionId = Guid.NewGuid();
            maxEnd = (wake.BodyStart ?? wake.WakeEnd) + SecondsToSamples(config.Dictation?.MaxSeconds ?? config.MaxSeconds ?? 60);
            if (wake.BodyStart is long start)
            {
                return FirstBody(recognition, start, copyAudio, now);
            }

            wakeEnd = wake.WakeEnd;
            wakeSourceEnd = recognition.Source.End;
            startTimeoutEnd = Math.Max(wake.WakeEnd, now) + MsToSamples(config.Dictation?.StartTimeoutMs ?? 3000);
            awaitingBody = true;
            return null;
        }

        // The closed utterance of the same audio follows and carries the stop and speech-end rules.
        if (recognition.Extent == RecognitionExtent.Probe)
        {
            return null;
        }

        if (recognition.Source.Start >= maxEnd)
        {
            return Finish(new SampleRange(bodyStart.Value, Math.Min(lastSpeechEnd, maxEnd)), FinishReason.MaximumDuration, copyAudio);
        }

        if (LastStop is { Ends: true } stop && stop.Range.Start >= bodyStart.Value
            && (stop.Kind != StopKind.Tail || stop.Range.Start > bodyStart.Value))
        {
            return Finish(new SampleRange(bodyStart.Value, stop.Range.Start), FinishReason.StandaloneStop, copyAudio);
        }

        lastSpeechEnd = Math.Min(Math.Max(lastSpeechEnd, recognition.Source.End), maxEnd);
        silenceFrom = Math.Max(silenceFrom, lastSpeechEnd);
        if (lastSpeechEnd >= maxEnd)
        {
            return Finish(new SampleRange(bodyStart.Value, maxEnd), FinishReason.MaximumDuration, copyAudio);
        }

        return null;
    }

    public bool StartAutomatic(SampleRange initialAudio, WakeOrigin origin, long now)
    {
        if (!origin.IsAutomatic || origin.InputIdleSeconds is null or < 0 || !double.IsFinite(origin.InputIdleSeconds.Value)
            || terminal || IsActive || IsAwaitingBody || config.Dictation?.NoWakeWord is not { Valid: true } options) return false;
        if (!(origin.Rule switch { WakeRule.AutoB => options.AutoIdle, WakeRule.Followup => options.Followup,
            WakeRule.RelaxedD2 => options.RelaxedReadingDistance2, _ => false })) return false;
        sessionId = Guid.NewGuid();
        Origin = origin;
        StartBody(initialAudio.Start, initialAudio.End, now);
        return true;
    }

    public bool StartManual(long now, double? idleSeconds)
    {
        if (terminal || IsActive || IsAwaitingBody || config.Dictation is null) return false;
        sessionId = Guid.NewGuid();
        Origin = new(WakeRule.Strict, idleSeconds);
        wakeEnd = wakeSourceEnd = now;
        maxEnd = now + SecondsToSamples(config.Dictation.MaxSeconds ?? config.MaxSeconds ?? 60);
        startTimeoutEnd = now + MsToSamples(config.Dictation.StartTimeoutMs ?? 3000);
        awaitingBody = true;
        return true;
    }

    public bool StartAction(WakeAction action, long now, double? idleSeconds)
    {
        if (!StartManual(now, idleSeconds)) return false;
        wakeSet = wakeSets.FirstOrDefault(set => set.Owner == action) ?? new WakeSet(action, action.Wakes());
        return true;
    }

    public DictationAudio? AdvanceTo(long sampleEnd, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        if (terminal)
        {
            return null;
        }

        if (awaitingBody && sampleEnd >= startTimeoutEnd)
        {
            Cancel(FinishReason.StartTimeout);
            return null;
        }

        if (bodyStart is long start && sampleEnd >= maxEnd)
        {
            var end = Math.Min(maxEnd, Math.Max(start, lastSpeechEnd));
            return Finish(new SampleRange(start, end), FinishReason.MaximumDuration, copyAudio);
        }

        return null;
    }

    public DictationAudio? AdvanceSpeechTo(long speechEnd, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        if (terminal || bodyStart is null)
        {
            return null;
        }

        lastSpeechEnd = Math.Min(Math.Max(lastSpeechEnd, speechEnd), maxEnd);
        silenceFrom = Math.Max(silenceFrom, lastSpeechEnd);
        return lastSpeechEnd >= maxEnd
            ? Finish(new SampleRange(bodyStart.Value, maxEnd), FinishReason.MaximumDuration, copyAudio)
            : null;
    }

    public DictationAudio? FinishSilenceAt(long sampleEnd, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        return SilenceDeadline is long deadline && sampleEnd >= deadline
            ? Finish(FinishReason.Silence, copyAudio)
            : null;
    }

    // Finish pressed after a lone wake word once speech followed it, before the recognizer turned that speech into the body.
    public DictationAudio? FinishHeard(long start, long end, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        if (!IsAwaitingBody)
        {
            return null;
        }

        var stop = Math.Min(end, maxEnd);
        return Finish(new SampleRange(start, Math.Max(start, stop)), FinishReason.FinishCommand, copyAudio);
    }

    public DictationAudio? Finish(FinishReason reason, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        if (terminal)
        {
            return null;
        }

        if (bodyStart is not long start || lastSpeechEnd <= start)
        {
            terminal = true;
            events.Add(DictationEvent.Cancelled(awaitingBody && reason == FinishReason.StartTimeout ? FinishReason.StartTimeout : FinishReason.Empty));
            return null;
        }

        return Finish(new SampleRange(start, lastSpeechEnd), reason, copyAudio);
    }

    public void Cancel(FinishReason reason = FinishReason.CancelCommand)
    {
        terminal = true;
        events.Add(DictationEvent.Cancelled(reason));
    }

    private DictationAudio? Finish(SampleRange range, FinishReason reason, Func<SampleRange, ImmutableArray<short>> copyAudio)
    {
        if (targetProbeEnd is not null)
        {
            Cancel(FinishReason.RecognitionFailed);
            return null;
        }
        terminal = true;
        if (range.IsEmpty)
        {
            events.Add(DictationEvent.Cancelled(FinishReason.Empty));
            return null;
        }

        var audio = new DictationAudio(sessionId, range, copyAudio(range), reason, Action: Action, Origin: Origin, TranscriptPolicy: transcriptPolicy);
        events.Add(DictationEvent.Submitted(sessionId, reason, range));
        return audio;
    }

    private static long SecondsToSamples(double seconds) =>
        checked((long)Math.Round(seconds * Segmenter.Rate, MidpointRounding.AwayFromZero));

    private static long MsToSamples(int ms) =>
        checked((long)Math.Round(ms * Segmenter.Rate / 1000.0, MidpointRounding.AwayFromZero));

    private DictationAudio? FirstBody(RecognizedUtterance recognition, long start, Func<SampleRange, ImmutableArray<short>> copyAudio, long now)
    {
        if (LastStop is not { Ends: true } stop)
        {
            StartBody(start, recognition.Source.End, now);
            return null;
        }

        if (stop.Range.Start <= start)
        {
            Cancel(FinishReason.Empty);
            return null;
        }

        StartBody(start, stop.Range.Start, now);
        return Finish(new SampleRange(start, stop.Range.Start), FinishReason.StandaloneStop, copyAudio);
    }

    private void StartBody(long start, long end, long now)
    {
        bodyStart = start;
        lastSpeechEnd = end;
        silenceFrom = Math.Max(end, now);
        maxEnd = start + SecondsToSamples(config.Dictation?.MaxSeconds ?? config.MaxSeconds ?? 60);
        awaitingBody = false;
        events.Add(DictationEvent.Started(sessionId, new SampleRange(start, end)));
    }
}

public static class Pcm16Wav
{
    public const int Rate = 16000;
    public const short Channels = 1;
    public const short BitsPerSample = 16;
    public const short BlockAlign = 2;
    public const int ByteRate = Rate * BlockAlign;

    public static byte[] Encode(ReadOnlySpan<short> samples)
    {
        var dataLength = checked(samples.Length * 2);
        using var stream = new MemoryStream(44 + dataLength);
        using var writer = new BinaryWriter(stream, Encoding.ASCII, leaveOpen: true);
        writer.Write(Encoding.ASCII.GetBytes("RIFF"));
        writer.Write(36 + dataLength);
        writer.Write(Encoding.ASCII.GetBytes("WAVE"));
        writer.Write(Encoding.ASCII.GetBytes("fmt "));
        writer.Write(16);
        writer.Write((short)1);
        writer.Write(Channels);
        writer.Write(16000);
        writer.Write(ByteRate);
        writer.Write(BlockAlign);
        writer.Write((short)16);
        writer.Write(Encoding.ASCII.GetBytes("data"));
        writer.Write(dataLength);
        foreach (var sample in samples)
        {
            writer.Write(sample);
        }

        writer.Flush();
        return stream.ToArray();
    }

    public static ImmutableArray<short> DecodeStrict(FileInfo file, int maxSamples)
    {
        if (maxSamples <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(maxSamples));
        }

        if (!file.Exists)
        {
            throw new FileNotFoundException("input WAV was not found.", file.FullName);
        }

        var maxBytes = checked(44L + maxSamples * 2L + 4096L);
        if (file.Length < 44 || file.Length > maxBytes)
        {
            throw new InvalidDataException($"input WAV length is outside the supported bounded PCM range: {file.Length} bytes.");
        }

        using var reader = new BinaryReader(file.OpenRead(), Encoding.ASCII);
        if (FourCc(reader) != "RIFF")
        {
            throw new InvalidDataException("input WAV must start with RIFF.");
        }

        var riffSize = ReadUInt32(reader, "RIFF size");
        if (riffSize + 8UL != (ulong)file.Length)
        {
            throw new InvalidDataException("input WAV RIFF size does not match file length.");
        }

        if (FourCc(reader) != "WAVE")
        {
            throw new InvalidDataException("input WAV must be WAVE.");
        }

        short? channels = null;
        int? rate = null;
        short? bits = null;
        short? blockAlign = null;
        int? byteRate = null;
        byte[]? data = null;
        while (reader.BaseStream.Position < reader.BaseStream.Length)
        {
            var chunk = FourCc(reader);
            var length = ReadUInt32(reader, $"{chunk} length");
            if (length > int.MaxValue || reader.BaseStream.Position + (long)length > reader.BaseStream.Length)
            {
                throw new InvalidDataException($"input WAV chunk {chunk} length is invalid.");
            }

            if (chunk == "fmt ")
            {
                if (length < 16)
                {
                    throw new InvalidDataException("input WAV fmt chunk is too short.");
                }

                var formatTag = reader.ReadInt16();
                channels = reader.ReadInt16();
                rate = reader.ReadInt32();
                byteRate = reader.ReadInt32();
                blockAlign = reader.ReadInt16();
                bits = reader.ReadInt16();
                reader.BaseStream.Position += (long)length - 16;
                if (formatTag != 1)
                {
                    throw new InvalidDataException("input WAV must be PCM.");
                }
            }
            else if (chunk == "data")
            {
                if (data is not null)
                {
                    throw new InvalidDataException("input WAV must contain exactly one data chunk.");
                }

                if ((length & 1) == 1 || length / 2 > (ulong)maxSamples)
                {
                    throw new InvalidDataException("input WAV data chunk is not bounded PCM16 data.");
                }

                data = reader.ReadBytes((int)length);
            }
            else
            {
                reader.BaseStream.Position += (long)length;
            }

            if ((length & 1) == 1)
            {
                reader.BaseStream.Position++;
            }
        }

        if (channels != Channels || rate != Rate || bits != BitsPerSample || blockAlign != BlockAlign || byteRate != ByteRate || data is null)
        {
            throw new InvalidDataException("input WAV must be PCM16 mono 16 kHz.");
        }

        var samples = new short[data.Length / 2];
        Buffer.BlockCopy(data, 0, samples, 0, data.Length);
        return samples.ToImmutableArray();
    }

    public static string Sha256Hex(ReadOnlySpan<short> samples)
    {
        var bytes = new byte[samples.Length * 2];
        Buffer.BlockCopy(samples.ToArray(), 0, bytes, 0, bytes.Length);
        return Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
    }

    public static string Sha256Hex(ReadOnlySpan<byte> bytes) =>
        Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();

    private static string FourCc(BinaryReader reader)
    {
        var bytes = reader.ReadBytes(4);
        if (bytes.Length != 4)
        {
            throw new EndOfStreamException("input WAV ended before a chunk id.");
        }

        return Encoding.ASCII.GetString(bytes);
    }

    private static uint ReadUInt32(BinaryReader reader, string name)
    {
        try
        {
            return reader.ReadUInt32();
        }
        catch (EndOfStreamException ex)
        {
            throw new InvalidDataException($"input WAV ended before {name}.", ex);
        }
    }
}
