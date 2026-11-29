using System.Collections.Immutable;
using System.Diagnostics;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

// Slice 4d: an external process that hangs or chatters must not hold the dictation past its deadline.
internal static class ProcessDeadlineTests
{
    private const string Dictation = "editorに「ハロー」と送って";

    // Mac waitForTmux gives each tmux call 5 s and kills it. A hung list-panes reads as NotRouted ("nothing sent");
    // a hung send-keys reads as SendFailed with the body (the handoff pastes it) and says the text may still arrive.
    public static TestOutcome HungTmuxCallSendsNothing()
    {
        var run = RunRoutes(FakeWsl("send-keys", Hang), FakeWsl("list-panes", Hang));
        if (run.Error is not null)
        {
            return TestOutcome.Fail(run.Error);
        }

        var (results, text, killed) = (run.Results, run.Log, run.Killed);
        return results[0] == RouteResult.SendFailed("ハロー")
            && run.AfterHandover.All(AtDeadline)
            && results[1] == RouteResult.NotRouted
            && text.Contains("tmux: send-keys timed out after 5 s; the text may still arrive", StringComparison.Ordinal)
            && text.Contains("tmux: list-panes timed out after 5 s; nothing sent", StringComparison.Ordinal)
            && !text.Contains("dictation delivered", StringComparison.Ordinal)
            && killed
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"send={results[0]} list={results[1]} killed={killed} after handover={string.Join(", ", run.AfterHandover)}\n{text}");
    }

    // A live server with one pane: send-keys exits 0, so the dictation counts as sent and nothing is pasted.
    public static TestOutcome HealthyTmuxCallDelivers() =>
        ExpectSent(FakeWsl(null, default), "a healthy tmux");

    // Mac checks isRunning after its deadline. A send-keys that already exited 0 while a leftover child still held
    // its output pipe did its work, so it must count as sent, not as a timeout that also pastes the body.
    // The fake hands the call over only once it has exited. On CI run 46265281671 the Windows fake had not exited by the
    // 5 s deadline (likely a slow PowerShell start), so the call was a real timeout. The child lives 30 s, so even after
    // the fake's 15 s exit wait it still holds the pipe past the deadline, and only the deadline can end the call.
    public static TestOutcome ExitedAtDeadlineCountsAsSent() =>
        ExpectSent(
            FakeWsl("send-keys", ("sleep 30 & exit 0", "Start-Process -NoNewWindow powershell.exe -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 30'; exit 0"), exitedFirst: true),
            "a send-keys that exited 0 at the deadline", atDeadline: true);

    // tmux explains a failed send-keys on stderr ("can't find pane"); the log line carries it like list-panes does.
    public static TestOutcome SendKeysStderrIsLogged()
    {
        var run = RunRoutes(FakeWsl("send-keys", ("echo 'no such pane' >&2; exit 1", "[Console]::Error.Write('no such pane'); exit 1")));
        if (run.Error is not null)
        {
            return TestOutcome.Fail(run.Error);
        }

        return run.Results[0] == RouteResult.SendFailed("ハロー")
            && run.Log.Contains("tmux: send-keys exited 1: no such pane", StringComparison.Ordinal)
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"send={run.Results[0]}\n{run.Log}");
    }

    private static TestOutcome ExpectSent(Func<List<int>, Action, Func<ProcessStartInfo, Process?>> wsl, string what, bool atDeadline = false)
    {
        var run = RunRoutes(wsl);
        if (run.Error is not null)
        {
            return TestOutcome.Fail(run.Error);
        }

        return run.Results[0] == RouteResult.Sent
            && run.Log.Contains("dictation delivered: pane %1", StringComparison.Ordinal)
            && !run.Log.Contains("timed out", StringComparison.Ordinal)
            && (!atDeadline || AtDeadline(run.AfterHandover[0]))
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"{what} gave {run.Results[0]} {run.AfterHandover[0]} after handover\n{run.Log}");
    }

    // The router's 5 s deadline, measured from the moment the fake handed the scripted call over: a longer deadline, or
    // output reads left outside it, waits on the leftover child instead and lands past the upper bound.
    private static bool AtDeadline(TimeSpan afterHandover) =>
        afterHandover >= TimeSpan.FromSeconds(4.5) && afterHandover < TimeSpan.FromSeconds(10);

    private sealed record RouteRun(RouteResult[] Results, string Log, bool Killed, TimeSpan[] AfterHandover, string? Error = null);

    // Routes the dictation once per fake wsl.exe, side by side, with pane Jev off and the log captured.
    // AfterHandover is how long each route ran on after its fake handed the scripted call over.
    private static RouteRun RunRoutes(params Func<List<int>, Action, Func<ProcessStartInfo, Process?>>[] wsls)
    {
        var keys = new[] { "TYPESAFE_API_KEY", "JEV_API_KEY" };
        var savedKeys = keys.Select(Environment.GetEnvironmentVariable).ToArray();
        var started = new List<int>();
        var previousOutput = Console.Out;
        using var output = new StringWriter();
        var log = TextWriter.Synchronized(output);
        try
        {
            // No key keeps pane Jev off, so the router never makes an HTTP call here.
            foreach (var key in keys)
            {
                Environment.SetEnvironmentVariable(key, null);
            }

            Console.SetOut(log);
            var handedOver = new long[wsls.Length];
            var routes = wsls.Select(async (wsl, index) =>
            {
                var result = await TmuxPaneRouter.RouteAsync(Dictation, wsl(started, () => handedOver[index] = Stopwatch.GetTimestamp()));
                return (Result: result, After: Stopwatch.GetElapsedTime(handedOver[index]));
            }).ToArray();
            try
            {
                Task.WhenAll(routes).WaitAsync(TimeSpan.FromSeconds(30)).GetAwaiter().GetResult();
            }
            catch (TimeoutException)
            {
                return new RouteRun([], "", false, [], "a tmux call still held the router after 30 s");
            }

            return new RouteRun(routes.Select(route => route.Result.Result).ToArray(), output.ToString(), started.All(Gone),
                routes.Select(route => route.Result.After).ToArray());
        }
        finally
        {
            Console.SetOut(previousOutput);
            for (var index = 0; index < keys.Length; index++)
            {
                Environment.SetEnvironmentVariable(keys[index], savedKeys[index]);
            }

            lock (started)
            {
                foreach (var pid in started.Where(pid => !Gone(pid)))
                {
                    using var left = Process.GetProcessById(pid);
                    left.Kill(entireProcessTree: true);
                }
            }
        }
    }

    // TranscribeDeadline is a total for the request: "ready" and malformed lines arriving faster than the deadline
    // must not keep the wait open (the caller then kills and recreates the child).
    public static TestOutcome ChattyRecognizerStillTimesOut()
    {
        var reader = new ScriptedReader(TimeSpan.FromMilliseconds(50), repeat: true, "{\"type\":\"ready\"}", "not json");
        var exchange = SpeechPowerShellDictationRecognizer.ExchangeAsync(new MemoryStream(), reader, Request(), new byte[20], TimeSpan.FromMilliseconds(300), CancellationToken.None);
        try
        {
            exchange.WaitAsync(TimeSpan.FromSeconds(3)).GetAwaiter().GetResult();
            return TestOutcome.Fail("exchange returned instead of timing out");
        }
        catch (TimeoutException) when (!exchange.IsCompleted)
        {
            return TestOutcome.Fail("ready and malformed lines kept the recognizer waiting past 3 s");
        }
        catch (TimeoutException ex)
        {
            return ex.Message == "dictation recognizer timed out." ? TestOutcome.Pass() : TestOutcome.Fail(ex.Message);
        }
    }

    // The total deadline still lets an answer that follows a ready line through.
    public static TestOutcome RecognizerAnswerAfterReadyComesBack()
    {
        var reader = new ScriptedReader(TimeSpan.FromMilliseconds(10), repeat: false, "{\"type\":\"ready\"}", "{\"type\":\"result\",\"id\":7,\"text\":\"hello\",\"lexemes\":[]}");
        var dto = SpeechPowerShellDictationRecognizer.ExchangeAsync(new MemoryStream(), reader, Request(), new byte[20], TimeSpan.FromSeconds(2), CancellationToken.None)
            .WaitAsync(TimeSpan.FromSeconds(5)).GetAwaiter().GetResult();
        return dto is { Id: 7, Text: "hello" } ? TestOutcome.Pass() : TestOutcome.Fail($"answer was {dto}");
    }

    // The router disposes its Process objects, so a child is followed by pid. Gives a kill up to 2 s to land.
    private static bool Gone(int pid)
    {
        var until = Stopwatch.GetTimestamp() + Stopwatch.Frequency * 2;
        while (Stopwatch.GetTimestamp() < until)
        {
            try
            {
                using var process = Process.GetProcessById(pid);
                if (process.HasExited)
                {
                    return true;
                }
            }
            catch (ArgumentException)
            {
                return true;
            }

            Thread.Sleep(20);
        }

        return false;
    }

    private static RecognitionRequest Request() =>
        new(7, RecognitionExtent.ClosedUtterance, new SampleRange(0, 10), ImmutableArray.Create(new short[10]));

    private static readonly (string Unix, string Windows) Hang = ("exec sleep 30", "Start-Sleep -Seconds 30");

    // Stands in for wsl.exe: the named tmux call runs script, the others answer like a live server with one pane.
    // exitedFirst returns the scripted call only after its process has exited, so the router's deadline starts after that.
    // handedOver marks the moment the scripted call reaches the router.
    internal static Func<List<int>, Action, Func<ProcessStartInfo, Process?>> FakeWsl(string? scripted, (string Unix, string Windows) script, bool exitedFirst = false) => (started, handedOver) => psi =>
    {
        var args = psi.ArgumentList.ToList();
        var call = args.Contains("send-keys") ? "send-keys" : args.Contains("list-panes") ? "list-panes" : "probe";
        var (unix, windows) = call == scripted ? script
            : call == "probe" ? ("printf '%s\\n%s' /usr/bin/tmux /tmp/tmux-test/default", "[Console]::Out.Write('/usr/bin/tmux' + [char]10 + '/tmp/tmux-test/default')")
            : call == "list-panes" ? ("printf '%s\\t%s\\t%s\\t%s\\n' %1 work editor vim", "[Console]::Out.Write('%1' + [char]9 + 'work' + [char]9 + 'editor' + [char]9 + 'vim' + [char]10)")
            : ("exit 0", "exit 0");
        psi.ArgumentList.Clear();
        if (OperatingSystem.IsWindows())
        {
            psi.FileName = "powershell.exe";
            foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-Command", windows })
            {
                psi.ArgumentList.Add(arg);
            }
        }
        else
        {
            psi.FileName = "/bin/sh";
            psi.ArgumentList.Add("-c");
            psi.ArgumentList.Add(unix);
        }

        var process = Process.Start(psi);
        if (process is not null)
        {
            lock (started)
            {
                started.Add(process.Id);
            }

            // Bounded: a fake that never exits still reaches the router, and its deadline reports the timeout.
            if (exitedFirst && call == scripted)
            {
                _ = process.WaitForExit(TimeSpan.FromSeconds(15));
            }
        }

        if (call == scripted)
        {
            handedOver();
        }

        return process;
    };

    private sealed class ScriptedReader(TimeSpan gap, bool repeat, params string[] lines) : TextReader
    {
        private int next;

        public override async ValueTask<string?> ReadLineAsync(CancellationToken cancellationToken)
        {
            await Task.Delay(gap, cancellationToken);
            if (next >= lines.Length)
            {
                if (!repeat)
                {
                    return null;
                }

                next = 0;
            }

            return lines[next++];
        }
    }
}
