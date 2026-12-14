using System.Collections.Concurrent;
using System.Collections.Immutable;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows;

public sealed record PcmFrame(long Start, ImmutableArray<short> Samples);

public interface IPcmCapture : IAsyncDisposable
{
    IAsyncEnumerable<PcmFrame> ReadFramesAsync(CancellationToken cancellation);
}

public sealed record RecognitionProcessIdentity(int ProcessId, DateTimeOffset StartTimeUtc);

public sealed record RecognitionDiagnostic(
    RecognitionRequest Request,
    DateTimeOffset StartTime,
    long ElapsedMilliseconds,
    long? ChildCpuMilliseconds,
    int? ChildProcessId = null,
    bool Running = false,
    RecognitionProcessIdentity? ChildProcess = null);

public interface IDictationRuntimeObserver
{
    void RecognitionQueued(RecognitionRequest request, int pending, long retainedStart, long retainedEnd);
    // Called on the runtime thread after a frame or recognition batch changes the phase; Ended -> Idle is not reported.
    void PhaseChanged(DictationPhase phase) { }
    // Called just before every PhaseChanged: the action the wake word chose while Waiting or Recording, null otherwise,
    // so a HUD never keeps an icon left from an earlier action.
    void ActionIcon(WakeAction? action) { }
    // A stop word or finish key just ended the recording, before the handoff starts. Return true when a sound was played so the runtime ignores the microphone briefly.
    bool PlayStopSound() => false;

    // Lone wake word only. Return true when a sound was played so the runtime ignores the microphone briefly.
    // action: the wake word chose an action, which rings its own chime so the mode is known by ear.
    bool PlayWakeSound(bool action) => false;

    // Mac HUD DeliveryState: Processing when a handoff begins, then exactly one of the others when it ends.
    void DeliveryChanged(DeliveryState state) { }
    // Separate from the earlier handoff's delivery so its completion cannot clear the warning.
    void HandoffBusy() { }
}

public enum DeliveryState
{
    Processing,
    Done,
    // No Superwhisper result, or the handoff threw.
    Failed,
    // A gate dropped it, or it went to local history only.
    Dropped
}

public sealed class WindowsDictationRuntime
{
    private const int MaxPendingRecognition = 8;
    private const int MaxPendingProbes = 2;
    private VoiceSwitchConfig config;
    private readonly IPcmCapture capture;
    private readonly IDictationRecognizer recognizer;
    private readonly IDictationHandoff handoff;
    private readonly IDictationRuntimeObserver? observer;
    private readonly bool dryRun;
    private readonly Func<nint> foregroundWindow;
    private readonly DictationHotkeys? hotkeys;
    private readonly Func<string?> readShortcuts;
    // Mac ConfigFile.reloadIfChanged: a new valid config, or null when the file is unchanged or invalid.
    private readonly Func<VoiceSwitchConfig?> reloadConfig;
    private readonly Func<nint, string?> windowProcess;
    private readonly Func<IReadOnlyCollection<string>, string?> micInUseBy;
    private readonly Func<string, string?>? wakeReading;
    private readonly Func<IReadOnlyCollection<string>, string?> automaticMicInUseBy;
    private readonly Func<double?> inputIdleSeconds;
    private readonly Func<uint?> lastInputTick;
    private readonly Func<ImmutableArray<short>, int> voicedWindows;
    // Characters two recognizers share for a recording (WordAgreement.CountAsync); null skips the check, as an unavailable recognizer does.
    private readonly Func<ImmutableArray<short>, Task<int>>? agreedCharacters;
    // Mac Dictation.confirmed: an automatic session records from its first sound but shows 録音中 only once the recognizers
    // agreed on words in it, so a cough no longer flashes it. Checked beside the loop after every further second of body.
    private Guid confirmedSession;
    // How far the word agreement and the stop window have looked. checkedSamples counts body samples as on Mac;
    // stopCheckedSamples is a capture position, the end of the last stop window, so no session resets it.
    private long checkedSamples;
    private long stopCheckedSamples;
    private (Guid Session, Task<bool> Agreed)? wordCheck;
    private readonly SampleStore originalStore;
    private readonly SampleStore analysisStore;
    private readonly Segmenter segmenter;
    private long idleRetainSamples;
    private long nextRecognitionId;
    private long eligibleRecognitionStart;
    private Task? inflight;
    private Task? localInflight;
    private CancellationToken localCancellation;
    // The phrase the user is speaking: voiced frames joined across gaps up to the hangover, which the VAD alone splits into short runs.
    private Phrase? phrase;
    private long followupUntil;
    private bool lastVadSpeech;
    private string? lastSilenceDiagnosticKey;
    private DictationPhase shownPhase;
    private bool endedByUser;
    private long? stopProbeEnd;
    private nint target;
    private string? lastAutomaticSkip;
    private long nextAutomaticMicCheck;
    // Mac heardSpeech: once the voice after the wake word is heard it stays heard, so a repeated wake word keeps 録音中.
    private bool heardAfterWake;
    // Frames before this sample index carry our own confirmation sound, which must not count as the text starting.
    private long deafUntil;
    // Sample positions where the VAD went from quiet to speech, oldest first, pruned with the store.
    private readonly List<long> speechOnsets = new();

    public WindowsDictationRuntime(
        VoiceSwitchConfig config,
        IPcmCapture capture,
        IDictationRecognizer recognizer,
        IDictationHandoff handoff,
        bool dryRun,
        IDictationRuntimeObserver? observer = null,
        Func<nint>? foregroundWindow = null,
        DictationHotkeys? hotkeys = null,
        Func<string?>? readShortcuts = null,
        Func<VoiceSwitchConfig?>? reloadConfig = null,
        Func<nint, string?>? windowProcess = null,
        Func<IReadOnlyCollection<string>, string?>? micInUseBy = null,
        Func<string, string?>? wakeReading = null,
        Func<double?>? inputIdleSeconds = null,
        Func<ImmutableArray<short>, int>? voicedWindows = null,
        Func<ImmutableArray<short>, Task<int>>? agreedCharacters = null,
        Func<uint?>? lastInputTick = null)
    {
        this.voicedWindows = voicedWindows ?? SpeechGate.VoicedWindows;
        this.agreedCharacters = agreedCharacters;
        this.wakeReading = wakeReading;
        this.inputIdleSeconds = inputIdleSeconds ?? InputActivity.IdleSeconds;
        this.lastInputTick = lastInputTick ?? InputActivity.LastInputTick;
        config = WithWakeReadings(config);
        this.config = config;
        this.capture = capture;
        this.recognizer = recognizer;
        this.handoff = handoff;
        this.observer = observer;
        this.dryRun = dryRun;
        this.foregroundWindow = foregroundWindow ?? (() => 0);
        this.hotkeys = hotkeys;
        this.readShortcuts = readShortcuts ?? ReadSuperwhisperPreferences;
        this.reloadConfig = reloadConfig ?? (() => null);
        this.windowProcess = windowProcess ?? ProcessOfWindow;
        this.micInUseBy = micInUseBy ?? MicInUse.By;
        automaticMicInUseBy = micInUseBy ?? MicInUse.BlockingAutomatic;
        originalStore = new SampleStore(RetainedSamples(config, 10));
        analysisStore = new SampleStore(RetainedSamples(config, 10));
        // Mac parity: the segmenter caps at the top-level maxSeconds (2.5 s) so steady room noise is judged within seconds;
        // the body length is the session's dictation.maxSeconds. Capping here at 60 s left the VAD deaf for a minute per lock.
        segmenter = new Segmenter(config) { AdaptFloor = true };
        idleRetainSamples = RetainedSamples(config, 2);
    }

    private static long RetainedSamples(VoiceSwitchConfig config, double extraSeconds) =>
        checked((long)((config.Dictation?.MaxSeconds ?? config.MaxSeconds ?? 60) + extraSeconds) * (long)Segmenter.Rate);

    public async Task<int> RunAsync(CancellationToken cancellation)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        localCancellation = linked.Token;
        var frames = Channel.CreateBounded<AnalysisFrame>(new BoundedChannelOptions(64)
        {
            FullMode = BoundedChannelFullMode.Wait,
            SingleReader = true,
            SingleWriter = true
        });
        var recognitions = Channel.CreateUnbounded<RecognitionOutcome>(new UnboundedChannelOptions
        {
            SingleReader = true,
            SingleWriter = false
        });
        var requests = Channel.CreateBounded<RecognitionWork>(new BoundedChannelOptions(MaxPendingRecognition)
        {
            FullMode = BoundedChannelFullMode.Wait,
            SingleReader = true,
            SingleWriter = true
        });

        var captureTask = Task.CompletedTask;
        var recognitionTask = PumpRecognitionAsync(requests.Reader, recognitions.Writer, linked.Token);
        var pending = new Dictionary<long, RecognitionWork>();
        var lastLiveSpeechEnd = 0L;
        var captureFlushed = false;
        try
        {
            Log.Info("dictation: Windows PCM capture, finite SAPI recognition, and Superwhisper file handoff are enabled");
            LogTiming();
            if (dryRun)
            {
                Log.Info("dictation dry-run: WAV creation and external app launch are suppressed");
            }

            var session = new DictationSession(config);
            var captureDone = false;
            // Why: Cold log initialization can outlast the gap before the body and batch the first two HUD phases.
            captureTask = PumpCaptureAsync(frames.Writer, linked.Token);
            while (!linked.IsCancellationRequested)
            {
                var frameReady = captureDone
                    ? Task.FromResult(false)
                    : frames.Reader.WaitToReadAsync(linked.Token).AsTask();
                var recognitionReady = recognitions.Reader.WaitToReadAsync(linked.Token).AsTask();
                if (captureDone)
                {
                    await recognitionReady;
                }
                else
                {
                    _ = await Task.WhenAny(frameReady, recognitionReady);
                }

                if (frameReady.IsFaulted)
                {
                    await frameReady;
                }

                if (recognitionReady.IsFaulted)
                {
                    await recognitionReady;
                }
                if (frameReady.IsCompletedSuccessfully && !frameReady.Result)
                {
                    captureDone = true;
                    if (!captureFlushed)
                    {
                        if (!FlushOpenUtterance(requests.Writer, pending))
                        {
                            session.Cancel(FinishReason.Overflow);
                            return 1;
                        }

                        captureFlushed = true;
                    }

                    requests.Writer.TryComplete();
                }

                if (frameReady.IsCompletedSuccessfully && frameReady.Result)
                {
                    while (frames.Reader.TryRead(out var frame))
                    {
                        if (!ProcessFrame(frame, ref session, requests.Writer, pending, ref lastLiveSpeechEnd))
                        {
                            session.Cancel(FinishReason.Overflow);
                            return 1;
                        }

                        if (ApplyHotkey(ref session, pending, lastLiveSpeechEnd))
                        {
                            TrimStore(session, pending);
                            continue;
                        }

                        // Superwhisper started recording after this automatic session opened, so the speech is the user's own
                        // Superwhisper dictation. Handing our copy off as a file while Superwhisper transcribes it fails with
                        // "Transcription in progress" (2026-10-31 22:47). ponytail: polled every 250 ms of audio.
                        if (session.Origin.IsAutomatic && session.IsActive && frame.Start >= nextAutomaticMicCheck)
                        {
                            nextAutomaticMicCheck = frame.Start + (long)Segmenter.Rate / 4;
                            if (AutomaticMicBlock() is { } busy)
                            {
                                Log.Info($"dictation cancelled: {busy} {Sid(session)}");
                                session.Cancel();
                                session = ResetSession(pending, analysisStore.Next);
                                TrimStore(session, pending);
                                continue;
                            }
                        }

                        if (pending.Count == 0 && session.AwaitingWakeSourceEnd is long wakeSourceEnd && lastLiveSpeechEnd <= wakeSourceEnd)
                        {
                            if (session.AdvanceTo(analysisStore.Next, originalStore.Copy) is not null)
                            {
                                session = ResetSession(pending, analysisStore.Next);
                                TrimStore(session, pending);
                                continue;
                            }

                            if (session.IsTerminal)
                            {
                                session = ResetSession(pending, analysisStore.Next);
                                TrimStore(session, pending);
                                continue;
                            }
                        }

                        if (pending.Count == 0 && session.AdvanceSpeechTo(lastLiveSpeechEnd, originalStore.Copy) is { } advanced)
                        {
                            Submit(advanced);
                            session = ResetSession(pending, advanced.Range.End);
                            TrimStore(session, pending);
                            continue;
                        }

                        if (TryFinishSilence(session, pending))
                        {
                            session = ResetSession(pending, eligibleRecognitionStart);
                            TrimStore(session, pending);
                        }

                        if (session.IsTerminal)
                        {
                            session = ResetSession(pending, analysisStore.Next);
                        }

                        TrimStore(session, pending);
                    }
                }

                if (recognitionReady.IsCompletedSuccessfully && recognitionReady.Result)
                {
                    while (recognitions.Reader.TryRead(out var outcome))
                    {
                        if (outcome.Recognition is { Extent: RecognitionExtent.PrefixHead } window && lastLiveSpeechEnd <= window.Source.End)
                        {
                            outcome = outcome with { Recognition = window with { TailSilenceSamples = analysisStore.Next - window.Source.End } };
                        }
                        var pendingBefore = pending.Count;
                        var wakeOrigin = outcome.Recognition is { } candidate ? RecognitionOrigin(session, candidate) : session.Origin;
                        // Queued for audio a reset session owned: a stop window or probe from the dictation a hotkey just ended.
                        var stale = !pending.ContainsKey(outcome.Work.Request.Id) || outcome.Work.Request.Range.Start < eligibleRecognitionStart
                            || (outcome.Work.BodyTail && !session.IsActive && !session.IsAwaitingBody);
                        if (outcome.Recognition is { } observed)
                        {
                            var origin = wakeOrigin;
                            if (!session.IsActive && !session.IsAwaitingBody && observed.Extent == RecognitionExtent.ClosedUtterance && !stale)
                                WakeMissLabel.Observe(outcome.Work.Request.Id, origin);
                            var leadingWake = DictationBoundaries.LeadingWake(observed, config.Wakes()) is not null;
                            var stopRange = DictationBoundaries.StandaloneStopRange(observed, config.StopWords ?? []);
                            // Mac logs "heard:" for what it transcribes while idle and never transcribes the body. Here a body longer
                            // than the segmenter cap arrives as PrefixHead and stays private; a closed utterance inside a session is
                            // a stop-word candidate, so its text, grammar and confidence are logged to make stop misses tunable.
                            // The tail of an over-cap body is body text too and stays private like its head, and so does a
                            // stale one: the session that owned its audio is gone by the time it completes.
                            var heard = config.Dictation?.NoWakeWord?.Enabled == true || outcome.Work.BodyTail
                                || config.Windows?.Actions?.Any(item => item.Target is not null) == true
                                || (session.IsActive || session.IsAwaitingBody || stale) && observed.Extent != RecognitionExtent.ClosedUtterance
                                ? $" textLen={TranscriptShape.Length(observed.Text)} filler={(TranscriptShape.IsFiller(observed.Text) ? 1 : 0)} conf={(observed.Confidence is double shapeConf ? shapeConf.ToString("0.00", CultureInfo.InvariantCulture) : "-")} rejectedLen={(observed.RejectedText is { } rejectedShape ? TranscriptShape.Length(rejectedShape) : 0)}"
                                : $" text=\"{observed.Text}\" conf={(observed.Confidence is double conf ? conf.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) : "-")}{(observed.RejectedText is { } rejectedText ? $" rejectedText=\"{rejectedText}\"" : "")} grammar={(observed.FromStopGrammar ? "stop" : "dictation")} reading=\"{string.Join(' ', observed.Lexemes.Where(lexeme => lexeme.Reading is not null).Select(lexeme => lexeme.Reading))}\"{(observed.Alternates.IsDefaultOrEmpty ? "" : $" alts=\"{string.Join('|', observed.Alternates.Select(alternate => $"{alternate.Text}/{alternate.Reading}"))}\"")}";
                            Log.Info($"dictation recognition: complete id={outcome.Work.Request.Id} extent={outcome.Work.Request.Extent} range={outcome.Work.Request.Range.Start}..{outcome.Work.Request.Range.End} rejected={observed.HadRejectedSpeech} leadingWake={leadingWake} standaloneStop={stopRange is not null} stopRange={(stopRange is null ? "-" : $"{stopRange.Value.Start}..{stopRange.Value.End}")}{WindowStopLog(observed)} pendingBefore={pendingBefore}{heard}{TailStopLog(observed)} {origin.Fields} {Sid(session)}");
                        }

                        pending.Remove(outcome.Work.Request.Id);
                        if (stale)
                        {
                            if (outcome.Recognition is { } late)
                            {
                                var staleStop = DictationBoundaries.StandaloneStopRange(late, config.StopWords ?? []) is not null;
                                Log.Info($"dictation recognition: stale id={outcome.Work.Request.Id} range={outcome.Work.Request.Range.Start}..{outcome.Work.Request.Range.End} standaloneStop={staleStop}{TailStopLog(late)} eligibleStart={eligibleRecognitionStart}");
                            }

                            continue;
                        }

                        stopProbeEnd = null;
                        // Mac drops a failed probe and keeps listening; resetting here would also discard the closed utterance of the same audio.
                        if (outcome.Error is not null && outcome.Work.Request.Extent == RecognitionExtent.Probe)
                        {
                            Log.Info($"dictation recognition: probe failed id={outcome.Work.Request.Id}: {ErrorDetail(outcome.Error, wakeOrigin)}");
                            continue;
                        }

                        if (outcome.Error is not null)
                        {
                            Log.Info($"dictation recognition failed: {ErrorDetail(outcome.Error, wakeOrigin)}");
                            // Once the body is open the recognizer only listens for a stop word; the body audio is in the
                            // store and the VAD still ends it by silence, so a failure must not throw the dictation away.
                            if (session.IsActive)
                            {
                                if (pending.Count == 0 && session.AdvanceSpeechTo(lastLiveSpeechEnd, originalStore.Copy) is { } kept)
                                {
                                    Submit(kept);
                                    session = ResetSession(pending, kept.Range.End);
                                }
                            }
                            else
                            {
                                session.Cancel(FinishReason.RecognitionFailed);
                                session = ResetSession(pending, outcome.Work.Request.Range.End);
                            }

                            TrimStore(session, pending);
                            continue;
                        }

                        // The automatic session opens on voice activity before the recognizer can see a wake word, so a spoken
                        // wake word replaces it with the dictation the user asked for.
                        if (session.Origin.IsAutomatic && session.IsActive
                            && DictationBoundaries.Verdict(outcome.Recognition!, DictationBoundaries.WakeSets(config)) is not null)
                        {
                            Log.Info($"dictation session: automatic replaced by wake word id={outcome.Work.Request.Id} {Sid(session)}");
                            session.Cancel(FinishReason.CancelCommand);
                            session = ResetSession(pending, outcome.Work.Request.Range.Start);
                            wakeOrigin = RecognitionOrigin(session, outcome.Recognition!);
                        }

                        var wasActive = session.IsActive;
                        var wasAwaiting = session.IsAwaitingBody;
                        var wasIdle = !wasActive && !wasAwaiting;
                        var audio = session.Apply(outcome.Recognition!, originalStore.Copy, analysisStore.Next, wakeOrigin, speechOnsets.LastOrDefault());
                        if (session.LastStop is { Kind: StopKind.Heard } heardStop && speechOnsets.LastOrDefault() < heardStop.Range.End)
                            stopProbeEnd = outcome.Work.Request.Range.End;
                        var effectiveStop = session.LastStop is { Ends: true } verdict ? verdict : null;

                        if (wasIdle && !session.IsActive && !session.IsAwaitingBody && outcome.Work.Request.Extent == RecognitionExtent.PrefixHead)
                        {
                            RebaseFloor($"id={outcome.Work.Request.Id}");
                        }

                        // A tail stop in the same utterance that opens the body finishes inside Apply, so the
                        // session is already terminal here. The window in front is still the one the wake landed in.
                        if (wasIdle && (session.IsActive || session.IsAwaitingBody || audio is not null))
                        {
                            // Superwhisper pastes into whatever is frontmost, so remember where the user was when the wake word landed.
                            target = foregroundWindow();
                            JournalNotes.Note(session.SessionId, focus: FocusOfWindow(target));
                            if ((session.Origin.IsAutomatic ? AutomaticMicBlock() ?? AutomaticForegroundSkipReason(target) : SkipReason(target, session.Action)) is { } skipped)
                            {
                                Log.Info(skipped);
                                session = ResetSession(pending, outcome.Recognition!.Source.End);
                                TrimStore(session, pending);
                                continue;
                            }

                            hotkeys?.Begin(DictationHotkeys.Load(readShortcuts()));
                        }

                        var probe = outcome.Work.Request.Extent == RecognitionExtent.Probe;
                        var prefix = DictationBoundaries.Verdict(outcome.Recognition!, DictationBoundaries.WakeSets(config))?.Prefix;
                        var byReading = config.Dictation?.NoWakeWord?.Enabled == true ? "" : session.Action is { } action ? $" action={action.Name}"
                            : prefix?.ByReading is { } readingWake ? $" via=reading d={prefix.Distance} wake=\"{readingWake.Reading}\"" : "";
                        if (probe && wasIdle && (session.IsActive || session.IsAwaitingBody))
                        {
                            Log.Info($"dictation session: early-wake id={outcome.Work.Request.Id} tail={outcome.Work.Request.TailSilenceSamples * 1000 / (long)Segmenter.Rate}ms{byReading} {Sid(session)}");
                        }

                        if (wasIdle && session.IsAwaitingBody)
                        {
                            var via = config.Dictation?.NoWakeWord?.Enabled == true ? "" : prefix is not null || session.Action is not null ? byReading : $" via=rejected conf={outcome.Recognition!.Confidence:0.00} rejectedText=\"{outcome.Recognition.RejectedText}\"";
                            Log.Info($"dictation session: wake-only id={outcome.Work.Request.Id} source={outcome.Work.Request.Range.Start}..{outcome.Work.Request.Range.End}{via} {Sid(session)}");
                        }
                        else if (!wasActive && session.PendingBody is { } started)
                        {
                            Log.Info($"dictation session: body-start id={outcome.Work.Request.Id} range={started.Start}..{started.End}{byReading} {Sid(session)}");
                        }
                        else if (wasIdle && effectiveStop is { Range: var ignored } && audio is null && !session.IsActive && !session.IsAwaitingBody)
                        {
                            Log.Info($"dictation session: ignored-stop-no-active id={outcome.Work.Request.Id} stopRange={ignored.Start}..{ignored.End}");
                        }
                        else if (wasAwaiting && effectiveStop is not null && audio is null && session.IsTerminal)
                        {
                            Log.Info($"dictation session: stop-while-waiting id={outcome.Work.Request.Id} {Sid(session)}");
                            endedByUser = true;
                        }

                        if (audio is not null)
                        {
                            if (audio.Reason == FinishReason.StandaloneStop && effectiveStop is { } stop)
                            {
                                var kindNote = stop.Kind switch
                                {
                                    StopKind.Trailing => " trailing=True",
                                    StopKind.Window => " window=True",
                                    StopKind.Tail => $" tailStop=True tailConf={stop.TailConfidence!.Value.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture)} tailRange={stop.Range.Start}..{stop.Range.End}",
                                    _ => ""
                                };
                                Log.Info($"dictation session: standalone-stop id={outcome.Work.Request.Id} trimExcluded={audio.Range.End}..{stop.Range.End}{kindNote} sid={audio.SessionId}");
                            }

                            Submit(audio);
                            session = ResetSession(pending, outcome.Recognition!.Source.End);
                        }

                        if (pending.Count == 0)
                        {
                            if (session.AwaitingWakeSourceEnd is long wakeSourceEnd && lastLiveSpeechEnd <= wakeSourceEnd)
                            {
                                _ = session.AdvanceTo(analysisStore.Next, originalStore.Copy);
                            }

                            var advanced = session.AdvanceSpeechTo(lastLiveSpeechEnd, originalStore.Copy);
                            if (advanced is not null)
                            {
                                Submit(advanced);
                                session = ResetSession(pending, advanced.Range.End);
                            }
                            else if (TryFinishSilence(session, pending))
                            {
                                session = ResetSession(pending, eligibleRecognitionStart);
                            }
                        }

                        if (session.IsTerminal)
                        {
                            session = ResetSession(pending, outcome.Work.Request.Range.End);
                        }

                        TrimStore(session, pending);
                    }
                }

                if (captureDone && recognitionTask.IsCompleted && !recognitions.Reader.TryPeek(out _))
                {
                    if (pending.Count == 0 && session.Finish(FinishReason.Silence, originalStore.Copy) is { } eof)
                    {
                        Submit(eof);
                        session = ResetSession(pending, eof.Range.End);
                        TrimStore(session, pending);
                    }

                    if (localInflight is not null) await localInflight.WaitAsync(linked.Token);
                    if (inflight is not null)
                    {
                        await inflight.WaitAsync(linked.Token);
                    }

                    break;
                }

                CheckWords(session);
                PublishPhase(session, lastLiveSpeechEnd);
            }

            return 0;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            return 0;
        }
        finally
        {
            // The EOF break above skips the loop bottom, so a stop word in the last batch is still reported here.
            PublishPhase(endedByUser ? DictationPhase.Ended : DictationPhase.Idle);
            // Pause or quit mid-dictation must give Superwhisper its shortcuts back (Mac: Hotkeys.end() on the empty frame).
            hotkeys?.End();
            try
            {
                linked.Cancel();
                requests.Writer.TryComplete();
                recognitions.Writer.TryComplete();
                try { await Task.WhenAll(captureTask, recognitionTask, localInflight ?? Task.CompletedTask); }
                catch (OperationCanceledException) { }
            }
            finally
            {
                await capture.DisposeAsync();
                if (recognizer is IAsyncDisposable warmRecognizer)
                {
                    await warmRecognizer.DisposeAsync();
                }
            }
        }
    }

    private bool ProcessFrame(
        AnalysisFrame frame,
        ref DictationSession session,
        ChannelWriter<RecognitionWork> requests,
        Dictionary<long, RecognitionWork> pending,
        ref long lastLiveSpeechEnd)
    {
        if (!session.IsActive
            && !session.IsAwaitingBody
            && pending.Count == 0
            && (!segmenter.HasOpenUtterance || segmenter.IsSkipping)
            && analysisStore.Next - analysisStore.Start > idleRetainSamples)
        {
            segmenter.Reset();
            var keepFrom = RetainStart(Math.Max(analysisStore.Start, analysisStore.Next - Segmenter.Frames(config.PrerollMs ?? 300) * Segmenter.FrameLength));
            originalStore.RetainFrom(keepFrom);
            analysisStore.RetainFrom(keepFrom);
        }

        originalStore.Append(frame.Start, frame.Original.AsSpan());
        analysisStore.Append(frame.Start, frame.Analysis.AsSpan());
        segmenter.AdaptFloor = !(session.IsActive || session.IsAwaitingBody);
        // Only the VAD goes deaf; the stores keep the real audio so SAPI and the preroll stay intact.
        var ev = segmenter.Push(frame.Start < deafUntil ? new float[frame.Analysis.Length] : ToFloat(frame.Analysis.AsSpan()));
        if (segmenter.LastWasSpeech != lastVadSpeech)
        {
            Log.Info(segmenter.LastWasSpeech
                ? $"dictation vad: speech-onset at={frame.Start}"
                : $"dictation vad: speech-end at={frame.Start}");
            lastVadSpeech = segmenter.LastWasSpeech;
            if (lastVadSpeech)
            {
                speechOnsets.Add(frame.Start);
            }
        }

        var bridge = Segmenter.Frames(config.HangoverMs ?? 300) * Segmenter.FrameLength;
        if (session.IsActive || session.IsAwaitingBody)
        {
            // Audio a session already owns never becomes the lookback of the next automatic one.
            phrase = null;
        }
        else if (segmenter.LastWasSpeech)
        {
            if (phrase is null || frame.Start - lastLiveSpeechEnd > bridge) phrase = new Phrase(frame.Start);
            phrase.Voiced += frame.Analysis.Length;
        }
        else if (frame.Start - lastLiveSpeechEnd > bridge)
        {
            phrase = null;
        }

        if (segmenter.LastWasSpeech)
        {
            lastLiveSpeechEnd = frame.Start + frame.Analysis.Length;
        }

        // Starts even while the user types or moves the mouse; input idle no longer gates it.
        if (config.Dictation?.NoWakeWord is { Enabled: true } && phrase is { } spoken && segmenter.LastWasSpeech
            && spoken.Voiced >= Segmenter.Frames(config.MinSpeechMs ?? 300) * Segmenter.FrameLength)
        {
            var idle = inputIdleSeconds();
            var origin = NoWakePolicy.OnSpeech(config.Dictation?.NoWakeWord, idle, spoken.Start < followupUntil);
            var window = origin is not null ? foregroundWindow() : 0;
            // The whole phrase with its preroll, even when it overlaps typing.
            var start = Math.Max(originalStore.Start, spoken.Start - Segmenter.Frames(config.PrerollMs ?? 300) * Segmenter.FrameLength);
            var skip = origin is null ? null : spoken.LatchMicBlock(AutomaticMicBlock) ?? AutomaticForegroundSkipReason(window);
            // Logged once per change: a blocked automatic wake was otherwise indistinguishable from silence in the log.
            if (skip != lastAutomaticSkip && skip is not null) Log.Info(skip);
            lastAutomaticSkip = skip;
            if (origin is not null && start < lastLiveSpeechEnd && localInflight is not { IsCompleted: false } && skip is null)
            {
                if (session.StartAutomatic(new SampleRange(start, lastLiveSpeechEnd), origin, analysisStore.Next))
                {
                    if (Confirmed(session)) ArmFinishKey();
                    target = window;
                    JournalNotes.Note(session.SessionId, focus: FocusOfWindow(window));
                    Log.Info($"dictation session: automatic {origin.Fields} range={start}..{lastLiveSpeechEnd} {Sid(session)}");
                }
            }
        }

        if (ev is null)
        {
            // Idle or recording, and at most two probes in flight: the serial SAPI queue (8) exits the runtime when it overflows,
            // yet the 150 ms probe must not be dropped while the 60 ms one is still decoding (prefix wakes fire only from it).
            if (!session.IsAwaitingBody
                && pending.Values.Count(work => work.Request.Extent == RecognitionExtent.Probe) < MaxPendingProbes
                && segmenter.Probe() is { } probe)
            {
                _ = QueueRecognition(RecognitionExtent.Probe, probe.Samples.Length, frame.Start + frame.Analysis.Length, requests, pending, probe.TailSilenceSamples);
            }

            // Mac ce14722: steady room noise above the threshold keeps the utterance open past the cap, so no closed utterance
            // or tail ever brings the stop word. The newest 4 s are checked every second meanwhile, one window at a time.
            var windowEnd = frame.Start + frame.Analysis.Length;
            if (session.IsActive && segmenter.IsSkipping && windowEnd - stopCheckedSamples >= (long)Segmenter.Rate
                && !pending.Values.Any(work => work.Request.Extent == RecognitionExtent.PrefixHead))
            {
                stopCheckedSamples = windowEnd;
                _ = QueueRecognition(RecognitionExtent.PrefixHead, (int)Math.Min(4 * (long)Segmenter.Rate, windowEnd - analysisStore.Start), windowEnd, requests, pending, 0);
            }

            return true;
        }

        if (ev.Kind == "head")
        {
            Log.Info($"dictation vad: cap reached at={frame.Start} samples={ev.Samples.Length} rms={segmenter.LastRms:0.0000} floor={segmenter.Floor:0.0000} threshold={segmenter.Threshold:0.0000}");
        }

        if (ev.Kind == "tail")
        {
            // Why: The serial recognizer may still be decoding the wake. Discard an idle tail when its turn comes.
            if (!session.IsActive && !session.IsAwaitingBody && pending.Count == 0)
            {
                return true;
            }

            Log.Info($"dictation vad: tail at={frame.Start} samples={ev.Samples.Length}");
        }

        // Mac checks between utterances: only here, with nothing open, can wake words and timings change under no one.
        if (!session.IsActive && !session.IsAwaitingBody && pending.Count == 0 && reloadConfig() is { } next)
        {
            ApplyConfig(next);
            session = new DictationSession(config);
        }

        return QueueRecognition(ev, frame.Start + frame.Analysis.Length, requests, pending);
    }

    private bool QueueRecognition(
        SegmenterEvent ev,
        long rangeEnd,
        ChannelWriter<RecognitionWork> requests,
        Dictionary<long, RecognitionWork> pending) =>
        QueueRecognition(ev.Kind == "head" ? RecognitionExtent.PrefixHead : RecognitionExtent.ClosedUtterance, ev.Samples.Length, rangeEnd, requests, pending, 0, ev.Kind == "tail");

    private void ApplyConfig(VoiceSwitchConfig next)
    {
        next = WithWakeReadings(next);
        // The SAPI child and the noise processor were built from the old config; they change only on a restart.
        if (next.EffectiveLocale != config.EffectiveLocale || next.NoiseReduction != config.NoiseReduction)
        {
            Log.Info("dictation config: locale and noiseReduction changes apply after Reload or a restart");
        }

        if ((next.Dictation?.DedicatedStopRecognizer == true) != (config.Dictation?.DedicatedStopRecognizer == true))
        {
            Log.Info("dictation config: dedicatedStopRecognizer changes apply after Reload or a restart");
        }

        config = next;
        if (DictationJournal.Enabled) DictationJournal.Bind(next, Log.Info);
        segmenter.Config = next;
        originalStore.EnsureCapacity(RetainedSamples(next, 10));
        analysisStore.EnsureCapacity(RetainedSamples(next, 10));
        idleRetainSamples = RetainedSamples(next, 2);
        LogTiming();
    }

    // Window text stays private, so only its word timings show why a stop window did or did not end the body.
    private string WindowStopLog(RecognizedUtterance observed)
    {
        if (observed.Extent != RecognitionExtent.PrefixHead) return "";
        var runs = observed.Lexemes.Where(run => TextMatching.Normalize(run.Text).Length > 0).ToArray();
        var stop = DictationBoundaries.WindowStopRange(observed, config.StopWords ?? []);
        var heard = DictationBoundaries.HeardStop(observed, config.StopWords ?? []);
        return $" windowStop={(stop is { } s ? $"{s.Start}..{s.End}" : "-")} stopHeard={(heard is { } h ? $"{h.Start}..{h.End}" : "-")} lexN={runs.Length} lexFirst={(runs.Length > 0 ? runs[0].Range.Start : -1)} lexLast={(runs.Length > 0 ? runs[^1].Range.End : -1)}";
    }

    // tailStop, confidence, and sample range only. The dictation text stays in the existing heard block.
    private static string TailStopLog(RecognizedUtterance observed)
    {
        var conf = observed.TailStopConfidence is double value
            ? value.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture)
            : "-";
        var range = observed.TailStopStart is long start && observed.TailStopEnd is long end
            ? start.ToString(System.Globalization.CultureInfo.InvariantCulture) + ".." + end.ToString(System.Globalization.CultureInfo.InvariantCulture)
            : "-";
        return $" tailStop={observed.TailStop} tailConf={conf} tailRange={range}";
    }

    private void LogTiming()
    {
        Log.Info($"dictation timing: startTimeoutMs={config.Dictation?.StartTimeoutMs ?? 3000} endSilenceMs={config.Dictation?.EndSilenceMs ?? 1200} hangoverMs={config.HangoverMs ?? 300} minSpeechMs={config.MinSpeechMs ?? 300} maxSeconds={config.Dictation?.MaxSeconds ?? config.MaxSeconds ?? 60} wakeReadings=\"{string.Join(',', config.Wakes().Select(wake => $"{wake.Text}={wake.Reading}"))}\"");
        if (DictationTimingGuard.ShouldWarnHighEndSilence(config.Dictation?.EndSilenceMs))
        {
            Log.Info($"dictation timing warn: endSilenceMs unusually high ({config.Dictation?.EndSilenceMs}); example is 2400");
        }

        if (DictationTimingGuard.ShouldWarnHighStartTimeout(config.Dictation?.StartTimeoutMs))
        {
            Log.Info($"dictation timing warn: startTimeoutMs unusually high ({config.Dictation?.StartTimeoutMs}); example is 3000");
        }
    }

    private VoiceSwitchConfig WithWakeReadings(VoiceSwitchConfig c) =>
        c with
        {
            WakeReadings = Readings(c.WakeWords),
            Windows = c.Windows is { Actions: { } actions } windows
                ? windows with { Actions = actions.Select(action => action with { WakeReadings = Readings(action.WakeWords) }).ToArray() }
                : c.Windows
        };

    private string?[] Readings(string[] words) =>
        wakeReading is null ? ImeReadings.Of(words) : words.Select(wakeReading).ToArray();

    private bool FlushOpenUtterance(
        ChannelWriter<RecognitionWork> requests,
        Dictionary<long, RecognitionWork> pending)
    {
        var ev = segmenter.Flush();
        return ev is null || QueueRecognition(ev, analysisStore.Next, requests, pending);
    }

    private bool QueueRecognition(
        RecognitionExtent extent,
        int length,
        long rangeEnd,
        ChannelWriter<RecognitionWork> requests,
        Dictionary<long, RecognitionWork> pending,
        long tailSilenceSamples,
        bool bodyTail = false)
    {
        var range = new SampleRange(rangeEnd - length, rangeEnd);
        var request = new RecognitionRequest(
            Interlocked.Increment(ref nextRecognitionId),
            extent,
            range,
            analysisStore.Copy(range),
            tailSilenceSamples);
        var work = new RecognitionWork(request, bodyTail);
        if (!requests.TryWrite(work))
        {
            return false;
        }

        pending[request.Id] = work;
        observer?.RecognitionQueued(request, pending.Count, analysisStore.Start, analysisStore.Next);
        Log.Info($"dictation recognition: enqueued id={request.Id} extent={request.Extent} range={request.Range.Start}..{request.Range.End} pending={pending.Count}{(extent == RecognitionExtent.Probe ? $" tail={tailSilenceSamples * 1000 / (long)Segmenter.Rate}ms" : "")}");
        return true;
    }

    private DictationSession ResetSession(Dictionary<long, RecognitionWork> pending, long preserveFrom)
    {
        eligibleRecognitionStart = Math.Max(eligibleRecognitionStart, preserveFrom);
        foreach (var item in pending.Where(item => item.Value.Request.Range.Start < eligibleRecognitionStart).Select(item => item.Key).ToArray())
        {
            pending.Remove(item);
        }

        lastSilenceDiagnosticKey = null;
        target = 0;
        heardAfterWake = false;
        stopProbeEnd = null;
        checkedSamples = 0;
        hotkeys?.End();
        return new DictationSession(config);
    }

    // True when a hotkey closed the session, which is then already reset.
    private bool ApplyHotkey(ref DictationSession session, Dictionary<long, RecognitionWork> pending, long lastLiveSpeechEnd)
    {
        if (hotkeys is null)
        {
            return false;
        }

        var command = hotkeys.Take(out var actionName);
        if (command == DictationCommand.Start)
        {
            var action = actionName is null ? null : (config.Windows?.Actions ?? []).FirstOrDefault(item => item.Name == actionName);
            if (actionName is not null && action is null)
            {
                Log.Info($"action hotkey ignored: {actionName} is not in the config");
                return false;
            }
            var window = foregroundWindow();
            if (SkipReason(window, action) is { } skipped)
            {
                Log.Info(skipped);
                return false;
            }
            // Why: only audio after the explicit shortcut belongs to its target.
            if (session.Origin.IsAutomatic && (session.IsActive || session.IsAwaitingBody))
            {
                session = ResetSession(pending, analysisStore.Next);
                segmenter.Reset();
                followupUntil = 0;
            }
            var started = action is null
                ? session.StartManual(analysisStore.Next, inputIdleSeconds())
                : session.StartAction(action, analysisStore.Next, inputIdleSeconds());
            if (!started) return false;
            target = window;
            hotkeys.Begin(DictationHotkeys.Load(readShortcuts()));
            JournalNotes.Note(session.SessionId, manual: true, focus: FocusOfWindow(window));
            var label = action is null ? "manual-hotkey" : $"action-hotkey {action.Name}";
            Log.Info($"dictation session: {label} {session.Origin.Fields} {Sid(session)}");
            return true;
        }
        if (command == DictationCommand.Cancel && (session.IsActive || session.IsAwaitingBody))
        {
            session.Cancel(FinishReason.CancelCommand);
            followupUntil = 0;
            Log.Info("dictation cancelled");
            session = ResetSession(pending, analysisStore.Next);
            return true;
        }

        if (command != DictationCommand.Finish)
        {
            return false;
        }

        DictationAudio? audio;
        if (session.IsActive)
        {
            audio = session.AdvanceSpeechTo(lastLiveSpeechEnd, originalStore.Copy) ?? session.Finish(FinishReason.FinishCommand, originalStore.Copy);
        }
        else if (HeardBodyStart(session) is long heardStart && HeardAfterWake(session, lastLiveSpeechEnd))
        {
            // Mac hands off what it heard at once; waiting for SAPI to confirm the body cost another 0.2-1 s.
            // The recognition still in flight goes stale with the reset below.
            audio = session.FinishHeard(heardStart, lastLiveSpeechEnd, originalStore.Copy);
        }
        else if (session.IsAwaitingBody)
        {
            session.Cancel(FinishReason.Empty);
            followupUntil = 0;
            session = ResetSession(pending, analysisStore.Next);
            segmenter.Reset();
            return true;
        }
        else
        {
            return false;
        }

        endedByUser = true;
        if (audio is not null)
        {
            Log.Info($"dictation ended by hotkey after {audio.Range.Length * 1000 / (long)Segmenter.Rate} ms of audio");
            Submit(audio);
        }

        session = ResetSession(pending, analysisStore.Next);
        return true;
    }

    // Mac order: a recorder already taking the microphone first, then an excluded app in front.
    // Mac URL actions check a handoff in flight and the microphone only: they paste nowhere, so the app in front does not matter.
    private string? SkipReason(nint window, WakeAction? action)
    {
        if (action is not null && inflight is { IsCompleted: false })
        {
            return "action skipped: previous dictation still in flight";
        }

        if (micInUseBy(config.SkipWhileMicInUseBy ?? []) is { } busy)
        {
            // Superwhisper would be recording this speech already, and its record toggle would stop it.
            return $"skipped: {busy} is using the microphone";
        }

        return action is null && config.Dictation?.ExcludeProcessNames is { Length: > 0 } excluded
            && windowProcess(window) is { } app
            && excluded.Any(name => string.Equals(Path.GetFileNameWithoutExtension(name), app, StringComparison.OrdinalIgnoreCase))
                ? $"dictation skipped: {app} is excluded"
                : null;
    }

    private string? AutomaticMicBlock() =>
        automaticMicInUseBy(config.SkipWhileMicInUseBy ?? []) is { } busy ? $"automatic wake blocked: {busy}" : null;

    private string? AutomaticForegroundSkipReason(nint window)
    {
        if (config.Dictation?.ExcludeProcessNames is not { Length: > 0 } excluded) return null;
        var app = windowProcess(window);
        if (window == 0 || app is null) return "automatic wake blocked: foreground process unavailable";
        return excluded.Any(name => string.Equals(Path.GetFileNameWithoutExtension(name), app, StringComparison.OrdinalIgnoreCase))
            ? "automatic wake blocked: excluded foreground process" : null;
    }

    // Keeps the live phrase so an automatic session that starts late can still record it from the beginning.
    // ponytail: capped at 10 s of audio; a longer phrase keeps only its tail.
    private long RetainStart(long keepFrom) =>
        phrase is not { } spoken || config.Dictation?.NoWakeWord is not { Enabled: true } ? keepFrom
            : Math.Min(keepFrom, Math.Max(spoken.Start - Segmenter.Frames(config.PrerollMs ?? 300) * Segmenter.FrameLength,
                analysisStore.Next - (long)(Segmenter.Rate * 10)));

    private WakeOrigin RecognitionOrigin(DictationSession session, RecognizedUtterance recognition)
    {
        if (session.IsActive || session.IsAwaitingBody) return session.Origin;
        var relaxed = config.Dictation?.NoWakeWord?.RelaxedReadingDistance2 == true
            && DictationBoundaries.Verdict(recognition, DictationBoundaries.WakeSets(config)) is null
            && NoWakePolicy.RelaxedWake(recognition, config.Wakes()) is not null;
        return new(relaxed ? WakeRule.RelaxedD2 : WakeRule.Strict, inputIdleSeconds());
    }

    private static string? ProcessOfWindow(nint window)
    {
        if (window == 0 || !OperatingSystem.IsWindows() || GetWindowThreadProcessId(window, out var pid) == 0)
        {
            return null;
        }

        try
        {
            using var process = Process.GetProcessById((int)pid);
            return process.ProcessName;
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException)
        {
            return null;
        }
    }

    // The session-start app for the journal: the name from the existing window helper plus the pid.
    // Null when no window was stored. Never throws; a focus failure must not drop the utterance.
    private FocusApp? FocusOfWindow(nint window)
    {
        if (window == 0) return null;
        try
        {
            var name = windowProcess(window);
            int? pid = null;
            if (OperatingSystem.IsWindows() && GetWindowThreadProcessId(window, out var id) != 0)
                pid = unchecked((int)id);
            if (name is null && pid is null) return null;
            return new FocusApp(name, null, name, pid);
        }
        catch
        {
            return null;
        }
    }

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out uint processId);

    private static string? ReadSuperwhisperPreferences()
    {
        try
        {
            var path = WindowsPaths.SuperwhisperPreferencesPath();
            return File.Exists(path) ? File.ReadAllText(path) : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private void PublishPhase(DictationSession session, long lastLiveSpeechEnd)
    {
        // Why: A continuation cancels the preview even when the earlier probe finishes after speech resumes.
        var recording = lastLiveSpeechEnd <= stopProbeEnd ? DictationPhase.Stopping : DictationPhase.Recording;
        PublishPhase(endedByUser ? DictationPhase.Ended
            : session.IsActive ? (Confirmed(session) ? recording : DictationPhase.Idle)
            : session.IsAwaitingBody ? (HeardAfterWake(session, lastLiveSpeechEnd) ? DictationPhase.Recording : DictationPhase.Waiting)
            : config.Dictation?.NoWakeWord?.Followup == true && analysisStore.Next < followupUntil ? DictationPhase.Followup
            : DictationPhase.Idle, session.Action);
    }

    private bool Confirmed(DictationSession session) =>
        !session.Origin.IsAutomatic || agreedCharacters is null || confirmedSession == session.SessionId;

    // Escape stays with the app the user is in. The finish key is the manual stop once the automatic HUD shows;
    // before that a press means the user is starting Superwhisper, so it passes through.
    private void ArmFinishKey() => hotkeys?.Begin(DictationHotkeys.Load(readShortcuts()), finishOnly: true);

    private void CheckWords(DictationSession session)
    {
        if (wordCheck is { Agreed.IsCompleted: true } done)
        {
            wordCheck = null;
            // A recognizer that fails confirms, as the handoff hands such a recording off.
            if (done.Session == session.SessionId && session.IsActive && (!done.Agreed.IsCompletedSuccessfully || done.Agreed.Result))
            {
                confirmedSession = session.SessionId;
                ArmFinishKey();
                Log.Info($"dictation session: automatic confirmed by {(done.Agreed.IsCompletedSuccessfully ? "agreed words" : "unavailable word agreement")} {Sid(session)}");
            }
        }

        if (agreedCharacters is not { } agreed || Confirmed(session) || wordCheck is not null
            || session.PendingBody is not { } body || body.Length - checkedSamples < (long)Segmenter.Rate) return;
        checkedSamples = body.Length;
        var samples = originalStore.Copy(body);
        wordCheck = (session.SessionId, Task.Run(async () => await agreed(samples) >= NoWakePolicy.MinAgreedCharacters));
    }

    private bool HeardAfterWake(DictationSession session, long lastLiveSpeechEnd) =>
        heardAfterWake |= session.AwaitingWakeSourceEnd is long wakeEnd && lastLiveSpeechEnd > wakeEnd;

    // Where the text after a lone wake word starts: its first speech onset less the preroll (Mac keeps the same margin
    // so the first syllable is whole), never reaching back into the wake word. Null until speech follows the wake.
    private long? HeardBodyStart(DictationSession session)
    {
        if (session.AwaitingWakeEnd is not long wakeEnd || session.AwaitingWakeSourceEnd is not long sourceEnd)
        {
            return null;
        }

        var onset = speechOnsets.FindIndex(at => at >= sourceEnd);
        if (onset < 0)
        {
            return null;
        }

        var preroll = (long)Segmenter.Frames(config.PrerollMs ?? 300) * Segmenter.FrameLength;
        return Math.Max(Math.Max(speechOnsets[onset] - preroll, wakeEnd), originalStore.Start);
    }

    private void PublishPhase(DictationPhase phase, WakeAction? action = null)
    {
        endedByUser = false;
        // Ended hides itself after a moment; the Idle that follows it is not a change.
        if (phase == shownPhase || (shownPhase == DictationPhase.Ended && phase == DictationPhase.Idle))
        {
            return;
        }

        shownPhase = phase;
        observer?.ActionIcon(phase is DictationPhase.Waiting or DictationPhase.Recording ? action : null);
        observer?.PhaseChanged(phase);
        Log.Info($"dictation phase: {phase}");

        // Only a lone wake word: in a one-breath dictation the user is already talking and the sound would be recorded.
        if (phase == DictationPhase.Waiting && observer?.PlayWakeSound(action is not null) == true)
        {
            deafUntil = analysisStore.Next + MsToSamples(600);
        }
    }

    private bool TryFinishSilence(DictationSession session, Dictionary<long, RecognitionWork> pending)
    {
        if (session.PendingBody is not { } body || session.SilenceDeadline is not long silenceAt || segmenter.LastWasSpeech)
        {
            return false;
        }

        var open = segmenter.HasOpenUtterance;
        if (analysisStore.Next < silenceAt)
        {
            LogSilence("armed", analysisStore.Next, body.End, silenceAt, pending.Count, open);
            return false;
        }

        if (pending.Count > 0 || open)
        {
            LogSilence("deferred", analysisStore.Next, body.End, silenceAt, pending.Count, open);
            return false;
        }

        LogSilence("fired", analysisStore.Next, body.End, silenceAt, pending.Count, open);
        if (session.FinishSilenceAt(analysisStore.Next, originalStore.Copy) is not { } silence)
        {
            return false;
        }

        Submit(silence);
        eligibleRecognitionStart = Math.Max(eligibleRecognitionStart, silence.Range.End);
        return true;
    }

    private void LogSilence(string state, long clock, long lastSpeech, long silenceAt, int pending, bool open)
    {
        var key = $"{state}:{lastSpeech}:{silenceAt}:{pending}:{open}";
        if (key == lastSilenceDiagnosticKey)
        {
            return;
        }

        lastSilenceDiagnosticKey = key;
        Log.Info($"dictation silence: {state} clock={clock} lastSpeech={lastSpeech} silenceAt={silenceAt} pending={pending} openUtterance={open}");
    }

    private void TrimStore(DictationSession session, Dictionary<long, RecognitionWork> pending)
    {
        if (segmenter.HasOpenUtterance)
        {
            return;
        }

        long? first = Math.Max(analysisStore.Start, analysisStore.Next - Segmenter.Frames(config.PrerollMs ?? 300) * Segmenter.FrameLength);
        if ((session.RequiredAudioStart ?? HeardBodyStart(session)) is long required)
        {
            first = Math.Min(first.Value, required);
        }

        foreach (var request in pending.Values)
        {
            first = first is long value ? Math.Min(value, request.Request.Range.Start) : request.Request.Range.Start;
        }

        var retainFrom = RetainStart(first ?? analysisStore.Next);
        originalStore.RetainFrom(retainFrom);
        analysisStore.RetainFrom(retainFrom);
        speechOnsets.RemoveAll(at => at < analysisStore.Start);
    }

    // Mac parity: one handoff at a time so a recordings-folder result is never attributed to the wrong dictation,
    // and the loop keeps listening while Superwhisper transcribes.
    // "-" before any session opened: a recognition heard while idle belongs to no session yet. A terminal session keeps its
    // id until the loop resets it, so stop-while-waiting and the like still name the session they closed.
    private static string Sid(DictationSession session) =>
        $"sid={(session.SessionId == Guid.Empty ? "-" : session.SessionId.ToString())}";

    // Mac de4c434: a whole maxSeconds with no agreed words was the room, not a voice.
    private bool RanOverRoomNoise(DictationAudio audio) =>
        audio.Wake.IsAutomatic && audio.Reason == FinishReason.MaximumDuration && agreedCharacters is not null && confirmedSession != audio.SessionId;

    // The idle path's over-cap head with no wake and an unagreed automatic maxSeconds both say the steady sound is the room.
    private void RebaseFloor(string why)
    {
        var floorBefore = segmenter.Floor;
        segmenter.RebaseFloor();
        Log.Info($"dictation vad: floor rebased {why} floor={floorBefore:0.0000}->{segmenter.Floor:0.0000} threshold={segmenter.Threshold:0.0000}");
    }

    private void Submit(DictationAudio audio)
    {
        // Why: the hook may have swallowed Escape while the loop was finishing the audio.
        if (hotkeys?.End() == DictationCommand.Cancel)
        {
            followupUntil = 0;
            endedByUser = false;
            Log.Info("dictation cancelled");
            return;
        }
        JournalNotes.Note(audio.SessionId, audio.Reason.ToString(), audio.Range.Length / Segmenter.Rate);
        Log.Info($"dictation session: end reason={audio.Reason} {audio.Wake.Fields} range={audio.Range.Start}..{audio.Range.End} seconds={audio.Range.Length / Segmenter.Rate:0.00} sid={audio.SessionId}");
        // Lifted here, on the loop and while the segmenter still holds the over-cap noise; the async discard comes too late,
        // and the next frame reopens.
        if (RanOverRoomNoise(audio)) RebaseFloor($"sid={audio.SessionId}");
        var stopped = audio.Reason is FinishReason.StandaloneStop or FinishReason.FinishCommand;
        // Why: Ended disarms the keyboard hook. Publish it only on confirmation, before even a synchronous delivery.
        if (stopped) PublishPhase(DictationPhase.Ended);
        // The user wants to know the recording is over, so ring before Superwhisper is launched, automatic sessions included.
        if (stopped && observer?.PlayStopSound() == true)
        {
            deafUntil = analysisStore.Next + MsToSamples(600);
        }

        audio = audio with { Target = target, WhisperRms = segmenter.WhisperRms };
        if (audio.Wake.IsAutomatic)
        {
            // Superwhisper takes focus when it opens the file; hand it back to wherever the user is now, not where the session began.
            audio = audio with { Target = foregroundWindow() };
            // Measured on 2026-10-12: no intended automatic dictation was shorter than 1.17 s, while sub-second
            // captures were all noise or backchannels whose handoff only played Superwhisper's sound.
            // Measure active (non-quiet) span against default 500 ms so >=0.5 s soliloquies pass while sub-0.5 s breaths/clicks drop.
            var activeSamples = audio.WhisperRms is float rms ? NoWakePolicy.WhisperSamples(audio.Samples.AsSpan(), rms).Length
                : NoWakePolicy.ActiveSampleCount(audio.Samples.AsSpan());
            if (activeSamples < MsToSamples(config.Dictation?.NoWakeWord?.MinHandoffMs ?? NoWakePolicy.DefaultMinHandoffMs))
            {
                Log.Info($"dictation dropped: automatic audio shorter than minHandoffMs reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
                return;
            }
            if (localInflight is { IsCompleted: false }) { Log.Info($"local history transcription busy; recording discarded sid={audio.SessionId}"); return; }
            localInflight = RunHandoffAsync(audio, confirmedSession == audio.SessionId);
            return;
        }
        if (config.Dictation?.NoWakeWord is { Followup: true } followup && audio.Action is null)
            followupUntil = analysisStore.Next + MsToSamples(followup.FollowupMs);
        if (inflight is { IsCompleted: false })
        {
            Log.Info($"dictation dropped: previous one still in flight reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
            if (!dryRun && audio.Action is null) observer?.HandoffBusy();
            return;
        }

        inflight = RunHandoffAsync(audio, confirmed: true);
    }

    // Not tied to the loop token: pausing or quitting must not abort a handoff Superwhisper is already reading.
    // confirmed: the recognizers already agreed on words while it was recorded; checking again would only delay Superwhisper.
    private async Task RunHandoffAsync(DictationAudio audio, bool confirmed)
    {
        observer?.DeliveryChanged(DeliveryState.Processing);
        var delivered = DeliveryState.Failed;
        try { delivered = await HandOffAsync(audio, confirmed); }
        finally { observer?.DeliveryChanged(delivered); }
    }

    private async Task<DeliveryState> HandOffAsync(DictationAudio audio, bool confirmed)
    {
        var wake = audio.Wake;
        // A cough or a keystroke still opens Superwhisper and leaves its own empty or "よっ!" entry; Silero finds no voice in them.
        // Off the capture loop: a long recording is thousands of Silero windows.
        if (wake.IsAutomatic)
        {
            try
            {
                if (await Task.Run(() => voicedWindows(audio.Samples)) == 0)
                {
                    Log.Info($"dictation dropped: automatic audio had no speech reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
                    return DeliveryState.Dropped;
                }
            }
            catch (Exception ex) { Log.Info($"speech gate failed; handing off anyway: {ErrorDetail(ex, wake)} sid={audio.SessionId}"); }
            if (!await Task.Run(() => SpeakerGate.Accepts(audio.Samples, config, Log.Info)))
            {
                Log.Info($"dictation dropped: automatic speaker not verified reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
                return DeliveryState.Dropped;
            }
        }
        // Silero still hears a voiced cough as speech; only a recording both recognizers write the same words for goes on.
        if (wake.IsAutomatic && !confirmed && agreedCharacters is { } agreed)
        {
            var began = Stopwatch.GetTimestamp();
            try
            {
                var shared = await Task.Run(() => agreed(audio.Samples));
                Log.Info($"dictation agreement: shared={shared} ms={(long)Stopwatch.GetElapsedTime(began).TotalMilliseconds} sid={audio.SessionId}");
                if (shared < NoWakePolicy.MinAgreedCharacters)
                {
                    Log.Info($"dictation dropped: automatic audio had no agreed words reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
                    return DeliveryState.Dropped;
                }
            }
            catch (Exception ex) { Log.Info($"word agreement failed; handing off anyway: {ErrorDetail(ex, wake)} sid={audio.SessionId}"); }
        }
        // Why: dropping segments from a target command could remove a retraction.
        if (audio.Action?.Target is not null)
            audio = audio with
            {
                TargetInputTick = lastInputTick(),
                TargetWords = (config.Windows?.Actions ?? []).Where(item => item.Target is not null).SelectMany(item => item.WakeWords).ToArray(),
                TargetSpeakerAccepted = !wake.IsAutomatic && await Task.Run(() => SpeakerGate.Accepts(audio.Samples, config, Log.Info))
            };
        else if (config.SpeakerEnrollment is not null)
            audio = audio with { Samples = await Task.Run(() => SpeakerGate.WithoutOtherSpeakers(audio.Samples, config, Log.Info)) };
        // Ending it with the stop word or the finish key shows the user meant to dictate into the window in front, so it is handed
        // off like a wake-word dictation and Superwhisper pastes it. One that ended on silence or maxSeconds stays history-only.
        if (wake.IsAutomatic && audio.Reason is FinishReason.StandaloneStop or FinishReason.FinishCommand)
        {
            audio = audio with { Origin = new WakeOrigin(WakeRule.Strict, audio.Wake.InputIdleSeconds) };
            Log.Info($"dictation session: automatic ended by {audio.Reason}, pasting like a wake-word dictation sid={audio.SessionId}");
        }
        try
        {
            var result = await handoff.SubmitAsync(audio, wake.IsAutomatic || audio.Action?.Target is not null ? localCancellation : CancellationToken.None);
            Log.Info($"dictation handoff: {result.Status} sid={result.Id} wav={result.Path ?? "-"} reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} {(config.Dictation?.NoWakeWord?.Enabled == true || wake.IsAutomatic ? "details suppressed" : result.Message)}");
            return result.Status switch
            {
                HandoffStatus.Transcribed => DeliveryState.Done,
                HandoffStatus.NoResult or HandoffStatus.FailedBeforeDispatch => DeliveryState.Failed,
                _ => DeliveryState.Dropped
            };
        }
        catch (Exception ex)
        {
            Log.Info($"dictation handoff failed: {ErrorDetail(ex, wake)} reason={audio.Reason} range={audio.Range.Start}..{audio.Range.End} sid={audio.SessionId}");
            return DeliveryState.Failed;
        }
    }

    private string ErrorDetail(Exception error, WakeOrigin origin) =>
        config.Dictation?.NoWakeWord?.Enabled == true || origin.IsAutomatic ? error.GetType().Name : error.Message;

    private async Task PumpCaptureAsync(ChannelWriter<AnalysisFrame> writer, CancellationToken cancellation)
    {
        try
        {
            var emitted = new Queue<AnalysisFrame>();
            var processor = new NoiseProcessor(
                config.NoiseReduction,
                emitted.Enqueue,
                config.VadMinRMS ?? 0.005f);
            await foreach (var frame in capture.ReadFramesAsync(cancellation).WithCancellation(cancellation))
            {
                processor.Push(frame);
                while (emitted.TryDequeue(out var analysis))
                {
                    await writer.WriteAsync(analysis, cancellation);
                }
            }

            processor.Complete();
            while (emitted.TryDequeue(out var analysis))
            {
                await writer.WriteAsync(analysis, cancellation);
            }

            writer.TryComplete();
        }
        catch (OperationCanceledException)
        {
            writer.TryComplete();
        }
        catch (Exception ex)
        {
            writer.TryComplete(ex);
        }
    }

    private async Task PumpRecognitionAsync(ChannelReader<RecognitionWork> reader, ChannelWriter<RecognitionOutcome> writer, CancellationToken cancellation)
    {
        try
        {
            await foreach (var work in reader.ReadAllAsync(cancellation))
            {
                try
                {
                    var recognition = await recognizer.RecognizeAsync(work.Request, cancellation);
                    await writer.WriteAsync(new RecognitionOutcome(work, recognition, null), cancellation);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    await writer.WriteAsync(new RecognitionOutcome(work, null, ex), cancellation);
                }
            }
        }
        catch (OperationCanceledException)
        {
        }
        finally
        {
            writer.TryComplete();
        }
    }

    private static float[] ToFloat(ReadOnlySpan<short> samples)
    {
        var values = new float[samples.Length];
        for (var i = 0; i < samples.Length; i++)
        {
            values[i] = samples[i] / 32768f;
        }

        return values;
    }

    private static long MsToSamples(int ms) =>
        checked((long)Math.Round(ms * Segmenter.Rate / 1000.0, MidpointRounding.AwayFromZero));

    private sealed record RecognitionWork(RecognitionRequest Request, bool BodyTail = false);

    // Reset as a unit by setting the runtime's phrase to null.
    private sealed class Phrase(long start)
    {
        private string? micBlock;
        public long Start { get; } = start;
        public long Voiced { get; set; }

        // Only a block latches: once Superwhisper releases the mic mid-phrase, its user's words would otherwise open a
        // session from the phrase head. A clear check is not kept, so a recorder taking the mic mid-phrase still blocks.
        public string? LatchMicBlock(Func<string?> check) => micBlock ??= check();
    }
    private sealed record RecognitionOutcome(RecognitionWork Work, RecognizedUtterance? Recognition, Exception? Error);
}

// One long-lived powershell.exe hosts SAPI for the whole run. A fresh child per request cost ~650 ms of PowerShell start,
// System.Speech load, C# compile and recognizer enumeration before any audio was heard; the warm child answers in ~100 ms.
public sealed class SpeechPowerShellDictationRecognizer : IDictationRecognizer, IAsyncDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new() { PropertyNameCaseInsensitive = true };
    private readonly VoiceSwitchConfig config;
    private readonly Action<RecognitionDiagnostic>? observe;
    private readonly SemaphoreSlim gate = new(1, 1);
    private SapiChild? child;

    public SpeechPowerShellDictationRecognizer(VoiceSwitchConfig config, Action<RecognitionDiagnostic>? observe = null)
    {
        this.config = config;
        this.observe = observe;
        // Warm up now so the first wake word after launch does not pay the child's startup; a failure surfaces on the first request.
        try
        {
            child = SapiChild.Start(config);
        }
        catch
        {
        }
    }

    public async Task<RecognizedUtterance> RecognizeAsync(RecognitionRequest request, CancellationToken cancellation)
    {
        await gate.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            if (child is null || child.Process.HasExited)
            {
                if (child is { } exited)
                {
                    child = null;
                    await exited.KillAsync().ConfigureAwait(false);
                }

                child = SapiChild.Start(config);
            }

            var current = child;
            var identity = current.Identity;
            var stopwatch = Stopwatch.StartNew();
            var cpuBefore = TryGetChildCpuMilliseconds(current.Process);
            RecognitionDto dto;
            try
            {
                observe?.Invoke(new RecognitionDiagnostic(request, identity.StartTimeUtc, 0, null, identity.ProcessId, Running: true, identity));
                using var killOnCancel = cancellation.Register(static state => KillProcess((Process)state!), current.Process);
                var pcm = ToBytes(request.Samples.AsSpan());
                var timeout = TimeSpan.FromSeconds(TranscribeDeadline.SecondsFromPcmBytes(pcm.Length));
                dto = await current.ExchangeAsync(request, pcm, timeout, cancellation).ConfigureAwait(false);
                cancellation.ThrowIfCancellationRequested();
            }
            catch
            {
                child = null;
                await current.KillAsync().ConfigureAwait(false);
                cancellation.ThrowIfCancellationRequested();
                throw;
            }
            finally
            {
                var cpuAfter = TryGetChildCpuMilliseconds(current.Process);
                var childCpuMilliseconds = cpuBefore is long before && cpuAfter is long after ? after - before : cpuAfter;
                observe?.Invoke(new RecognitionDiagnostic(request, identity.StartTimeUtc, stopwatch.ElapsedMilliseconds, childCpuMilliseconds, identity.ProcessId, Running: false, identity));
            }

            Log.Info($"dictation recognition: stt id={request.Id} ms={stopwatch.ElapsedMilliseconds} audioMs={request.Samples.Length / 16}");
            return ToUtterance(request, dto);
        }
        finally
        {
            gate.Release();
        }
    }

    public async ValueTask DisposeAsync()
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (child is { } current)
            {
                child = null;
                await current.DisposeAsync().ConfigureAwait(false);
            }
        }
        finally
        {
            gate.Release();
        }
    }

    private static RecognizedUtterance ToUtterance(RecognitionRequest request, RecognitionDto dto)
    {
        if (dto.Id != request.Id)
        {
            throw new InvalidOperationException($"dictation recognizer returned id {dto.Id}, expected {request.Id}.");
        }

        var lexemes = (dto.Lexemes ?? [])
            .Select(item => new LexicalRun(item.Text ?? "", new SampleRange(item.Start, item.End), string.IsNullOrEmpty(item.Reading) ? null : item.Reading))
            .ToImmutableArray();
        if (lexemes.Any(item => item.Range.Start < request.Range.Start || item.Range.End > request.Range.End))
        {
            throw new InvalidOperationException("dictation recognizer returned lexical ranges outside the request.");
        }

        long? tailStart = dto.TailStopStart >= 0 ? dto.TailStopStart : null;
        long? tailEnd = dto.TailStopEnd >= 0 ? dto.TailStopEnd : null;
        var tailStop = dto.TailStop;
        if (tailStart is not long tailStartSample || tailEnd is not long tailEndSample || tailEndSample <= tailStartSample
            || tailStartSample < request.Range.Start || tailEndSample > request.Range.End)
        {
            tailStop = false;
            tailStart = null;
            tailEnd = null;
        }

        return new RecognizedUtterance(
            dto.Id,
            request.Extent,
            request.Range,
            dto.Text ?? "",
            lexemes,
            dto.Rejected,
            dto.Confidence >= 0 ? dto.Confidence : null,
            string.IsNullOrEmpty(dto.RejectedText) ? null : dto.RejectedText,
            dto.StopGrammar,
            (dto.Alternates ?? []).Select(item => new RecognitionAlternate(item.Text ?? "", item.Reading ?? "")).ToImmutableArray(),
            request.TailSilenceSamples,
            tailStop,
            dto.TailStopConfidence >= 0 ? dto.TailStopConfidence : null,
            string.IsNullOrEmpty(dto.TailStopWord) ? null : dto.TailStopWord,
            tailStart,
            tailEnd);
    }

    internal static async Task RetainUntilProcessExitedAsync(Func<bool> hasExited, Action requestKill, TimeSpan? retryDelay = null)
    {
        var delay = retryDelay ?? TimeSpan.FromMilliseconds(250);
        if (delay <= TimeSpan.Zero)
        {
            delay = TimeSpan.FromMilliseconds(250);
        }

        while (true)
        {
            try
            {
                if (hasExited())
                {
                    return;
                }
            }
            catch
            {
            }

            try
            {
                requestKill();
            }
            catch
            {
            }

            try
            {
                if (hasExited())
                {
                    return;
                }
            }
            catch
            {
            }

            await Task.Delay(delay, CancellationToken.None).ConfigureAwait(false);
        }
    }

    private static RecognitionProcessIdentity ReadIdentity(Process process)
    {
        var startTime = DateTime.SpecifyKind(process.StartTime.ToUniversalTime(), DateTimeKind.Utc);
        return new RecognitionProcessIdentity(process.Id, new DateTimeOffset(startTime));
    }

    private static long? TryGetChildCpuMilliseconds(Process process)
    {
        try
        {
            return (long)Math.Round(process.TotalProcessorTime.TotalMilliseconds, MidpointRounding.AwayFromZero);
        }
        catch
        {
            return null;
        }
    }

    // One request and its answer over the child's pipes. Null when stdout closed before an answer.
    // timeout is a total from the start of the request (monotonic clock): "ready" or malformed lines do not restart it.
    internal static async Task<RecognitionDto?> ExchangeAsync(Stream stdin, TextReader stdout, RecognitionRequest request, byte[] pcm, TimeSpan timeout, CancellationToken cancellation)
    {
        var started = Stopwatch.GetTimestamp();
        TimeSpan Remaining()
        {
            var left = timeout - Stopwatch.GetElapsedTime(started);
            return left > TimeSpan.Zero ? left : throw new TimeoutException("dictation recognizer timed out.");
        }

        var header = new byte[28];
        System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(0), request.Id);
        System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(8), request.Range.Start);
        System.Buffers.Binary.BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(16), request.Range.End);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(24), pcm.Length);
        try
        {
            // A child that stops reading stdin blocks the write, so the write counts against the deadline too.
            await stdin.WriteAsync(header, cancellation).AsTask().WaitAsync(Remaining(), cancellation).ConfigureAwait(false);
            await stdin.WriteAsync(pcm, cancellation).AsTask().WaitAsync(Remaining(), cancellation).ConfigureAwait(false);
            await stdin.FlushAsync(cancellation).WaitAsync(Remaining(), cancellation).ConfigureAwait(false);
        }
        catch (TimeoutException)
        {
            throw new TimeoutException("dictation recognizer timed out.");
        }

        while (true)
        {
            string? line;
            try
            {
                line = await stdout.ReadLineAsync(cancellation).AsTask().WaitAsync(Remaining(), cancellation).ConfigureAwait(false);
            }
            catch (TimeoutException)
            {
                throw new TimeoutException("dictation recognizer timed out.");
            }

            if (line is null)
            {
                return null;
            }

            RecognitionDto? dto;
            try
            {
                dto = JsonSerializer.Deserialize<RecognitionDto>(line, JsonOptions);
            }
            catch (JsonException)
            {
                continue;
            }

            if (dto is null || dto.Type == "ready")
            {
                continue;
            }

            if (dto.Type == "error")
            {
                throw new InvalidOperationException($"dictation recognizer failed: {dto.Message}");
            }

            return dto;
        }
    }

    private sealed class SapiChild
    {
        private readonly Stream stdin;
        private readonly StreamReader stdout;
        private readonly Task<string> stderr;

        private SapiChild(Process process)
        {
            Process = process;
            Identity = ReadIdentity(process);
            stdin = process.StandardInput.BaseStream;
            stdout = process.StandardOutput;
            // Drained from the start: a child blocked on a full stderr pipe would never answer.
            stderr = process.StandardError.ReadToEndAsync();
        }

        public Process Process { get; }
        public RecognitionProcessIdentity Identity { get; }

        public static SapiChild Start(VoiceSwitchConfig config)
        {
            var psi = CreatePowerShell();
            psi.Environment["VOICE_SWITCH_LOCALE"] = config.EffectiveLocale;
            psi.Environment["VOICE_SWITCH_STOP_WORDS"] = ConfigLoader.ToJsonArray(config.StopWords ?? []);
            psi.Environment["VOICE_SWITCH_DEDICATED_STOP"] = config.Dictation?.DedicatedStopRecognizer == true ? "1" : "0";
            psi.Environment["VOICE_SWITCH_STOP_MIN_CONFIDENCE"] = DictationBoundaries.StopGrammarMinConfidence.ToString(System.Globalization.CultureInfo.InvariantCulture);
            var process = ChildProcessJob.Start(psi);
            Log.Info($"dictation recognizer: SAPI child started pid={process.Id}");
            return new SapiChild(process);
        }

        public async Task<RecognitionDto> ExchangeAsync(RecognitionRequest request, byte[] pcm, TimeSpan timeout, CancellationToken cancellation)
        {
            if (await SpeechPowerShellDictationRecognizer.ExchangeAsync(stdin, stdout, request, pcm, timeout, cancellation).ConfigureAwait(false) is { } dto)
            {
                return dto;
            }

            var error = await ErrorTextAsync().ConfigureAwait(false);
            throw new InvalidOperationException($"dictation recognizer exited {(Process.HasExited ? Process.ExitCode : -1)}: {error}");
        }

        public async Task KillAsync()
        {
            KillProcess(Process);
            await RetainUntilProcessExitedAsync(() => Process.HasExited, () => KillProcess(Process)).ConfigureAwait(false);
            Process.Dispose();
        }

        // Closing stdin lets the child exit on its own; it is killed only if it lingers.
        public async ValueTask DisposeAsync()
        {
            try
            {
                stdin.Close();
                await Process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(2)).ConfigureAwait(false);
            }
            catch
            {
            }

            await KillAsync().ConfigureAwait(false);
        }

        private async Task<string> ErrorTextAsync()
        {
            try
            {
                return (await stderr.WaitAsync(TimeSpan.FromSeconds(2)).ConfigureAwait(false)).Trim();
            }
            catch
            {
                return "";
            }
        }
    }

    internal static ProcessStartInfo CreatePowerShell()
    {
        var psi = PowerShellScript.StartInfo("dictation.ps1", Script);
        psi.RedirectStandardInput = true;
        return psi;
    }

    private static void KillProcess(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
            }
        }
        catch
        {
        }
    }

    private static byte[] ToBytes(ReadOnlySpan<short> samples)
    {
        var bytes = new byte[samples.Length * 2];
        Buffer.BlockCopy(samples.ToArray(), 0, bytes, 0, bytes.Length);
        return bytes;
    }

    internal sealed record RecognitionDto(string? Type, string? Message, long Id, string? Text, bool Rejected, LexemeDto[] Lexemes, double Confidence = -1.0, string? RejectedText = null, bool StopGrammar = false, AlternateDto[]? Alternates = null, bool TailStop = false, double TailStopConfidence = -1.0, string? TailStopWord = null, long TailStopStart = -1, long TailStopEnd = -1);
    internal sealed record LexemeDto(string? Text, long Start, long End, string? Reading = null);
    internal sealed record AlternateDto(string? Text, string? Reading);

    // Protocol: each request is a 28-byte little-endian header (int64 id, int64 start, int64 end, int32 pcmLength) followed by
    // the PCM bytes; each answer is one JSON line. A "ready" line precedes the first answer; EOF on stdin ends the child.
    internal const string Script = """
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Speech
$locale = $env:VOICE_SWITCH_LOCALE
$stopWords = [string[]]@()
if ($env:VOICE_SWITCH_STOP_WORDS) {
  # Assigned before enumerating: piping ConvertFrom-Json straight into ForEach-Object hands over the array as one element.
  $parsedStopWords = $env:VOICE_SWITCH_STOP_WORDS | ConvertFrom-Json
  $stopWords = [string[]]@($parsedStopWords | ForEach-Object { [string]$_ })
}
$dedicatedStop = $false
if ($env:VOICE_SWITCH_DEDICATED_STOP -eq '1') { $dedicatedStop = $true }
# 0.4 matches DictationBoundaries.StopGrammarMinConfidence when the env var is missing.
$stopMinConfidence = 0.4
if ($env:VOICE_SWITCH_STOP_MIN_CONFIDENCE) {
  $parsedConfidence = 0.0
  $confidenceStyles = [System.Globalization.NumberStyles]::Float
  $confidenceCulture = [System.Globalization.CultureInfo]::InvariantCulture
  if ([double]::TryParse($env:VOICE_SWITCH_STOP_MIN_CONFIDENCE, $confidenceStyles, $confidenceCulture, [ref]$parsedConfidence)) {
    $stopMinConfidence = $parsedConfidence
  }
}
$stdout = [Console]::OpenStandardOutput()
$reader = [System.IO.BinaryReader]::new([Console]::OpenStandardInput())
function Send-Json($obj) {
  $bytes = [System.Text.Encoding]::UTF8.GetBytes((($obj | ConvertTo-Json -Compress -Depth 6) + "`n"))
  $stdout.Write($bytes, 0, $bytes.Length)
  $stdout.Flush()
}
Add-Type -ReferencedAssemblies System.Speech -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Speech.AudioFormat;
using System.Speech.Recognition;
using System.Threading;

public sealed class VoiceSwitchSapiCollector
{
    private readonly long requestId;
    private readonly long requestStart;
    private readonly long requestEnd;
    private readonly List<string> texts = new List<string>();
    private readonly List<string> rejectedTexts = new List<string>();
    private readonly List<VoiceSwitchLexeme> lexemes = new List<VoiceSwitchLexeme>();
    private readonly List<VoiceSwitchAlternate> alternates = new List<VoiceSwitchAlternate>();
    private readonly ManualResetEventSlim done = new ManualResetEventSlim(false);
    private bool rejected;
    private double confidence = -1.0;
    private string error;
    private Grammar stopGrammar;
    private int stopResults;
    private int dictationResults;
    private bool tailStop;
    private double tailStopConfidence = -1.0;
    private string tailStopWord;
    private long tailStopStart = -1;
    private long tailStopEnd = -1;
    private double stopMinConfidence = 0.4;

    public VoiceSwitchSapiCollector(long requestId, long requestStart, long requestEnd)
    {
        this.requestId = requestId;
        this.requestStart = requestStart;
        this.requestEnd = requestEnd;
    }

    public long Id { get { return requestId; } }
    public string Text { get { return string.Concat(texts); } }
    public string RejectedText { get { return string.Concat(rejectedTexts); } }
    public bool Rejected { get { return rejected; } }
    // Lowest confidence over the accepted and rejected results; -1 when SAPI returned none.
    public double Confidence { get { return confidence; } }
    public VoiceSwitchLexeme[] Lexemes { get { return lexemes.ToArray(); } }
    public VoiceSwitchAlternate[] Alternates { get { return alternates.ToArray(); } }
    public string Error { get { return error; } }
    // Every accepted result came from the stop-word grammar; a body phrase that also yielded a dictation result is not a stop.
    public bool StopGrammar { get { return stopResults > 0 && dictationResults == 0; } }
    public bool TailStop { get { return tailStop; } }
    public double TailStopConfidence { get { return tailStopConfidence; } }
    public string TailStopWord { get { return tailStopWord; } }
    public long TailStopStart { get { return tailStopStart; } }
    public long TailStopEnd { get { return tailStopEnd; } }

    public void Run(RecognizerInfo info, byte[] pcm, string[] stopWords, bool dedicatedStop, double stopMinConfidence)
    {
        if (stopMinConfidence > 0)
        {
            this.stopMinConfidence = stopMinConfidence;
        }

        using (var engine = new SpeechRecognitionEngine(info))
        using (var stream = new MemoryStream(pcm, false))
        {
            engine.LoadGrammar(new DictationGrammar());
            // Free dictation spells katakana stop words phonetically ("入力しTAP"), so the stop words are also offered as
            // a closed choice list; SAPI picks whichever grammar scores the utterance better.
            if (stopWords.Length > 0)
            {
                var builder = new GrammarBuilder(new Choices(stopWords));
                builder.Culture = info.Culture;
                stopGrammar = new Grammar(builder);
                stopGrammar.Name = "stop";
                engine.LoadGrammar(stopGrammar);
            }

            engine.SpeechRecognized += OnRecognized;
            engine.SpeechRecognitionRejected += OnRejected;
            engine.RecognizeCompleted += OnCompleted;
            var format = new SpeechAudioFormatInfo(16000, AudioBitsPerSample.Sixteen, AudioChannel.Mono);
            engine.SetInputToAudioStream(stream, format);
            engine.RecognizeAsync(RecognizeMode.Multiple);
            if (!done.Wait(TimeSpan.FromSeconds(Math.Max(10.0, pcm.Length / 32000.0 + 10.0))))
            {
                rejected = true;
                error = "SAPI recognition did not complete before timeout.";
                try { engine.RecognizeAsyncCancel(); } catch { }
                done.Wait(TimeSpan.FromSeconds(2));
            }
        }

        // Option C: a second engine whose only grammar is wildcard + stop word. It does not replace the dictation result.
        if (dedicatedStop && stopWords != null && stopWords.Length > 0 && string.IsNullOrEmpty(error))
        {
            RunDedicatedStop(info, pcm, stopWords);
        }
    }

    private void RunDedicatedStop(RecognizerInfo info, byte[] pcm, string[] stopWords)
    {
        stopWordsForTail = stopWords;
        try
        {
            using (var engine = new SpeechRecognitionEngine(info))
            using (var stream = new MemoryStream(pcm, false))
            using (var finished = new ManualResetEventSlim(false))
            {
                var builder = new GrammarBuilder();
                builder.Culture = info.Culture;
                builder.AppendWildcard();
                builder.Append(new Choices(stopWords));
                var grammar = new Grammar(builder);
                grammar.Name = "tailStop";
                engine.LoadGrammar(grammar);
                engine.SpeechRecognized += OnTailRecognized;
                engine.RecognizeCompleted += delegate(object sender, RecognizeCompletedEventArgs args) { finished.Set(); };
                var format = new SpeechAudioFormatInfo(16000, AudioBitsPerSample.Sixteen, AudioChannel.Mono);
                engine.SetInputToAudioStream(stream, format);
                engine.RecognizeAsync(RecognizeMode.Multiple);
                if (!finished.Wait(TimeSpan.FromSeconds(Math.Max(10.0, pcm.Length / 32000.0 + 10.0))))
                {
                    try { engine.RecognizeAsyncCancel(); } catch { }
                    finished.Wait(TimeSpan.FromSeconds(2));
                }
            }
        }
        catch
        {
            // A failure of the tail engine must not reject the dictation result already collected.
        }
    }

    private void OnTailRecognized(object sender, SpeechRecognizedEventArgs args)
    {
        var result = args.Result;
        int first;
        int last;
        string matched;
        if (!TryStopSpan(result, stopWordsForTail, out first, out last, out matched))
        {
            return;
        }

        long start;
        long end;
        if (!TryTailRange(result, first, last, out start, out end))
        {
            return;
        }

        if (tailStopStart >= 0 && (start < tailStopStart || (start == tailStopStart && result.Confidence <= tailStopConfidence)))
        {
            return;
        }

        tailStopWord = matched;
        tailStopConfidence = result.Confidence;
        tailStopStart = start;
        tailStopEnd = end;
        tailStop = result.Confidence >= stopMinConfidence;
    }

    private string[] stopWordsForTail;

    private bool TryStopSpan(RecognitionResult result, string[] stopWords, out int first, out int last, out string matched)
    {
        first = -1;
        last = -1;
        matched = null;
        if (result == null || result.Words == null || stopWords == null || result.Words.Count == 0)
        {
            return false;
        }

        var end = result.Words.Count - 1;
        while (end >= 0 && Compact(result.Words[end].Text).Length == 0)
        {
            end--;
        }

        if (end < 0)
        {
            return false;
        }

        var maxLen = 0;
        for (var i = 0; i < stopWords.Length; i++)
        {
            var len = Compact(stopWords[i]).Length;
            if (len > maxLen)
            {
                maxLen = len;
            }
        }

        if (maxLen == 0)
        {
            return false;
        }

        var acc = "";
        for (var k = end; k >= 0; k--)
        {
            acc = Compact(result.Words[k].Text) + acc;
            for (var i = 0; i < stopWords.Length; i++)
            {
                if (acc == Compact(stopWords[i]))
                {
                    first = k;
                    last = end;
                    matched = stopWords[i];
                }
            }

            if (acc.Length >= maxLen)
            {
                break;
            }
        }

        return first >= 0;
    }

    private bool TryTailRange(RecognitionResult result, int first, int last, out long start, out long end)
    {
        start = 0;
        end = 0;
        try
        {
            var wordAudio = result.GetAudioForWordRange(result.Words[first], result.Words[last]);
            if (wordAudio == null || result.Audio == null)
            {
                return false;
            }

            start = requestStart + TickSamples(result.Audio.AudioPosition.Ticks + wordAudio.AudioPosition.Ticks);
            end = start + TickSamples(wordAudio.Duration.Ticks);
            return start >= requestStart && end <= requestEnd && end > start;
        }
        catch
        {
            return false;
        }
    }

    private static string Compact(string value)
    {
        if (string.IsNullOrEmpty(value))
        {
            return "";
        }

        var chars = new char[value.Length];
        var count = 0;
        for (var i = 0; i < value.Length; i++)
        {
            var c = value[i];
            if (char.IsWhiteSpace(c) || c == '、' || c == '。' || c == ',' || c == '.' || c == '!' || c == '?' || c == '！' || c == '？' || c == '「' || c == '」')
            {
                continue;
            }

            chars[count++] = c;
        }

        return new string(chars, 0, count);
    }

    private void OnRecognized(object sender, SpeechRecognizedEventArgs args)
    {
        var result = args.Result;
        if (result == null)
        {
            rejected = true;
            return;
        }

        if (!string.IsNullOrEmpty(result.Text))
        {
            texts.Add(result.Text);
        }

        if (stopGrammar != null && ReferenceEquals(result.Grammar, stopGrammar))
        {
            stopResults++;
        }
        else
        {
            dictationResults++;
        }

        TrackConfidence(result);
        foreach (RecognizedWordUnit word in result.Words)
        {
            try
            {
                var wordAudio = result.GetAudioForWordRange(word, word);
                if (wordAudio == null || result.Audio == null)
                {
                    rejected = true;
                    continue;
                }

                var start = requestStart + TickSamples(result.Audio.AudioPosition.Ticks + wordAudio.AudioPosition.Ticks);
                var end = start + TickSamples(wordAudio.Duration.Ticks);
                if (start < requestStart || end > requestEnd || end < start)
                {
                    rejected = true;
                    continue;
                }

                lexemes.Add(new VoiceSwitchLexeme(word.Text, word.LexicalForm ?? "", start, end));
            }
            catch
            {
                rejected = true;
            }
        }

        // Alternates are diagnostics only, so a failure reading them must not reject the recognized text.
        try
        {
            foreach (RecognizedPhrase alternate in result.Alternates)
            {
                if (alternates.Count >= 3)
                {
                    break;
                }

                if (alternate.Text == result.Text)
                {
                    continue;
                }

                var reading = new List<string>();
                foreach (RecognizedWordUnit unit in alternate.Words)
                {
                    reading.Add(unit.LexicalForm ?? "");
                }

                alternates.Add(new VoiceSwitchAlternate(alternate.Text, string.Concat(reading)));
            }
        }
        catch
        {
        }
    }

    private void OnRejected(object sender, SpeechRecognitionRejectedEventArgs args)
    {
        rejected = true;
        var result = args.Result;
        if (result == null)
        {
            return;
        }

        if (!string.IsNullOrEmpty(result.Text))
        {
            rejectedTexts.Add(result.Text);
        }

        TrackConfidence(result);
    }

    private void TrackConfidence(RecognizedPhrase result)
    {
        confidence = confidence < 0 ? result.Confidence : Math.Min(confidence, result.Confidence);
    }

    private void OnCompleted(object sender, RecognizeCompletedEventArgs args)
    {
        if (args.Error != null)
        {
            error = args.Error.Message;
        }

        if (args.Cancelled)
        {
            rejected = true;
        }

        done.Set();
    }

    private static long TickSamples(long ticks)
    {
        return (long)Math.Round(((double)ticks) * 16000.0 / 10000000.0, MidpointRounding.AwayFromZero);
    }
}

public sealed class VoiceSwitchLexeme
{
    public VoiceSwitchLexeme(string text, string reading, long start, long end)
    {
        Text = text;
        Reading = reading;
        Start = start;
        End = end;
    }

    public string Text { get; private set; }
    public string Reading { get; private set; }
    public long Start { get; private set; }
    public long End { get; private set; }
}

public sealed class VoiceSwitchAlternate
{
    public VoiceSwitchAlternate(string text, string reading)
    {
        Text = text;
        Reading = reading;
    }

    public string Text { get; private set; }
    public string Reading { get; private set; }
}
"@
$infos = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
$info = $infos | Where-Object { $_.Culture.Name -eq $locale } | Select-Object -First 1
if ($null -eq $info) { Send-Json @{ type='error'; message=("No installed Windows speech recognizer for " + $locale) }; exit 2 }
Send-Json @{ type='ready'; recognizer=$info.Description }
while ($true) {
  try {
    $requestId = $reader.ReadInt64()
    $requestStart = $reader.ReadInt64()
    $requestEnd = $reader.ReadInt64()
    $length = $reader.ReadInt32()
    $pcm = $reader.ReadBytes($length)
  } catch {
    exit 0
  }
  if ($pcm.Length -ne $length) { exit 0 }
  try {
    $collector = [VoiceSwitchSapiCollector]::new($requestId, $requestStart, $requestEnd)
    $collector.Run($info, $pcm, $stopWords, $dedicatedStop, $stopMinConfidence)
    if ($collector.Error) { Send-Json @{ type='error'; id=$requestId; message=$collector.Error }; continue }
    Send-Json @{ id=$collector.Id; text=$collector.Text; rejected=$collector.Rejected; rejectedText=$collector.RejectedText; confidence=$collector.Confidence; stopGrammar=$collector.StopGrammar; tailStop=$collector.TailStop; tailStopConfidence=$collector.TailStopConfidence; tailStopWord=$collector.TailStopWord; tailStopStart=$collector.TailStopStart; tailStopEnd=$collector.TailStopEnd; lexemes=@($collector.Lexemes | ForEach-Object { @{ text=$_.Text; reading=$_.Reading; start=$_.Start; end=$_.End } }); alternates=@($collector.Alternates | ForEach-Object { @{ text=$_.Text; reading=$_.Reading } }) }
  } catch {
    Send-Json @{ type='error'; id=$requestId; message=$_.Exception.Message }
  }
}
""";
}
