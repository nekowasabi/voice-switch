using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Text;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

// The router's Jev log lines are what a user reads to learn why a dictation went where it did. Each case routes one
// dictation through a fake wsl.exe and a fake Jev endpoint, and compares the jev and decision lines whole.
internal static class JevRouteLogTests
{
    private const string Quoted = "editorに「ハロー」と送って";
    private const string Unquoted = "editorにハローと送って";

    private static HttpResponseMessage Answer(string json) =>
        new(HttpStatusCode.OK) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    private static Func<HttpResponseMessage> Pane(string choice) =>
        () => Answer($"{{\"answers\":{{\"pane\":{{\"type\":\"choice\",\"choice\":\"{choice}\",\"confidence\":0.9}}}}}}");

    private static Func<HttpResponseMessage> Body(string choice) =>
        () => Answer($"{{\"answers\":{{\"body\":{{\"type\":\"choice\",\"choice\":\"{choice}\",\"confidence\":0.9}}}}}}");

    private static readonly Func<HttpResponseMessage> Http500 = () => new HttpResponseMessage(HttpStatusCode.InternalServerError);
    private static readonly Func<HttpResponseMessage> Unreachable = () => throw new HttpRequestException("unreachable");

    public static TestOutcome JevOutcomesLogTheSameLines()
    {
        var cases = new (string Name, string Dictation, bool Key, Func<HttpResponseMessage>[] Replies, string[] Expected)[]
        {
            ("no key", Quoted, false, [], ["tmux: hits=1 jev=off body=quoted -> send %1 (unique hit)"]),
            ("no key, body", Unquoted, false, [], ["tmux: hits=1 jev=off body=no body pick -> skip (no send body for %1; not sending)"]),
            ("pane pick", Quoted, true, [Pane("%1")], ["tmux: hits=1 jev=%1@0.90 body=quoted -> send %1 (unique hit)"]),
            ("pane none", Quoted, true, [Pane("none")], ["tmux: hits=1 jev=none@0.90 body=- -> skip (jev rejected)"]),
            ("pane http 500", Quoted, true, [Http500], ["jev: http 500", "tmux: hits=1 jev=error body=quoted -> send %1 (unique hit)"]),
            ("pane unreachable", Quoted, true, [Unreachable], ["jev: request failed or timed out", "tmux: hits=1 jev=error body=quoted -> send %1 (unique hit)"]),
            ("pane not in catalog", Quoted, true, [Pane("%9")], ["jev: answer was not a catalog choice", "tmux: hits=1 jev=error body=quoted -> send %1 (unique hit)"]),
            ("body pick", Unquoted, true, [Pane("%1"), Body("c0")], ["tmux: hits=1 jev=%1@0.90 body=jev body -> send %1 (unique hit)"]),
            ("body http 500", Unquoted, true, [Pane("%1"), Http500], ["jev body: http 500", "tmux: hits=1 jev=%1@0.90 body=jev body error -> skip (no send body for %1; not sending)"]),
            ("body unreachable", Unquoted, true, [Pane("%1"), Unreachable], ["jev body: request failed or timed out", "tmux: hits=1 jev=%1@0.90 body=jev body error -> skip (no send body for %1; not sending)"]),
            ("body not in catalog", Unquoted, true, [Pane("%1"), Body("c9")], ["jev body: answer was not a catalog choice", "tmux: hits=1 jev=%1@0.90 body=jev body error -> skip (no send body for %1; not sending)"]),
        };
        var failures = new List<string>();
        foreach (var (name, dictation, key, replies, expected) in cases)
        {
            var actual = Route(dictation, key, replies);
            if (!actual.SequenceEqual(expected))
            {
                failures.Add($"{name}:\n  " + string.Join("\n  ", actual));
            }
        }

        return failures.Count == 0 ? TestOutcome.Pass() : TestOutcome.Fail(string.Join("\n", failures));
    }

    // The jev and decision lines of one route, timestamps dropped. replies answer the Jev requests in order.
    private static string[] Route(string dictation, bool key, Func<HttpResponseMessage>[] replies)
    {
        var keys = new[] { "TYPESAFE_API_KEY", "JEV_API_KEY" };
        var savedKeys = keys.Select(Environment.GetEnvironmentVariable).ToArray();
        var pending = new Queue<Func<HttpResponseMessage>>(replies);
        var previousOutput = Console.Out;
        using var output = new StringWriter();
        try
        {
            // A key only switches Jev on; send never leaves the process, so no dictation reaches the real endpoint.
            Environment.SetEnvironmentVariable(keys[0], key ? "test-key" : null);
            Environment.SetEnvironmentVariable(keys[1], null);
            Console.SetOut(output);
            TmuxPaneRouter.RouteAsync(
                    dictation,
                    ProcessDeadlineTests.FakeWsl(null, default)([]),
                    _ => Task.FromResult(pending.Dequeue()()))
                .WaitAsync(TimeSpan.FromSeconds(30)).GetAwaiter().GetResult();
        }
        finally
        {
            Console.SetOut(previousOutput);
            for (var index = 0; index < keys.Length; index++)
            {
                Environment.SetEnvironmentVariable(keys[index], savedKeys[index]);
            }
        }

        return output.ToString().Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Select(line => line.TrimEnd('\r').Split(' ', 2)[1])
            .Where(line => line.StartsWith("jev", StringComparison.Ordinal) || line.StartsWith("tmux: hits=", StringComparison.Ordinal))
            .ToArray();
    }
}
