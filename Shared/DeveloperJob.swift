import Foundation

enum DeveloperJobAction: String, Codable, CaseIterable, Identifiable, Sendable {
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

    var explanation: String {
        switch self {
        case .workingCopy: "Build, sign, and notarize your local changes on the build Mac, then launch the app here."
        case .preview: "Build the selected pushed commit with ad hoc signing and return a private ZIP."
        case .test: "Sign and notarize the selected pushed commit and return a private ZIP."
        case .beta: "Publish a prerelease from the current release branch tip."
        case .stable: "Publish a stable release from the current release branch tip."
        }
    }
}

struct ShipHookXcodeProject: Codable, Hashable, Sendable {
    let repository: String
    let path: String

    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
}

struct DeveloperXcodeSibling: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let scheme: String
    let branch: String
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
    var supportsServerCheck: Bool? = nil
    var pushTargets: [DeveloperPushTarget]? = nil
    var supportsReleaseQueries: Bool? = nil
    var xcodeProject: ShipHookXcodeProject? = nil
    var xcodeSiblings: [DeveloperXcodeSibling]? = nil
    var xcodeBuildContainer: String? = nil
    var signedInAs: String? = nil
    var prefersCuratedReleaseNotes: Bool? = nil
    var customReleaseNotesPath: String? = nil
    var usesCustomServerReleaseNotes: Bool? = nil
    var supportsReleaseSource: Bool? = nil

    var slug: String { "\(owner)/\(repository)" }
}

struct DeveloperReleaseSource: Codable, Equatable {
    let branch: String
    let commit: String
    let subject: String
}

struct DeveloperReleaseBuild: Codable, Identifiable {
    let id: String
    let version: String
    let commit: String
    let builtAt: Date
    let channel: String?
    let summary: String?
}

struct DeveloperReleaseLog: Codable {
    let status: DeveloperProjectServerStatus
    let log: String
}

struct DeveloperPushTarget: Codable, Equatable, Sendable {
    let name: String
    let branch: String
    let monitored: Bool
    let scheme: String?
    let product: String?
    let configuration: String?
    let publishedVersion: String?
    let publishedBuild: String?
    let autoIncrementBuild: Bool
    let skipsUnchangedBuild: Bool
    var publishedBetaVersion: String? = nil
    var publishedBetaBuild: String? = nil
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
    var buildPhase: String? = nil
    var lastActionWasCheck: Bool? = nil
    var feedUpdates: [DeveloperFeedUpdate]? = nil

    var isBusy: Bool { activity == "polling" || activity == "building" }

    var activityTitle: String? {
        switch (activity, buildPhase) {
        case ("polling", _): "Checking GitHub"
        case ("building", "queued"): "Server Build Queued"
        case ("building", "syncing"): "Fetching Source"
        case ("building", "planningRelease"): "Planning Release"
        case ("building", "archiving"): "Archiving in Xcode"
        case ("building", "signing"): "Signing"
        case ("building", "notarizing"): "Notarizing"
        case ("building", "publishing"): "Publishing Release"
        case ("building", _): "Building on Server"
        case ("succeeded", _): "Server Build Succeeded"
        case ("failed", _): lastActionWasCheck == true ? "GitHub Check Failed" : "Server Build Failed"
        case ("idle", _) where lastActionWasCheck == true: "GitHub Check Complete"
        default: nil
        }
    }
}

struct DeveloperFeedUpdate: Codable, Hashable, Sendable {
    let branch: String
    let commit: String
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

struct DeveloperJobRequest: Codable, Equatable, Sendable {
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

    static func isManagedPath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.first == "docs" else { return false }
        var relative = components.dropFirst()
        if relative.first == "apps", relative.count >= 3, !relative[relative.index(after: relative.startIndex)].isEmpty {
            relative = relative.dropFirst(2)
        }
        if relative.first == "beta" { relative = relative.dropFirst() }
        return relative.elementsEqual(["appcast.xml"]) ||
            (relative.count == 2 && relative.first == "release-notes" && relative.last?.hasSuffix(".html") == true)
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
