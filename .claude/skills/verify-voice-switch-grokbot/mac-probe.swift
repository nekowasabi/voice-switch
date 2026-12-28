import Foundation

// Prints what a macOS.actions entry sends, from the production Config code. Opens nothing and posts nothing.
let args = CommandLine.arguments
guard args.count == 4 else {
    FileHandle.standardError.write(Data("usage: mac-probe CONFIG NAME TEXT\n".utf8))
    exit(2)
}
let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
guard let action = config.macOS?.actions?.first(where: { $0.name == args[2] }) else {
    FileHandle.standardError.write(Data("no macOS.actions entry named \(args[2])\n".utf8))
    exit(1)
}
if action.tokenEnv == nil {
    print(action.openArguments(input: args[3]).last!)
} else {
    for (name, value) in action.postFields(text: args[3], recordedAtMs: 1_700_000_000_000) { print("\(name)=\(value)") }
}
