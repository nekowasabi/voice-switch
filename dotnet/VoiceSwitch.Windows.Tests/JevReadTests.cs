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
}
