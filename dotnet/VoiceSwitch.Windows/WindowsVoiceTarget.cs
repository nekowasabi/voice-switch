using System.Diagnostics;
using System.Windows.Automation;
using VoiceSwitch.Windows.Core;
using VoiceSwitch.Windows.Tray;

namespace VoiceSwitch.Windows;

internal static class WindowsVoiceTarget
{
    public static VoiceTargetField? Resolve(VoiceTarget target, Func<bool> stillCurrent)
    {
        // Why: the finish shortcut is itself an input. Compare the tick captured at stop before every effect.
        if (InputActivity.LastInputTick() is not uint input) return null;
        var windows = AutomationElement.RootElement.FindAll(TreeScope.Children,
            new PropertyCondition(AutomationElement.NameProperty, target.WindowTitle));
        var window = windows.Cast<AutomationElement>().SingleOrDefault(candidate =>
        {
            using var process = Process.GetProcessById(candidate.Current.ProcessId);
            return string.Equals(process.MainModule?.FileName, target.ExecutablePath, StringComparison.OrdinalIgnoreCase);
        });
        if (window is null || window.Current.ControlType != ControlType.Window) return null;
        var pid = window.Current.ProcessId;
        nint handle = window.Current.NativeWindowHandle;
        if (!WindowFocus.BelongsTo(handle, pid) || !window.Current.IsEnabled || window.Current.IsOffscreen) return null;

        AutomationElement? Find(string id) => window.FindAll(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.AutomationIdProperty, id)).Cast<AutomationElement>().SingleOrDefault();
        var field = Find(target.FieldIdentifier);
        if (field is null || field.Current.ProcessId != pid || field.Current.ControlType != ControlType.Edit
            || !field.TryGetCurrentPattern(ValuePattern.Pattern, out var pattern)) return null;
        var value = (ValuePattern)pattern;
        var button = target.SendButtonIdentifier is { } id ? Find(id) : null;
        if (target.SendButtonIdentifier is not null && (button is null || button.Current.ProcessId != pid
            || button.Current.ControlType != ControlType.Button || button.Current.IsOffscreen)) return null;

        bool Focused() => WindowFocus.Foreground() == handle && field.Current.HasKeyboardFocus;
        bool Current() => InputActivity.LastInputTick() == input && stillCurrent();
        bool Safe() => WindowFocus.BelongsTo(handle, pid) && window.Current.Name == target.WindowTitle && field.Current.ProcessId == pid
            && field.Current.AutomationId == target.FieldIdentifier && VoiceTargetField.CanWrite(
                field.GetCurrentPropertyValue(AutomationElement.IsPasswordProperty, true) as bool?,
                field.Current.IsEnabled, field.Current.IsKeyboardFocusable, field.Current.IsOffscreen, value.Current.IsReadOnly)
            && Current();
        if (!Safe()) return null;
        var contents = value.Current.Value;
        void Focus()
        {
            if (Safe() && WindowFocus.Activate(handle) && Current()) field.SetFocus();
        }
        void Write(string text)
        {
            if (!Safe() || value.Current.Value.Length != 0 || button is not null && !Focused() || !Current())
                throw new InvalidOperationException("Target changed before input.");
            value.SetValue(text);
        }
        void Send()
        {
            // Why: cancellation and focus changes can arrive while the provider returns the invocation pattern.
            if (button is null || !button.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke)
                || !button.Current.IsEnabled || button.Current.ProcessId != pid || button.Current.AutomationId != target.SendButtonIdentifier
                || !Safe() || !Focused() || value.Current.Value != contents || !Current())
                throw new InvalidOperationException("Target changed before send.");
            ((InvokePattern)invoke).Invoke();
        }

        static string Identity(AutomationElement control) => control.GetRuntimeId() is { Length: > 0 } parts
            ? string.Join('.', parts) : throw new InvalidOperationException("Missing control identity.");
        return new((pid, handle, Identity(field), button is null ? null : Identity(button), input),
            Focused(), contents, Focus, Write, button is null ? null : Send);
    }
}
