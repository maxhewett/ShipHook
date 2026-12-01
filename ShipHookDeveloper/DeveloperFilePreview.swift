import AVKit
import ImageIO
import PDFKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct DeveloperPatchView: View {
    let document: DeveloperPatch
    var hunkAction: ((Int) -> Void)? = nil
    var hunkTitle = "Stage Hunk"
    var busy = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(document.rows.indices.filter { !document.rows[$0].fileHeader }, id: \.self) { index in
                    line(document.rows[index])
                }
                if document.truncated {
                    Text("Showing the first \(DeveloperPatch.maximumLines.formatted()) diff lines.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            }
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func line(_ row: DeveloperPatch.Row) -> some View {
        HStack(alignment: .top, spacing: 0) {
            number(row.before, label: "Old line")
            number(row.after, label: "New line")
            Text(row.kind.marker)
                .foregroundStyle(row.kind.markerColor)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(row.code)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
            if let index = row.hunkIndex, let hunkAction {
                Button(hunkTitle) { hunkAction(index) }
                    .controlSize(.small)
                    .disabled(busy)
                    .padding(.trailing, 8)
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 2)
        .background(row.kind.background)
    }

    private func number(_ value: Int?, label: String) -> some View {
        Text(value.map { String($0) } ?? "")
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: 42, alignment: .trailing)
            .accessibilityLabel(value.map { "\(label) \($0)" } ?? "")
            .accessibilityHidden(value == nil)
    }
}

struct DeveloperPatch: Sendable {
    enum Kind: Sendable {
        case metadata, hunk, context, added, removed

        var marker: String {
            switch self {
            case .added: "+"
            case .removed: "−"
            default: " "
            }
        }

        var markerColor: Color {
            switch self {
            case .added: .green
            case .removed: .red
            default: .secondary
            }
        }

        var background: Color {
            switch self {
            case .metadata: Color.secondary.opacity(0.06)
            case .hunk: Color.accentColor.opacity(0.10)
            case .added: Color.green.opacity(0.11)
            case .removed: Color.red.opacity(0.11)
            case .context: .clear
            }
        }
    }

    struct Row: Sendable {
        let kind: Kind
        let before: Int?
        let after: Int?
        let code: AttributedString
        var hunkIndex: Int? = nil
        var fileHeader = false
    }

    static let maximumLines = 5_000
    private static let hunk = try! NSRegularExpression(pattern: #"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@"#)

    let rows: [Row]
    let truncated: Bool
    let rawPatch: String?
    var canStageHunks: Bool {
        guard let rawPatch, !rawPatch.contains("\u{fffd}") else { return false }
        return !rawPatch.contains("\nold mode ") && !rawPatch.contains("\nnew mode ")
    }

    init(_ patch: String, path: String? = nil) {
        rawPatch = patch
        var language = DeveloperSyntax(path: path)
        var before: Int?
        var after: Int?
        var hunkIndex = 0
        let lines = patch.isEmpty ? [] : patch.utf8.split(separator: 0x0A, maxSplits: Self.maximumLines, omittingEmptySubsequences: false)
        truncated = lines.count > Self.maximumLines
        rows = lines.prefix(Self.maximumLines).map { raw in
            let line = String(decoding: raw.last == 0x0D ? raw.dropLast() : raw, as: UTF8.self)
            if line.hasPrefix("diff --git ") {
                before = nil
                after = nil
                language = DeveloperSyntax(path: path)
            } else if before == nil, line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                let name = String(line.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if name != "/dev/null" { language = DeveloperSyntax(path: name) }
            }
            if let match = Self.hunk.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let old = Range(match.range(at: 1), in: line), let new = Range(match.range(at: 2), in: line) {
                before = Int(line[old])
                after = Int(line[new])
                defer { hunkIndex += 1 }
                return Row(kind: .hunk, before: nil, after: nil, code: AttributedString(line), hunkIndex: hunkIndex)
            }
            if let old = before, let new = after, let marker = line.first {
                let content = String(line.dropFirst()).replacingOccurrences(of: "\t", with: "    ")
                switch marker {
                case "+":
                    after = new + 1
                    return Row(kind: .added, before: nil, after: new, code: language.highlight(content))
                case "-":
                    before = old + 1
                    return Row(kind: .removed, before: old, after: nil, code: language.highlight(content))
                case " ":
                    before = old + 1
                    after = new + 1
                    return Row(kind: .context, before: old, after: new, code: language.highlight(content))
                default: break
                }
            }
            let fileHeader = ["diff --git ", "index ", "--- ", "+++ "].contains { line.hasPrefix($0) }
            return Row(kind: .metadata, before: nil, after: nil, code: AttributedString(line.isEmpty ? " " : line), fileHeader: fileHeader)
        }
    }

    init(source: String, path: String) {
        rawPatch = nil
        let language = DeveloperSyntax(path: path)
        let lines = source.utf8.split(separator: 0x0A, maxSplits: Self.maximumLines, omittingEmptySubsequences: false)
        truncated = lines.count > Self.maximumLines
        rows = lines.prefix(Self.maximumLines).enumerated().map { index, raw in
            let line = String(decoding: raw.last == 0x0D ? raw.dropLast() : raw, as: UTF8.self)
                .replacingOccurrences(of: "\t", with: "    ")
            return Row(kind: .context, before: nil, after: index + 1, code: language.highlight(line))
        }
    }
}

private struct DeveloperSyntax {
    private enum Language {
        case cStyle, hashComment, properties, markup, plain
    }

    private let language: Language
    private static let cStyle = pattern(comments: #"//.*|/\*.*?(?:\*/|$)"#)
    private static let hashComment = pattern(comments: #"#.*"#)
    private static let properties = pattern(comments: #"//.*|#.*"#)
    private static let markup = try! NSRegularExpression(pattern: #"(<!--.*?(?:-->|$))|("[^"]*"|'[^']*')|(?:</?[\w:-]+|/?>|&[\w#]+;)"#)

    private static func pattern(comments: String) -> NSRegularExpression {
        let strings = #"(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60)"#
        let keywords = #"actor|as|async|await|break|case|catch|class|const|continue|def|defer|do|else|enum|export|extension|false|final|fn|for|from|func|function|guard|if|impl|import|in|init|interface|let|match|mut|new|nil|null|private|protocol|pub|public|raise|return|self|static|struct|super|switch|throw|throws|trait|true|try|type|undefined|use|var|void|while|with|yield|False|None|True"#
        return try! NSRegularExpression(pattern: "(\(comments))|(\(strings))|(\\b(?:0[xX][0-9A-Fa-f]+|\\d+(?:\\.\\d+)?)\\b)|\\b(?:\(keywords))\\b")
    }

    init(path: String?) {
        let ext = ((path ?? "") as NSString).pathExtension.lowercased()
        let filename = ((path ?? "") as NSString).lastPathComponent.lowercased()
        switch ext {
        case "swift", "c", "h", "cc", "cpp", "hpp", "m", "mm", "js", "jsx", "mjs", "ts", "tsx", "go", "rs", "java", "kt", "css":
            language = .cStyle
        case "py", "rb", "sh", "bash", "zsh":
            language = .hashComment
        case "json", "jsonc", "yml", "yaml", "toml", "ini":
            language = .properties
        case "html", "xml", "plist", "svg":
            language = .markup
        default:
            language = ["makefile", "dockerfile", "gemfile"].contains(filename) ? .hashComment : .plain
        }
    }

    func highlight(_ line: String) -> AttributedString {
        guard !line.isEmpty else { return AttributedString(" ") }
        let pattern: NSRegularExpression
        switch language {
        case .cStyle: pattern = Self.cStyle
        case .hashComment: pattern = Self.hashComment
        case .properties: pattern = Self.properties
        case .markup: pattern = Self.markup
        case .plain: return AttributedString(line)
        }
        // Display very long generated lines in full and avoid tokenizing them.
        guard line.utf16.count <= 4_096 else { return AttributedString(line) }
        var result = AttributedString()
        var cursor = line.startIndex
        for match in pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(match.range, in: line) else { continue }
            result += AttributedString(String(line[cursor..<range.lowerBound]))
            var token = AttributedString(String(line[range]))
            if match.range(at: 1).location != NSNotFound {
                token.foregroundColor = .secondary
            } else if match.range(at: 2).location != NSNotFound {
                token.foregroundColor = Color(nsColor: .systemRed)
            } else if match.numberOfRanges > 3, match.range(at: 3).location != NSNotFound {
                token.foregroundColor = Color(nsColor: .systemIndigo)
            } else {
                token.foregroundColor = Color(nsColor: .systemPurple)
            }
            result += token
            cursor = range.upperBound
        }
        result += AttributedString(String(line[cursor...]))
        return result
    }
}

enum DeveloperFilePreview: Sendable {
    case patch(DeveloperPatch)
    case versions(Versions)
    case unavailable(String)

    private static func usesRichPreview(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let isMedia = type.map {
            $0.conforms(to: .image) || $0.conforms(to: .pdf)
                || $0.conforms(to: .audiovisualContent) || $0.conforms(to: .rtf)
        } ?? false
        return isMedia || ["docx", "xlsx", "pptx", "pages", "numbers", "key"].contains(ext)
    }

    private static func isBinaryDiff(_ diff: String) -> Bool {
        diff.split(separator: "\n").contains { $0.hasPrefix("Binary files ") && $0.hasSuffix(" differ") }
    }

    static func load(_ change: DeveloperChange, staged: Bool, at checkout: DeveloperCheckout) throws -> Self {
        if !usesRichPreview(change.path) {
            let diff = try DeveloperGit.diff(change, staged: staged, at: checkout)
            if !isBinaryDiff(diff) { return .patch(DeveloperPatch(diff, path: change.path)) }
        }
        do {
            let versions = try Versions(change, staged: staged, checkout: checkout)
            guard versions.before != nil || versions.after != nil else {
                return .unavailable("This file has no previewable version.")
            }
            return .versions(versions)
        } catch let error as CocoaError where error.code == .fileReadTooLarge {
            return .unavailable("File previews are limited to 32 MiB per version.")
        }
    }

    static func load(_ change: DeveloperCommittedChange, in commit: DeveloperHistoryCommit, at checkout: URL) throws -> Self {
        if !usesRichPreview(change.path) {
            let diff = try DeveloperGit.commitPatch(commit, change: change, at: checkout)
            if !isBinaryDiff(diff) { return .patch(DeveloperPatch(diff, path: change.path)) }
        }
        let original = change.previousPath ?? change.path
        do {
            let before = change.snapshot == nil ? try commit.parents.first.flatMap { try blob("\($0):\(original)", at: checkout) } : nil
            let after = try blob("\(change.snapshot ?? commit.id):\(change.path)", at: checkout)
            return try showVersions(before, previousPath: original, after: after, path: change.path)
        } catch let error as CocoaError where error.code == .fileReadTooLarge {
            return .unavailable("File previews are limited to 32 MiB per version.")
        }
    }

    static func load(_ entry: DeveloperTreeEntry, at checkout: URL) throws -> Self {
        if entry.kind == "commit" { return .unavailable("Submodule commit \(entry.object)") }
        do {
            guard let data = try blob(entry.object, at: checkout) else { return .unavailable("The file is missing from this commit.") }
            if !usesRichPreview(entry.name), !data.contains(0), let source = String(data: data, encoding: .utf8) {
                return .patch(DeveloperPatch(source: source, path: entry.name))
            }
            return try showVersions(nil, previousPath: entry.name, after: data, path: entry.name)
        } catch let error as CocoaError where error.code == .fileReadTooLarge {
            return .unavailable("File previews are limited to 32 MiB per version.")
        }
    }

    private static func blob(_ spec: String, at checkout: URL) throws -> Data? {
        try DeveloperGit.previewBlob(spec, at: checkout, maximumSize: Versions.maximumSize)
    }

    private static func showVersions(_ before: Data?, previousPath: String, after: Data?, path: String) throws -> Self {
        guard before != nil || after != nil else { return .unavailable("This file has no previewable version.") }
        return .versions(try Versions(before, previousPath: previousPath, after: after, path: path))
    }

    final class Versions: Sendable {
        fileprivate static let maximumSize = 32 * 1024 * 1024
        private let folder: URL
        let before: URL?
        let after: URL?

        convenience init(_ change: DeveloperChange, staged: Bool, checkout: DeveloperCheckout) throws {
            let previousPath = staged || change.worktree == "R" || change.worktree == "C" ? change.previousPath ?? change.path : change.path
            let previous = change.isUntracked ? nil : try DeveloperGit.previewBlob(
                staged ? "\(checkout.head):\(previousPath)" : ":\(previousPath)",
                at: checkout.path, maximumSize: Self.maximumSize
            )
            let current = staged
                ? try DeveloperGit.previewBlob(":\(change.path)", at: checkout.path, maximumSize: Self.maximumSize)
                : try Self.readWorkingFile(change.path, root: checkout.path)
            try self.init(previous, previousPath: previousPath, after: current, path: change.path)
        }

        fileprivate init(_ previous: Data?, previousPath: String, after current: Data?, path: String) throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShipHook-Preview-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                before = try Self.store(previous, name: (previousPath as NSString).lastPathComponent, label: "Before", in: folder)
                after = try Self.store(current, name: (path as NSString).lastPathComponent, label: "After", in: folder)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            self.folder = folder
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private static func readWorkingFile(_ path: String, root: URL) throws -> Data? {
            let root = root.resolvingSymlinksInPath()
            let file = root.appendingPathComponent(path)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            guard file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  let properties = try? file.resourceValues(forKeys: keys),
                  properties.isRegularFile == true, properties.isSymbolicLink != true else { return nil }
            guard (properties.fileSize ?? 0) <= maximumSize else { throw CocoaError(.fileReadTooLarge) }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: maximumSize + 1) ?? Data()
            guard data.count <= maximumSize else { throw CocoaError(.fileReadTooLarge) }
            return data
        }

        private static func store(_ data: Data?, name: String, label: String, in folder: URL) throws -> URL? {
            guard let data else { return nil }
            let directory = folder.appendingPathComponent(label, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let destination = directory.appendingPathComponent(name)
            try data.write(to: destination)
            return destination
        }
    }
}

struct DeveloperFileVersionsView: View {
    let versions: DeveloperFilePreview.Versions
    var isSnapshot = false
    @State private var showBefore = false

    private var item: URL? { showBefore ? versions.before : versions.after ?? versions.before }

    var body: some View {
        VStack(spacing: 0) {
            if !isSnapshot { HStack {
                if versions.before != nil, versions.after != nil {
                    Picker("File version", selection: $showBefore) {
                        Text("Before").tag(true)
                        Text("After").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                } else {
                    Text(versions.after == nil ? "Before deletion" : "Added file")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(8)
            Divider()
            }
            if let item {
                DeveloperPreviewItem(url: item).id(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct DeveloperPreviewItem: View {
    let url: URL
    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var thumbnailFailed = false

    private var type: UTType? { UTType(filenameExtension: url.pathExtension) }

    var body: some View {
        Group {
            if type?.conforms(to: .pdf) == true {
                DeveloperPDFView(url: url)
            } else if type?.conforms(to: .audiovisualContent) == true {
                VideoPlayer(player: player)
            } else if let image {
                DeveloperImagePreview(image: image, name: url.lastPathComponent)
            } else if thumbnailFailed {
                ContentUnavailableView("Preview Unavailable", systemImage: "doc", description: Text(url.lastPathComponent))
            } else {
                ProgressView()
            }
        }
        .task {
            if type?.conforms(to: .audiovisualContent) == true {
                player = AVPlayer(url: url)
            } else if type?.conforms(to: .pdf) != true {
                await loadThumbnail()
            }
        }
        .onDisappear { player?.pause() }
    }

    private func loadThumbnail() async {
        if type?.conforms(to: .image) == true {
            let thumbnail = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2_048
                ] as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            if let thumbnail {
                image = NSImage(cgImage: thumbnail, size: .zero)
                return
            }
        }
        let generator = QLThumbnailGenerator.shared
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1_000, height: 1_000),
                                                   scale: 2, representationTypes: .thumbnail)
        let result = await withTaskCancellationHandler {
            try? await generator.generateBestRepresentation(for: request)
        } onCancel: {
            generator.cancel(request)
        }
        guard !Task.isCancelled else { return }
        image = result?.nsImage
        thumbnailFailed = result == nil
    }
}

private struct DeveloperImagePreview: View {
    let image: NSImage
    let name: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    private static let minimumZoom: CGFloat = 0.25
    private static let maximumZoom: CGFloat = 8
    private static let checkerboard = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        NSColor(white: 0.58, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.44, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        NSRect(x: 10, y: 10, width: 10, height: 10).fill()
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button { zoom = limited(zoom / 1.25) } label: {
                    Label("Zoom Out", systemImage: "minus").labelStyle(.iconOnly)
                }
                .disabled(zoom <= Self.minimumZoom)
                .help("Zoom Out")

                Button(zoom == 1 ? "Fit" : Double(zoom).formatted(.number.precision(.fractionLength(0...2))) + "×") {
                    zoom = 1
                }
                .font(.caption.monospacedDigit())
                .frame(minWidth: 44)
                .help("Reset Zoom to Fit")
                .accessibilityLabel("Reset Zoom to Fit")
                .accessibilityValue(Double(zoom).formatted(.percent) + " of fit")

                Button { zoom = limited(zoom * 1.25) } label: {
                    Label("Zoom In", systemImage: "plus").labelStyle(.iconOnly)
                }
                .disabled(zoom >= Self.maximumZoom)
                .help("Zoom In")
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            Divider()

            GeometryReader { geometry in
                let viewport = geometry.size
                let fitted = fit(in: viewport)
                let scale = fitted * limited(zoom * pinch)
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
                        .background {
                            Image(nsImage: Self.checkerboard).resizable(resizingMode: .tile).accessibilityHidden(true)
                        }
                        .border(Color.black.opacity(0.24))
                        .accessibilityLabel(name)
                        .padding(12)
                        .frame(minWidth: viewport.width, minHeight: viewport.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in zoom = limited(zoom * value.magnification) })
            }
            .background(Color(white: colorScheme == .dark ? 0.28 : 0.86))
        }
    }

    private func fit(in viewport: CGSize) -> CGFloat {
        min(1, viewport.width * 0.8 / max(image.size.width, 1), viewport.height * 0.8 / max(image.size.height, 1))
    }

    private func limited(_ value: CGFloat) -> CGFloat {
        min(Self.maximumZoom, max(Self.minimumZoom, value))
    }
}

private struct DeveloperPDFView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
