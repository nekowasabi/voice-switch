using System.Collections.Immutable;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

internal static class VoiceControlTests
{
    public static bool LateCancel()
    {
        var keys = new DictationHotkeys();
        keys.Begin(DictationHotkeys.Load(null));
        if (keys.Take() is not null || !keys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 1)) return false;
        keys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 2);
        keys.RequestAction("other");
        return keys.End() == DictationCommand.Cancel && keys.Take() is null && keys.End() is null;
    }

    public static bool ProbeExcludesPreroll()
    {
        var segmenter = new Segmenter(Config with { EarlyWakeMs = 300, PrerollMs = 300 });
        var probes = new List<int>();
        for (var i = 0; i < 12; i++) segmenter.Push(new float[Segmenter.FrameLength]);
        for (var i = 1; i <= 20; i++)
        {
            segmenter.Push(Enumerable.Repeat(0.1f, Segmenter.FrameLength).ToArray());
            if (segmenter.Probe() != null) probes.Add(i);
        }
        return probes.SequenceEqual([10, 20]);
    }

    private static readonly VoiceSwitchConfig Config = new(["音声入力"], "ja-JP", "wake",
        StopWords: ["ストップ", "入力ストップ"], StopCommand: "stop", Dictation: new());

    private static RecognizedUtterance Heard(params string[] words) =>
        new(1, RecognitionExtent.ClosedUtterance, new(0, 20000), string.Concat(words),
            words.Select((word, i) => new LexicalRun(word, new(i * 2000, (i + 1) * 2000))).ToImmutableArray());

    public static bool FirstBodyStop()
    {
        var store = new SampleStore();
        store.Append(0, Enumerable.Range(0, 20000).Select(n => (short)n).ToArray());
        var breath = new DictationSession(Config);
        var first = breath.Apply(Heard("音声入力", "本文", "入力", "ストップ。"), store.Copy);
        var waiting = new DictationSession(Config);
        waiting.StartManual(0, null);
        var next = waiting.Apply(Heard("本文", "入力", "ストップ"), store.Copy);
        var empty = new DictationSession(Config);
        var none = empty.Apply(Heard("音声入力", "入力", "ストップ"), store.Copy);
        return first is { Reason: FinishReason.StandaloneStop, Range.Start: 2000, Range.End: 4000 }
            && first.Samples[0] == 2000 && first.Samples[^1] == 3999
            && next is { Reason: FinishReason.StandaloneStop, Range.Start: 0, Range.End: 2000 }
            && none is null && empty.IsTerminal;
    }

    public static bool QuotedAndEmbeddedWords()
    {
        var sets = DictationBoundaries.WakeSets(Config);
        var continued = Heard("本文", "入力", "ストップ", "という言葉を消して") with
        {
            TailStop = true, TailStopConfidence = 0.96, TailStopWord = "入力ストップ",
            TailStopStart = 2000, TailStopEnd = 6000
        };
        var quoted = Heard("本文", "「", "入力", "ストップ", "」。");
        var literal = Heard("「入力ストップ」");
        var actual = Heard("「本文」", "入力", "ストップ");
        return DictationBoundaries.Verdict(Heard("「音声入力」", "と書く"), sets) is null
            && TextMatching.Decide("「音声入力」", Config).Kind == "ignore"
            && TextMatching.Decide("「入力ストップ」", Config).Kind == "ignore"
            && DictationBoundaries.TrailingStopRange(Heard("agre", "ed."), ["ed"]) is null
            && DictationBoundaries.TrailingStopRange(Heard("text ", "ed."), ["ed"]) is not null
            && DictationBoundaries.TrailingStopRange(actual, Config.StopWords!) == new SampleRange(2000, 6000)
            && new[] { continued, quoted, literal, Heard("本文", "「入力", "ストップ") }
                .All(heard => Enum.GetValues<RecognitionExtent>().All(extent =>
                    DictationBoundaries.FindStop(heard with { Extent = extent }, Config.StopWords!, true, true) is null));
    }

    public static bool ShortWakePause()
    {
        string[] words = ["音声", "音声入力"];
        var partial = Heard("音声入力") with { Extent = RecognitionExtent.Probe, HadRejectedSpeech = true, TailSilenceSamples = 960 };
        return DictationBoundaries.LeadingWake(Heard("音声", "、", "本文"), words) is { BodyStart: 2000 }
            && DictationBoundaries.LeadingWake(Heard("音声、", "本文"), words) is { BodyStart: 2000 }
            && DictationBoundaries.LeadingWake(Heard("音声", "、本文"), words) is { BodyStart: 2000 }
            && DictationBoundaries.LeadingWake(Heard("音声", "認識。"), words) is null
            && DictationBoundaries.LeadingWake(Heard("音声入力", "の", "設定を開く"), words) is null
            && DictationBoundaries.LeadingWake(Heard("音声入力の設定を開く"), words) is null
            && DictationBoundaries.LeadingWake(Heard("音声入力", "という言葉"), words) is null
            && DictationBoundaries.LeadingWake(Heard("音声入力", "に", "ついて調べて"), words) is null
            && DictationBoundaries.LeadingWake(Heard("音声入力", "、の設定"), words) is { BodyStart: 2000 }
            && DictationBoundaries.LeadingWake(Heard("音声入力", "のどが痛い"), words) is { BodyStart: 2000 }
            && DictationBoundaries.Verdict(partial, DictationBoundaries.WakeSets(Config)) is null;
    }

    public static bool PlaybackChange()
    {
        var device = "headset";
        var applied = new List<string>();
        var reference = new EchoCancelledCapture.PlaybackReference(() => device, id =>
        {
            if (id == "offline") throw new InvalidOperationException("synthetic render endpoint unavailable");
            applied.Add(id);
        });
        reference.Refresh(0);
        device = "speakers";
        for (var ms = 10; ms <= 100; ms += 10) reference.Refresh(ms);
        if (reference.Id != "speakers") return false;
        device = "offline";
        reference.Refresh(200);
        if (reference.Id != "speakers") return false;
        device = "headset";
        reference.Refresh(300);
        return applied.SequenceEqual(["headset", "speakers", "headset"]);
    }

    public static bool ResumedAfterWindow() => DelayedWindow(resume: true) && DelayedWindow(resume: false);

    private static bool DelayedWindow(bool resume)
    {
        var frames = new List<PcmFrame>();
        TestFrames.AddSquare(frames, 4, 0);
        TestFrames.AddSquare(frames, 12, 9000);
        TestFrames.AddSquare(frames, 12, 0);
        TestFrames.AddSquare(frames, 27, 9000);
        if (resume)
        {
            TestFrames.AddSquare(frames, 3, 0);
            TestFrames.AddSquare(frames, 10, 7000);
        }
        TestFrames.AddSquare(frames, 12, 0);
        var config = Config with { MaxSeconds = 0.5, MinSpeechMs = 90, PrerollMs = 60, Dictation = new(MaxSeconds: 60) };
        var observer = new WindowObserver();
        var capture = new FixturePcmCapture(frames, delayAfterFrame: 26) { WaitAfterFrame = observer.Recording.Task.WaitAsync };
        var recognizer = new ScriptedDictationRecognizer(async request =>
        {
            if (request.Id == 1)
                return new(1, request.Extent, request.Range, "音声入力本文",
                    [new("音声入力", new(1920, 3840)), new("本文", new(3840, 7680))]);
            if (request.Extent != RecognitionExtent.PrefixHead)
                return new(request.Id, request.Extent, request.Range, resume ? "という言葉" : "", []);
            await observer.Closed.Task.WaitAsync(TimeSpan.FromSeconds(2));
            var stopEnd = resume ? request.Range.Start + 2400 : request.Range.End;
            return new(request.Id, request.Extent, request.Range, "入力ストップ",
                [new("入力ストップ", new(stopEnd - 1920, stopEnd))]);
        });
        var handoff = new RecordingDictationHandoff();
        var runtime = new WindowsDictationRuntime(config, capture, recognizer, handoff, dryRun: true, observer, wakeReading: value => value);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        return runtime.RunAsync(timeout.Token).GetAwaiter().GetResult() == 0
            && observer.Closed.Task.IsCompleted && recognizer.Requests.Any(r => r.Extent == RecognitionExtent.PrefixHead)
            && handoff.Submissions is [var audio]
            && (resume ? audio.Reason == FinishReason.Silence && audio.Samples.Contains((short)7000)
                : audio.Reason == FinishReason.StandaloneStop && audio.Range.End == 24480);
    }

    private sealed class WindowObserver : IDictationRuntimeObserver
    {
        public readonly TaskCompletionSource Recording = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly TaskCompletionSource Closed = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public void PhaseChanged(DictationPhase phase)
        {
            if (phase == DictationPhase.Recording) Recording.TrySetResult();
        }
        public void RecognitionQueued(RecognitionRequest request, int pending, long retainedStart, long retainedEnd)
        {
            if (request.Id > 1 && request.Extent == RecognitionExtent.ClosedUtterance) Closed.TrySetResult();
        }
    }

    public static bool ActionDuringAutomatic()
    {
        var frames = new List<PcmFrame>();
        TestFrames.AddSquare(frames, 4, 0);
        TestFrames.AddSquare(frames, 12, 9000);
        TestFrames.AddSquare(frames, 10, 0);
        TestFrames.AddSquare(frames, 12, 7000);
        TestFrames.AddSquare(frames, 20, 0);
        var hotkeys = new DictationHotkeys();
        var action = new WakeAction("dev", ["開発に"], "https://example.invalid");
        var config = Config with
        {
            MinSpeechMs = 90, PrerollMs = 60, HangoverMs = 120, Windows = new([action]),
            Dictation = new(EndSilenceMs: 240, NoWakeWord: new(AutoIdle: true))
        };
        var active = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var observer = new PhaseRecorder(phase =>
        {
            if (phase == DictationPhase.Recording && !active.Task.IsCompleted)
            {
                hotkeys.RequestAction("dev");
                active.TrySetResult();
            }
        });
        var capture = new FixturePcmCapture(frames, [15, 25, 41])
        {
            WaitAfterFrame = async token =>
            {
                if (!active.Task.IsCompleted) await Task.WhenAny(active.Task, Task.Delay(1000, token));
                else await Task.Delay(100, token);
            }
        };
        var recognizer = new ScriptedDictationRecognizer(r => Task.FromResult(new RecognizedUtterance(
            r.Id, r.Extent, r.Range, "本文", [new LexicalRun("本文", r.Range)])));
        var handoff = new RecordingDictationHandoff();
        var runtime = new WindowsDictationRuntime(config, capture, recognizer, handoff, dryRun: true, observer,
            hotkeys: hotkeys, readShortcuts: () => null, inputIdleSeconds: () => 0, wakeReading: value => value,
            voicedWindows: _ => 5);
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var code = runtime.RunAsync(timeout.Token).GetAwaiter().GetResult();
        if (code != 0 || !active.Task.IsCompleted || !observer.Phases.Contains(DictationPhase.Waiting)
            || handoff.Submissions is not [var sent]) return false;
        // The runtime attaches phonetic readings to the configured action.
        return sent.Action is { } selected && selected with { WakeReadings = null } == action
            && !sent.Wake.IsAutomatic && sent.Range.Start >= 16 * Segmenter.FrameLength
            && sent.Samples.Contains((short)7000) && sent.Samples.All(x => x is 0 or 7000 or -7000);
    }

    public static bool EarlyAutomaticWake()
    {
        var frames = new List<PcmFrame>();
        TestFrames.AddSquare(frames, 4, 0);
        TestFrames.AddSquare(frames, 12, 9000);
        TestFrames.AddSquare(frames, 20, 0);
        var config = Config with
        {
            MinSpeechMs = 90, PrerollMs = 60, EarlyWakeMs = 10000,
            Dictation = new(NoWakeWord: new(AutoIdle: true))
        };
        var waiting = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var beforeClose = false;
        var capture = new FixturePcmCapture(frames, delayAfterFrame: 17)
        {
            WaitAfterFrame = async token =>
            {
                await Task.WhenAny(waiting.Task, Task.Delay(1500, token));
                beforeClose = waiting.Task.IsCompleted;
            }
        };
        var observer = new PhaseRecorder(phase => { if (phase == DictationPhase.Waiting) waiting.TrySetResult(); });
        var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(
            new RecognizedUtterance(request.Id, request.Extent, request.Range, "音声入力",
                [new LexicalRun("音声入力", new(1920, 7680))], TailSilenceSamples: request.TailSilenceSamples)));
        var handoff = new RecordingDictationHandoff();
        var runtime = new WindowsDictationRuntime(config, capture, recognizer, handoff, dryRun: true, observer,
            inputIdleSeconds: () => 0, wakeReading: value => value, agreedCharacters: _ => Task.FromResult(0));
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        return runtime.RunAsync(timeout.Token).GetAwaiter().GetResult() == 0 && beforeClose
            && !observer.Phases.Contains(DictationPhase.Recording) && handoff.Submissions.Count == 0;
    }
}
