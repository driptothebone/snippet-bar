import Foundation
import Glibc

// The Linux `snippet-bar` executable (docs/CLI.md, "Linux"). The supervisor
// and guardian modes must be dispatched first, before anything can start
// another thread.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == LinuxSwitchSupervisor.flag {
    LinuxSwitchSupervisor.run(Array(CommandLine.arguments.dropFirst(2)))
}
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == LinuxSwitchGuardian.flag {
    LinuxSwitchGuardian.run(Array(CommandLine.arguments.dropFirst(2)))
}

// A clipboard tool that quits early must not kill this process.
signal(SIGPIPE, SIG_IGN)

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())
let directory = Result { try SnippetDataLocation.directory(environment: environment, fileManager: .default) }
// The supervisor is a copy of this very executable, by its resolved path.
let executable = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]

var linux = LinuxCommands()
linux.environment = environment
linux.switches = { LinuxSwitches(directory: try directory.get(), helperPath: executable) }
let storage = LinuxCLIStorage(
    repository: {
        let file = try directory.get().appending(path: "snippets.json")
        return RepositoryCLIStorage(repository: SnippetRepository(userURL: file, defaultsURL: file,
                                                                  builtInDefaults: LinuxCommands.starterDocument))
    },
    switches: linux.switches
)
var cli = SnippetCLI(storage: storage)
cli.version = SnippetCLI.bundleVersion
cli.linux = linux
cli.dataFilePath = try? directory.get().appending(path: "snippets.json").path
let output = cli.run(arguments)
FileHandle.standardOutput.write(Data(output.stdout.utf8))
FileHandle.standardError.write(Data(output.stderr.utf8))
exit(output.commandStatus ?? output.exit.rawValue)
