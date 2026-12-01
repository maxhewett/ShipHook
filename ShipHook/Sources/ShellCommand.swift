import Darwin
import Foundation

struct CommandResult {
    var exitCode: Int32
    var output: String
}

enum CommandError: LocalizedError {
    case nonZeroExit(CommandResult)

    var errorDescription: String? {
        switch self {
        case let .nonZeroExit(result):
            return "Command failed with exit code \(result.exitCode).\n\(Self.outputSummary(result.output))"
        }
    }

    private static func outputSummary(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "No command output was captured."
        }

        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        var diagnostics: [Substring] = []
        var context: [Substring] = []
        for line in lines {
            let lowercased = line.lowercased()
            if lowercased.contains("error:") || lowercased.contains("fatal:")
                || lowercased.contains("the timestamp service is not available") {
                diagnostics.append(line)
            } else if lowercased.contains("failed")
                || lowercased.contains("permission denied")
                || lowercased.contains("could not") {
                context.append(line)
            }
        }
        let selectedLines = diagnostics.isEmpty && context.isEmpty
            ? Array(lines.suffix(12))
            : Array(diagnostics.prefix(6)) + Array(context.suffix(10 - min(diagnostics.count, 6)))
        let summary = selectedLines
            .map { line -> String in
                let text = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count > 360 {
                    return "\(text.prefix(360))..."
                }
                return text
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if !summary.isEmpty {
            return summary
        }
        if trimmed.count > 360 {
            return "\(trimmed.prefix(360))..."
        }
        return trimmed
    }
}

struct ShellCommandRunner {
    func run(
        _ command: String,
        currentDirectory: String,
        environment: [String: String]
    ) throws -> CommandResult {
        try run(
            command,
            currentDirectory: currentDirectory,
            environment: environment,
            onOutput: nil
        )
    }

    func run(
        _ command: String,
        currentDirectory: String,
        environment: [String: String],
        onOutput: ((String) -> Void)?
    ) throws -> CommandResult {
        try ProcessCommandRunner().run(
            "/bin/zsh",
            arguments: ["-lc", command],
            currentDirectory: currentDirectory,
            environment: environment,
            onOutput: onOutput
        )
    }
}

final class CommandCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var active: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let active { terminate(active) }
        }
    }

    func watch(_ process: Process) {
        lock.withLock {
            active = process
            if cancelled { terminate(process) }
        }
    }

    func finished(_ process: Process) {
        lock.withLock {
            if active === process { active = nil }
        }
    }

    private func terminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        if pid > 1, getpgid(pid) == pid {
            kill(-pid, SIGTERM)
        } else {
            process.terminate()
        }
    }
}

struct ProcessCommandRunner {
    var cancellation: CommandCancellation? = nil

    func run(
        _ executable: String,
        arguments: [String],
        currentDirectory: String,
        environment: [String: String] = [:]
    ) throws -> CommandResult {
        try run(
            executable,
            arguments: arguments,
            currentDirectory: currentDirectory,
            environment: environment,
            onOutput: nil
        )
    }

    func run(
        _ executable: String,
        arguments: [String],
        currentDirectory: String,
        environment: [String: String] = [:],
        onOutput: ((String) -> Void)?
    ) throws -> CommandResult {
        try cancellation?.check()
        let process = Process()
        if executable.contains("/") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + arguments
        }
        process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)

        var mergedEnvironment = ProcessInfo.processInfo.environment
        environment.forEach { mergedEnvironment[$0.key] = $0.value }
        process.environment = mergedEnvironment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        var outputData = Data()
        let handle = pipe.fileHandleForReading
        defer { try? handle.close() }
        try process.run()
        cancellation?.watch(process)
        defer { cancellation?.finished(process) }
        while true {
            let data = handle.availableData
            guard !data.isEmpty else { break }
            outputData.append(data)
            onOutput?(String(decoding: data, as: UTF8.self))
        }
        process.waitUntilExit()
        try cancellation?.check()
        let output = String(decoding: outputData, as: UTF8.self)
        let result = CommandResult(exitCode: process.terminationStatus, output: output)

        if result.exitCode != 0 {
            throw CommandError.nonZeroExit(result)
        }

        return result
    }
}
