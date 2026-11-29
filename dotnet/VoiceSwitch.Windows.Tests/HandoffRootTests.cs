using System.Collections.Immutable;
using System.Diagnostics;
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
            if (RegisteredSuperwhisperHandoff.ShortPath(profile) is not { } alias)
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
}
