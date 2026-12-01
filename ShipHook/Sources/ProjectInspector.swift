import Foundation

struct ProjectInspectionResult: Codable {
    var owner: String?
    var repo: String?
    var branch: String?
    var workspacePath: String?
    var projectPath: String?
    var schemes: [String]
    var suggestedScheme: String?
    var releaseNotesPath: String?
    var appProductsByScheme: [String: String]? = nil
}

enum ProjectInspectorError: LocalizedError {
    case pathNotFound
    case noXcodeProject

    var errorDescription: String? {
        switch self {
        case .pathNotFound:
            return "The local checkout path does not exist."
        case .noXcodeProject:
            return "No .xcodeproj or .xcworkspace was found in the checkout."
        }
    }
}

struct ProjectInspector {
    private static let generatedDirectories: Set<String> = [
        "build", "derived-data", "deriveddata", "sourcepackages", "pods", "carthage", "node_modules"
    ]

    private let fileManager = FileManager.default
    private let processRunner = ProcessCommandRunner()

    func releaseVersion(at root: URL, scheme: String, product: String?, configuration: String,
                        containerPath: String? = nil) throws -> (version: String, build: String) {
        struct Target: Decodable { let buildSettings: [String: String] }
        let configured = containerPath.map { root.appendingPathComponent($0).resolvingSymlinksInPath() }
        let rootPath = root.resolvingSymlinksInPath().path + "/"
        let selected = configured.flatMap { $0.path.hasPrefix(rootPath) && fileManager.fileExists(atPath: $0.path) ? $0 : nil }
        guard let container = selected ?? findXcodeContainers(under: root).first else { throw ProjectInspectorError.noXcodeProject }
        let type = container.pathExtension == "xcworkspace" ? "-workspace" : "-project"
        let output = try XcodeTools().run(.xcodebuild, arguments: [
            type, container.path, "-scheme", scheme, "-configuration", configuration,
            "-destination", "generic/platform=macOS", "-disableAutomaticPackageResolution", "-showBuildSettings", "-json"
        ], currentDirectory: root.path).output
        let settings = try JSONDecoder().decode([Target].self, from: extractJSON(from: output)).map(\.buildSettings)
            .filter { $0["WRAPPER_EXTENSION"] == "app" }
        let match = product.flatMap { product in
            settings.first { $0["PRODUCT_NAME"] == product || $0["FULL_PRODUCT_NAME"] == "\(product).app" }
        } ?? (settings.count == 1 ? settings.first : nil)
        guard let match, let version = match["MARKETING_VERSION"], let build = match["CURRENT_PROJECT_VERSION"],
              !version.isEmpty, !build.isEmpty else {
            throw DeveloperJobError("Could not read the version and build number for \(scheme).")
        }
        return (version, build)
    }

    func inspect(localCheckoutPath: String) throws -> ProjectInspectionResult {
        let root = (localCheckoutPath as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProjectInspectorError.pathNotFound
        }

        let rootURL = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        let containers = findXcodeContainers(under: rootURL)
        guard let primary = containers.first else {
            throw ProjectInspectorError.noXcodeProject
        }

        let workspace = primary.pathExtension == "xcworkspace" ? primary : nil
        let project = workspace == nil ? primary : companionProject(for: primary, among: containers)
        let (availableSchemes, usesWorkspace) = try findSchemes(workspacePath: workspace?.path, projectPath: project?.path, root: root)
        let workspacePath = usesWorkspace ? workspace?.path : nil
        let projectPath = project?.path
        let metadata = sharedSchemeMetadata(workspacePath: workspacePath, projectPath: projectPath)
        let schemes = availableSchemes.filter { scheme in
            // Xcode may generate a scheme without a shared file. Keep it available in that case.
            metadata[scheme]?.buildableNameHasAppSuffix != false
        }
        let remote = try? processRunner.run("git", arguments: ["remote", "get-url", "origin"], currentDirectory: root).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = try? processRunner.run("git", arguments: ["rev-parse", "--abbrev-ref", "HEAD"], currentDirectory: root).output.trimmingCharacters(in: .whitespacesAndNewlines)

        let parsedRemote = remote.flatMap(parseGitHubRemote(_:))
        let suggestedScheme = suggestScheme(
            from: schemes,
            workspacePath: workspacePath,
            projectPath: projectPath,
            root: root,
            metadataByName: metadata
        )
        let releaseNotesPath = findReleaseNotesPath(under: root)
        let products = metadata.filter { schemes.contains($0.key) }.compactMapValues { entry in
            entry.buildableNameHasAppSuffix ? entry.primaryBuildableName.map { String($0.dropLast(4)) } : nil
        }

        return ProjectInspectionResult(
            owner: parsedRemote?.owner,
            repo: parsedRemote?.repo,
            branch: branch,
            workspacePath: workspacePath,
            projectPath: projectPath,
            schemes: schemes,
            suggestedScheme: suggestedScheme,
            releaseNotesPath: releaseNotesPath,
            appProductsByScheme: products
        )
    }

    private func findSchemes(workspacePath: String?, projectPath: String?, root: String) throws -> (schemes: [String], usesWorkspace: Bool) {
        var commands: [(arguments: [String], usesWorkspace: Bool)] = []
        if let workspacePath, !workspacePath.isEmpty {
            commands.append((["-workspace", workspacePath, "-list", "-json"], true))
        }
        if let projectPath, !projectPath.isEmpty {
            commands.append((["-project", projectPath, "-list", "-json"], false))
        }

        var successfulContainer: Bool?
        var lastError: Error?
        for command in commands {
            do {
                let output = try XcodeTools().run(.xcodebuild, arguments: command.arguments, currentDirectory: root).output
                let data = try extractJSON(from: output)
                let decoded = try JSONDecoder().decode(XcodeListResponse.self, from: data)
                successfulContainer = command.usesWorkspace
                if !decoded.schemes.isEmpty {
                    return (decoded.schemes, command.usesWorkspace)
                }
            } catch let error as XcodeTools.SetupError {
                throw error
            } catch {
                lastError = error
            }
        }

        if let successfulContainer { return ([], successfulContainer) }
        if let lastError { throw lastError }
        return ([], workspacePath != nil)
    }

    private func suggestScheme(
        from schemes: [String],
        workspacePath: String?,
        projectPath: String?,
        root: String,
        metadataByName: [String: SchemeMetadata]
    ) -> String? {
        guard !schemes.isEmpty else {
            return nil
        }

        let preferredNames = Set([
            rootName(for: root),
            rootName(for: workspacePath),
            rootName(for: projectPath),
        ].compactMap(normalizeName(_:)))

        return schemes.max { lhs, rhs in
            score(for: lhs, preferredNames: preferredNames, metadata: metadataByName[lhs])
                < score(for: rhs, preferredNames: preferredNames, metadata: metadataByName[rhs])
        }
    }

    private func sharedSchemeMetadata(
        workspacePath: String?,
        projectPath: String?
    ) -> [String: SchemeMetadata] {
        let candidateDirectories = [
            workspacePath.map { "\($0)/xcshareddata/xcschemes" },
            projectPath.map { "\($0)/xcshareddata/xcschemes" },
        ].compactMap { $0 }

        var metadata: [String: SchemeMetadata] = [:]
        for directory in candidateDirectories {
            guard let enumerator = fileManager.enumerator(atPath: directory) else {
                continue
            }

            while let next = enumerator.nextObject() as? String {
                guard (next as NSString).pathExtension == "xcscheme" else {
                    continue
                }

                let fullPath = (directory as NSString).appendingPathComponent(next)
                let schemeName = ((next as NSString).lastPathComponent as NSString).deletingPathExtension
                guard metadata[schemeName] == nil else {
                    continue
                }

                metadata[schemeName] = parseSchemeMetadata(at: fullPath)
            }
        }

        return metadata
    }

    private func parseSchemeMetadata(at path: String) -> SchemeMetadata? {
        guard let data = fileManager.contents(atPath: path) else { return nil }
        let parser = XMLParser(data: data)
        let delegate = SchemeMetadataParser()
        parser.delegate = delegate
        return parser.parse() ? delegate.metadata : nil
    }

    private func score(
        for scheme: String,
        preferredNames: Set<String>,
        metadata: SchemeMetadata?
    ) -> Int {
        let normalizedScheme = normalizeName(scheme) ?? ""
        let normalizedBlueprint = normalizeName(metadata?.primaryBlueprintName)
        let normalizedBuildable = normalizeName(metadata?.primaryBuildableName)

        var score = 0
        if preferredNames.contains(normalizedScheme) {
            score += 100
        }
        if let normalizedBlueprint, preferredNames.contains(normalizedBlueprint) {
            score += 90
        }
        if let normalizedBuildable, preferredNames.contains(normalizedBuildable) {
            score += 80
        }
        if metadata?.buildableNameHasAppSuffix == true {
            score += 40
        }
        if normalizedScheme.hasSuffix("tests") {
            score -= 50
        }
        if normalizedScheme.hasSuffix("cli") {
            score -= 15
        }
        return score
    }

    private func rootName(for path: String?) -> String? {
        guard let path, !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func normalizeName(_ value: String?) -> String? {
        guard let value else {
            return nil
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let withoutExtension = (trimmed as NSString).deletingPathExtension
        let stripped = withoutExtension.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        guard !stripped.isEmpty else {
            return nil
        }
        return String(String.UnicodeScalarView(stripped)).lowercased()
    }

    private func findReleaseNotesPath(under root: String) -> String? {
        let candidates = [
            "\(root)/docs/release-notes/latest.html",
            "\(root)/docs/release-notes/index.html",
        ]
        return candidates.first(where: fileManager.fileExists(atPath:))
    }

    func findXcodeContainers(under root: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = fileManager.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return [] }

        var containers: [URL] = []
        for case let url as URL in enumerator {
            guard let properties = try? url.resourceValues(forKeys: keys), properties.isDirectory == true else { continue }
            if properties.isSymbolicLink == true || Self.generatedDirectories.contains(url.lastPathComponent.lowercased()) {
                enumerator.skipDescendants()
                continue
            }
            switch url.pathExtension {
            case "xcodeproj", "xcworkspace":
                enumerator.skipDescendants()
                let manifest = url.pathExtension == "xcodeproj" ? "project.pbxproj" : "contents.xcworkspacedata"
                if fileManager.fileExists(atPath: url.appendingPathComponent(manifest).path) {
                    containers.append(url)
                }
            default:
                break
            }
        }

        let checkoutName = normalizeName(root.lastPathComponent)
        return containers.sorted { lhs, rhs in
            let left = (
                lhs.pathComponents.count,
                lhs.pathExtension == "xcworkspace" ? 0 : 1,
                normalizeName(lhs.lastPathComponent) == checkoutName ? 0 : 1,
                lhs.path
            )
            let right = (
                rhs.pathComponents.count,
                rhs.pathExtension == "xcworkspace" ? 0 : 1,
                normalizeName(rhs.lastPathComponent) == checkoutName ? 0 : 1,
                rhs.path
            )
            return left < right
        }
    }

    private func companionProject(for workspace: URL, among containers: [URL]) -> URL? {
        let expected = workspace.deletingPathExtension().appendingPathExtension("xcodeproj")
        let projects = containers.filter {
            $0.pathExtension == "xcodeproj" && $0.path.hasPrefix(workspace.deletingLastPathComponent().path + "/")
        }
        return projects.first { $0.path == expected.path } ?? (projects.count == 1 ? projects.first : nil)
    }

    private func parseGitHubRemote(_ remote: String) -> (owner: String, repo: String)? {
        let patterns = [
            #"github\.com[:/]([^/]+)/([^/.]+)(\.git)?$"#,
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: remote, range: NSRange(remote.startIndex..., in: remote)),
               let ownerRange = Range(match.range(at: 1), in: remote),
               let repoRange = Range(match.range(at: 2), in: remote) {
                return (String(remote[ownerRange]), String(remote[repoRange]))
            }
        }
        return nil
    }

    private func extractJSON(from output: String) throws -> Data {
        if let data = output.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }

        for marker in ["{", "["] {
            for index in output.indices where output[index] == Character(marker) {
                let candidate = String(output[index...])
                guard let data = candidate.data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    continue
                }
                return data
            }
        }

        throw CocoaError(.coderReadCorrupt)
    }
}

private struct SchemeMetadata {
    var primaryBlueprintName: String?
    var primaryBuildableName: String?

    static let empty = SchemeMetadata(primaryBlueprintName: nil, primaryBuildableName: nil)

    var buildableNameHasAppSuffix: Bool {
        primaryBuildableName?.hasSuffix(".app") == true
    }
}

private final class SchemeMetadataParser: NSObject, XMLParserDelegate {
    private(set) var metadata = SchemeMetadata.empty
    private var isInsidePrimaryBuildActionEntry = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "BuildActionEntry" {
            isInsidePrimaryBuildActionEntry = attributeDict["buildForArchiving"] == "YES"
            return
        }

        guard elementName == "BuildableReference", isInsidePrimaryBuildActionEntry else {
            return
        }

        if metadata.primaryBuildableName == nil || (!metadata.buildableNameHasAppSuffix && attributeDict["BuildableName"]?.hasSuffix(".app") == true) {
            metadata.primaryBlueprintName = attributeDict["BlueprintName"]
            metadata.primaryBuildableName = attributeDict["BuildableName"]
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "BuildActionEntry" {
            isInsidePrimaryBuildActionEntry = false
        }
    }
}

private struct XcodeListResponse: Decodable {
    struct Container: Decodable {
        var schemes: [String]?
    }

    var project: Container?
    var workspace: Container?

    var schemes: [String] {
        project?.schemes ?? workspace?.schemes ?? []
    }
}
