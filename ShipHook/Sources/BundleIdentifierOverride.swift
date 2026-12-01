import Foundation

enum BundleIdentifierOverride {
    struct TargetSettings: Decodable {
        var target: String
        var buildSettings: [String: String]
    }

    static func validated(_ value: String?) throws -> String? {
        let identifier = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !identifier.isEmpty else { return nil }
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
            }
        }) else {
            throw DeveloperJobError("Enter a bundle ID such as com.example.MyApp. Use letters, numbers, hyphens, and dots.")
        }
        return identifier
    }

    static func apply(
        _ identifier: String,
        xcode: XcodeBuildConfiguration,
        settings: [TargetSettings],
        checkout: URL
    ) throws {
        let appFile = URL(fileURLWithPath: xcode.artifactPath).lastPathComponent
        let appTargets = settings.filter {
            $0.buildSettings["PRODUCT_TYPE"] == "com.apple.product-type.application"
                || $0.buildSettings["WRAPPER_EXTENSION"] == "app"
        }
        let matchingApps = appTargets.filter { $0.buildSettings["FULL_PRODUCT_NAME"] == appFile }
        let candidates = matchingApps.isEmpty ? appTargets : matchingApps
        guard candidates.count == 1, let selected = candidates.first,
              let projectPath = selected.buildSettings["PROJECT_FILE_PATH"] else {
            throw DeveloperJobError("ShipHook could not identify a single app target for the bundle ID override. Check the shared scheme and artifact path.")
        }

        let project = URL(fileURLWithPath: projectPath, isDirectory: true).resolvingSymlinksInPath()
        let checkout = checkout.resolvingSymlinksInPath()
        guard project.pathExtension == "xcodeproj", project.path.hasPrefix(checkout.path + "/") else {
            throw DeveloperJobError("The app target’s Xcode project must be inside the build checkout to override its bundle ID.")
        }
        let projectFile = project.appendingPathComponent("project.pbxproj").resolvingSymlinksInPath()
        guard projectFile.path.hasPrefix(project.path + "/"),
              var document = try readPlist(projectFile),
              var objects = document["objects"] as? [String: [String: Any]],
              let rootID = document["rootObject"] as? String,
              let projectTargets = objects[rootID]?["targets"] as? [String] else {
            throw DeveloperJobError("ShipHook could not read the selected Xcode project’s build settings.")
        }

        let targets = projectTargets.compactMap { objects[$0] }.filter {
            $0["isa"] as? String == "PBXNativeTarget" && $0["name"] as? String == selected.target
        }
        let configurationName = selected.buildSettings["CONFIGURATION"] ?? xcode.configuration
        guard targets.count == 1,
              let configurationList = targets.first?["buildConfigurationList"] as? String,
              let configurations = objects[configurationList]?["buildConfigurations"] as? [String],
              let configurationID = configurations.first(where: { objects[$0]?["name"] as? String == configurationName }),
              var configuration = objects[configurationID] else {
            throw DeveloperJobError("ShipHook could not locate the app target’s \(configurationName) build configuration.")
        }

        var buildSettings = configuration["buildSettings"] as? [String: Any] ?? [:]
        set("PRODUCT_BUNDLE_IDENTIFIER", to: identifier, in: &buildSettings)
        set("INFOPLIST_KEY_CFBundleIdentifier", to: identifier, in: &buildSettings)

        if let plist = try appInfoPlist(for: selected.buildSettings, identifier: identifier, checkout: checkout) {
            set("INFOPLIST_FILE", to: plist.path, in: &buildSettings)
        }
        configuration["buildSettings"] = buildSettings
        objects[configurationID] = configuration
        document["objects"] = objects
        try writePlist(document, to: projectFile)
    }

    static func verify(_ identifier: String, at artifactPath: String) throws {
        let app = URL(fileURLWithPath: artifactPath)
        let info = try? readPlist(app.appendingPathComponent("Contents/Info.plist"))
        let actual = info?["CFBundleIdentifier"] as? String
        guard actual == identifier else {
            throw DeveloperJobError("Expected bundle ID \(identifier) in \(app.lastPathComponent), but the archive contains \(actual ?? "no bundle ID"). Check the target’s Info.plist and build settings.")
        }
    }

    private static func set(_ key: String, to value: String, in settings: inout [String: Any]) {
        for conditional in settings.keys.filter({ $0.hasPrefix(key + "[") }) {
            settings.removeValue(forKey: conditional)
        }
        settings[key] = value
    }

    private static func appInfoPlist(for settings: [String: String], identifier: String, checkout: URL) throws -> URL? {
        guard let path = settings["INFOPLIST_FILE"], !path.isEmpty,
              let root = settings["SRCROOT"] else { return nil }
        let source = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).standardizedFileURL
        // A target can generate or preprocess its plist. The archive check still verifies its output.
        guard var info = try? readPlist(source) else { return nil }
        let original = info["CFBundleIdentifier"] as? String
        if original == identifier { return nil }
        if ["$(PRODUCT_BUNDLE_IDENTIFIER)", "${PRODUCT_BUNDLE_IDENTIFIER}"].contains(original ?? ""),
           settings["INFOPLIST_EXPAND_BUILD_SETTINGS"] != "NO" { return nil }

        info["CFBundleIdentifier"] = identifier
        let directory = checkout.appendingPathComponent(".shiphook", isDirectory: true).resolvingSymlinksInPath()
        guard directory.path.hasPrefix(checkout.path + "/") else {
            throw DeveloperJobError("The generated Info.plist must stay inside the isolated checkout.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("AppBundleIdentifier-Info.plist")
        try writePlist(info, to: destination)
        return destination
    }

    private static func readPlist(_ url: URL) throws -> [String: Any]? {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
    }

    private static func writePlist(_ dictionary: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0).write(to: url, options: .atomic)
    }
}
