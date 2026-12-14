using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;
using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows;

// Wake-word audio is pasted by Superwhisper in its active mode; automatic audio needs a verified no-auto-paste mode and stays in history.
public sealed class RegisteredSuperwhisperHandoff : IDictationHandoff
{
    private static readonly TimeSpan Tick = TimeSpan.FromMilliseconds(100);
    // A WAV kept after NoResult may still be read by a cold-starting Superwhisper; ten minutes outlives that.
    private static readonly TimeSpan SweepAge = TimeSpan.FromMinutes(10);
    private readonly string root;
    private readonly string recordingsDir;
    private readonly Func<ProcessStartInfo, Process?> startProcess;
    private readonly bool dryRun;
    private readonly Action<nint> restoreFocus;
    private readonly Func<TimeSpan, Task> delay;
    private readonly Func<string, Task<RouteResult>>? onTranscribed;
    private readonly string? superwhisperMode;
    private readonly string[]? preserveTranscriptModeNames;
    private readonly IReadOnlyDictionary<string, string>? transcriptReplacements;
    private readonly string preferencesPath;
    private readonly string modesDir;
    private readonly Func<WakeAction, string, CancellationToken, Task> post;
    private readonly string? sharedRoot;
    private static readonly SemaphoreSlim ModeOwner = new(1, 1);
    private static string JournalPath(string dir) => Path.Combine(dir, "mode-restore.json");

    public RegisteredSuperwhisperHandoff(
        string root,
        string recordingsDir,
        Func<ProcessStartInfo, Process?>? startProcess = null,
        bool dryRun = false,
        Action<nint>? restoreFocus = null,
        Func<TimeSpan, Task>? delay = null,
        Func<string, Task<RouteResult>>? onTranscribed = null,
        string? superwhisperMode = null,
        string? preferencesPath = null,
        string? modesDir = null,
        Func<WakeAction, string, CancellationToken, Task>? post = null,
        string? sharedRoot = null,
        string[]? preserveTranscriptModeNames = null,
        IReadOnlyDictionary<string, string>? transcriptReplacements = null)
    {
        this.root = root;
        // Earlier versions put a non-ASCII profile's root there, and a crash may have left its mode recovery behind.
        this.sharedRoot = string.Equals(sharedRoot, root, StringComparison.OrdinalIgnoreCase) ? null : sharedRoot;
        this.post = post ?? PostAction.SendAsync;
        this.recordingsDir = recordingsDir;
        this.startProcess = startProcess ?? Process.Start;
        this.dryRun = dryRun;
        this.restoreFocus = restoreFocus ?? (_ => { });
        this.delay = delay ?? (span => Task.Delay(span));
        this.onTranscribed = onTranscribed;
        this.superwhisperMode = string.IsNullOrWhiteSpace(superwhisperMode) ? null : superwhisperMode.Trim();
        this.preserveTranscriptModeNames = preserveTranscriptModeNames;
        this.transcriptReplacements = transcriptReplacements;
        this.preferencesPath = preferencesPath ?? WindowsPaths.SuperwhisperPreferencesPath();
        this.modesDir = modesDir ?? WindowsPaths.SuperwhisperModesPath();
        if (!dryRun)
        {
            Sweep(sharedRoot);
        }
    }

    public async Task<HandoffResult> SubmitAsync(DictationAudio audio, CancellationToken cancellation)
    {
        await ModeOwner.WaitAsync(cancellation);
        try { return await SubmitOwnedAsync(audio, cancellation); }
        finally { ModeOwner.Release(); }
    }

    private async Task<HandoffResult> SubmitOwnedAsync(DictationAudio audio, CancellationToken cancellation)
    {
        // Nobody asked for an automatic recording, so it may only enter a mode verified not to paste.
        var controlled = audio.Wake.IsAutomatic;
        var protect = HasProtectedModes(preserveTranscriptModeNames);
        // Keeps the file write and process launch off the runtime loop even though they start synchronously.
        await Task.Yield();
        if (dryRun)
        {
            return new HandoffResult(HandoffStatus.DryRunSuppressed, audio.SessionId, null, "dry-run kept audio in memory only");
        }

        if (audio.Action?.Target is not null)
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "target actions require local recognition");
        if (DictationHistory.Shared.Select(audio.SessionId) is not null)
            return new HandoffResult(HandoffStatus.RecordedLocally, audio.SessionId, null, "duplicate session already retained");
        var wav = HandoffWav(audio);
        if (wav is null)
            return new HandoffResult(HandoffStatus.NoResult, audio.SessionId, null, "no speech above room noise");
        var historyGeneration = DictationHistory.Shared.Generation;
        var wavPath = Path.Combine(root, $"{audio.SessionId:N}.wav");
        if (BuildFileIntakeArgument(wavPath) is not { } argument)
        {
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null,
                $"Superwhisper file intake needs an ASCII path without spaces; nothing was written or sent: {Path.GetFullPath(wavPath)}");
        }

        if (!TryOwnMode(root, out var ownership))
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "mode ownership unavailable; local history required");
        using var heldOwnership = ownership;
        if (File.Exists(JournalPath(root)) && !await AwaitRunsSettledAsync())
        {
            Log.Info($"superwhisper mode: an earlier run is still in flight; recording goes to local history sid={audio.SessionId}");
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "an earlier run is still in flight; local history required");
        }
        if (!await RecoverOwnedAsync(root, audio.Target) || !await RecoverFromAsync(sharedRoot, audio.Target))
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "mode recovery is unresolved");
        var actionMode = string.IsNullOrWhiteSpace(audio.Action?.SuperwhisperMode) ? null : audio.Action.SuperwhisperMode.Trim();
        // An action's text goes only to its URL, so it also needs the no-auto-paste mode unless the action names its own.
        var wantedMode = controlled ? superwhisperMode : audio.Action is null ? null : actionMode ?? superwhisperMode;
        if (controlled && !SuperwhisperModes.HasAutoPasteDisabled(wantedMode, ReadModes()))
            return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "no verified no-auto-paste mode; local history required");
        var (modeRequested, previousMode) = await EnterModeAsync(wantedMode, audio.Target);
        string? text = null;
        var originalRetained = false;
        HashSet<string> previousRuns = [];
        var launched = false;
        var since = 0L;
        try
        {
            if (controlled && (!modeRequested || !SuperwhisperModes.HasAutoPasteDisabled(wantedMode, ReadModes())))
                return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "controlled mode not confirmed; local history required");
            if (controlled || protect)
            {
                try { previousRuns = Directory.Exists(recordingsDir) ? Directory.GetDirectories(recordingsDir).Select(Path.GetFileName).OfType<string>().ToHashSet(StringComparer.Ordinal) : []; }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                { return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, "recordings baseline unavailable; local history required"); }
            }
            var ownsWav = false;
            try
            {
                ValidateOwnedState(root);
                Directory.CreateDirectory(root);
                ValidateOwnedState(root);
                ownsWav = true;
                await File.WriteAllBytesAsync(wavPath, wav, cancellation);
                Launch(argument);
                launched = true;
            }
            catch (Exception ex)
            {
                if (ownsWav)
                {
                    TryDelete(wavPath);
                }

                return new HandoffResult(HandoffStatus.FailedBeforeDispatch, audio.SessionId, null, ex.Message);
            }

            since = DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 2;
            var clock = Stopwatch.StartNew();
            var waitForLlm = (previousMode is not null || protect)
                && SuperwhisperModes.UsesLanguageModel(wantedMode, ReadModes(), protect ? ReadActiveMode() : null);
            HashSet<string>? observedFolders = protect || controlled || audio.Action is not null ? [] : null;
            for (var i = 0; i < 300 && text is null; i++)
            {
                // Why: restoring focus and checking the result together avoids a fixed two-second wait.
                if (i < 20) restoreFocus(audio.Target);
                text = FindResult(recordingsDir, since, previousRuns, waitForLlm,
                    preserveTranscriptModeNames: preserveTranscriptModeNames, transcriptReplacements: transcriptReplacements,
                    observedFolders: observedFolders, onRetained: () => originalRetained = true);
                if (observedFolders is { Count: > 1 }) break;
                if (text is null)
                {
                    await delay(Tick);
                }
            }

            if (text is null && observedFolders is null) text = FindResult(recordingsDir, since, previousRuns, acceptPending: true);

            if (text is not null)
            {
                Log.Info($"dictation: {text.Length} chars in {clock.ElapsedMilliseconds} ms audio={audio.Samples.Length / (double)Pcm16Wav.Rate:F2}s sid={audio.SessionId}");
            }
        }
        finally
        {
            // Restoring while Superwhisper still works on the file lets it paste in the restored mode. With no judged run the
            // recovery state stays, and the next handoff or launch restores it once nothing is in flight.
            if (previousMode is not null)
            {
                if (!launched || text is not null || (!protect
                    && ReadRuns(recordingsDir, since, previousRuns).Any(meta => SuperwhisperRuns.Classify(meta) != SuperwhisperRun.Unjudged)))
                    await RecoverOwnedAsync(root, audio.Target);
                else
                    Log.Info($"superwhisper mode: kept {wantedMode} until the run finishes sid={audio.SessionId}");
            }
        }

        if (text is null)
        {
            Log.Info($"dictation: no superwhisper result within 30 s, kept {wavPath}");
            return new HandoffResult(HandoffStatus.NoResult, audio.SessionId, wavPath, "no Superwhisper result within 30 s; WAV kept");
        }

        TryDelete(wavPath);
        cancellation.ThrowIfCancellationRequested();
        JournalDelivery? delivery = controlled ? JournalDelivery.History
            : audio.Action is not null ? JournalDelivery.Action
            : onTranscribed is null ? JournalDelivery.Paste : null;
        JournalNotes.Note(audio.SessionId, delivery: delivery);
        if (!DictationHistory.Shared.Add(audio.SessionId, text, audio.Wake, historyGeneration, audio.TranscriptPolicy,
                originalRetained: originalRetained && !controlled && audio.Action is null))
            return new HandoffResult(HandoffStatus.RecordedLocally, audio.SessionId, null, "transcript discarded");
        if (controlled)
            return new HandoffResult(HandoffStatus.Transcribed, audio.SessionId, null, "Superwhisper result added to history");
        if (audio.Action is { } action)
        {
            // Mac parity: an action's text goes only to its URL, never to a tmux pane or a paste.
            try
            {
                if (action.TokenEnv is not null)
                {
                    await post(action, text, cancellation);
                    Log.Info($"dictation delivered: post {action.Name}");
                }
                else
                {
                    if (GrokBotPrompt.IsPrompt(action.Url))
                    {
                        var (_, truncated) = GrokBotPrompt.Fit(text);
                        if (truncated)
                        {
                            Log.Info($"grokbot prompt text truncated to 1000 encoded chars for action {action.Name}");
                        }
                    }

                    LaunchUrl(action.InputUrl(text));
                    Log.Info($"dictation delivered: action {action.Name}");
                }
            }
            catch (Exception ex)
            {
                Log.Info($"dictation action {action.Name} failed: {ex.Message}");
            }

            return new HandoffResult(HandoffStatus.Transcribed, audio.SessionId, null, "Superwhisper result found; WAV deleted");
        }

        var route = RouteResult.NotRouted;
        if (onTranscribed is not null)
        {
            // The route is a side effect on the result; whatever it throws must not change the handoff status.
            try
            {
                route = await onTranscribed(text);
            }
            catch (Exception ex)
            {
                Log.Info($"tmux: route failed: {ex.Message}");
                route = RouteResult.NotRouted;
            }
        }

        // Why: Superwhisper may already have pasted its rewrite. Offer the original without a second paste.
        if (originalRetained)
            Log.Info($"dictation: original retained, no second paste sid={audio.SessionId}");
        else if (SuperwhisperModes.Decide(modeRequested, route.Disposition) == DictationDelivery.Superwhisper)
            Log.Info("dictation delivered: superwhisper");

        return new HandoffResult(HandoffStatus.Transcribed, audio.SessionId, null, "Superwhisper result found; WAV deleted");
    }

    private static byte[]? HandoffWav(DictationAudio audio)
    {
        var samples = audio.Samples.AsSpan();
        if (audio.WhisperRms is not float rms) return Pcm16Wav.Encode(TrimQuietTail(TrimQuietHead(samples)));
        var speech = NoWakePolicy.WhisperSamples(samples, rms, padded: true);
        return speech.IsEmpty ? null : Pcm16Wav.Encode(speech);
    }

    // Superwhisper drops the first sentence of quiet speech when the file opens with the session's 300 ms preroll of
    // room noise (voice-switch.log 2026-10-12; reproduced 4/5 with the real app, 0/20 once the head was cut), so the file
    // it reads starts at most 120 ms before the first sample that is clearly speech. The session range is untouched.
    internal static ReadOnlySpan<short> TrimQuietHead(ReadOnlySpan<short> samples)
    {
        const short speech = 300;
        const int keep = Pcm16Wav.Rate * 120 / 1000;
        var first = 0;
        while (first < samples.Length && Math.Abs((int)samples[first]) < speech) first++;
        // ponytail: a fixed amplitude gate; a click in the preroll keeps the whole head. Use frame RMS if that shows up in the log.
        return first == samples.Length ? samples : samples[Math.Max(0, first - keep)..];
    }

    internal static ReadOnlySpan<short> TrimQuietTail(ReadOnlySpan<short> samples)
    {
        const short speech = 300;
        const int keep = Pcm16Wav.Rate * 150 / 1000;
        var last = samples.Length - 1;
        while (last >= 0 && Math.Abs((int)samples[last]) < speech) last--;
        return last < 0 ? samples : samples[..Math.Min(samples.Length, last + 1 + keep)];
    }

    // Requested is true only when the configured mode is confirmed active; Previous is the mode to switch back to.
    // Without a readable activeMode there would be nothing to switch back to, so the mode is left alone.
    // A failed poll leaves Requested false and production rejects file intake.
    private async Task<(bool Requested, string? Previous)> EnterModeAsync(string? superwhisperMode, nint target)
    {
        if (superwhisperMode is null)
        {
            return (false, null);
        }

        var key = SuperwhisperModes.ResolveKey(superwhisperMode, ReadModes());
        if (key is null)
        {
            Log.Info($"superwhisper mode \"{superwhisperMode}\" not found; using the active mode");
            return (false, null);
        }

        var active = ReadActiveMode();
        if (active is null)
        {
            Log.Info("superwhisper mode: activeMode is unreadable; using the active mode");
            return (false, null);
        }

        if (active == key)
        {
            return (true, null);
        }

        if (!SaveRestore(new ModeRestore(active, key))) return (false, null);
        Log.Info($"superwhisper mode: {key} (was {active})");
        await SwitchModeAsync(key, target);
        // Mirror Mac enterSuperwhisperMode: only claim Requested when activeMode actually matches.
        if (ReadActiveMode() != key)
        {
            return (false, active);
        }

        return (true, active);
    }

    private async Task<bool> SwitchModeAsync(string key, nint target)
    {
        try
        {
            Launch("superwhisper://mode?key=" + Uri.EscapeDataString(key));
        }
        catch (Exception ex)
        {
            Log.Info($"superwhisper mode: switch to {key} failed to start: {ex.Message}");
            return false;
        }

        for (var i = 0; i < 30; i++)
        {
            await delay(Tick);
            // A Superwhisper URL may bring it to the front, as the file URL does.
            restoreFocus(target);
            if (ReadActiveMode() == key)
            {
                return true;
            }
        }

        Log.Info($"superwhisper mode: {key} not active after 3 s; continuing");
        return false;
    }

    public async Task<bool> RecoverAsync(CancellationToken cancellation)
    {
        if (dryRun) return true;
        await ModeOwner.WaitAsync(cancellation);
        try { return await RecoverFromAsync(root, 0) && await RecoverFromAsync(sharedRoot, 0); }
        finally { ModeOwner.Release(); }
    }

    // Owns dir's lock only while its journal exists, so a missing ProgramData folder is never created here.
    private async Task<bool> RecoverFromAsync(string? dir, nint target)
    {
        if (dir is null || !File.Exists(JournalPath(dir))) return true;
        if (!TryOwnMode(dir, out var ownership)) return false;
        using var heldOwnership = ownership;
        if (!await AwaitRunsSettledAsync())
        {
            Log.Info("superwhisper mode: an earlier run is still in flight; the next handoff restores the mode");
            return false;
        }
        return await RecoverOwnedAsync(dir, target);
    }

    private static bool TryOwnMode(string dir, out FileStream? ownership)
    {
        ownership = null;
        try
        {
            ValidateOwnedState(dir);
            Directory.CreateDirectory(dir);
            ValidateOwnedState(dir);
            ownership = new FileStream(Path.Combine(dir, "mode-owner.lock"), FileMode.OpenOrCreate,
                FileAccess.ReadWrite, FileShare.None, 1, FileOptions.DeleteOnClose);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException) { return false; }
    }

    private bool SaveRestore(ModeRestore state)
    {
        try
        {
            ValidateOwnedState(root);
            Directory.CreateDirectory(root);
            ValidateOwnedState(root);
            var temporary = JournalPath(root) + "." + Guid.NewGuid().ToString("N");
            File.WriteAllText(temporary, JsonSerializer.Serialize(state));
            File.Move(temporary, JournalPath(root), true);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            Log.Info("superwhisper mode: cannot save recovery state; no mode switch");
            return false;
        }
    }

    private async Task<bool> RecoverOwnedAsync(string dir, nint target)
    {
        var journal = JournalPath(dir);
        try
        {
            ValidateOwnedState(dir);
            if (!File.Exists(journal)) return true;
            if (new FileInfo(journal).Length > 8192) return false;
            var state = JsonSerializer.Deserialize<ModeRestore>(File.ReadAllText(journal));
            if (state is null) return false;
            switch (state.Decide(ReadActiveMode()))
            {
                case ModeRecovery.Unknown: return false;
                case ModeRecovery.Restore:
                    if (!await SwitchModeAsync(state.Previous, target)) return false;
                    Log.Info("superwhisper mode restored from recovery state");
                    break;
            }
            File.Delete(journal);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            Log.Info("superwhisper mode recovery unavailable; local history required");
            return false;
        }
    }

    private string? ReadActiveMode()
    {
        try
        {
            return SuperwhisperModes.ActiveMode(File.Exists(preferencesPath) ? File.ReadAllText(preferencesPath) : null);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private IEnumerable<string> ReadModes()
    {
        try
        {
            return Directory.Exists(modesDir)
                ? Directory.EnumerateFiles(modesDir, "*.json").Order(StringComparer.Ordinal).Select(File.ReadAllText).ToList()
                : [];
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return [];
        }
    }

    private void Launch(string argument)
    {
        var psi = new ProcessStartInfo(ResolveSuperwhisperExecutable())
        {
            UseShellExecute = false,
            CreateNoWindow = true
        };
        psi.ArgumentList.Add(argument);
        (startProcess(psi) ?? throw new InvalidOperationException("Process.Start returned null")).Dispose();
    }

    // Same launcher as PlatformDefaults.SuperwhisperToggle, without a shell; the URL is validated and percent-encoded, so it
    // needs no quoting.
    private void LaunchUrl(string url)
    {
        var psi = new ProcessStartInfo("rundll32.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true
        };
        psi.ArgumentList.Add("url.dll,FileProtocolHandler");
        psi.ArgumentList.Add(url);
        (startProcess(psi) ?? throw new InvalidOperationException("Process.Start returned null")).Dispose();
    }

    // The levels DefaultSharedRoot puts below the ProgramData base: voice-switch, dictation-handoffs, <SID>.
    private const int SharedRootDepth = 3;

    // The ProgramData folder only this user can open; also where earlier versions put every non-ASCII profile's root.
    public static string DefaultSharedRoot()
    {
        var sid = OperatingSystem.IsWindows() ? WindowsIdentity.GetCurrent().User?.Value ?? "user" : "user";
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "voice-switch", "dictation-handoffs", sid);
    }

    // The production root, decided once per run start and logged.
    public static string DefaultRoot()
    {
        var preferred = WindowsPaths.DefaultHandoffPath();
        var root = DecideRoot(preferred, ShortPath, DefaultSharedRoot());
        Log.Info(root is PreferredRoot or UnusableRoot
            ? $"dictation handoff: WAV folder {root.Path}"
            : $"dictation handoff: WAV folder {root.Path} (fallback: {preferred} is not a plain ASCII path)");
        return root.Path;
    }

    // Superwhisper's file intake takes only plain ASCII paths, so a non-ASCII or spaced profile name would fail every
    // dictation. Fall back to the folder's 8.3 short name, then to a folder under ProgramData that only this user can open.
    public static HandoffRoot DecideRoot(string preferred, Func<string, string?> shortPath, string shared)
    {
        if (IsIntakeSafe(IntakePath(preferred)))
        {
            return new PreferredRoot(preferred);
        }

        try
        {
            // A short name exists only for a folder that exists, and only where the volume generates 8.3 names.
            Directory.CreateDirectory(preferred);
            // A relative answer (only a test resolver gives one) is judged as given.
            if (shortPath(preferred) is { } shortened
                && IsIntakeSafe(Path.IsPathFullyQualified(shortened) ? IntakePath(shortened) : shortened))
            {
                return new ShortNameRoot(shortened);
            }

            CreatePrivateDirectory(shared);
            return new SharedRoot(shared);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            Log.Info($"dictation handoff: no intake-safe WAV folder: {ex.Message}");
            return new UnusableRoot(preferred);
        }
    }

    public static string? ShortPath(string path)
    {
        if (!OperatingSystem.IsWindows())
        {
            return null;
        }

        var buffer = new StringBuilder(1024);
        var length = GetShortPathName(path, buffer, buffer.Capacity);
        return length > 0 && length < buffer.Capacity ? buffer.ToString() : null;
    }

    private static void CreatePrivateDirectory(string path)
    {
        if (!OperatingSystem.IsWindows())
        {
            Directory.CreateDirectory(path);
            return;
        }

        // ProgramData lets every user read what another creates, and these WAVs are the user's voice.
        var user = WindowsIdentity.GetCurrent().User ?? throw new InvalidOperationException("current user SID is unavailable");
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(user, FileSystemRights.FullControl,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        var dir = new DirectoryInfo(path);
        Directory.CreateDirectory(dir.Parent!.FullName);
        if (dir.Exists)
        {
            dir.SetAccessControl(security);
        }
        else
        {
            dir.Create(security);
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int GetShortPathName(string longPath, StringBuilder shortPath, int bufferLength);

    private static bool HasProtectedModes(string[]? names) =>
        names?.Any(name => !string.IsNullOrWhiteSpace(name)) == true;

    // Superwhisper writes one <unix-seconds>/meta.json per run; the newest run at or after `since` is ours.
    // waitForLlm: it writes `result` first and `llmResult` after its language model, and pastes per the mode active at that
    // second write, so a temporary mode must stay until then (restoring at the first write pasted automatic recordings).
    internal static string? FindResult(string recordingsDir, long sinceUnixSeconds, IReadOnlySet<string>? previousRuns = null,
        bool waitForLlm = false, bool acceptPending = false, string[]? preserveTranscriptModeNames = null,
        IReadOnlyDictionary<string, string>? transcriptReplacements = null, HashSet<string>? observedFolders = null,
        Action? onRetained = null)
    {
        var protect = HasProtectedModes(preserveTranscriptModeNames);
        if (protect) observedFolders ??= [];
        foreach (var meta in ReadRuns(recordingsDir, sinceUnixSeconds, previousRuns, observedFolders))
        {
            if (protect && SuperwhisperRuns.Classify(meta) == SuperwhisperRun.Unjudged) return null;
            foreach (var key in new[] { "llmResult", "result" })
            {
                var text = SuperwhisperRuns.Text(meta, key);
                if (text.Length == 0) continue;
                // A pending transcript can still be transformed or redacted after this write.
                var pending = SuperwhisperRuns.Classify(meta) == SuperwhisperRun.Transcribed && SuperwhisperRuns.InFlight(meta);
                var finished = meta.TryGetProperty("languageModelProcessingTime", out var elapsed);
                if (key == "result" && !finished && (waitForLlm || pending)
                    && (!acceptPending || protect)) return null;
                if (!protect) return text;
                // The active preference can change while processing. Only trust this recording's mode.
                var modeName = SuperwhisperRuns.Text(meta, "modeName");
                if (string.IsNullOrWhiteSpace(modeName) || preserveTranscriptModeNames?.Contains(modeName) != true)
                    return key == "result" ? null : text;
                var original = SuperwhisperRuns.Text(meta, "result");
                // Why: a plain transcript also reaches "result", but has no completed rewrite to recover.
                var retained = key == "llmResult"
                    ? SuperwhisperRuns.ChangedTranscript(original, text, transcriptReplacements)
                    : elapsed.ValueKind == JsonValueKind.Number && elapsed.TryGetDouble(out var ms) && double.IsFinite(ms) && ms > 0
                        && meta.TryGetProperty("llmResult", out var rewrite) && rewrite.ValueKind == JsonValueKind.String && rewrite.GetString() == "";
                if (!retained) return text;
                onRetained?.Invoke();
                return original;
            }
        }

        return null;
    }

    // Newest first; unreadable runs are skipped.
    private static IEnumerable<JsonElement> ReadRuns(string recordingsDir, long sinceUnixSeconds, IReadOnlySet<string>? previousRuns,
        HashSet<string>? observedFolders = null)
    {
        string[] dirs;
        try
        {
            dirs = Directory.GetDirectories(recordingsDir);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            yield break;
        }

        var runs = dirs
            .Select(dir => (Dir: dir, Ok: long.TryParse(Path.GetFileName(dir), NumberStyles.None, CultureInfo.InvariantCulture, out var time), Time: time))
            .Where(run => run.Ok && run.Time >= sinceUnixSeconds && previousRuns?.Contains(Path.GetFileName(run.Dir)) != true)
            .OrderByDescending(run => run.Time).ToArray();
        // Count folders across polls. A second writer may not have finished meta.json or may disappear.
        if (observedFolders is not null)
        {
            observedFolders.UnionWith(runs.Select(run => run.Dir));
            if (observedFolders.Count != 1) yield break;
        }
        foreach (var run in runs)
        {
            JsonElement meta;
            try
            {
                using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(run.Dir, "meta.json")));
                meta = document.RootElement.Clone();
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
            {
                continue;
            }

            if (meta.ValueKind == JsonValueKind.Object) yield return meta;
        }
    }

    // A handoff that timed out kept its temporary mode; restoring it while that run still works lets the run paste.
    // Waits up to 30 s for runs of the last three minutes to finish; true when none is left in flight.
    private async Task<bool> AwaitRunsSettledAsync()
    {
        var since = DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 180;
        for (var i = 0; i < 300; i++)
        {
            if (!ReadRuns(recordingsDir, since, null).Any(SuperwhisperRuns.InFlight)) return true;
            await delay(Tick);
        }

        return false;
    }

    // The shared root is where an earlier version put a non-ASCII profile's WAVs; nothing else would ever remove them.
    // shared is the constructor's argument: root itself is the shared root for a profile Superwhisper cannot read.
    private void Sweep(string? shared)
    {
        SweepDirectory(root, isShared: string.Equals(shared, root, StringComparison.OrdinalIgnoreCase));
        if (sharedRoot is not null)
        {
            SweepDirectory(sharedRoot, isShared: true);
        }
    }

    // Never creates dir: a missing ProgramData folder stays missing. Deletes only the names SubmitOwnedAsync writes,
    // since the shared root sits in ProgramData beside other apps' and users' files.
    private static void SweepDirectory(string dir, bool isShared)
    {
        try
        {
            if (isShared)
            {
                ValidateSharedRoot(dir);
            }

            ValidateOwnedState(dir);
            if (!Directory.Exists(dir))
            {
                return;
            }

            var cutoff = DateTime.UtcNow - SweepAge;
            foreach (var path in Directory.EnumerateFiles(dir, "*.wav"))
            {
                try
                {
                    if (IsHandoffWavName(Path.GetFileName(path)) && File.GetLastWriteTimeUtc(path) < cutoff)
                    {
                        File.Delete(path);
                    }
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                {
                    Log.Info($"dictation handoff: sweep skipped {path}: {ex.Message}");
                }
            }
        }
        // The ACL read maps unexpected Win32 errors to InvalidOperationException or NotSupportedException (a volume
        // without security); the sweep is cleanup, so none of them may stop the start.
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException
                                       or InvalidOperationException or NotSupportedException or ArgumentException)
        {
            Log.Info($"dictation handoff: sweep skipped: {ex.Message}");
        }
    }

    // <session GUID in N format>.wav, as SubmitOwnedAsync names it.
    private static bool IsHandoffWavName(string name) =>
        name.EndsWith(".wav", StringComparison.Ordinal) && Guid.TryParseExact(name[..^4], "N", out _);

    // Every user can create folders in ProgramData, so a link at any level from the base down could aim the sweep at
    // another user's files; on Windows the folder must also carry the private ACL CreatePrivateDirectory gives it.
    private static void ValidateSharedRoot(string dir)
    {
        var level = Path.GetFullPath(dir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        for (var depth = 0; depth <= SharedRootDepth && !string.IsNullOrEmpty(level); depth++)
        {
            ValidateOwnedDirectory(level);
            level = Path.GetDirectoryName(level);
        }

        if (OperatingSystem.IsWindows() && Directory.Exists(dir))
        {
            var user = WindowsIdentity.GetCurrent().User;
            var security = new DirectoryInfo(dir).GetAccessControl();
            var rules = security.GetAccessRules(includeExplicit: true, includeInherited: true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>();
            if (!security.AreAccessRulesProtected
                || !rules.All(rule => rule.AccessControlType == AccessControlType.Allow && rule.IdentityReference.Equals(user)))
            {
                throw new InvalidDataException("handoff shared root does not carry the private ACL");
            }
        }
    }

    private static string ResolveSuperwhisperExecutable()
    {
        if (!OperatingSystem.IsWindows())
        {
            return "Superwhisper.exe";
        }

        using var key = Registry.ClassesRoot.OpenSubKey(@"Applications\Superwhisper.exe\shell\open\command");
        var command = key?.GetValue(null) as string;
        if (string.IsNullOrWhiteSpace(command))
        {
            throw new InvalidOperationException("Superwhisper registered open command was not found.");
        }

        var trimmed = command.Trim();
        if (trimmed.StartsWith('"'))
        {
            var end = trimmed.IndexOf('"', 1);
            if (end > 1)
            {
                return trimmed[1..end];
            }
        }

        return trimmed.Split(' ', 2)[0];
    }

    private static void ValidateOwnedDirectory(string root)
    {
        var fullRoot = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        if (Path.Exists(fullRoot)
            && (File.GetAttributes(fullRoot) & FileAttributes.ReparsePoint) != 0)
        {
            throw new InvalidDataException("handoff owned directory root is a reparse point");
        }
    }

    // The profile above root may legitimately be redirected (e.g. FSLogix).
    // The owned root and all its entries must be ordinary paths before the WAV write or the sweep touches them.
    private static void ValidateOwnedState(string root)
    {
        ValidateOwnedDirectory(root);
        if (!Directory.Exists(root)) return;
        foreach (var path in Directory.EnumerateFileSystemEntries(root))
        {
            var attributes = File.GetAttributes(path);
            if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
            {
                throw new InvalidDataException("handoff owned entry is a directory or reparse point");
            }
        }
    }

    private static string? BuildFileIntakeArgument(string wavPath)
    {
        var fullPath = IntakePath(wavPath);
        return IsIntakeSafe(fullPath) ? "superwhisper://file//" + fullPath : null;
    }

    // The path Superwhisper reads, used by both the root decision and the submit. Folds "." and ".." and mixed separators
    // by text: Path.GetFullPath would also expand an 8.3 alias back to the long name on Windows.
    private static string IntakePath(string path)
    {
        if (!Path.IsPathFullyQualified(path)) return Path.GetFullPath(path);
        var root = Path.GetPathRoot(path)!;
        var segments = new List<string>();
        foreach (var segment in path[root.Length..].Split([Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar], StringSplitOptions.RemoveEmptyEntries))
        {
            if (segment == "..")
            {
                if (segments.Count > 0) segments.RemoveAt(segments.Count - 1);
            }
            else if (segment != ".")
            {
                segments.Add(segment);
            }
        }

        return root.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Replace(Path.AltDirectorySeparatorChar, Path.DirectorySeparatorChar)
            + Path.DirectorySeparatorChar + string.Join(Path.DirectorySeparatorChar, segments);
    }

    private static bool IsIntakeSafe(string fullPath) =>
        fullPath.All(c => char.IsAsciiLetterOrDigit(c) || c is '/' or '\\' or ':' or '-' or '_' or '.' or '~');

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Log.Info($"dictation handoff: could not delete {path}: {ex.Message}");
        }
    }
}

// Where the handoff WAVs go. Unusable keeps the preferred path, so the handoff fails before dispatch and history keeps the audio.
public abstract record HandoffRoot(string Path);

public sealed record PreferredRoot(string Path) : HandoffRoot(Path);

public sealed record ShortNameRoot(string Path) : HandoffRoot(Path);

public sealed record SharedRoot(string Path) : HandoffRoot(Path);

public sealed record UnusableRoot(string Path) : HandoffRoot(Path);
