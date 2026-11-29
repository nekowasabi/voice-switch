// Config launch harness. Runs the real ConfigFile against JSON files; see SKILL.md.
//   main <dir>      one line per *.json: "ACCEPT <name>" or "REJECT <name>" (always exits 0)
//   main --reload   writes a good file, breaks it, calls reloadIfChanged; exits 1 if the old settings or the log line are lost
import Foundation

let args = CommandLine.arguments
let fm = FileManager.default

if args.count == 3, args[1] == "--reload" {
    // args[2] is a scratch dir. Stdout is swapped for a file around the reload because log() prints to stdout.
    let path = args[2] + "/reload.json"
    let good = #"{"wakeWords":["alpha"],"command":"true"}"#
    try! good.write(toFile: path, atomically: true, encoding: .utf8)
    guard let file = try? ConfigFile(path: path) else { print("FAIL good config was rejected"); exit(1) }
    try! "{ not json".write(toFile: path, atomically: true, encoding: .utf8)
    // A new mtime is needed: reloadIfChanged returns early when it is unchanged.
    try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: path)
    let capture = args[2] + "/stdout.txt"
    fflush(stdout)
    let saved = dup(1)
    let fd = open(capture, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    dup2(fd, 1)
    file.reloadIfChanged()
    fflush(stdout)
    dup2(saved, 1)
    close(fd)
    let logged = (try? String(contentsOfFile: capture, encoding: .utf8)) ?? ""
    var ok = true
    if file.cfg.wakeWords != ["alpha"] { print("FAIL a failed reload replaced the previous settings"); ok = false }
    if !logged.contains("config reload failed") { print("FAIL a failed reload left no \"config reload failed\" log line"); ok = false }
    if ok { print("PASS failed reload keeps the previous settings and logs it") }
    exit(ok ? 0 : 1)
}

guard args.count == 2 else { print("usage: main <dir> | main --reload <scratch dir>"); exit(2) }
for name in ((try? fm.contentsOfDirectory(atPath: args[1])) ?? []).sorted() where name.hasSuffix(".json") {
    // ConfigFile.init logs timing warnings to stdout; those lines never start with ACCEPT/REJECT.
    print((try? ConfigFile(path: args[1] + "/" + name)) == nil ? "REJECT \(name)" : "ACCEPT \(name)")
}
