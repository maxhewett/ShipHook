import Darwin
import Foundation

struct CommandResult {
    var exitCode: Int32
    var output: String
}

enum CommandError: LocalizedError {
    case nonZeroExit(CommandResult)
    case timedOut(TimeInterval)

    var errorDescription: String? {
        switch self {
        case let .nonZeroExit(result):
            return "Command failed with exit code \(result.exitCode).\n\(Self.outputSummary(result.output))"
        case let .timedOut(seconds):
            return "The command timed out after \(Int(seconds)) seconds without output."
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
    private var timeout: TimeInterval?
    private var active: Process?
    private var processGroup: pid_t?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func check() throws {
        try lock.withLock {
            if let timeout { throw CommandError.timedOut(timeout) }
            if cancelled { throw CancellationError() }
        }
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
            let pid = process.processIdentifier
            processGroup = pid > 1 && getpgid(pid) == pid ? pid : nil
            if cancelled { terminate(process) }
        }
    }

    func expire(_ process: Process, after seconds: TimeInterval) {
        lock.withLock {
            guard active === process, !cancelled else { return }
            cancelled = true
            timeout = seconds
            terminate(process)
        }
    }

    func finished(_ process: Process) {
        lock.withLock {
            if active === process {
                active = nil
                processGroup = nil
            }
        }
    }

    private func terminate(_ process: Process) {
        if let processGroup {
            kill(-processGroup, SIGTERM)
            // A Git helper can keep the pipe open even after its parent exits.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self, weak process] in
                guard let self, let process else { return }
                self.lock.withLock {
                    if self.active === process { kill(-processGroup, SIGKILL) }
                }
            }
        } else if process.isRunning {
            process.terminate()
        }
    }
}

struct ProcessCommandRunner {
    var cancellation: CommandCancellation? = nil
    var idleTimeout: TimeInterval? = nil
    var noninteractive = false
    var removingEnvironment: [String] = []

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
        let cancellation = cancellation ?? idleTimeout.map { _ in CommandCancellation() }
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
        if noninteractive { process.standardInput = FileHandle.nullDevice }

        var mergedEnvironment = ProcessInfo.processInfo.environment
        for key in removingEnvironment { mergedEnvironment.removeValue(forKey: key) }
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
        let timer = idleTimeout.flatMap { seconds in
            cancellation.map { cancellation in
                CommandIdleTimer(seconds: seconds) { cancellation.expire(process, after: seconds) }
            }
        }
        defer { timer?.finish() }
        while true {
            let data = handle.availableData
            guard !data.isEmpty else { break }
            timer?.markOutput()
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

private final class CommandIdleTimer: @unchecked Sendable {
    private let timer: DispatchSourceTimer
    private let seconds: TimeInterval

    init(seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void) {
        self.seconds = seconds
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler(handler: onTimeout)
        markOutput()
        timer.resume()
    }

    func markOutput() { timer.schedule(deadline: .now() + seconds) }
    func finish() { timer.cancel() }
}
