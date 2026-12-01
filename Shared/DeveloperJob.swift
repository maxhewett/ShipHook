import Foundation

enum DeveloperJobAction: String, Codable, CaseIterable, Identifiable {
    case preview, test, workingCopy, beta, stable

    var id: String { rawValue }

    var isPrivateBuild: Bool { self == .preview || self == .test || self == .workingCopy }

    var title: String {
        switch self {
        case .preview: "Build Preview"
        case .test: "Build for Testing"
        case .workingCopy: "Run Working Copy"
        case .beta: "Publish Beta"
        case .stable: "Publish Stable"
        }
    }
}

struct DeveloperProject: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var owner: String
    var repository: String
    var releaseBranch: String
    var testBranches: [String]
    var canPublish: Bool
    var canImportArchive: Bool
    var releaseTagPrefix: String?
    var setupNotice: String? = nil
    var publishesSparkleFeed: Bool? = nil
    var supportsPreviewBuilds: Bool? = nil
    var canRunWorkingCopy: Bool? = nil
    var iconDataURL: String? = nil
    var serverStatus: DeveloperProjectServerStatus? = nil
    var xcodeScheme: String? = nil
    var xcodeProductName: String? = nil

    var slug: String { "\(owner)/\(repository)" }
}

struct DeveloperProjectServerStatus: Codable, Equatable {
    enum Mode: String, Codable {
        case monitoring, paused, manual

        var title: String {
            switch self {
            case .monitoring: "Monitoring"
            case .paused: "Monitoring Paused"
            case .manual: "Manual Releases"
            }
        }
    }

    let mode: Mode
    let activity: String?
    let summary: String?
    let lastCheck: Date?
    let lastBuild: Date?
    let lastBuiltCommit: String?
}

enum DeveloperBuildStage: String, Codable, CaseIterable {
    case fetching, applying, archiving, signing, notarizing, packaging
    case checkingArchive, exportingArchive, verifyingPreview

    var title: String {
        switch self {
        case .fetching: "Fetching Source"
        case .applying: "Applying Working Copy"
        case .archiving: "Archiving in Xcode"
        case .signing: "Verifying Developer ID Signing"
        case .notarizing: "Notarizing with Apple"
        case .packaging: "Packaging the App"
        case .checkingArchive: "Checking the Uploaded Archive"
        case .exportingArchive: "Exporting with Developer ID"
        case .verifyingPreview: "Verifying Development Signature"
        }
    }
}

struct DeveloperJobRequest: Codable, Equatable {
    var repositoryID: String
    var branch: String
    var commit: String
    var action: DeveloperJobAction
    var archiveName: String?
}

struct DeveloperWorkingCopyBuild: Codable, Sendable {
    static let maximumPatchBytes = 12 * 1024 * 1024

    let id: UUID
    let branch: String
    let baseCommit: String
    let patch: Data
}

struct DeveloperArchiveUpload: Codable {
    static let chunkSize = 2 * 1024 * 1024
    static let maximumSize = 512 * 1024 * 1024

    var name: String
    var size: Int
}

struct DeveloperJob: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        case queued, running, completed, skipped, failed, cancelled

        var isFinished: Bool {
            self == .completed || self == .skipped || self == .failed || self == .cancelled
        }
    }

    var id: UUID
    var request: DeveloperJobRequest
    var createdAt: Date
    var state: State
    var detail: String
    var version: String?
    var hasDownload = false
    var stage: DeveloperBuildStage? = nil
}

struct DeveloperJobError: LocalizedError {
    var errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}


enum ShipHookFeedCommit {
    static func isManaged(_ message: String) -> Bool {
        let subject = message.prefix(while: { !$0.isNewline }).lowercased()
        return subject.hasPrefix("chore(shiphook): ")
            && (subject.contains("[shiphook skip]") || subject.contains("[skip shiphook]"))
            && (subject.contains("appcast") || subject.contains("rollback"))
    }
}

enum ShipHookReleaseTag {
    static func matches(_ tag: String, prefix: String) -> Bool {
        guard tag.hasPrefix(prefix) else { return false }
        let version = tag.dropFirst(prefix.count)
        return version.first?.isNumber == true
            && version.range(of: #"-v[0-9]"#, options: .regularExpression) == nil
    }
}

struct DeveloperSignInChallenge: Codable {
    let id: UUID
    let secret: String
    let verificationCode: String
}

struct DeveloperSignInExchange: Codable {
    let id: UUID
    let secret: String
}

struct DeveloperSignInResult: Codable {
    let token: String?
    var message: String? = nil
}

struct DeveloperServerInfo: Codable {
    let supportsProjectSetup: Bool
}

struct DeveloperProjectSetup: Codable, Equatable {
    let owner: String
    let repository: String
    let branch: String
    let scheme: String

    var slug: String { "\(owner)/\(repository)" }
}
