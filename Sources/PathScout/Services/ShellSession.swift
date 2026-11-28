import Foundation
import Observation

/// Runs one-off shell commands in the browser's current folder for the Terminal module.
/// `cd` is handled here so it moves the browser too.
@MainActor
@Observable
final class ShellSession {
    private(set) var output = ""
    private(set) var isRunning = false
    var cwd: URL = FileManager.default.homeDirectoryForCurrentUser
    private(set) var history: [String] = []

    @ObservationIgnored private var process: Process?
    private static let maxOutput = 200_000

    func run(_ raw: String, navigate: (URL) -> Void) {
        let cmd = raw.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        history.removeAll { $0 == cmd }
        history.append(cmd)
        append("\(cwd.tildePath) % \(cmd)\n")

        if cmd == "clear" { output = ""; return }
        if cmd == "cd" || cmd.hasPrefix("cd ") {
            var arg = cmd == "cd" ? "~" : String(cmd.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            arg = arg.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let target = expandPath(arg.isEmpty ? "~" : arg, relativeTo: cwd)
            if dirExists(target) {
                cwd = target.asDirectory
                navigate(cwd)
            } else {
                append("cd: no such directory: \(arg)\n")
            }
            return
        }
        guard !isRunning else { append("A command is still running. Press Stop first.\n"); return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", cmd]
        p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["PAGER"] = "cat"
        env["GIT_PAGER"] = "cat"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice

        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(text) } }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    reader.readabilityHandler = nil
                    let rest = reader.readDataToEndOfFile()
                    if !rest.isEmpty { self?.append(String(decoding: rest, as: UTF8.self)) }
                    if status != 0 { self?.append("[exit \(status)]\n") }
                    self?.isRunning = false
                    self?.process = nil
                }
            }
        }
        do {
            try p.run()
            process = p
            isRunning = true
        } catch {
            append("error: \(error.localizedDescription)\n")
        }
    }

    func stop() {
        process?.interrupt()
        process?.terminate()
    }

    func clear() { output = "" }

    private func append(_ text: String) {
        output += text
        if output.utf8.count > Self.maxOutput {
            output = String(output.suffix(Self.maxOutput * 3 / 4))
        }
    }
}
