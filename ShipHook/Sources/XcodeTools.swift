import Foundation

struct XcodeTools {
    enum Tool: String {
        case xcodebuild
        case xcrun
    }

    struct Installation {
        let applicationURL: URL
        let developerDirectory: URL

        init?(path: String) {
            let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return nil }
            let location = URL(fileURLWithPath: expanded, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
            let application = location.pathExtension == "app"
                ? location
                : location.deletingLastPathComponent().deletingLastPathComponent()
            let directory = application.appendingPathComponent("Contents/Developer", isDirectory: true)
            guard application.pathExtension == "app",
                  (location.path == application.path || location.path == directory.path),
                  Bundle(url: application)?.bundleIdentifier == "com.apple.dt.Xcode",
                  FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("usr/bin/xcodebuild").path) else {
                return nil
            }
            applicationURL = application
            developerDirectory = directory
        }
    }

    enum SetupError: LocalizedError {
        case missingXcode
        case invalidInstallation
        case invalidOverride(String)
        case firstLaunchRequired(Installation)

        var errorDescription: String? {
            switch self {
            case .missingXcode:
                return "ShipHook needs the full Xcode app to inspect Xcode projects. Install Xcode or choose an existing installation."
            case .invalidInstallation:
                return "Choose an installed Xcode application that contains the build tools."
            case let .invalidOverride(path):
                return "DEVELOPER_DIR points to an invalid Xcode installation at \(path). Update the repository environment and retry."
            case .firstLaunchRequired:
                return "Open Xcode to accept its license and install any required components, then retry inspection."
            }
        }
    }

    private static let preferredXcodeKey = "ShipHookPreferredXcodeApplicationPath"
    private let processRunner: ProcessCommandRunner

    init(cancellation: CommandCancellation? = nil) {
        processRunner = ProcessCommandRunner(cancellation: cancellation)
    }

    static func setPreferredApplication(_ url: URL) throws {
        guard let installation = Installation(path: url.path) else {
            throw SetupError.invalidInstallation
        }
        UserDefaults.standard.set(installation.applicationURL.path, forKey: preferredXcodeKey)
    }

    func run(
        _ tool: Tool,
        arguments: [String],
        currentDirectory: String,
        environment: [String: String] = [:],
        onOutput: ((String) -> Void)? = nil
    ) throws -> CommandResult {
        let installation = try resolveInstallation(environment: environment)
        var toolEnvironment = environment
        toolEnvironment["DEVELOPER_DIR"] = installation.developerDirectory.path

        do {
            return try processRunner.run(
                "/usr/bin/\(tool.rawValue)",
                arguments: arguments,
                currentDirectory: currentDirectory,
                environment: toolEnvironment,
                onOutput: onOutput
            )
        } catch let CommandError.nonZeroExit(result) {
            if Self.requiresFirstLaunch(result.output) {
                throw SetupError.firstLaunchRequired(installation)
            }
            throw CommandError.nonZeroExit(result)
        }
    }

    func resolveInstallation(environment: [String: String] = [:]) throws -> Installation {
        if let override = environment["DEVELOPER_DIR"], !override.isEmpty {
            guard let installation = Installation(path: override) else {
                throw SetupError.invalidOverride(override)
            }
            return installation
        }
        if let preferred = UserDefaults.standard.string(forKey: Self.preferredXcodeKey),
           let installation = Installation(path: preferred) {
            return installation
        }
        if let inherited = ProcessInfo.processInfo.environment["DEVELOPER_DIR"],
           let installation = Installation(path: inherited) {
            return installation
        }

        let systemPath = try? processRunner.run("/usr/bin/xcode-select", arguments: ["--print-path"], currentDirectory: "/").output
        if let systemPath, let installation = Installation(path: systemPath) {
            return installation
        }

        let applicationFolders = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        for folder in applicationFolders {
            if let installation = Installation(path: folder.appendingPathComponent("Xcode.app").path) {
                return installation
            }
        }
        for folder in applicationFolders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            let applications = entries.filter { $0.pathExtension == "app" && $0.lastPathComponent.lowercased().hasPrefix("xcode") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            if let installation = applications.lazy.compactMap({ Installation(path: $0.path) }).first {
                return installation
            }
        }
        throw SetupError.missingXcode
    }

    static func requiresFirstLaunch(_ output: String) -> Bool {
        let detail = output.lowercased()
        return detail.contains("xcodebuild -runfirstlaunch")
            || detail.contains("xcodebuild -license")
            || detail.contains("have not agreed to the xcode license")
            || detail.contains("first launch tasks")
    }
}
