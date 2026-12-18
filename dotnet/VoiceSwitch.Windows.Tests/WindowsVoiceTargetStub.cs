using VoiceSwitch.Windows.Core;

namespace VoiceSwitch.Windows;

// Test stub: the real WindowsVoiceTarget needs UI Automation (Windows Desktop). The portable tests never access a live desktop.
internal static class WindowsVoiceTarget
{
    public static VoiceTargetField? Resolve(VoiceTarget target, Func<bool> stillCurrent) => throw new PlatformNotSupportedException();
}
