using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Core;

// A Jev body holding a raw lone surrogate (not a \u escape) cannot ride tests/parity/fixtures/jev_contract.json, whose
// Python and Swift loaders need valid UTF-8. System.Text.Json rejects it with ArgumentException; it must read as no answer.
internal static class JevReadTests
{
    public static bool RawLoneSurrogateIsNoAnswer()
    {
        const string body = "{\"answers\":{\"\ud800\":1,"
            + "\"pane\":{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9},"
            + "\"body\":{\"type\":\"choice\",\"choice\":\"c0\",\"confidence\":0.9}}}";
        return PaneRoute.ParseJevPick(body, ["%0"]) is null && PaneRoute.ParseJevBodyPick(body, ["c0"]) is null;
    }

    // An HTTP 200 whose Content-Type names an unknown charset: reading it as text throws before any parse, and both
    // TmuxPaneRouter entries read the body the same way. It must read as no answer, not escape the router.
    public static bool UnknownCharsetIsNoAnswer()
    {
        using var content = new StringContent("{\"answers\":{\"pane\":{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9}}}");
        content.Headers.ContentType = MediaTypeHeaderValue.Parse("application/json; charset=unknown-charset");
        return PaneRoute.ParseJevPick(TmuxPaneRouter.ReadJevBodyAsync(content).GetAwaiter().GetResult(), ["%0"]) is null;
    }

    private static readonly byte[] PaneAnswer =
        Encoding.UTF8.GetBytes("\"pane\":{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9}}}");

    private static JevPick? ReadPane(byte[] bytes, string contentType)
    {
        using var content = new ByteArrayContent(bytes);
        content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType);
        return PaneRoute.ParseJevPick(TmuxPaneRouter.ReadJevBodyAsync(content).GetAwaiter().GetResult(), ["%0"]);
    }

    // A UTF-8 byte order mark before valid JSON reads like the body without it.
    public static bool Utf8BomStillReads()
    {
        byte[] bytes = [0xEF, 0xBB, 0xBF, .. Encoding.UTF8.GetBytes("{\"answers\":{"), .. PaneAnswer];
        return ReadPane(bytes, "application/json") is { Pane: "%0" } && ReadPane(bytes, "application/json; charset=utf-8") is { Pane: "%0" };
    }

    // A raw invalid UTF-8 byte (0xFF, written ~ below) that ReadAsStringAsync turns into U+FFFD. Swift's parseJevAnswers
    // (probed on the real JevAnswer.swift) drops the pane answer for a byte in a key of the top level, of answers or of
    // the pane answer, or in its type or choice, and still reads it for a byte in a value or an answer it does not read.
    public static bool RawInvalidUtf8ReadsWhereSwiftDoes()
    {
        const string pane = "{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9}";
        (string Body, bool Reads)[] rows =
        [
            ("{\"answers\":{\"pane\":" + pane + "}}", true),
            ("{\"~\":1,\"answers\":{\"pane\":" + pane + "}}", false),
            ("{\"answers\":{\"~\":" + pane + ",\"pane\":" + pane + "}}", false),
            ("{\"answers\":{\"pane\":{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9,\"~\":1}}}", false),
            ("{\"answers\":{\"pane\":{\"type\":\"choice~\",\"choice\":\"%0\",\"confidence\":0.9}}}", false),
            ("{\"answers\":{\"pane\":{\"type\":\"choice\",\"choice\":\"%0~\",\"confidence\":0.9}}}", false),
            ("{\"meta\":\"~\",\"answers\":{\"pane\":" + pane + "}}", true),
            ("{\"answers\":{\"pane\":{\"type\":\"choice\",\"choice\":\"%0\",\"confidence\":0.9,\"x\":\"~\"}}}", true),
            ("{\"meta\":{\"~\":1},\"answers\":{\"pane\":" + pane + "}}", true),
            ("{\"answers\":{\"other\":{\"type\":\"choice\",\"choice\":\"~\",\"confidence\":0.5},\"pane\":" + pane + "}}", true),
            ("{\"answers\":{\"other\":{\"~\":1,\"noul\":0.5},\"pane\":" + pane + "}}", true),
        ];
        return rows.All(row =>
        {
            var bytes = Encoding.UTF8.GetBytes(row.Body).Select(b => b == (byte)'~' ? (byte)0xFF : b).ToArray();
            return ReadPane(bytes, "application/json") is { Pane: "%0" } == row.Reads;
        });
    }
}
