import Foundation
import LocalAuthentication
import SwiftUI

struct DeveloperReleaseRequest: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let projectID: UUID
    let request: DeveloperJobRequest
    let createdAt: Date

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShipHook Developer", isDirectory: true)
            .appendingPathComponent("Release Requests", isDirectory: true)
    }

    private var file: URL { Self.directory.appendingPathComponent("\(id.uuidString).json") }

    static func pending(projectID: UUID? = nil) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: .skipsHiddenFiles
        )) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", let request = read(file), file.lastPathComponent == request.file.lastPathComponent,
                  projectID == nil || request.projectID == projectID else { return nil }
            return request
        }.sorted { $0.createdAt < $1.createdAt }
    }

    static func save(_ request: DeveloperJobRequest, projectID: UUID) throws -> Self {
        if let existing = pending(projectID: projectID).first(where: { $0.request == request }) { return existing }
        let release = Self(id: UUID(), projectID: projectID, request: request, createdAt: Date())
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(release).write(to: release.file, options: .atomic)
        return release
    }

    func isPending() -> Bool { Self.read(file) == self }

    func remove() throws {
        guard isPending() else { throw DeveloperJobError("This release request changed. Reopen the review.") }
        try FileManager.default.removeItem(at: file)
    }

    private static func read(_ file: URL) -> Self? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size < 16_384,
              let data = try? Data(contentsOf: file),
              let release = try? JSONDecoder().decode(Self.self, from: data),
              [.beta, .stable].contains(release.request.action), release.request.archiveName == nil,
              release.request.commit.utf8.count == 40,
              release.request.commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return release
    }

    @MainActor
    func authenticate() async throws {
        let context = LAContext()
        let reason = "Approve the \(request.action.rawValue) release of commit \(request.commit.prefix(7)) on \(request.branch)."
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
            throw DeveloperJobError("This release still needs your approval.")
        }
    }
}

struct DeveloperReleaseChanges: Codable, Sendable {
    let tag: String?
    let commits: [String]
}

struct DeveloperReleasePreview: Equatable, Sendable {
    var version: String?
    var build: String?
    var lastRelease: String?
    var notes: String?
    var notesSource: String?
    var commitChanges: [String] = []
    var autoIncrementsBuild = false
}

struct DeveloperReleaseReviewView: View {
    let title: String
    let repository: String
    let request: DeveloperJobRequest
    let publishesSparkle: Bool
    let fromAgent: Bool
    let sourceSubject: String?
    let preview: DeveloperReleasePreview?
    let approving: Bool
    let error: String?
    let close: () -> Void
    let decline: () -> Void
    let approve: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: "shippingbox").font(.title2.bold())
            Text(repository).font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("Source") {
                        Text("origin/\(request.branch) · \(request.commit)").monospaced().textSelection(.enabled)
                    }
                    if let sourceSubject, !sourceSubject.isEmpty {
                        Text(sourceSubject).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    LabeledContent("Destination", value: publishesSparkle ? "GitHub and Sparkle" : "GitHub")
                    if let preview {
                        versionDetails(preview)
                        if let notes = preview.notes {
                            DisclosureGroup(preview.notesSource ?? "Release Notes") {
                                Text(notes).font(.callout).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else if let source = preview.notesSource {
                            LabeledContent("Release Notes", value: source)
                        }
                        if !preview.commitChanges.isEmpty {
                            DisclosureGroup("Commits Since \(preview.lastRelease ?? "Last Release")") {
                                Text(preview.commitChanges.joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else {
                        ProgressView("Reading release details…").controlSize(.small)
                    }
                    if fromAgent {
                        Text("An agent prepared this request. Publishing requires Touch ID or your Mac password.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 255)
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
            Divider()
            HStack {
                if fromAgent {
                    Button("Decline Request", role: .destructive, action: decline).disabled(approving)
                }
                Spacer()
                Button("Close", role: .cancel, action: close).disabled(approving)
                Button(fromAgent ? "Approve and Publish…" : "Publish", action: approve)
                    .buttonStyle(.borderedProminent)
                    .disabled(preview == nil || approving)
            }
        }
        .padding(20)
        .frame(width: 570)
        .interactiveDismissDisabled(approving)
    }

    private func versionDetails(_ preview: DeveloperReleasePreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Project Version", value: preview.version ?? "Unavailable")
            LabeledContent("Project Build", value: preview.build ?? "Unavailable")
            if let previous = preview.lastRelease {
                LabeledContent("Last Release", value: previous)
            }
            if preview.autoIncrementsBuild {
                Text("The build Mac can advance the build number for Sparkle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
