using System.ComponentModel;
using System.Diagnostics;
using System.Net.Http.Headers;
using System.Text;
using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows;

// Mirrors PaneRoute.swift routeDictation. tmux lives in WSL, so every tmux call goes through
// `wsl.exe -e <tmux> -S <socket> ...` with ArgumentList: no shell, no joined command line.
public static class TmuxPaneRouter
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(5) };

    // Preamble is the BOM ReadJevBodyAsync skips; it is never written.
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: true, throwOnInvalidBytes: true);

    private sealed record TmuxServer(string Binary, string Socket);

    // Why: `wsl.exe -e` skips the login shell. A TMUX_TMPDIR set there (e.g. /run/user/1000) is invisible, and
    // PATH may resolve an older /usr/bin/tmux whose protocol the running server rejects ("server exited
    // unexpectedly"). So take the binary of a running `tmux: server` from /proc and probe both socket roots,
    // as focusbm's WslTmuxService does. The script is fixed text; the dictation never passes through a shell.
    // ponytail: first live server wins; pick by session name if several servers ever run at once.
    private const string FindServerScript =
        "for p in /proc/[0-9]*; do [ \"$(cat \"$p/comm\" 2>/dev/null)\" = \"tmux: server\" ] || continue; " +
        "b=$(readlink \"$p/exe\") || continue; " +
        "for s in /run/user/*/tmux-*/* /tmp/tmux-*/*; do [ -S \"$s\" ] && \"$b\" -S \"$s\" list-sessions >/dev/null 2>&1 " +
        "&& { printf '%s\\n%s' \"$b\" \"$s\"; exit 0; }; done; done; exit 1";

    // Sent when send-keys ran and exited 0. SkippedNoBody when a pane was chosen but had no extractable body
    // (must not fall through to paste). SendFailed when pane+body were known but send-keys failed; it carries the
    // exact body send-keys tried so the handoff pastes that. NotRouted when nothing took the dictation.
    public static Task<RouteResult> RouteAsync(string text) => RouteAsync(text, Process.Start);

    // start is the process seam: production passes Process.Start, tests pass a stand-in for wsl.exe.
    internal static Task<RouteResult> RouteAsync(string text, Func<ProcessStartInfo, Process?> start) =>
        RouteAsync(text, start, Http.SendAsync);

    // send is the HTTP seam: production passes the shared client, tests answer Jev without the network.
    internal static async Task<RouteResult> RouteAsync(
        string text,
        Func<ProcessStartInfo, Process?> start,
        Func<HttpRequestMessage, Task<HttpResponseMessage>> send)
    {
        var server = await FindServerAsync(start);
        if (server is null)
        {
            return RouteResult.NotRouted;
        }

        var panes = await ListPanesAsync(start, server);
        if (panes is null)
        {
            return RouteResult.NotRouted;
        }

        var hits = PaneRoute.MatchingPanes(text, panes);
        var paneJev = await AskJevAsync(text, panes, send);
        var decision = PaneRoute.Decide(hits, (paneJev as JevOutcome<JevPick>.Pick)?.Value);
        if (decision.Pane is { } chosen && !PaneRoute.IsPaneId(chosen))
        {
            decision = new RouteDecision(null, "pane id rejected");
        }

        // Matching and pane Jev saw the full dictation. Body is quoted extract, else body Jev Choice, never the full text.
        var body = (string?)null;
        var bodySource = "-";
        if (decision.Pane is not null)
        {
            var labels = PaneRoute.LabelsForHits(hits);
            var (needJev, early, candidates) = PaneRoute.BeginBodyResolve(text, labels);
            if (!needJev)
            {
                body = early!.Body;
                bodySource = early.Reason;
            }
            else
            {
                var resolved = PaneRoute.CompleteBodyResolve(text, labels, await AskJevBodyAsync(text, candidates, send));
                body = resolved.Body;
                bodySource = resolved.Reason;
            }
        }

        decision = PaneRoute.RequireSendBody(decision, body);
        // Sibling scan line before the decision: measurement only (H3); routing unchanged.
        Log.Info(PaneRoute.ScanLog(panes, text));
        Log.Info(PaneRoute.LogLine(hits.Count, PaneRoute.JevField(paneJev), decision, bodySource));
        var sent = decision.Pane is { } pane && body is not null && await SendKeysAsync(start, server, pane, body);
        return PaneRoute.Disposition(decision, sent, body);
    }

    private static async Task<TmuxServer?> FindServerAsync(Func<ProcessStartInfo, Process?> start)
    {
        var call = await RunAsync(start, Wsl("sh", ["-c", FindServerScript]), "server probe");
        if (call is TmuxCall.Exited { Code: 0 } found
            && found.Stdout.Split('\n') is [var binary, var socket]
            && binary.StartsWith('/') && socket.StartsWith('/'))
        {
            return new TmuxServer(binary, socket);
        }

        Log.Info($"tmux: no running server reachable from wsl.exe{(call is TmuxCall.Exited exited ? Detail(exited.Stderr) : "")}; nothing sent");
        return null;
    }

    // tmux says why a call failed on stderr ("can't find pane"); empty when it said nothing.
    private static string Detail(string stderr) => stderr.Trim() is { Length: > 0 } detail ? ": " + detail : "";

    // Does not start a tmux server. Failure or no server returns null and sends nothing.
    private static async Task<IReadOnlyList<PaneLabel>?> ListPanesAsync(Func<ProcessStartInfo, Process?> start, TmuxServer server)
    {
        var call = await RunAsync(start, Wsl(server.Binary, ["-S", server.Socket, .. PaneRoute.ListPanesArguments]), "list-panes");
        switch (call)
        {
            case TmuxCall.Exited { Code: 0 } exited:
                var panes = PaneRoute.ParsePanes(exited.Stdout);
                if (panes is null)
                {
                    Log.Info("tmux: list-panes output was not a four-field catalog; nothing sent");
                }

                return panes;
            case TmuxCall.Exited exited:
                Log.Info($"tmux: list-panes exited {exited.Code}{Detail(exited.Stderr)}; nothing sent");
                return null;
            default:
                return null;
        }
    }

    // Key from TYPESAFE_API_KEY, else JEV_API_KEY. No key means no request. The key and the dictation are never logged.
    private static async Task<JevOutcome<JevPick>> AskJevAsync(
        string dictation,
        IReadOnlyList<PaneLabel> panes,
        Func<HttpRequestMessage, Task<HttpResponseMessage>> send)
    {
        var key = new[] { "TYPESAFE_API_KEY", "JEV_API_KEY" }
            .Select(Environment.GetEnvironmentVariable)
            .FirstOrDefault(value => !string.IsNullOrEmpty(value));
        if (key is null)
        {
            return new JevOutcome<JevPick>.Off();
        }

        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, PaneRoute.JevEndpoint);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            request.Content = new StringContent(PaneRoute.JevRequestBody(dictation, panes), Encoding.UTF8, "application/json");
            using var response = await send(request);
            if (!response.IsSuccessStatusCode)
            {
                Log.Info($"jev: http {(int)response.StatusCode}");
                return new JevOutcome<JevPick>.Error();
            }

            var pick = PaneRoute.ParseJevPick(await ReadJevBodyAsync(response.Content), panes.Select(pane => pane.Id));
            if (pick is null)
            {
                Log.Info("jev: answer was not a catalog choice");
                return new JevOutcome<JevPick>.Error();
            }

            return new JevOutcome<JevPick>.Pick(pick);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            Log.Info("jev: request failed or timed out");
            return new JevOutcome<JevPick>.Error();
        }
    }


    // Body Choice after a pane is chosen and quotes missed. Same keys / timeout as pane Jev. Never logs the key.
    private static async Task<JevOutcome<JevBodyPick>> AskJevBodyAsync(
        string dictation,
        IReadOnlyList<string> candidates,
        Func<HttpRequestMessage, Task<HttpResponseMessage>> send)
    {
        var key = new[] { "TYPESAFE_API_KEY", "JEV_API_KEY" }
            .Select(Environment.GetEnvironmentVariable)
            .FirstOrDefault(value => !string.IsNullOrEmpty(value));
        if (key is null)
        {
            return new JevOutcome<JevBodyPick>.Off();
        }

        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, PaneRoute.JevEndpoint);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            request.Content = new StringContent(PaneRoute.JevBodyRequestBody(dictation, candidates), Encoding.UTF8, "application/json");
            using var response = await send(request);
            if (!response.IsSuccessStatusCode)
            {
                Log.Info($"jev body: http {(int)response.StatusCode}");
                return new JevOutcome<JevBodyPick>.Error();
            }

            var catalog = Enumerable.Range(0, candidates.Count).Select(i => $"c{i}").ToList();
            var pick = PaneRoute.ParseJevBodyPick(await ReadJevBodyAsync(response.Content), catalog);
            if (pick is null)
            {
                Log.Info("jev body: answer was not a catalog choice");
                return new JevOutcome<JevBodyPick>.Error();
            }

            return new JevOutcome<JevBodyPick>.Pick(pick);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            Log.Info("jev body: request failed or timed out");
            return new JevOutcome<JevBodyPick>.Error();
        }
    }

    // Any failure reading the body is no answer: an unknown charset in Content-Type throws InvalidOperationException
    // before the JSON is parsed, invalid UTF-8 throws DecoderFallbackException, and "" parses as no answer.
    internal static async Task<string> ReadJevBodyAsync(HttpContent content)
    {
        try
        {
            // A charset that resolves to UTF-8 under any alias takes the strict path; an unknown one throws here.
            if (content.Headers.ContentType?.CharSet?.Trim('"') is { Length: > 0 } charset
                && Encoding.GetEncoding(charset).CodePage != StrictUtf8.CodePage)
            {
                return await content.ReadAsStringAsync();
            }

            // Why: ReadAsStringAsync puts U+FFFD for a byte that is not UTF-8, so Windows would act on a body that
            // Swift JSONDecoder and Python reject. Decode strictly; skip a byte order mark as ReadAsStringAsync does.
            var bytes = await content.ReadAsByteArrayAsync();
            var start = bytes.AsSpan().StartsWith(StrictUtf8.Preamble) ? StrictUtf8.Preamble.Length : 0;
            return StrictUtf8.GetString(bytes, start, bytes.Length - start);
        }
        catch (Exception)
        {
            return "";
        }
    }

    private static async Task<bool> SendKeysAsync(Func<ProcessStartInfo, Process?> start, TmuxServer server, string pane, string body)
    {
        var call = await RunAsync(start, Wsl(server.Binary, ["-S", server.Socket, "send-keys", "-t", pane, "-l", "--", body]), "send-keys");
        if (call is TmuxCall.Exited { Code: not 0 } exited)
        {
            Log.Info($"tmux: send-keys exited {exited.Code}{Detail(exited.Stderr)}");
        }

        if (call is not TmuxCall.Exited { Code: 0 })
        {
            return false;
        }

        Log.Info($"dictation delivered: pane {pane}");
        return true;
    }

    // What one wsl.exe tmux call came to. Exited with code 0 is the only outcome that counts as done.
    private abstract record TmuxCall
    {
        public sealed record Exited(int Code, string Stdout, string Stderr) : TmuxCall;

        public sealed record TimedOut : TmuxCall;

        public sealed record Failed : TmuxCall;
    }

    // Same deadline as Mac waitForTmux: a wedged tmux server must not hold dictation delivery.
    private static readonly TimeSpan TmuxTimeout = TimeSpan.FromSeconds(5);

    // Logs its own line for a timeout or a start failure; the caller only maps the outcome.
    private static async Task<TmuxCall> RunAsync(Func<ProcessStartInfo, Process?> start, ProcessStartInfo psi, string label)
    {
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.StandardOutputEncoding = Encoding.UTF8;
        psi.StandardErrorEncoding = Encoding.UTF8;
        try
        {
            using var process = start(psi) ?? throw new InvalidOperationException("Process.Start returned null");
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            try
            {
                // Reads are inside the deadline too: a child that keeps its pipe open blocks ReadToEnd, not only exit.
                await Task.WhenAll(process.WaitForExitAsync(), stdout, stderr).WaitAsync(TmuxTimeout);
            }
            catch (TimeoutException)
            {
                try
                {
                    process.Kill(entireProcessTree: true);
                }
                catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
                {
                    // Exited between the deadline and the kill: nothing is left to stop.
                }

                // Mac checks isRunning after its deadline: a call that already exited 0 did its work. Output a leftover
                // child still holds open is not waited for; an empty stdout makes the probe and list-panes send nothing.
                if (process.HasExited && process.ExitCode == 0)
                {
                    return new TmuxCall.Exited(0, Finished(stdout), Finished(stderr));
                }

                // shortcut: killing the client does not cancel keys a stopped tmux server already queued, so a timed-out
                // send-keys may still arrive while the handoff pastes the body too (Mac does the same; a duplicated line is
                // visible, a lost dictation is not), upgrade to checking the pane before pasting if duplicates show up.
                var outcome = label == "send-keys" ? "the text may still arrive" : "nothing sent";
                Log.Info($"tmux: {label} timed out after {TmuxTimeout.TotalSeconds:0} s; {outcome}");
                return new TmuxCall.TimedOut();
            }

            return new TmuxCall.Exited(process.ExitCode, await stdout, await stderr);
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or IOException)
        {
            Log.Info($"tmux: {label} failed to start: {ex.Message}");
            return new TmuxCall.Failed();
        }
    }

    private static string Finished(Task<string> read) => read.IsCompletedSuccessfully ? read.Result : "";

    private static ProcessStartInfo Wsl(string command, IEnumerable<string> arguments)
    {
        var psi = new ProcessStartInfo("wsl.exe") { UseShellExecute = false, CreateNoWindow = true };
        psi.ArgumentList.Add("-e");
        psi.ArgumentList.Add(command);
        foreach (var argument in arguments)
        {
            psi.ArgumentList.Add(argument);
        }

        return psi;
    }
}
