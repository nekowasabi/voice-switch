using VoiceSwitch.Windows.Tray;

// TrayRuntimeSupervisor.RunEnded over every (shown state, current or stale run, exit kind): what the tray shows after
// a run ends, and whether the device retry still restarts it.
internal static class TrayRunEndTests
{
    private const string Fault = "runtime crashed";

    public static bool EveryStateRunAndExit()
    {
        var failures = new List<string>();
        foreach (var shown in Enum.GetValues<TrayState>())
        {
            foreach (var current in new[] { true, false })
            {
                foreach (var (exit, code, fault) in new[] { ("exit 0", 0, (string?)null), ("exit 3", 3, null), ("threw", 1, Fault) })
                {
                    var got = TrayRuntimeSupervisor.RunEnded(shown, "stop timed out", current, code, fault);
                    var want = Expected(shown, current, exit);
                    if (got != want)
                    {
                        failures.Add($"{shown} {(current ? "current" : "stale")} {exit}: got {got?.ToString() ?? "unchanged"}, want {want?.ToString() ?? "unchanged"}");
                    }
                }
            }
        }

        foreach (var failure in failures)
        {
            Console.Error.WriteLine(failure);
        }

        return failures.Count == 0;
    }

    // Error kept by a late exit 0 must stay eligible for the device retry; Finished must not be.
    public static bool StaleExitZeroAfterErrorKeepsRetry() =>
        TrayRuntimeSupervisor.RunEnded(TrayState.Error, "stop timed out", true, 0, null) is { } kept
            && TrayRuntimeSupervisor.ShouldRetryStart(kept.State, true, "mic", 1)
            && TrayRuntimeSupervisor.RunEnded(TrayState.Listening, null, true, 0, null) is { } finished
            && !TrayRuntimeSupervisor.ShouldRetryStart(finished.State, true, "mic", 1);

    private static (TrayState State, string? Error, int ExitCode)? Expected(TrayState shown, bool current, string exit) =>
        (current, exit, shown) switch
        {
            // An older run, an older generation, or a quit: the tray keeps what it shows.
            (false, _, _) => null,
            // A stop that timed out already showed Error; its late exit 0 keeps that Error and its message.
            (true, "exit 0", TrayState.Error) => (TrayState.Error, "stop timed out", 0),
            (true, "exit 0", _) => (TrayState.Finished, null, 0),
            (true, "exit 3", _) => (TrayState.Error, "runtime exited 3", 3),
            (true, "threw", _) => (TrayState.Error, Fault, 1),
            _ => throw new ArgumentOutOfRangeException(nameof(exit), exit, null),
        };
}
