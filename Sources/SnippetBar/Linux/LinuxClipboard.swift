import Foundation

/// `snippet-bar copy` on Linux: hands the text to the desktop's clipboard
/// tool. Wayland first (`wl-copy`, needs WAYLAND_DISPLAY), then X11
/// (`xclip -selection clipboard`, then `xsel -b -i`, both need DISPLAY). A
/// headless session has none of these; `copy --stdout` prints instead.
enum LinuxClipboard {
    struct Tool: Equatable {
        let name: String
        let path: String
        let arguments: [String]
    }

    static let candidates: [(name: String, arguments: [String], display: String)] = [
        ("wl-copy", [], "WAYLAND_DISPLAY"),
        ("xclip", ["-selection", "clipboard"], "DISPLAY"),
        ("xsel", ["-b", "-i"], "DISPLAY"),
    ]

    static let unavailable = "No clipboard: install wl-clipboard (Wayland), xclip or xsel (X11) and run this in your desktop session, or use --stdout to print the text."

    /// The first tool that is on PATH and whose display is set.
    static func tool(environment: [String: String],
                     isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Tool? {
        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for candidate in candidates {
            guard let display = environment[candidate.display], !display.isEmpty else { continue }
            for directory in directories {
                let path = directory + "/" + candidate.name
                if isExecutable(path) { return Tool(name: candidate.name, path: path, arguments: candidate.arguments) }
            }
        }
        return nil
    }

    /// Pipes `text` to the tool and waits for it. Its output goes to
    /// /dev/null: wl-copy and xclip leave a child serving the clipboard,
    /// which must not hold a pipe this process waits on.
    static func write(_ text: String, with tool: Tool, environment: [String: String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool.path)
        process.arguments = tool.arguments
        process.environment = environment
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw CLIError.failed("Could not start \(tool.name): \(error.localizedDescription)")
        }
        // A tool that quits early fails below by its exit status (SIGPIPE is
        // ignored in main.swift, so this write just fails with EPIPE).
        try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw CLIError.failed("\(tool.name) could not set the clipboard (exit \(process.terminationStatus)).")
        }
    }
}
