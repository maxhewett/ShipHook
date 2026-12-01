import Foundation

struct AppVersion: Equatable {
    var marketingVersion: String
    var buildVersion: String
}

struct AppcastVersion: Equatable {
    var marketingVersion: String?
    var buildVersion: String
}

struct ReleasePlan {
    var version: AppVersion
    var appcastURL: String?
    var latestAppcastItem: AppcastVersion?
    var originalVersion: AppVersion
    var shouldSkipPublish: Bool
    var skipReason: String?
}

struct ReleaseInspection {
    var projectVersion: AppVersion
    var projectBundleIdentifier: String?
    var latestAppcastItem: AppcastVersion?
    var appcastURL: String?
    var suggestedNextBuild: String
}

enum ReleasePlannerError: LocalizedError {
    case xcodeProjectRequired
    case nonNumericBuild(String)
    case missingVersionSettings
    case couldNotUpdateProjectVersion

    var errorDescription: String? {
        switch self {
        case .xcodeProjectRequired:
            return "A concrete .xcodeproj path is required to update build/version settings."
        case let .nonNumericBuild(build):
            return "Sparkle build versions must be numeric, or beta-prefixed numeric (for example `42` or `b42`). Found: \(build)"
        case .missingVersionSettings:
            return "Could not determine MARKETING_VERSION or CURRENT_PROJECT_VERSION from the target project."
        case .couldNotUpdateProjectVersion:
            return "ShipHook could not update the target project's MARKETING_VERSION/CURRENT_PROJECT_VERSION."
        }
    }
}

struct ReleasePlanner {

    func prepareRelease(for repository: RepositoryConfiguration, channel: ReleaseChannel = .stable) throws -> ReleasePlan? {
        guard repository.buildMode == .xcodeArchive, let xcode = repository.xcode else {
            return nil
        }

        let current = try inspectProject(xcode: xcode, environment: repository.environment).version
        let latest = try fetchLatestAppcastVersion(for: repository, channel: channel)
        let desiredBuild = try computeNextBuild(
            currentBuild: current.buildVersion,
            latestAppcast: latest,
            autoIncrement: repository.sparkle?.autoIncrementBuild ?? true
        )
        let candidate = AppVersion(marketingVersion: current.marketingVersion, buildVersion: desiredBuild)

        if let latest,
           repository.sparkle?.skipIfVersionIsNotNewer ?? true,
           !isVersionNewer(candidate, than: latest) {
            return ReleasePlan(
                version: candidate,
                appcastURL: resolvedAppcastURL(for: repository, channel: channel),
                latestAppcastItem: latest,
                originalVersion: current,
                shouldSkipPublish: true,
                skipReason: "Skipping publish because \(candidate.marketingVersion) (\(candidate.buildVersion)) is not newer than the current appcast item."
            )
        }

        return ReleasePlan(
            version: AppVersion(marketingVersion: current.marketingVersion, buildVersion: desiredBuild),
            appcastURL: resolvedAppcastURL(for: repository, channel: channel),
            latestAppcastItem: latest,
            originalVersion: current,
            shouldSkipPublish: false,
            skipReason: nil
        )
    }

    func inspectReleaseState(for repository: RepositoryConfiguration, channel: ReleaseChannel = .stable) throws -> ReleaseInspection? {
        guard repository.buildMode == .xcodeArchive, let xcode = repository.xcode else {
            return nil
        }

        let project = try inspectProject(xcode: xcode, environment: repository.environment)
        let current = project.version
        let latest = try fetchLatestAppcastVersion(for: repository, channel: channel)
        let suggestedBuild = try computeNextBuild(currentBuild: current.buildVersion, latestAppcast: latest, autoIncrement: true)
        return ReleaseInspection(
            projectVersion: current,
            projectBundleIdentifier: project.bundleIdentifier,
            latestAppcastItem: latest,
            appcastURL: resolvedAppcastURL(for: repository, channel: channel),
            suggestedNextBuild: suggestedBuild
        )
    }

    func inspectProject(
        xcode: XcodeBuildConfiguration,
        environment: [String: String],
        macOSOnly: Bool = false
    ) throws -> (version: AppVersion, bundleIdentifier: String?, appName: String?, teamID: String?) {
        let workingDirectory = ((xcode.sanitizedWorkspacePath ?? xcode.projectPath ?? "") as NSString).expandingTildeInPath
        let root = URL(fileURLWithPath: workingDirectory).deletingLastPathComponent().path
        var arguments: [String] = []
        if let workspacePath = xcode.sanitizedWorkspacePath, !workspacePath.isEmpty {
            arguments += ["-workspace", (workspacePath as NSString).expandingTildeInPath]
        } else if let projectPath = xcode.projectPath, !projectPath.isEmpty {
            arguments += ["-project", (projectPath as NSString).expandingTildeInPath]
        } else {
            throw ReleasePlannerError.xcodeProjectRequired
        }

        arguments += ["-scheme", xcode.scheme, "-configuration", xcode.configuration]
        if macOSOnly { arguments += ["-destination", "generic/platform=macOS"] }
        arguments += ["-showBuildSettings", "-json"]
        let output = try XcodeTools().run(.xcodebuild, arguments: arguments, currentDirectory: root, environment: environment).output
        let data = try JSONExtraction.extract(from: output)
        let response = try JSONDecoder().decode([BuildSettingsResponse].self, from: data)
        let appTargets = macOSOnly ? response.filter {
            $0.buildSettings["WRAPPER_EXTENSION"] == "app" && $0.buildSettings["PLATFORM_NAME"] == "macosx"
        } : response
        let settingsForApp = appTargets.first {
            $0.buildSettings["PRODUCT_NAME"] == xcode.appName
                || $0.buildSettings["FULL_PRODUCT_NAME"] == "\(xcode.appName).app"
        } ?? appTargets.first { $0.buildSettings["WRAPPER_EXTENSION"] == "app" }
        if macOSOnly && settingsForApp == nil {
            throw DeveloperJobError("The selected Xcode scheme must build a macOS application.")
        }
        guard let settings = (settingsForApp ?? response.first)?.buildSettings else {
            throw ReleasePlannerError.missingVersionSettings
        }

        let marketingVersion = settings["MARKETING_VERSION"] ?? settings["CFBundleShortVersionString"]
        let buildVersion = settings["CURRENT_PROJECT_VERSION"] ?? settings["CFBundleVersion"]

        guard let marketingVersion, let buildVersion else {
            throw ReleasePlannerError.missingVersionSettings
        }

        let bundleID = settings["PRODUCT_BUNDLE_IDENTIFIER"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            AppVersion(marketingVersion: marketingVersion, buildVersion: buildVersion),
            bundleID?.isEmpty == false ? bundleID : nil,
            settings["PRODUCT_NAME"],
            settings["DEVELOPMENT_TEAM"]
        )
    }

    private func fetchLatestAppcastVersion(for repository: RepositoryConfiguration, channel: ReleaseChannel) throws -> AppcastVersion? {
        guard let urlString = resolvedAppcastURL(for: repository, channel: channel), let url = URL(string: urlString) else {
            return nil
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return nil
        }
        let parser = AppcastParser()
        return parser.parse(data: data)
    }

    private func computeNextBuild(currentBuild: String, latestAppcast: AppcastVersion?, autoIncrement: Bool) throws -> String {
        guard let current = parsedBuild(currentBuild) else {
            throw ReleasePlannerError.nonNumericBuild(currentBuild)
        }

        guard let latest = latestAppcast else {
            return currentBuild
        }

        guard let latestBuild = parsedBuild(latest.buildVersion) else {
            throw ReleasePlannerError.nonNumericBuild(latest.buildVersion)
        }

        if current.number > latestBuild.number {
            return currentBuild
        }

        if autoIncrement {
            let nextBuild = String(latestBuild.number + 1)
            let width = max(current.width, latestBuild.width)
            let prefix = current.prefix.isEmpty ? latestBuild.prefix : current.prefix
            if current.hasLeadingZero || latestBuild.hasLeadingZero {
                let padded = nextBuild.count < width
                    ? String(repeating: "0", count: width - nextBuild.count) + nextBuild
                    : nextBuild
                return "\(prefix)\(padded)"
            }
            return "\(prefix)\(nextBuild)"
        }

        // Let prepareRelease() convert non-newer builds into a clean skip when
        // skipIfVersionIsNotNewer is enabled, instead of surfacing this as a failure.
        return currentBuild
    }

    private func isVersionNewer(_ current: AppVersion, than latest: AppcastVersion) -> Bool {
        guard let currentBuild = parsedBuild(current.buildVersion), let latestBuild = parsedBuild(latest.buildVersion) else {
            return current.buildVersion != latest.buildVersion
        }

        if currentBuild.number != latestBuild.number {
            return currentBuild.number > latestBuild.number
        }

        if let latestMarketing = latest.marketingVersion, !latestMarketing.isEmpty {
            return current.marketingVersion != latestMarketing
        }

        return false
    }

    private func parsedBuild(_ value: String) -> ParsedBuild? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let lowercased = trimmed.lowercased()
        let prefix: String
        let numericPart: String
        if lowercased.hasPrefix("b") {
            prefix = "b"
            numericPart = String(lowercased.dropFirst())
        } else {
            prefix = ""
            numericPart = lowercased
        }

        guard !numericPart.isEmpty,
              numericPart.allSatisfy(\.isNumber),
              let number = Int(numericPart) else {
            return nil
        }

        return ParsedBuild(
            number: number,
            prefix: prefix,
            width: numericPart.count,
            hasLeadingZero: numericPart.hasPrefix("0")
        )
    }

    private func resolvedAppcastURL(for repository: RepositoryConfiguration, channel: ReleaseChannel) -> String? {
        guard repository.githubOnlyReleases != true else { return nil }
        if let configured = repository.sparkle?.appcastURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty,
           let explicitURL = URL(string: configured),
           let scheme = explicitURL.scheme?.lowercased(),
           ["http", "https", "file"].contains(scheme) {
            if channel == .beta {
                return betaAppcastURL(from: configured)
            }
            return configured
        }

        return repository.defaultFeedURL(for: channel)
    }

    private func betaAppcastURL(from urlString: String) -> String {
        guard let url = URL(string: urlString) else {
            return urlString
        }

        let path = url.path
        let betaPath: String
        if path.hasSuffix("/appcast.xml") {
            betaPath = String(path.dropLast("/appcast.xml".count)) + "/beta/appcast.xml"
        } else if path.hasSuffix("appcast.xml") {
            betaPath = String(path.dropLast("appcast.xml".count)) + "beta/appcast.xml"
        } else {
            betaPath = path.hasSuffix("/") ? path + "beta/appcast.xml" : path + "/beta/appcast.xml"
        }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = betaPath
        return components?.url?.absoluteString ?? urlString
    }
}

private struct ParsedBuild {
    var number: Int
    var prefix: String
    var width: Int
    var hasLeadingZero: Bool
}

private enum JSONExtraction {
    static func extract(from output: String) throws -> Data {
        if let data = output.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }

        for marker in ["[", "{"] {
            for index in output.indices where output[index] == Character(marker) {
                let slice = output[index...]
                guard let data = String(slice).data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    continue
                }
                return data
            }
        }

        throw CocoaError(.coderReadCorrupt)
    }
}

private struct BuildSettingsResponse: Decodable {
    var buildSettings: [String: String]
}

private final class AppcastParser: NSObject, XMLParserDelegate {
    private var currentElement = ""
    private var currentTitle = ""
    private var currentBuildVersion = ""
    private var currentShortVersion = ""
    private var currentElementText = ""
    private var latestItem: AppcastVersion?

    func parse(data: Data) -> AppcastVersion? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return latestItem
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = qName ?? elementName
        currentElementText = ""
        if elementName == "item" {
            currentTitle = ""
            currentBuildVersion = attributeDict["sparkle:version"] ?? ""
            currentShortVersion = attributeDict["sparkle:shortVersionString"] ?? ""
        }
        if elementName == "enclosure" {
            if currentBuildVersion.isEmpty {
                currentBuildVersion = attributeDict["sparkle:version"] ?? ""
            }
            if currentShortVersion.isEmpty {
                currentShortVersion = attributeDict["sparkle:shortVersionString"] ?? ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentElementText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let resolvedElement = qName ?? elementName
        let trimmedText = currentElementText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch resolvedElement {
        case "title":
            currentTitle += trimmedText
        case "sparkle:version":
            if !trimmedText.isEmpty {
                currentBuildVersion = trimmedText
            }
        case "sparkle:shortVersionString":
            if !trimmedText.isEmpty {
                currentShortVersion = trimmedText
            }
        default:
            break
        }

        if elementName == "item", latestItem == nil, !currentBuildVersion.isEmpty {
            latestItem = AppcastVersion(
                marketingVersion: currentShortVersion.isEmpty ? currentTitle.trimmingCharacters(in: .whitespacesAndNewlines) : currentShortVersion,
                buildVersion: currentBuildVersion
            )
        }
        currentElement = ""
        currentElementText = ""
    }
}
