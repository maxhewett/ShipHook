import Foundation
import ImageIO
import UniformTypeIdentifiers

enum DeveloperProjectIcon {
    private struct Target {
        let score: Int
        let iconName: String?
        let infoIcon: String?
        let resources: Set<String>
    }

    static func dataURL(in checkout: URL, scheme: String?, product: String?, projectName: String) -> String? {
        let root = checkout.resolvingSymlinksInPath()
        let projects = ProjectInspector().findXcodeContainers(under: root).filter { $0.pathExtension == "xcodeproj" }
        let targetNames = [scheme, product, projectName]
        let targets = projects.flatMap { project in
            Self.targets(in: project, checkout: root, names: targetNames)
        }
        let target = targets.filter { $0.score > 0 }.max { $0.score < $1.score }
            ?? (targets.count == 1 ? targets.first : nil)
        let iconNames = [target?.iconName, target?.infoIcon, product, scheme, projectName, "AppIcon"]
        let names = iconNames.compactMap { $0 }.map { ($0 as NSString).deletingPathExtension.lowercased() }
        let sources = iconSources(in: root)
        let candidates: [(source: URL, score: Int)] = sources.compactMap { source in
            let name = source.deletingPathExtension().lastPathComponent.lowercased()
            guard let priority = names.firstIndex(of: name) else { return nil }
            let isTargetResource = target?.resources.contains(source.lastPathComponent) == true
                || target?.resources.contains(source.deletingLastPathComponent().lastPathComponent) == true
            let kind = source.pathExtension.lowercased() == "icon" ? 0 : 1
            return (source, priority * 10 + kind - (isTargetResource ? 4 : 0))
        }
        let ranked = candidates.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.source.path.count < rhs.source.path.count : lhs.score < rhs.score
        }

        for (source, _) in ranked {
            let png: Data?
            switch source.pathExtension.lowercased() {
            case "icon": png = compileComposerIcon(source)
            case "appiconset": png = catalogImage(in: source).flatMap(thumbnailPNG)
            default: png = thumbnailPNG(from: source)
            }
            if let png { return "data:image/png;base64," + png.base64EncodedString() }
        }
        return nil
    }

    private static func targets(in project: URL, checkout: URL, names: [String?]) -> [Target] {
        guard let plist = dictionary(at: project.appendingPathComponent("project.pbxproj")),
              let objects = plist["objects"] as? [String: [String: Any]] else { return [] }
        let projectSettings = settings(for: plist["rootObject"] as? String, objects: objects)
        let names = names.map { $0.map(normalized) ?? "" }
        return objects.compactMap { id, object in
            guard object["isa"] as? String == "PBXNativeTarget",
                  object["productType"] as? String == "com.apple.product-type.application" else { return nil }
            let buildSettings = projectSettings.merging(settings(for: id, objects: objects)) { _, target in target }
            let identifiers = [object["name"], object["productName"], buildSettings["PRODUCT_NAME"]]
                .compactMap { $0 as? String }.map(normalized)
            let score = names.enumerated().reduce(0) { score, candidate in
                score + (candidate.element.isEmpty || !identifiers.contains(candidate.element) ? 0 : names.count - candidate.offset)
            }
            let projectFolder = project.deletingLastPathComponent()
            let info = literal(buildSettings["INFOPLIST_FILE"] as? String).flatMap { path in
                let url = projectFolder.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
                return url.path.hasPrefix(checkout.path + "/") ? dictionary(at: url) : nil
            }
            let infoIcon = literal(buildSettings["INFOPLIST_KEY_CFBundleIconFile"] as? String)
                ?? literal(info?["CFBundleIconFile"] as? String)
                ?? literal(info?["CFBundleIconName"] as? String)
            let phases = (object["buildPhases"] as? [String] ?? []).compactMap { objects[$0] }
            let resources = phases.filter { $0["isa"] as? String == "PBXResourcesBuildPhase" }
                .flatMap { $0["files"] as? [String] ?? [] }.compactMap { objects[$0]?["fileRef"] as? String }
                .compactMap { objects[$0]?["path"] as? String }.map { ($0 as NSString).lastPathComponent }
            let iconName = literal(buildSettings["ASSETCATALOG_COMPILER_APPICON_NAME[sdk=macosx*]"] as? String)
                ?? literal(buildSettings["ASSETCATALOG_COMPILER_APPICON_NAME"] as? String)
            return Target(score: score, iconName: iconName, infoIcon: infoIcon, resources: Set(resources))
        }
    }

    private static func settings(for id: String?, objects: [String: [String: Any]]) -> [String: Any] {
        guard let id, let listID = objects[id]?["buildConfigurationList"] as? String,
              let list = objects[listID], let ids = list["buildConfigurations"] as? [String] else { return [:] }
        let configs = ids.compactMap { objects[$0] }
        let config = configs.first { $0["name"] as? String == "Release" }
            ?? configs.first { $0["name"] as? String == list["defaultConfigurationName"] as? String }
            ?? configs.first
        return config?["buildSettings"] as? [String: Any] ?? [:]
    }

    private static func literal(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let path = value.replacingOccurrences(of: "$(SRCROOT)/", with: "")
            .replacingOccurrences(of: "$(PROJECT_DIR)/", with: "")
            .replacingOccurrences(of: "${SRCROOT}/", with: "")
            .replacingOccurrences(of: "${PROJECT_DIR}/", with: "")
        return path.contains("$") ? nil : path
    }

    private static func normalized(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func dictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return value as? [String: Any]
    }

    private static func iconSources(in root: URL) -> [URL] {
        let excluded = Set(["build", "deriveddata", "derived-data", "node_modules", "sourcepackages", "pods", "carthage"])
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in entries {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true || (values?.isDirectory == true && excluded.contains(url.lastPathComponent.lowercased())) {
                entries.skipDescendants()
                continue
            }
            if ["icon", "appiconset", "icns"].contains(url.pathExtension.lowercased()) {
                result.append(url)
                if values?.isDirectory == true { entries.skipDescendants() }
            }
        }
        return result
    }

    private static func catalogImage(in source: URL) -> URL? {
        struct IconSet: Decodable {
            struct Image: Decodable {
                let filename: String?
                let idiom: String?
                let size: String?
                let scale: String?
            }
            let images: [Image]
        }
        guard let data = try? Data(contentsOf: source.appendingPathComponent("Contents.json")),
              let icons = try? JSONDecoder().decode(IconSet.self, from: data) else { return nil }
        return icons.images.compactMap { image -> (URL, Double)? in
            guard let file = image.filename, file == (file as NSString).lastPathComponent else { return nil }
            let url = source.appendingPathComponent(file).resolvingSymlinksInPath()
            guard url.deletingLastPathComponent() == source.resolvingSymlinksInPath(),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            let size = image.size?.split(separator: "x").first.flatMap { Double($0) } ?? 512
            let scale = image.scale.flatMap { Double($0.dropLast()) } ?? 1
            return (url, size * scale + (image.idiom == "mac" ? 10_000 : 0))
        }.max { $0.1 < $1.1 }?.0
    }

    private static func compileComposerIcon(_ source: URL) -> Data? {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ShipHook-Icon-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let name = source.deletingPathExtension().lastPathComponent
            _ = try XcodeTools().run(.xcrun, arguments: [
                "actool", "--compile", scratch.path, "--platform", "macosx", "--minimum-deployment-target", "26.0",
                "--target-device", "mac", "--app-icon", name, "--output-partial-info-plist",
                scratch.appendingPathComponent("Info.plist").path, source.path
            ], currentDirectory: scratch.path)
            return thumbnailPNG(from: scratch.appendingPathComponent(name).appendingPathExtension("icns"))
        } catch {
            return nil
        }
    }

    private static func thumbnailPNG(from url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let index = (0..<CGImageSourceGetCount(source)).max(by: { pixelWidth($0, in: source) < pixelWidth($1, in: source) }),
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 96
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    private static func pixelWidth(_ index: Int, in source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    }
}
