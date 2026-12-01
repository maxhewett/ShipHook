import Foundation

enum DeveloperXcodeHandoff {
    struct Scheme: Identifiable, Sendable {
        let file: URL
        let container: URL
        let name: String
        let product: String
        let isConfigured: Bool
        fileprivate let target: Target?

        var id: URL { file }
        var isShared: Bool { file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "xcshareddata" }
    }

    fileprivate struct Target: Sendable {
        let id: String
        let name: String
        let product: String
        let archiveConfiguration: String
        let debugConfiguration: String
    }

    static func schemes(in checkout: URL, preferred: String?, product: String?) -> [Scheme] {
        let root = checkout.resolvingSymlinksInPath()
        let projects = ProjectInspector().findXcodeContainers(under: root)
        let containers = projects + projects.filter { $0.pathExtension == "xcodeproj" }
            .map { $0.appendingPathComponent("project.xcworkspace") }
        var available: [Scheme] = []
        for container in containers {
            var names = Set<String>()
            for folder in [personalSchemes(in: container), container.appendingPathComponent("xcshareddata/xcschemes")] {
                let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for file in files where file.pathExtension == "xcscheme" && contains(file, in: root) {
                    let name = file.deletingPathExtension().lastPathComponent
                    guard names.insert(name).inserted, let data = try? readScheme(file),
                          let document = try? parse(data), let target = archiveTarget(in: document) else { continue }
                    let productName = target.attribute(forName: "BuildableName")?.stringValue ?? ""
                    available.append(.init(file: file, container: container, name: name, product: productName,
                                           isConfigured: handoffAction(in: document) != nil, target: nil))
                }
            }
        }

        if let preferred, !preferred.isEmpty {
            let named = available.filter { $0.name == preferred || $0.name == dedicatedName(preferred) }
            if !named.isEmpty { return sorted(preferredProduct(named, product: product)) }
            let sameApp = available.filter { ($0.product as NSString).deletingPathExtension == product }
            if !sameApp.isEmpty { return sorted(sameApp) }
        } else if !available.isEmpty {
            return sorted(preferredProduct(available, product: product))
        }

        let generated = projects.filter { $0.pathExtension == "xcodeproj" }.flatMap { project in
            applicationTargets(in: project).compactMap { target -> Scheme? in
                guard preferred == nil || preferred == target.name || product == (target.product as NSString).deletingPathExtension,
                      !target.name.contains("/") else { return nil }
                let name = dedicatedName(target.name)
                let file = personalSchemes(in: project).appendingPathComponent(name).appendingPathExtension("xcscheme")
                guard contains(file, in: root) else { return nil }
                let configured = (try? readScheme(file)).flatMap { try? parse($0) }.flatMap(handoffAction) != nil
                return Scheme(file: file, container: project, name: name, product: target.product,
                              isConfigured: configured, target: target)
            }
        }
        return sorted(preferredProduct(generated, product: product))
    }

    static func enable(_ scheme: Scheme, in checkout: URL) throws {
        let root = checkout.resolvingSymlinksInPath()
        let file = scheme.file
        guard contains(file, in: root) else {
            throw DeveloperJobError("The scheme lives outside this checkout.")
        }
        let exists = FileManager.default.fileExists(atPath: file.path)
        let original: Data? = exists ? try readScheme(file) : nil
        let document: XMLDocument
        if let original {
            document = try parse(original)
        } else if let target = scheme.target {
            document = defaultScheme(target: target, in: scheme.container)
        } else {
            throw DeveloperJobError("The scheme moved. Refresh the checkout and try again.")
        }

        if handoffAction(in: document) != nil { return }
        guard let archive = document.rootElement()?.elements(forName: "ArchiveAction").first,
              let target = archiveTarget(in: document),
              let buildable = target.copy() as? XMLElement else {
            throw DeveloperJobError("This scheme needs an app target enabled for Archive.")
        }

        let postActions = archive.elements(forName: "PostActions").first ?? element("PostActions")
        if postActions.parent == nil { archive.addChild(postActions) }
        let action = element("ExecutionAction", ["ActionType": "Xcode.IDEStandardExecutionActionsCore.ExecutionActionType.ShellScriptAction"])
        let content = element("ActionContent", ["title": "Send Archive to ShipHook Developer", "scriptText": script])
        let environment = element("EnvironmentBuildable")
        environment.addChild(buildable)
        content.addChild(environment)
        action.addChild(content)
        postActions.addChild(action)

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = FileManager.default.fileExists(atPath: file.path) ? try readScheme(file) : nil
        guard original == current, contains(file, in: root) else {
            throw DeveloperJobError("The scheme changed during setup. Try enabling handoff again.")
        }
        try schemeData(document).write(to: file, options: .atomic)
    }

    private static func schemeData(_ document: XMLDocument) -> Data {
        // XML parsers fold literal line breaks in attributes into spaces. Xcode stores scripts in attributes.
        let marker = "ShipHookWhitespace" + UUID().uuidString
        let escapes = [("\n", "LF", "&#10;"), ("\r", "CR", "&#13;"), ("\t", "TAB", "&#9;")]
        func escapeAttributes(_ element: XMLElement) {
            for attribute in element.attributes ?? [] {
                if let value = attribute.stringValue {
                    let escaped = escapes.reduce(value) { $0.replacingOccurrences(of: $1.0, with: marker + $1.1) }
                    if escaped != value { attribute.stringValue = escaped }
                }
            }
            for case let child as XMLElement in element.children ?? [] { escapeAttributes(child) }
        }
        if let root = document.rootElement() { escapeAttributes(root) }
        document.characterEncoding = "UTF-8"
        let xml = document.xmlString(options: .nodePrettyPrint)
        return Data(escapes.reduce(xml) { $0.replacingOccurrences(of: marker + $1.1, with: $1.2) }.utf8)
    }

    private static func archiveTarget(in document: XMLDocument) -> XMLElement? {
        document.rootElement()?.elements(forName: "BuildAction").first?
            .elements(forName: "BuildActionEntries").first?.elements(forName: "BuildActionEntry")
            .filter { $0.attribute(forName: "buildForArchiving")?.stringValue == "YES" }
            .compactMap { $0.elements(forName: "BuildableReference").first }
            .first { $0.attribute(forName: "BuildableName")?.stringValue?.hasSuffix(".app") == true }
    }

    private static func handoffAction(in document: XMLDocument) -> XMLElement? {
        document.rootElement()?.elements(forName: "ArchiveAction").first?
            .elements(forName: "PostActions").first?.elements(forName: "ExecutionAction")
            .first { action in
                guard let script = action.elements(forName: "ActionContent").first?
                    .attribute(forName: "scriptText")?.stringValue else { return false }
                return script.contains(".shiphookarchive") && script.contains("com.example.ShipHookDeveloper")
            }
    }

    private static func readScheme(_ file: URL) throws -> Data {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 512 * 1024 else {
            throw DeveloperJobError("This Xcode scheme is too large to update.")
        }
        return try Data(contentsOf: file)
    }

    private static func parse(_ data: Data) throws -> XMLDocument {
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveCDATA])
        guard document.rootElement()?.name == "Scheme" else {
            throw DeveloperJobError("This file is not an Xcode scheme.")
        }
        return document
    }

    private static func applicationTargets(in project: URL) -> [Target] {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("project.pbxproj")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let objects = plist["objects"] as? [String: [String: Any]] else { return [] }
        return objects.compactMap { id, item in
            guard item["isa"] as? String == "PBXNativeTarget",
                  item["productType"] as? String == "com.apple.product-type.application",
                  let name = item["name"] as? String,
                  let ref = item["productReference"] as? String,
                  let product = objects[ref]?["path"] as? String,
                  let listID = item["buildConfigurationList"] as? String,
                  let list = objects[listID] else { return nil }
            let configurations = (list["buildConfigurations"] as? [String] ?? []).compactMap { objects[$0]?["name"] as? String }
            let fallback = list["defaultConfigurationName"] as? String ?? configurations.first ?? "Release"
            return Target(id: id, name: name, product: product,
                          archiveConfiguration: configurations.contains("Release") ? "Release" : fallback,
                          debugConfiguration: configurations.contains("Debug") ? "Debug" : fallback)
        }
    }

    private static func defaultScheme(target: Target, in container: URL) -> XMLDocument {
        let root = element("Scheme", ["version": "1.3"])
        let reference = element("BuildableReference", [
            "BuildableIdentifier": "primary", "BlueprintIdentifier": target.id, "BuildableName": target.product,
            "BlueprintName": target.name, "ReferencedContainer": "container:" + container.lastPathComponent
        ])
        let build = element("BuildAction", ["parallelizeBuildables": "YES", "buildImplicitDependencies": "YES"])
        let entries = element("BuildActionEntries")
        let entry = element("BuildActionEntry", ["buildForArchiving": "YES", "buildForRunning": "YES"])
        entry.addChild(reference)
        entries.addChild(entry)
        build.addChild(entries)
        root.addChild(build)

        let launch = element("LaunchAction", ["buildConfiguration": target.debugConfiguration])
        let runnable = element("BuildableProductRunnable", ["runnableDebuggingMode": "0"])
        if let copy = reference.copy() as? XMLElement { runnable.addChild(copy) }
        launch.addChild(runnable)
        root.addChild(launch)
        root.addChild(element("ArchiveAction", ["buildConfiguration": target.archiveConfiguration, "revealArchiveInOrganizer": "YES"]))
        let document = XMLDocument(rootElement: root)
        document.version = "1.0"
        document.characterEncoding = "UTF-8"
        return document
    }

    private static func element(_ name: String, _ attributes: [String: String] = [:]) -> XMLElement {
        let element = XMLElement(name: name)
        for (name, value) in attributes.sorted(by: { $0.key < $1.key }) {
            element.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
        }
        return element
    }

    private static func personalSchemes(in container: URL) -> URL {
        container.appendingPathComponent("xcuserdata/\(NSUserName()).xcuserdatad/xcschemes", isDirectory: true)
    }

    private static func contains(_ file: URL, in root: URL) -> Bool {
        // A missing destination may still sit below a symlinked scheme directory.
        var ancestor = file
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            ancestor.deleteLastPathComponent()
        }
        let path = ancestor.resolvingSymlinksInPath().path
        return path == root.path || path.hasPrefix(root.path + "/")
    }

    private static func dedicatedName(_ name: String) -> String { "\(name) (ShipHook Archive)" }

    static func archiveMatchesScheme(_ archiveScheme: String, configured scheme: String) -> Bool {
        archiveScheme == scheme || archiveScheme == dedicatedName(scheme)
    }

    static func archiveScheme(in archive: URL) -> String? {
        let plist = archive.appendingPathComponent("Info.plist")
        guard let size = try? plist.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 256_000,
              let data = try? Data(contentsOf: plist) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["SchemeName"] as? String
    }

    private static func preferredProduct(_ schemes: [Scheme], product: String?) -> [Scheme] {
        guard let product else { return schemes }
        let matching = schemes.filter { ($0.product as NSString).deletingPathExtension == product }
        return matching.isEmpty ? schemes : matching
    }

    private static func sorted(_ schemes: [Scheme]) -> [Scheme] {
        schemes.sorted { ($0.name, $0.container.path) < ($1.name, $1.container.path) }
    }

    static let script = #"""
    #!/bin/bash
    set -eu
    [[ -n "${SRCROOT:-}" && -d "${ARCHIVE_PATH:-}" ]] || exit 0
    [[ -z "${SHIPHOOK_REPO_ID:-}" ]] || exit 0
    checkout="$(/usr/bin/git -C "$SRCROOT" rev-parse --show-toplevel)"
    commit="$(/usr/bin/git -C "$checkout" rev-parse HEAD)"
    temporary="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/shiphook-archive.XXXXXX")"
    handoff="$temporary/Archive.shiphookarchive"
    trap '/bin/rm -f "$handoff"; /bin/rmdir "$temporary"' EXIT
    /usr/bin/plutil -create xml1 "$handoff"
    /usr/bin/plutil -insert checkout -string "$checkout" "$handoff"
    /usr/bin/plutil -insert archive -string "$ARCHIVE_PATH" "$handoff"
    /usr/bin/plutil -insert commit -string "$commit" "$handoff"
    # Wait for the application to read the handoff before removing it.
    if /usr/bin/open -b com.example.ShipHookDeveloper "$handoff"; then
      trap - EXIT
      ( /bin/sleep 30; /bin/rm -f "$handoff"; /bin/rmdir "$temporary" ) >/dev/null 2>&1 &
    fi
    """#
}
