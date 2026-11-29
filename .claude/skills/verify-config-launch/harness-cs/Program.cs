// Windows config launch harness. Runs the real ConfigLoader.Load on every *.json in a directory; see SKILL.md.
//   config-launch <dir>   one line per file: "ACCEPT <name>" or "REJECT <name>" (exits 0)
using VoiceSwitch.Windows.Core;

if (args.Length != 1)
{
    Console.WriteLine("usage: config-launch <dir>");
    return 2;
}

foreach (var path in Directory.GetFiles(args[0], "*.json").Order(StringComparer.Ordinal))
{
    Console.WriteLine($"{(Loads(path) ? "ACCEPT" : "REJECT")} {Path.GetFileName(path)}");
}

return 0;

static bool Loads(string path)
{
    try
    {
        ConfigLoader.Load(path);
        return true;
    }
    // Why: the tray cannot start on any exception from Load, not only the InvalidDataException it documents.
    catch (Exception)
    {
        return false;
    }
}
