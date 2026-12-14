using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows
{
    // The portable tests never access a live desktop.
    internal static class WindowsVoiceTarget
    {
        public static VoiceTargetField? Resolve(VoiceTarget target, Func<bool> stillCurrent) => throw new PlatformNotSupportedException();
    }
}

internal static class VoiceTargetTests
{
    private const string Destination = """
        {"executablePath":"C:\\Apps\\Chat.exe","windowTitle":"開発","fieldIdentifier":"body","sendButtonIdentifier":"send"}
        """;

    public static bool Config()
    {
        using var temp = new TestRuntime(Directory.CreateTempSubdirectory().FullName, "config.json");
        var path = Path.Combine(temp.Dir, temp.ConfigPath);
        string WithTarget(string target, string extras = "", string other = "") =>
            $$$"""{"wakeWords":["入力"],"command":"wake","dictation":{},"windows":{"actions":[{"name":"dev","wakeWords":["開発用のチャットに"],"target":{{{target}}}{{{extras}}}}{{{other}}}]}}""";
        bool Rejects(string json)
        {
            File.WriteAllText(path, json);
            try { ConfigLoader.Load(path); }
            catch (InvalidDataException) { return true; }
            return false;
        }

        File.WriteAllText(path, WithTarget(Destination));
        var config = ConfigLoader.Load(path);
        return config.Windows?.Actions?.Single().Target == Target && UnknownConfigKeys.In(path).Count == 0
            && !Rejects(WithTarget(Destination.Replace(",\"sendButtonIdentifier\":\"send\"", "")))
            && Rejects(WithTarget(Destination.Replace("sendButtonIdentifier", "sendKey")))
            && Rejects(WithTarget("{}"))
            && Rejects(WithTarget(Destination.Replace(@"C:\\Apps\\", "")))
            && Rejects(WithTarget(Destination.Replace("開発", " ")))
            && Rejects(WithTarget(Destination.Replace("body", "")))
            && Rejects(WithTarget(Destination.Replace("\"send\"", "\"body\"")))
            && Rejects(WithTarget(Destination, ",\"url\":\"alter://message\""))
            && Rejects(WithTarget(Destination, ",\"inputParam\":\"text\""))
            && Rejects(WithTarget(Destination, ",\"tokenEnv\":\"TEST\""))
            && Rejects(WithTarget(Destination, ""","fields":{}"""))
            && Rejects(WithTarget(Destination, ",\"superwhisperMode\":\"voice\""))
            && Rejects(WithTarget(Destination, ",\"shortcut\":\"bad\""))
            && Rejects(WithTarget(Destination, ",\"shortcut\":\"Control+KeyT\"")
                .Replace("\"dictation\":{}", "\"pauseShortcut\":\"Ctrl+KeyT\",\"dictation\":{}"))
            && Rejects(WithTarget(Destination).Replace("開発用のチャットに", "入力ストップ"))
            && Rejects(WithTarget(Destination).Replace("開発用のチャットに", "入、力"))
            && Rejects(WithTarget(Destination, other: """,{"name":"dev","wakeWords":["他"],"url":"alter://x"}"""))
            && Rejects(WithTarget(Destination, other: """,{"name":"x","wakeWords":["開発用のチャットに。"],"url":"alter://x"}"""));
    }

    private static readonly VoiceTarget Target = new(@"C:\Apps\Chat.exe", "開発", "body", "send");
    private static readonly WakeAction Action = new("dev", ["開発用のチャットに"], Target: Target);
    private const string Body = "修正を確認しました";
    private const string Send = "「修正を確認しました」と入れて送信";

    public static bool StrictWake()
    {
        var config = new VoiceSwitchConfig(["入力"], "ja_JP", "wake", Dictation: new(), Windows: new([Action]));
        var sets = DictationBoundaries.WakeSets(config);
        const string wake = "開発用のチャットに";
        var speech = new RecognizedUtterance(1, RecognitionExtent.ClosedUtterance, new(0, 8000), wake + Send,
            [new(wake, new(0, 2000)), new(Send, new(2000, 8000))]);
        var session = new DictationSession(config);
        session.Apply(speech, _ => []);
        var result = session.Finish(FinishReason.Silence, _ => [1]);
        var probe = speech with { Extent = RecognitionExtent.Probe };
        var corrected = new DictationSession(config);
        corrected.Apply(probe, _ => []);
        if (!corrected.IsActive) return false;
        corrected.Apply(speech with { Text = "別室に" + Send, Lexemes = [new("別室に", new(0, 2000)), new(Send, new(2000, 8000))] }, _ => []);
        var pending = new DictationSession(config);
        pending.Apply(probe, _ => []);
        return result?.Action == Action && result.Range.Start == 2000
            && corrected.Finish(FinishReason.Silence, _ => [1]) is null
            && pending.Finish(FinishReason.FinishCommand, _ => [1]) is null
            && DictationBoundaries.Verdict(speech with { HadRejectedSpeech = true }, sets) is null
            && DictationBoundaries.Verdict(speech with { Text = "別の発話", Lexemes = [new("別の発話", new(0, 2000), wake)] }, sets) is null
            && DictationBoundaries.Verdict(speech with { Text = "開発用のチャットは", Lexemes = [new("開発用のチャットは", new(0, 2000))] }, sets) is null;
    }

    public static bool Intent()
    {
        foreach (var correction in new[] { "送信するな。", "送信しなくていい。", "やめて、", "やっぱり別の人に、", "開発用のチャットではなく総務に、" })
            if (VoiceTargetCommand.Parse(correction + "本文と入れて送信") is not null) return false;
        if (VoiceTargetCommand.Parse("「送信するな」と入れて送信") != new VoiceTargetCommand("送信するな", true)) return false;
        foreach (var correction in new[] { "送信はしません。", "送信を保留。", "保留にして", "一旦保留してください。", "いったん送信保留、", "転送は見送ります。", "送りません。", "いいえ、総務に" })
            if (VoiceTargetCommand.Parse(correction + "本文と入れて送信") is not null) return false;
        if (VoiceTargetCommand.Parse("「送信は保留」と入れて送信") != new VoiceTargetCommand("送信は保留", true)) return false;
        foreach (var (phrase, send) in new[] { ("と入れて送ってください", true), ("を入れて送信してください", true),
            ("と入力して送らないでください", false), ("を入力してください", false) })
            if (VoiceTargetCommand.Parse(Body + phrase) != new VoiceTargetCommand(Body, send)) return false;
        foreach (var text in new[] { Send, "『修正を確認しました』と入力して送って", "修正を確認しました と 入れて 送信して。", Send + "！", "、修正を確認しましたと、入れて送信。" })
            if (VoiceTargetCommand.Parse(text) != new VoiceTargetCommand(Body, true)) return false;
        foreach (var text in new[] { "『修正を確認しました』と入れて。送らないで", "修正を確認しましたと入力して、送信しないで。",
            Send + "。やっぱり送らないで", "修正を確認しましたと入れて", "修正を確認しましたと入れて、送信はしないで" })
            if (VoiceTargetCommand.Parse(text) != new VoiceTargetCommand(Body, false)) return false;
        foreach (var text in new[] { "送って", "と入れて送信", "「」と入れて送信", "「本文と入れて送信", Body, Send + "？",
            "送信するのは保留、本文と入れて送信", "転送することは保留、本文と入れて送信", "送信は一旦保留、本文と入れて送信",
            "送信の方は保留、本文と入れて送信", "送信は止めて、本文と入れて送信", "送信をお待ちください、本文と入れて送信",
            "列室に昨日の修正と入れて送信", "別質に確認と入れて送信",
            Send + "という指示", Send + "。やっぱり取消", Send + "。取り消して", Send + "。送信しないで。送信",
            Body + "と入れて送信と入れて送信", "取り消して。" + Send, "違う会話に「本文」と入れて送信",
            "いや、別室に修正を確認しましたと入れて送信", "別 室 に、本文と入れて", "送信しないで、本文と入れて送信",
            Send + "ください", Send + "してください？", "本文を入力して送ってください。やっぱり取消" })
            if (VoiceTargetCommand.Parse(text, ["別室に"]) is not null) return false;
        return VoiceTargetCommand.Parse("「A、B! と入れて送信」と入れて") == new VoiceTargetCommand("A、B! と入れて送信", false)
            && VoiceTargetCommand.Parse("「送らないで」と入れて送信") == new VoiceTargetCommand("送らないで", true)
            && VoiceTargetCommand.Parse("「別室にいます」と入れて", ["別室に"]) == new VoiceTargetCommand("別室にいます", false)
            && VoiceTargetCommand.Parse("別室で確認しますと入れて", ["別室に"]) == new VoiceTargetCommand("別室で確認します", false)
            && VoiceTargetCommand.Parse("明日に変更と入れて", ["別室に"]) == new VoiceTargetCommand("明日に変更", false);
    }

    private sealed class Fixture
    {
        public readonly DictationHistory History = new();
        public readonly FixedResultHandoff Other = new(HandoffStatus.Transcribed);
        public readonly List<string> Attempts = [];
        public readonly CancellationTokenSource Cancel = new();
        public readonly VoiceTargetHandoff Handoff;
        public DictationAudio Audio = new(Guid.NewGuid(), new(0, 2), [1, 2], Action: Action) { TargetSpeakerAccepted = true, TargetInputTick = 1234 };
        public RecognizedUtterance Speech = new(1, RecognitionExtent.ClosedUtterance, new(0, 2), Send, []);
        public string Text = "";
        public bool Focused;
        public Action AfterWrite = () => { };
        public Func<int, VoiceTargetField, VoiceTargetField?> Change = (_, field) => field;
        private int lookups;

        public Fixture() => Handoff = new(Other, (_, _) => Task.FromResult(Speech), (target, _) => Resolve(target), History);

        private VoiceTargetField? Resolve(VoiceTarget target)
        {
            if (target.ExecutablePath != Target.ExecutablePath || target.WindowTitle != Target.WindowTitle
                || target.FieldIdentifier != Target.FieldIdentifier) return null;
            return Change(++lookups, new((10, 20, "field", target.SendButtonIdentifier, 1234), Focused, Text,
                () => { Attempts.Add("focus"); Focused = true; },
                value => { Attempts.Add("write"); Text = value; AfterWrite(); },
                target.SendButtonIdentifier is null ? null : () => Attempts.Add("send")));
        }

        public HandoffStatus Run() => Handoff.SubmitAsync(Audio, Cancel.Token).GetAwaiter().GetResult().Status;
    }

    public static bool Delivery()
    {
        foreach (var slope in new[] { 440, 0, -180 })
        foreach (var gap in new[] { 60, 300, 900, 960, 1020, 1080, 2100 })
        {
            var f = new Fixture();
            var tone = Enumerable.Range(0, 8000).Select(i =>
            {
                var t = i / 16000.0;
                var tail = Math.Max(0, t - 0.28);
                return (short)(3277 * Math.Sin(2 * Math.PI * (165 * t + slope * tail * tail / 2)));
            });
            f.Audio = f.Audio with { Samples = [.. tone, .. new short[gap * 16]] };
            var status = f.Run();
            if (f.History.Select(f.Audio.SessionId) != Body) return false;
            if (slope > 0 ? status != HandoffStatus.RecordedLocally || f.Attempts.Count != 0
                : status != HandoffStatus.Transcribed || f.Attempts is not ["focus", "write", "send"]) return false;
        }
        var sent = new Fixture();
        if (sent.Run() != HandoffStatus.Transcribed || sent.Run() != HandoffStatus.RecordedLocally
            || sent.Attempts is not ["focus", "write", "send"] || sent.Text != Body
            || sent.Other.Count != 0 || sent.History.Select(sent.Audio.SessionId) != Body) return false;
        var draft = new Fixture();
        draft.Speech = draft.Speech with { Text = Send + "。やっぱり送らないで" };
        if (draft.Run() != HandoffStatus.Transcribed || draft.Attempts is not ["write"] || draft.Text != Body
            || draft.Focused || draft.Other.Count != 0) return false;
        var ordinary = new Fixture();
        ordinary.Audio = ordinary.Audio with { Action = null };
        return ordinary.Run() == HandoffStatus.Transcribed && ordinary.Other.Count == 1 && ordinary.Attempts.Count == 0;
    }

    public static bool StopsSafely()
    {
        foreach (var password in new bool?[] { false, true, null })
        for (var mask = 0; mask < 16; mask++)
        {
            var writable = VoiceTargetField.CanWrite(password, (mask & 1) != 0, (mask & 2) != 0, (mask & 4) != 0, (mask & 8) != 0);
            if (writable != (password == false && mask == 3)) return false;
        }
        foreach (var blocked in new Action<Fixture>[]
        {
            f => f.Audio = f.Audio with { TargetSpeakerAccepted = false },
            f => f.Audio = f.Audio with { Origin = new(WakeRule.AutoB, 1) },
            f => f.Audio = f.Audio with { Reason = FinishReason.CancelCommand },
        })
        {
            var f = new Fixture();
            blocked(f);
            if (f.Run() != HandoffStatus.NoResult || f.Attempts.Count != 0 || f.Other.Count != 0 || f.History.Snapshot().Count != 0) return false;
        }
        var guards = new Action<Fixture>[]
        {
            f => f.Text = "draft",
            f => f.Speech = f.Speech with { HadRejectedSpeech = true },
            f => f.Audio = f.Audio with { TargetInputTick = 1233 },
            f => f.Audio = f.Audio with { TargetInputTick = null },
            f => f.Audio = f.Audio with { Reason = FinishReason.MaximumDuration },
            f => f.Audio = f.Audio with { Action = Action with { Target = Target with { SendButtonIdentifier = null } } },
            f => f.Change = (_, _) => null,
            f => f.Change = (_, _) => throw new InvalidOperationException("ambiguous"),
        };
        foreach (var guard in guards)
        {
            var f = new Fixture();
            guard(f);
            if (f.Run() != HandoffStatus.RecordedLocally || f.Attempts.Count != 0 || f.Other.Count != 0
                || f.History.Select(f.Audio.SessionId) != Body) return false;
        }
        foreach (var step in new[] { 2, 3 })
        foreach (var change in new Func<VoiceTargetField, VoiceTargetField?>[]
        {
            _ => null,
            field => field with { Identity = (10, 21, "field", "send", 1234) },
            field => field with { Identity = (10, 20, "other", "send", 1234) },
            field => field with { Identity = (10, 20, "field", "other", 1234) },
            field => field with { Identity = (10, 20, "field", "send", 1235) },
            field => field with { Focused = false },
            field => field with { Value = "changed" },
        })
        {
            var f = new Fixture { Change = (n, field) => n == step ? change(field) : field };
            if (f.Run() != HandoffStatus.RecordedLocally || f.Other.Count != 0 || f.History.Select(f.Audio.SessionId) != Body
                || (step == 2 ? f.Attempts is not ["focus"] : f.Attempts is not ["focus", "write"])) return false;
        }
        foreach (var reset in new Action<Fixture>[] { f => f.Cancel.Cancel(), f => f.History.Clear() })
        {
            var f = new Fixture();
            f.AfterWrite = () => reset(f);
            if (f.Run() != HandoffStatus.RecordedLocally || f.Attempts is not ["focus", "write"] || f.Other.Count != 0) return false;
        }
        var invokes = 0;
        var uncertain = new Fixture { Change = (n, field) => n == 3
            ? field with { Send = () => { invokes++; throw new InvalidOperationException("unknown result"); } } : field };
        if (uncertain.Run() != HandoffStatus.RecordedLocally) return false;
        uncertain.History.Clear();
        uncertain.Text = "";
        return uncertain.Run() == HandoffStatus.RecordedLocally && invokes == 1
            && uncertain.Other.Count == 0 && uncertain.Attempts is ["focus", "write"];
    }

    public static bool Runtime(VoiceSwitchConfig config, IReadOnlyList<PcmFrame> frames)
    {
        var fixture = new Fixture();
        var phase = new PhaseRecorder();
        var recognizer = new ScriptedDictationRecognizer(request =>
        {
            var start = request.Range.Start;
            var wake = Action.WakeWords[0];
            return Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, wake + Send,
                [new(wake, new(start, start + 1600)), new(Send, new(start + 1600, request.Range.End))]));
        });
        var runtime = new WindowsDictationRuntime(config with { Windows = new([Action]) }, new FixturePcmCapture(frames),
            recognizer, fixture.Handoff, dryRun: false, observer: phase, wakeReading: word => word, micInUseBy: _ => null,
            lastInputTick: () => 1234);
        using var cancellation = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        if (runtime.RunAsync(cancellation.Token).GetAwaiter().GetResult() != 0 || cancellation.IsCancellationRequested
            || phase.Deliveries is not [DeliveryState.Processing, DeliveryState.Done]
            || fixture.Attempts is not ["focus", "write", "send"] || fixture.Text != Body || fixture.Other.Count != 0) return false;

        using var temp = new TestRuntime(Directory.CreateTempSubdirectory().FullName, "config.json");
        var launches = 0;
        var direct = new RegisteredSuperwhisperHandoff(temp.Dir, temp.Dir, startProcess: _ => { launches++; return null; });
        var result = direct.SubmitAsync(fixture.Audio, CancellationToken.None).GetAwaiter().GetResult();
        return result.Status == HandoffStatus.FailedBeforeDispatch && launches == 0 && Directory.GetFiles(temp.Dir, "*.wav").Length == 0;
    }
}
