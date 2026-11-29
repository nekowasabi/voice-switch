using System.Collections.Immutable;
using System.Diagnostics;
using System.Text.Json;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

internal static class HandoffRootTests
{
    // The resolver's alias must be judged and returned as given. Before the fix the decision ran Path.GetFullPath on it:
    // on Windows that expands a real 8.3 alias back to the long non-ASCII name, and here it prefixes the non-ASCII
    // working directory to a relative alias, so both hosts fell back to the shared folder.
    public static bool DecisionKeepsTheShortName()
    {
        var temp = Directory.CreateTempSubdirectory("vs-handoff-root-");
        var cwd = Directory.GetCurrentDirectory();
        try
        {
            var ascii = Path.Combine(temp.FullName, "handoff");
            var profile = Path.Combine(temp.FullName, "Jöhn Smith", "handoff");
            var shared = Path.Combine(temp.FullName, "shared", "S-1-5-21-1");
            var blocker = Path.Combine(temp.FullName, "blocker");
            File.WriteAllText(blocker, "a file where the shared folder's parent should be");
            var alias = Path.Combine("JHNSMI~1", "handoff");
            Directory.SetCurrentDirectory(Directory.CreateDirectory(Path.Combine(temp.FullName, "cwd ö")).FullName);
            var asked = new List<string>();
            var preferred = RegisteredSuperwhisperHandoff.DecideRoot(ascii, path => { asked.Add(path); return null; }, shared);
            var shortName = RegisteredSuperwhisperHandoff.DecideRoot(profile, path => { asked.Add(path); return alias; }, shared);
            var unsafeShort = RegisteredSuperwhisperHandoff.DecideRoot(profile, _ => "Jöhn~1", shared);
            var noShort = RegisteredSuperwhisperHandoff.DecideRoot(profile, _ => null, shared);
            var unusable = RegisteredSuperwhisperHandoff.DecideRoot(profile, _ => null, Path.Combine(blocker, "S-1-5-21-1"));
            return preferred == new PreferredRoot(ascii)
                && shortName == new ShortNameRoot(alias)
                && asked.SequenceEqual([profile])
                && Directory.Exists(profile)
                && unsafeShort == new SharedRoot(shared)
                && noShort == new SharedRoot(shared)
                && Directory.Exists(shared)
                && unusable is UnusableRoot { Path: var kept } && kept == profile;
        }
        finally
        {
            Directory.SetCurrentDirectory(cwd);
            temp.Delete(recursive: true);
        }
    }

    // End to end on a real volume: the OS alias of a non-ASCII folder becomes the root and reaches Superwhisper unexpanded.
    public static TestOutcome RealShortNameReachesSuperwhisper()
    {
        if (!OperatingSystem.IsWindows())
        {
            return TestOutcome.Skip("requires native Windows 8.3 short names");
        }

        var temp = Directory.CreateTempSubdirectory("vs-handoff-root-");
        try
        {
            // A space alone makes the long name intake-unsafe and gives an ASCII alias wherever the volume makes 8.3 names.
            var profile = Path.Combine(temp.FullName, "John Smith", "handoff");
            var shared = Path.Combine(temp.FullName, "shared", "S-1-5-21-1");
            Directory.CreateDirectory(profile);
            // Without 8.3 names GetShortPathName succeeds and returns the long path unchanged.
            if (RegisteredSuperwhisperHandoff.ShortPath(profile) is not { } alias
                || string.Equals(alias, profile, StringComparison.OrdinalIgnoreCase))
            {
                return TestOutcome.Skip("this volume does not generate 8.3 short names");
            }

            var root = RegisteredSuperwhisperHandoff.DecideRoot(profile, RegisteredSuperwhisperHandoff.ShortPath, shared);
            if (root != new ShortNameRoot(alias))
            {
                return TestOutcome.Fail($"root={root} alias={alias}");
            }

            var arguments = new List<string>();
            var handoff = new RegisteredSuperwhisperHandoff(root.Path, Path.Combine(temp.FullName, "recordings"),
                psi => { arguments.AddRange(psi.ArgumentList); return Process.GetCurrentProcess(); }, delay: _ => Task.CompletedTask);
            var result = handoff.SubmitAsync(new DictationAudio(Guid.NewGuid(), new SampleRange(0, 3), ImmutableArray.Create<short>(1, 2, 3)),
                CancellationToken.None).GetAwaiter().GetResult();
            return result.Status != HandoffStatus.FailedBeforeDispatch
                && arguments.Any(argument => argument.StartsWith("superwhisper://file//" + alias, StringComparison.Ordinal))
                ? TestOutcome.Pass()
                : TestOutcome.Fail($"status={result.Status} {result.Message} arguments={string.Join(" ", arguments)}");
        }
        finally
        {
            temp.Delete(recursive: true);
        }
    }

    // ".." and mixed separators in a fully qualified root: the decision and the submit read the same normalized path.
    // Before the fix the submit kept such a path as given, so a root the decision accepted failed or reached
    // Superwhisper with ".." in it.
    public static bool DecisionAndSubmitNormalizeAlike()
    {
        var temp = Directory.CreateTempSubdirectory("vs-handoff-root-");
        try
        {
            var slash = Path.AltDirectorySeparatorChar;
            var shared = Path.Combine(temp.FullName, "shared", "S-1-5-21-1");
            var throughUnsafe = temp.FullName + slash + "Jöhn Smith" + slash + ".." + slash + "handoff";
            var alias = Path.Combine(temp.FullName, "JHNSMI~1") + slash + "x" + slash + ".." + slash + "handoff";
            var preferred = RegisteredSuperwhisperHandoff.DecideRoot(throughUnsafe, _ => null, shared);
            var shortName = RegisteredSuperwhisperHandoff.DecideRoot(Path.Combine(temp.FullName, "Jöhn Smith", "handoff"), _ => alias, shared);
            return preferred is PreferredRoot && shortName is ShortNameRoot
                && Submits(preferred.Path, Path.Combine(temp.FullName, "handoff"))
                && Submits(shortName.Path, Path.Combine(temp.FullName, "JHNSMI~1", "handoff"));
        }
        finally
        {
            temp.Delete(recursive: true);
        }

        static bool Submits(string root, string normalized)
        {
            var arguments = new List<string>();
            var handoff = new RegisteredSuperwhisperHandoff(root, normalized + "-recordings",
                psi => { arguments.AddRange(psi.ArgumentList); return Process.GetCurrentProcess(); }, delay: _ => Task.CompletedTask);
            var id = Guid.NewGuid();
            var result = handoff.SubmitAsync(new DictationAudio(id, new SampleRange(0, 3), ImmutableArray.Create<short>(1, 2, 3)),
                CancellationToken.None).GetAwaiter().GetResult();
            return result.Status != HandoffStatus.FailedBeforeDispatch
                && arguments.Contains("superwhisper://file//" + Path.Combine(normalized, $"{id:N}.wav"));
        }
    }

    // An upgrade moves the root off the ProgramData folder an earlier version used. A temporary mode that version left
    // recorded there after a crash is still restored, once, and a missing ProgramData folder is not created.
    public static bool RecoversTheSharedRootAfterAnUpgrade()
    {
        var temp = Directory.CreateTempSubdirectory("vs-handoff-upgrade-");
        try
        {
            var active = Path.Combine(temp.FullName, "JHNSMI~1", "handoff");
            var shared = Directory.CreateDirectory(Path.Combine(temp.FullName, "shared", "S-1-5-21-1")).FullName;
            var prefs = Path.Combine(temp.FullName, "preferences.json");
            var journal = Path.Combine(shared, "mode-restore.json");
            File.WriteAllText(prefs, "{\"activeMode\":\"temporary\"}");
            File.WriteAllText(journal, JsonSerializer.Serialize(new ModeRestore("before", "temporary")));
            var launches = new List<string>();
            RegisteredSuperwhisperHandoff Handoff(string sharedRoot) => new(active, Path.Combine(temp.FullName, "recordings"), psi =>
            {
                var argument = psi.ArgumentList[0];
                launches.Add(argument);
                if (argument.Contains("mode?key=", StringComparison.Ordinal))
                    File.WriteAllText(prefs, JsonSerializer.Serialize(new { activeMode = Uri.UnescapeDataString(argument.Split("key=")[1]) }));
                return new Process();
            }, delay: _ => Task.CompletedTask, preferencesPath: prefs, modesDir: Path.Combine(temp.FullName, "modes"), sharedRoot: sharedRoot);
            var handoff = Handoff(shared);
            var first = handoff.RecoverAsync(CancellationToken.None).GetAwaiter().GetResult();
            var second = handoff.RecoverAsync(CancellationToken.None).GetAwaiter().GetResult();
            var absent = Path.Combine(temp.FullName, "absent", "S-1-5-21-1");
            var missing = Handoff(absent).RecoverAsync(CancellationToken.None).GetAwaiter().GetResult();
            var recovered = launches.SequenceEqual(["superwhisper://mode?key=before"]) && !File.Exists(journal);
            // A crash-left record found only at the next handoff is restored before that handoff dispatches.
            File.WriteAllText(prefs, "{\"activeMode\":\"temporary\"}");
            File.WriteAllText(journal, JsonSerializer.Serialize(new ModeRestore("before", "temporary")));
            launches.Clear();
            var submitted = handoff.SubmitAsync(new DictationAudio(Guid.NewGuid(), new SampleRange(0, 3), ImmutableArray.Create<short>(1, 2, 3)),
                CancellationToken.None).GetAwaiter().GetResult();
            return first && second && missing && recovered
                && submitted.Status != HandoffStatus.FailedBeforeDispatch
                && launches.Count == 2 && launches[0] == "superwhisper://mode?key=before" && launches[1].StartsWith("superwhisper://file//", StringComparison.Ordinal)
                && !File.Exists(journal)
                && File.ReadAllText(prefs).Contains("\"before\"", StringComparison.Ordinal)
                && !Directory.Exists(Path.GetDirectoryName(absent));
        }
        finally
        {
            temp.Delete(recursive: true);
        }
    }

    // An upgrade off the ProgramData folder must not strand the WAVs an earlier version left there: the start sweep
    // removes them by the same age rule as the active root's, and never through a link or beside a foreign entry.
    public static TestOutcome SweepsTheSharedRootAfterAnUpgrade()
    {
        var temp = Directory.CreateTempSubdirectory("vs-handoff-shared-sweep-");
        try
        {
            var stale = DateTime.UtcNow.AddMinutes(-11);
            // Every WAV carries a name the handoff writes, so only the guard under test can keep it.
            var old = () => $"{Guid.NewGuid():N}.wav";
            string Wav(string dir, string name, DateTime? stamp = null)
            {
                Directory.CreateDirectory(dir);
                var path = Path.Combine(dir, name);
                File.WriteAllBytes(path, [1]);
                if (stamp is { } at) File.SetLastWriteTimeUtc(path, at);
                return path;
            }

            void Start(string active, string shared) =>
                _ = new RegisteredSuperwhisperHandoff(active, Path.Combine(temp.FullName, "recordings"), sharedRoot: shared);

            var active = Path.Combine(temp.FullName, "active");
            var shared = Path.Combine(temp.FullName, "shared", "S-1-5-21-1");
            // Created the way the root decision creates it, so on Windows it carries the private ACL.
            _ = RegisteredSuperwhisperHandoff.DecideRoot(Path.Combine(temp.FullName, "Jöhn Smith", "handoff"), _ => null, shared);
            var sharedOld = Wav(shared, old(), stale);
            var sharedFresh = Wav(shared, "fresh.wav");
            var journal = Path.Combine(shared, "mode-restore.json");
            File.WriteAllText(journal, JsonSerializer.Serialize(new ModeRestore("before", "temporary")));
            File.SetLastWriteTimeUtc(journal, stale);
            Start(active, shared);
            if (File.Exists(sharedOld) || !File.Exists(sharedFresh) || !File.Exists(journal))
                return TestOutcome.Fail($"shared root: old={File.Exists(sharedOld)} fresh={File.Exists(sharedFresh)} journal={File.Exists(journal)}");

            // A foreign directory beside the WAVs stops that root's sweep and only that root's.
            var blocked = Path.Combine(temp.FullName, "blocked");
            var blockedOld = Wav(blocked, old(), stale);
            Directory.CreateDirectory(Path.Combine(blocked, "foreign"));
            var activeOld = Wav(active, old(), stale);
            Start(active, blocked);
            if (!File.Exists(blockedOld) || File.Exists(activeOld))
                return TestOutcome.Fail($"blocked shared root: shared old kept={File.Exists(blockedOld)} active old kept={File.Exists(activeOld)}");

            var absent = Path.Combine(temp.FullName, "absent", "S-1-5-21-1");
            Start(active, absent);
            if (Directory.Exists(Path.GetDirectoryName(absent)))
                return TestOutcome.Fail("a missing shared root was created");

            if (OperatingSystem.IsWindows()) return TestOutcome.Pass();
            // Links are portable only off Windows: a linked shared root, or a linked WAV in it, deletes nothing.
            var outside = Path.Combine(temp.FullName, "outside");
            var outsideOld = Wav(outside, old(), stale);
            var linkedRoot = Path.Combine(temp.FullName, "linked-root");
            Directory.CreateSymbolicLink(linkedRoot, outside);
            Start(active, linkedRoot);
            var withLink = Path.Combine(temp.FullName, "with-link");
            var besideLinkOld = Wav(withLink, old(), stale);
            File.CreateSymbolicLink(Path.Combine(withLink, old()), outsideOld);
            Start(active, withLink);
            return File.Exists(outsideOld) && File.Exists(besideLinkOld)
                ? TestOutcome.Pass()
                : TestOutcome.Fail($"links: outside kept={File.Exists(outsideOld)} beside link kept={File.Exists(besideLinkOld)}");
        }
        finally
        {
            temp.Delete(recursive: true);
        }
    }

    // ProgramData is shared with other apps and users, and the active root may be that same folder: the start sweep
    // deletes only the names the handoff writes (<session GUID in N format>.wav), whatever else is old there.
    public static TestOutcome SweepKeepsWavsTheHandoffDidNotName()
    {
        var temp = Directory.CreateTempSubdirectory("vs-handoff-sweep-names-");
        try
        {
            var stale = DateTime.UtcNow.AddMinutes(-11);
            var foreignNames = new[] { "old.wav", "meeting.wav", $"{Guid.NewGuid():D}.wav", $"{Guid.NewGuid():N}.wav.wav", $"{Guid.NewGuid():N}x.wav" };
            (string Ours, string[] Foreign) Fill(string dir)
            {
                Directory.CreateDirectory(dir);
                string Stale(string name)
                {
                    var path = Path.Combine(dir, name);
                    File.WriteAllBytes(path, [1]);
                    File.SetLastWriteTimeUtc(path, stale);
                    return path;
                }

                return (Stale($"{Guid.NewGuid():N}.wav"), foreignNames.Select(Stale).ToArray());
            }

            var active = Path.Combine(temp.FullName, "active");
            var shared = Path.Combine(temp.FullName, "shared", "S-1-5-21-1");
            _ = RegisteredSuperwhisperHandoff.DecideRoot(Path.Combine(temp.FullName, "Jöhn Smith", "handoff"), _ => null, shared);
            var inActive = Fill(active);
            var inShared = Fill(shared);
            _ = new RegisteredSuperwhisperHandoff(active, Path.Combine(temp.FullName, "recordings"), sharedRoot: shared);
            var kept = inActive.Foreign.Concat(inShared.Foreign).Where(File.Exists).Count();
            return !File.Exists(inActive.Ours) && !File.Exists(inShared.Ours) && kept == foreignNames.Length * 2
                ? TestOutcome.Pass()
                : TestOutcome.Fail($"active ours kept={File.Exists(inActive.Ours)} shared ours kept={File.Exists(inShared.Ours)} foreign kept={kept}/{foreignNames.Length * 2}");
        }
        finally
        {
            temp.Delete(recursive: true);
        }
    }
}
