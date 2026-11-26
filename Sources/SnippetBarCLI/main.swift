import Darwin
import MachO

// `snippet-bar`, shipped in Snippet Bar.app/Contents/Helpers. A small launcher:
// it finds the app's own executable (../MacOS/SnippetBar, after resolving any
// symlink you put on your PATH) and runs it in command-line mode, so the tool
// always matches the app it came with. The commands live in the app target
// (SnippetCLI.swift); see docs/CLI.md.

func executablePath() -> String? {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buffer, &size) == 0, let resolved = realpath(buffer, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

func directory(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "." }
    return String(path[..<slash])
}

guard let own = executablePath() else {
    fputs("snippet-bar: cannot locate this executable.\n", stderr)
    exit(1)
}
let here = directory(of: own)
// Inside the app bundle; a development build keeps both products side by side.
let candidates = [here + "/../MacOS/SnippetBar", here + "/SnippetBar"]
guard let app = candidates.first(where: { access($0, X_OK) == 0 }) else {
    fputs("snippet-bar: Snippet Bar's app executable was not found next to this tool. Run the copy inside Snippet Bar.app/Contents/Helpers.\n", stderr)
    exit(1)
}
let arguments = [app, "--cli"] + CommandLine.arguments.dropFirst()
var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
execv(app, &argv)
fputs("snippet-bar: could not start Snippet Bar (\(String(cString: strerror(errno)))).\n", stderr)
exit(1)
