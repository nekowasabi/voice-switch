using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows;

public sealed class LocalHistoryHandoff(
    IDictationHandoff manual,
    Func<DictationAudio, CancellationToken, Task<string>> transcribeLocal,
    DictationHistory? history = null,
    Func<string, nint, bool>? pasteManualFallback = null) : IDictationHandoff
{
    private readonly DictationHistory history = history ?? DictationHistory.Shared;

    public async Task<HandoffResult> SubmitAsync(DictationAudio audio, CancellationToken cancellation)
    {
        var result = await manual.SubmitAsync(audio, cancellation);
        if (result.Status != HandoffStatus.FailedBeforeDispatch || audio.Action is not null
            || !audio.Wake.IsAutomatic && pasteManualFallback is null) return result;
        cancellation.ThrowIfCancellationRequested();
        var generation = history.Generation;
        var text = await transcribeLocal(audio, cancellation);
        cancellation.ThrowIfCancellationRequested();
        JournalNotes.Note(audio.SessionId, delivery: audio.Wake.IsAutomatic ? JournalDelivery.History : JournalDelivery.Paste);
        var retained = history.Add(audio.SessionId, text, audio.Wake, generation, audio.TranscriptPolicy);
        if (retained && !audio.Wake.IsAutomatic) pasteManualFallback?.Invoke(text, audio.Target);
        return new HandoffResult(HandoffStatus.RecordedLocally, audio.SessionId, null,
            retained ? "local transcript added to history" : "local transcript discarded");
    }

    public static IDictationHandoff Wrap(IDictationHandoff manual, VoiceSwitchConfig config, Func<string, nint, bool>? pasteManualFallback = null,
        Func<VoiceTarget, Func<bool>, VoiceTargetField?>? resolveTarget = null)
    {
        async Task<RecognizedUtterance> Recognize(DictationAudio audio, CancellationToken cancellation)
        {
            await using var recognizer = new SpeechPowerShellDictationRecognizer(config);
            return await recognizer.RecognizeAsync(new RecognitionRequest(1, RecognitionExtent.ClosedUtterance,
                new SampleRange(0, audio.Samples.Length), audio.Samples), cancellation);
        }

        var standard = new LocalHistoryHandoff(manual, async (audio, cancellation) => (await Recognize(audio, cancellation)).Text,
            pasteManualFallback: pasteManualFallback);
        // Why: Superwhisper could paste into the foreground app before we can check the configured field.
        return new VoiceTargetHandoff(standard, Recognize, resolveTarget ?? ((_, _) => null));
    }
}
