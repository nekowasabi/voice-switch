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
}
