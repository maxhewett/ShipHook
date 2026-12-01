import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security
import Swifter

private enum WebDashboardBrand {
    static let css = """
    :root {
      color-scheme: light dark;
      --font-body: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      --font-display: "Avenir Next", var(--font-body);
      --font-mono: ui-monospace, "SF Mono", Consolas, monospace;
      --control-radius: 6px;
      --surface-radius: 8px;
      --bg: #141a2b;
      --sidebar: #111831;
      --surface: #1c243a;
      --well: #101725;
      --selected: #252f55;
      --hover: #222b43;
      --text: #f3f5ff;
      --muted: #b0bad3;
      --line: #343e58;
      --line-strong: #52617e;
      --accent: #c2ccff;
      --accent-2: #a6c9ff;
      --action: #c2ccff;
      --action-ink: #151d3b;
      --action-hover: #dce3ff;
      --success: #86d9b4;
      --warning: #f4ca7b;
      --danger: #ffa2ae;
      --scrim: #090d18b8;
      --overlay-shadow: 0 18px 50px #05081466;
    }
    @media (prefers-color-scheme: light) {
      :root {
        --bg: #f8f8f4;
        --sidebar: #efefeb;
        --surface: #fff;
        --well: #f0f1ee;
        --selected: #e6e9fb;
        --hover: #eaece7;
        --text: #171a2a;
        --muted: #4e5363;
        --line: #cdd0d7;
        --line-strong: #a3aabb;
        --accent: #343ca3;
        --accent-2: #234f99;
        --action: #171a2a;
        --action-ink: #fff;
        --action-hover: #343ca3;
        --success: #176248;
        --warning: #815105;
        --danger: #a53046;
        --scrim: #232b4b66;
        --overlay-shadow: 0 18px 50px #171a2a29;
      }
    }
    """

    static let favicon = """
    <link rel="icon" type="image/png" href="/assets/glyph-light.png" media="(prefers-color-scheme: light)">
    <link rel="icon" type="image/png" href="/assets/glyph-dark.png" media="(prefers-color-scheme: dark)">
    """

    static func glyph(cssClass: String, developer: Bool = false) -> String {
        let name = developer ? "developer-glyph" : "glyph"
        return """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="/assets/\(name)-dark.png">
          <img class="\(cssClass)" src="/assets/\(name)-light.png" alt="">
        </picture>
        """
    }
}

struct WebDashboardSnapshot: Codable {
    var generatedAt: Date
    var global: Global
    var repositories: [Repository]

    struct Global: Codable {
        var pollIntervalSeconds: Double
        var githubToken: String?
        var githubTokenStored: Bool
        var githubTokenEnvVar: String?
        var generatedDataRetentionCount: Int
        var autoPauseFailureCount: Int
        var webDashboardEnabled: Bool
        var webDashboardPort: Int
        var configPath: String
        var hasUnsavedChanges: Bool
        var lastGlobalError: String?
        var launchesAtLogin: Bool
        var launchAtLoginStatusMessage: String?
        var webDashboardStatusMessage: String
        var webDashboardURLString: String?
        var availableNotarizationProfiles: [String]
        var lastSigningIdentityError: String?
        var signingDiagnosticsSummary: String?
        var signingDiagnosticsDetails: [String]
        var availableSigningIdentities: [SigningIdentityOption]

        static let empty = Global(
            pollIntervalSeconds: 300,
            githubToken: nil,
            githubTokenStored: false,
            githubTokenEnvVar: "GITHUB_TOKEN",
            generatedDataRetentionCount: 3,
            autoPauseFailureCount: 3,
            webDashboardEnabled: false,
            webDashboardPort: 8787,
            configPath: "",
            hasUnsavedChanges: false,
            lastGlobalError: nil,
            launchesAtLogin: false,
            launchAtLoginStatusMessage: nil,
            webDashboardStatusMessage: "Local web dashboard is turned off.",
            webDashboardURLString: nil,
            availableNotarizationProfiles: [],
            lastSigningIdentityError: nil,
            signingDiagnosticsSummary: nil,
            signingDiagnosticsDetails: [],
            availableSigningIdentities: []
        )
    }

    struct SigningIdentityOption: Codable {
        var fingerprint: String
        var commonName: String
        var teamID: String?
        var kind: String
        var displayName: String
        var isRecommendedForSparkle: Bool
    }

    struct Repository: Codable {
        var id: String
        var name: String
        var iconDataURL: String?
        var configuration: RepositoryConfiguration
        var runtime: Runtime
        var version: String?
        var publishedVersion: String?
        var latestBuild: Build?
        var recentBuilds: [Build]
        var recentReleases: [Release]
        var progress: Progress?

        struct Runtime: Codable {
            var isEnabled: Bool
            var slug: String
            var branch: String
            var activity: String
            var phase: String
            var summary: String
            var stageMessages: [String]
            var releaseChannel: String?
            var version: String?
            var publishedVersion: String?
            var lastSeenSHA: String?
            var lastBuiltSHA: String?
            var lastCheckDate: Date?
            var lastSuccessDate: Date?
            var buildStartedAt: Date?
            var lastCommitAuthorLogin: String?
            var lastCommitAuthorAvatarURL: String?
            var lastCommitAuthorProfileURL: String?
            var lastLog: String
            var lastLogPath: String?
            var lastError: String?
            var lastErrorSuggestions: [BuildErrorSuggestion]
        }
    }

    struct Build: Codable {
        var version: String
        var sha: String
        var builtAt: Date
        var releaseChannel: String?
        var authorLogin: String?
        var authorAvatarURL: String?
        var authorProfileURL: String?
        var summary: String?
        var logPath: String?
    }

    struct Release: Codable {
        var tagName: String
        var name: String
        var body: String
        var isPrerelease: Bool
        var publishedAt: Date?
        var htmlURL: String?
        var authorLogin: String?
        var authorAvatarURL: String?
        var authorProfileURL: String?
    }

    struct Progress: Codable {
        var currentStep: Int
        var totalSteps: Int
        var label: String
        var fractionComplete: Double
    }
}

struct WebDashboardNotarizationProfileInput: Codable {
    var profileName: String
    var appleID: String
    var teamID: String
    var appSpecificPassword: String
}

struct WebDashboardRepositoryInspectionRequest: Codable {
    var localCheckoutPath: String
    var fallbackOwner: String
    var fallbackRepo: String
    var fallbackBranch: String
}

struct WebDashboardRepositoryInspectionPreview: Codable {
    var inspection: ProjectInspectionResult
    var suggestedRepository: RepositoryConfiguration
}

struct WebDashboardRepositoryInspectionSubmission: Codable {
    var localCheckoutPath: String
    var fallbackOwner: String
    var fallbackRepo: String
    var fallbackBranch: String
    var selectedScheme: String?
    var bundleIdentifierOverride: String?
}

struct WebDashboardGitHubLinkRequest: Codable {
    var token: String
}

struct WebDashboardGitHubRepositoriesResponse: Codable {
    var ok: Bool
    var repositories: [GitHubRepositorySummary]
}

struct WebDashboardGitHubCloneRequest: Codable {
    var owner: String
    var repo: String
    var branch: String
    var cloneURL: String
    var localCheckoutPath: String
}

enum WebDashboardCommand: Codable {
    case saveConfiguration(AppConfiguration)
    case reloadConfiguration
    case addRepository
    case inspectRepository(WebDashboardRepositoryInspectionRequest)
    case addRepositoryFromInspection(WebDashboardRepositoryInspectionSubmission)
    case removeRepository(String)
    case pollAll
    case pollRepository(String)
    case pullRepository(String)
    case recloneRepository(String)
    case setRepositoryEnabled(repositoryID: String, enabled: Bool)
    case resetBuildState(String)
    case refreshReleases(String)
    case rollbackRelease(repositoryID: String, tagName: String)
    case setLaunchAtLogin(Bool)
    case restartAgent
    case refreshSigningIdentities
    case storeNotarizationProfile(WebDashboardNotarizationProfileInput)

    private enum CodingKeys: String, CodingKey {
        case type
        case configuration
        case inspectionRequest
        case inspectionSubmission
        case repositoryID
        case tagName
        case enabled
        case notarizationProfile
    }

    private enum CommandType: String, Codable {
        case saveConfiguration
        case reloadConfiguration
        case addRepository
        case inspectRepository
        case addRepositoryFromInspection
        case removeRepository
        case pollAll
        case pollRepository
        case pullRepository
        case recloneRepository
        case setRepositoryEnabled
        case resetBuildState
        case refreshReleases
        case rollbackRelease
        case setLaunchAtLogin
        case restartAgent
        case refreshSigningIdentities
        case storeNotarizationProfile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(CommandType.self, forKey: .type)

        switch type {
        case .saveConfiguration:
            self = .saveConfiguration(try container.decode(AppConfiguration.self, forKey: .configuration))
        case .reloadConfiguration:
            self = .reloadConfiguration
        case .addRepository:
            self = .addRepository
        case .inspectRepository:
            self = .inspectRepository(try container.decode(WebDashboardRepositoryInspectionRequest.self, forKey: .inspectionRequest))
        case .addRepositoryFromInspection:
            self = .addRepositoryFromInspection(try container.decode(WebDashboardRepositoryInspectionSubmission.self, forKey: .inspectionSubmission))
        case .removeRepository:
            self = .removeRepository(try container.decode(String.self, forKey: .repositoryID))
        case .pollAll:
            self = .pollAll
        case .pollRepository:
            self = .pollRepository(try container.decode(String.self, forKey: .repositoryID))
        case .pullRepository:
            self = .pullRepository(try container.decode(String.self, forKey: .repositoryID))
        case .recloneRepository:
            self = .recloneRepository(try container.decode(String.self, forKey: .repositoryID))
        case .setRepositoryEnabled:
            self = .setRepositoryEnabled(
                repositoryID: try container.decode(String.self, forKey: .repositoryID),
                enabled: try container.decode(Bool.self, forKey: .enabled)
            )
        case .resetBuildState:
            self = .resetBuildState(try container.decode(String.self, forKey: .repositoryID))
        case .refreshReleases:
            self = .refreshReleases(try container.decode(String.self, forKey: .repositoryID))
        case .rollbackRelease:
            self = .rollbackRelease(
                repositoryID: try container.decode(String.self, forKey: .repositoryID),
                tagName: try container.decode(String.self, forKey: .tagName)
            )
        case .setLaunchAtLogin:
            self = .setLaunchAtLogin(try container.decode(Bool.self, forKey: .enabled))
        case .restartAgent:
            self = .restartAgent
        case .refreshSigningIdentities:
            self = .refreshSigningIdentities
        case .storeNotarizationProfile:
            self = .storeNotarizationProfile(
                try container.decode(WebDashboardNotarizationProfileInput.self, forKey: .notarizationProfile)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .saveConfiguration(configuration):
            try container.encode(CommandType.saveConfiguration, forKey: .type)
            try container.encode(configuration, forKey: .configuration)
        case .reloadConfiguration:
            try container.encode(CommandType.reloadConfiguration, forKey: .type)
        case .addRepository:
            try container.encode(CommandType.addRepository, forKey: .type)
        case let .inspectRepository(request):
            try container.encode(CommandType.inspectRepository, forKey: .type)
            try container.encode(request, forKey: .inspectionRequest)
        case let .addRepositoryFromInspection(submission):
            try container.encode(CommandType.addRepositoryFromInspection, forKey: .type)
            try container.encode(submission, forKey: .inspectionSubmission)
        case let .removeRepository(repositoryID):
            try container.encode(CommandType.removeRepository, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case .pollAll:
            try container.encode(CommandType.pollAll, forKey: .type)
        case let .pollRepository(repositoryID):
            try container.encode(CommandType.pollRepository, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case let .pullRepository(repositoryID):
            try container.encode(CommandType.pullRepository, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case let .recloneRepository(repositoryID):
            try container.encode(CommandType.recloneRepository, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case let .setRepositoryEnabled(repositoryID, enabled):
            try container.encode(CommandType.setRepositoryEnabled, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
            try container.encode(enabled, forKey: .enabled)
        case let .resetBuildState(repositoryID):
            try container.encode(CommandType.resetBuildState, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case let .refreshReleases(repositoryID):
            try container.encode(CommandType.refreshReleases, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
        case let .rollbackRelease(repositoryID, tagName):
            try container.encode(CommandType.rollbackRelease, forKey: .type)
            try container.encode(repositoryID, forKey: .repositoryID)
            try container.encode(tagName, forKey: .tagName)
        case let .setLaunchAtLogin(enabled):
            try container.encode(CommandType.setLaunchAtLogin, forKey: .type)
            try container.encode(enabled, forKey: .enabled)
        case .restartAgent:
            try container.encode(CommandType.restartAgent, forKey: .type)
        case .refreshSigningIdentities:
            try container.encode(CommandType.refreshSigningIdentities, forKey: .type)
        case let .storeNotarizationProfile(profile):
            try container.encode(CommandType.storeNotarizationProfile, forKey: .type)
            try container.encode(profile, forKey: .notarizationProfile)
        }
    }
}

struct WebDashboardCommandResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var snapshot: WebDashboardSnapshot
    var inspectionPreview: WebDashboardRepositoryInspectionPreview?
}

private struct WebDashboardErrorResponse: Encodable {
    var ok: Bool
    var error: String
}

private struct WebDashboardMessageResponse: Encodable {
    var ok: Bool
    var message: String
}

private struct WebDashboardSecurityStateResponse: Codable {
    struct GitHubProfile: Codable {
        var login: String
        var name: String?
        var avatarURL: String?
        var profileURL: String?
        var linkedAt: Date?
    }

    struct Admin: Codable {
        var username: String
        var mustChangePassword: Bool
        var createdAt: Date
        var isCurrentUser: Bool
        var github: GitHubProfile?
    }

    struct Passkey: Codable {
        var username: String
        var name: String
        var addedAt: Date
    }

    struct AuditEntry: Codable {
        var id: String
        var occurredAt: Date
        var username: String?
        var action: String
        var detail: String?
        var remoteAddress: String?
    }

    struct APIToken: Codable {
        var id: String
        var name: String
        var prefix: String
        var scopes: [String]?
        var repositoryID: String?
        var createdAt: Date
        var expiresAt: Date?
        var lastUsedAt: Date?
    }

    var ok: Bool
    var currentUsername: String
    var currentGitHub: GitHubProfile?
    var admins: [Admin]
    var passkeys: [Passkey]
    var apiTokens: [APIToken]
    var auditEntries: [AuditEntry]
}

private struct DeveloperSignInLinks {
    let id: UUID?

    var returnTo: String { id.map { "/developer/connect?id=\($0.uuidString)" } ?? "/" }
    var passwordChange: String {
        "/security?force-password=1" + (id.map { "&developerSignIn=\($0.uuidString)" } ?? "")
    }
    var login: String { "/api/auth/login" + (id.map { "?developerSignIn=\($0.uuidString)" } ?? "") }
}

private struct WebDashboardAPITokenCreateRequest: Codable {
    var name: String
    var scopes: [String]?
    var repositoryID: String?
    var expiresInDays: Int?
    var expiresAt: Date?
}

private struct WebDashboardAPITokenCreateResponse: Codable {
    var ok: Bool
    var id: String
    var name: String
    var prefix: String
    var token: String
    var message: String
}

private struct WebDashboardAPITokenDeleteRequest: Codable {
    var id: String
}

private struct WebDashboardAPIRepositoryActionRequest: Codable {
    var repositoryID: String?
}

private struct WebDashboardAPIRepositoryActionResponse: Codable {
    var ok: Bool
    var message: String
    var repositoryID: String?
    var snapshot: WebDashboardSnapshot?
}

private struct WebDashboardAPILogTailResponse: Codable {
    var ok: Bool
    var repositoryID: String
    var path: String
    var tail: String
}

private struct WebDashboardAPIFileListResponse: Codable {
    struct Entry: Codable {
        var name: String
        var path: String
        var kind: String
        var size: Int64?
    }

    var ok: Bool
    var repositoryID: String
    var path: String
    var entries: [Entry]
}

private struct WebDashboardAPIFileReadResponse: Codable {
    var ok: Bool
    var repositoryID: String
    var path: String
    var encoding: String
    var content: String
    var truncated: Bool
    var size: Int64
}

enum DeveloperServerFile: String {
    case log = "console.log"
    case download = "app.zip"
}

struct DesktopWebAccount: Identifiable {
    let username: String
    let needsSetup: Bool

    var id: String { username }
}

enum DeveloperServerCommand {
    case project(String, canPublish: Bool, canImportArchive: Bool, canRunWorkingCopy: Bool = false)
    case status(String)
    case releases(String)
    case releaseLog(String)
    case check(String)
    case jobs(String, tokenID: String)
    case submit(DeveloperJobRequest)
    case runWorkingCopy(String, tokenID: String, DeveloperWorkingCopyBuild)
    case stopWorkingCopy(String, tokenID: String, UUID)
    case file(String, tokenID: String, UUID, DeveloperServerFile)
    case beginArchive(String, String, DeveloperArchiveUpload)
    case archiveChunk(String, String, UUID, Int, Data)
    case finishArchive(String, String, UUID)
    case cancelArchive(String, String, UUID)

    var repositoryID: String {
        switch self {
        case let .project(id, _, _, _), let .status(id), let .releases(id), let .releaseLog(id),
             let .check(id), let .jobs(id, _), let .file(id, _, _, _),
             let .runWorkingCopy(id, _, _), let .stopWorkingCopy(id, _, _),
             let .beginArchive(id, _, _), let .archiveChunk(id, _, _, _, _),
             let .finishArchive(id, _, _), let .cancelArchive(id, _, _): id
        case let .submit(request): request.repositoryID
        }
    }
}

enum DeveloperServerResponse {
    case project(DeveloperProject)
    case status(DeveloperProjectServerStatus)
    case releases([DeveloperReleaseBuild])
    case releaseLog(DeveloperReleaseLog)
    case jobs([DeveloperJob])
    case job(DeveloperJob)
    case file(URL, diagnostic: String? = nil)
    case upload(UUID)
    case offset(Int)
    case canceled(Bool)
}

final class WebDashboardServer {
    enum Status: Equatable {
        case stopped
        case running(url: String)
        case failed(message: String)

        var message: String {
            switch self {
            case .stopped:
                return "Local web dashboard is turned off."
            case let .running(url):
                return "Local web dashboard is available at \(url)"
            case let .failed(message):
                return message
            }
        }

        var urlString: String? {
            switch self {
            case let .running(url):
                return url
            case .stopped, .failed:
                return nil
            }
        }
    }

    private let snapshotProvider: @MainActor () -> WebDashboardSnapshot
    private let commandHandler: @MainActor (WebDashboardCommand) -> WebDashboardCommandResponse
    private let developerHandler: @MainActor (DeveloperServerCommand) throws -> DeveloperServerResponse
    private let releaseSourceHandler: @MainActor (String) async throws -> DeveloperReleaseSource
    private let projectSetupHandler: @MainActor (DeveloperProjectSetup, String?, String?, Bool) async throws -> DeveloperProject
    private var server = HttpServer()
    private let securityController = WebDashboardSecurityController()
    private let processRunner = ProcessCommandRunner()
    private var isConfigured = false
    private var currentPort: in_port_t?
    private var currentAddress: String?
    private var status: Status = .stopped

    init(
        snapshotProvider: @escaping @MainActor () -> WebDashboardSnapshot,
        commandHandler: @escaping @MainActor (WebDashboardCommand) -> WebDashboardCommandResponse,
        developerHandler: @escaping @MainActor (DeveloperServerCommand) throws -> DeveloperServerResponse,
        releaseSourceHandler: @escaping @MainActor (String) async throws -> DeveloperReleaseSource,
        projectSetupHandler: @escaping @MainActor (DeveloperProjectSetup, String?, String?, Bool) async throws -> DeveloperProject
    ) {
        self.snapshotProvider = snapshotProvider
        self.commandHandler = commandHandler
        self.developerHandler = developerHandler
        self.releaseSourceHandler = releaseSourceHandler
        self.projectSetupHandler = projectSetupHandler
    }

    func configure(enabled: Bool, port: Int, localAddress: String? = nil) -> Status {
        let address = localAddress ?? "127.0.0.1"
        if enabled, currentPort.map(Int.init) == port, currentAddress == address, server.operating {
            return status
        }
        stop()

        guard enabled else {
            status = .stopped
            return status
        }

        guard (1024...65535).contains(port) else {
            status = .failed(message: "Web dashboard port must be between 1024 and 65535.")
            return status
        }

        guard localAddress == nil || ShipHookServerAddress.isPrivateIPv4(address) else {
            status = .failed(message: "Enter the build Mac’s private IPv4 address, or leave it blank for localhost.")
            return status
        }

        if isConfigured {
            server = HttpServer()
            isConfigured = false
        }
        configureRoutesIfNeeded()

        let resolvedPort = in_port_t(clamping: port)
        do {
            server.listenAddressIPv4 = address
            try server.start(resolvedPort, forceIPv4: true)
            currentPort = resolvedPort
            currentAddress = address
            status = .running(url: "http://\(localAddress ?? "localhost"):\(resolvedPort)")
        } catch {
            currentPort = nil
            status = .failed(message: "Web dashboard failed to start: \(error.localizedDescription)")
        }

        return status
    }

    func currentStatus() -> Status {
        status
    }

    func desktopWebAccounts() -> [DesktopWebAccount] {
        securityController.desktopWebAccounts()
    }

    func inviteDesktopWebAccount(username: String, baseURL: String?, localURL: String) throws -> URL {
        try securityController.inviteDesktopWebAccount(username: username, baseURL: baseURL, localURL: localURL)
    }

    func stop() {
        server.stop()
        currentPort = nil
        currentAddress = nil
    }

    private func configureRoutesIfNeeded() {
        guard !isConfigured else {
            return
        }
        isConfigured = true

        server["/robots.txt"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.textResponse(
                "User-agent: *\nDisallow: /\n",
                statusCode: 200,
                reason: "OK",
                request: request,
                contentType: "text/plain; charset=utf-8"
            )
        }

        server.POST["/api/auth/setup"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAuthSetup(request: request)
        }

        server.POST["/api/auth/login"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handlePasswordLogin(request: request)
        }

        server.POST["/api/auth/logout"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleLogout(request: request)
        }

        server["/api/auth/security-state"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleSecurityState(request: request)
        }

        server.POST["/api/auth/change-password"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handlePasswordChange(request: request)
        }

        server.POST["/api/auth/invite/accept"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleInviteAcceptance(request: request)
        }

        server.POST["/api/auth/admins/invite"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAdminInvite(request: request)
        }

        server.POST["/api/auth/admins/reset"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAdminReset(request: request)
        }

        server.POST["/api/auth/admins/delete"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAdminDelete(request: request)
        }

        server.POST["/api/auth/tokens"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAPITokenCreate(request: request)
        }

        server.POST["/api/auth/tokens/revoke"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleAPITokenRevoke(request: request)
        }

        server.POST["/api/auth/passkeys/register/begin"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleBeginPasskeyRegistration(request: request)
        }

        server.POST["/api/auth/passkeys/register/finish"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleFinishPasskeyRegistration(request: request)
        }

        server.POST["/api/auth/passkeys/authenticate/begin"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleBeginPasskeyAuthentication(request: request)
        }

        server.POST["/api/auth/passkeys/authenticate/finish"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleFinishPasskeyAuthentication(request: request)
        }

        server.POST["/api/github/link"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleGitHubLink(request: request)
        }

        server.POST["/api/github/unlink"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleGitHubUnlink(request: request)
        }

        server["/api/github/repositories"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleGitHubRepositories(request: request)
        }

        server.POST["/api/github/clone-inspect"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.handleGitHubCloneInspect(request: request)
        }

        server["/api/state"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            guard self.securityController.isAuthorized(request: request, requiringScope: "status") else {
                return self.unauthorizedJSONResponse(request: request)
            }
            return self.jsonResponse(for: self.currentSnapshot(), request: request)
        }

        server["/api"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            guard self.securityController.isAuthorized(request: request) else {
                return self.rootResponse(for: request)
            }
            return self.htmlResponse(self.apiDocumentationHTML(), request: request)
        }

        server["/api/v1/repositories"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPIRepositories(request: request)
        }

        server["/api/v1/repository"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPIRepository(request: request)
        }

        server["/api/v1/status"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPIStatus(request: request)
        }

        server["/api/v1/log"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPILog(request: request)
        }

        server["/api/v1/files/list"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPIFileList(request: request)
        }

        server["/api/v1/files/read"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPIFileRead(request: request)
        }

        server.POST["/api/v1/check"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPICommand(request: request, command: "check")
        }

        server.POST["/api/v1/build"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPICommand(request: request, command: "build")
        }

        server["/api/v1/developer/project"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .project) ?? .internalServerError
        }
        server.GET["/api/v1/developer/status"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .status) ?? .internalServerError
        }
        server.GET["/api/v1/developer/releases"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .releases) ?? .internalServerError
        }
        server.GET["/api/v1/developer/build-log"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .releaseLog) ?? .internalServerError
        }
        server.GET["/api/v1/developer/release-source"] = { [weak self] request in
            self?.handleReleaseSource(request) ?? .internalServerError
        }
        server.POST["/api/v1/developer/check"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .check) ?? .internalServerError
        }

        server.GET["/developer/connect"] = { [weak self] request in
            self?.developerSignInPage(request: request) ?? .internalServerError
        }
        server.POST["/developer/connect/approve"] = { [weak self] request in
            self?.approveDeveloperSignIn(request: request) ?? .internalServerError
        }
        server.GET["/api/v1/developer/setup"] = { [weak self] request in
            self?.jsonResponse(for: DeveloperServerInfo(supportsProjectSetup: true), request: request) ?? .internalServerError
        }
        server.POST["/api/v1/developer/setup/start"] = { [weak self] request in
            self?.developerSignIn(request: request, action: .startSetup) ?? .internalServerError
        }
        server.POST["/api/v1/developer/sign-in/start"] = { [weak self] request in
            self?.developerSignIn(request: request, action: .start) ?? .internalServerError
        }
        server.POST["/api/v1/developer/sign-in/poll"] = { [weak self] request in
            self?.developerSignIn(request: request, action: .poll) ?? .internalServerError
        }
        server.POST["/api/v1/developer/sign-in/cancel"] = { [weak self] request in
            self?.developerSignIn(request: request, action: .cancel) ?? .internalServerError
        }

        server["/api/v1/developer/jobs"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .list) ?? .internalServerError
        }

        server.POST["/api/v1/developer/run"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .runWorkingCopy) ?? .internalServerError
        }
        server.POST["/api/v1/developer/run/stop"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .stopWorkingCopy) ?? .internalServerError
        }
        server.POST["/api/v1/developer/jobs"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .submit) ?? .internalServerError
        }

        server["/api/v1/developer/log"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .log) ?? .internalServerError
        }

        server["/api/v1/developer/download"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .download) ?? .internalServerError
        }
        server.POST["/api/v1/developer/archive"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .beginArchive) ?? .internalServerError
        }
        server.POST["/api/v1/developer/archive/chunk"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .archiveChunk) ?? .internalServerError
        }
        server.POST["/api/v1/developer/archive/finish"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .finishArchive) ?? .internalServerError
        }
        server.POST["/api/v1/developer/archive/cancel"] = { [weak self] request in
            self?.handleDeveloperRequest(request, route: .cancelArchive) ?? .internalServerError
        }

        server.POST["/api/v1/pull"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPICommand(request: request, command: "pull")
        }

        server.POST["/api/v1/reclone"] = { [weak self] request in
            guard let self else { return .internalServerError }
            return self.handleAPICommand(request: request, command: "reclone")
        }

        server.POST["/api/v1/restart"] = { [weak self] request in
            guard let self else { return .internalServerError }
            guard self.securityController.isAuthorized(request: request, requiringScope: "admin") else {
                return self.unauthorizedJSONResponse(request: request)
            }
            self.securityController.recordAuditEvent(
                action: "api.agent.restart_requested",
                detail: nil,
                request: request,
                username: self.securityController.currentUsername(request: request)
            )
            let response = self.perform(.restartAgent)
            return self.jsonResponse(
                for: WebDashboardAPIRepositoryActionResponse(ok: response.ok, message: response.message ?? response.error ?? "Restart requested.", repositoryID: nil, snapshot: response.snapshot),
                request: request
            )
        }

        server.POST["/api/v1/hard-restart"] = { [weak self] request in
            guard let self else { return .internalServerError }
            guard self.securityController.isAuthorized(request: request, requiringScope: "admin") else {
                return self.unauthorizedJSONResponse(request: request)
            }
            self.securityController.recordAuditEvent(
                action: "api.agent.hard_restart_requested",
                detail: nil,
                request: request,
                username: self.securityController.currentUsername(request: request)
            )
            self.scheduleHardRestart()
            return self.jsonResponse(
                for: WebDashboardMessageResponse(ok: true, message: "Hard restart scheduled. ShipHook should reconnect shortly."),
                request: request
            )
        }

        server["/api/log"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            guard self.securityController.isAuthorized(request: request, requiringScope: "files") else {
                return self.unauthorizedJSONResponse(request: request)
            }
            return self.logDownloadResponse(request: request)
        }

        server.POST["/api/command"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            do {
                let command = try self.decodeCommand(from: request)
                guard self.securityController.isAuthorized(request: request, requiringScope: self.requiredScope(for: command)) else {
                    return self.unauthorizedJSONResponse(request: request)
                }
                let response = self.perform(command)
                if response.ok {
                    let (action, detail) = self.auditDescription(for: command)
                    self.securityController.recordAuditEvent(
                        action: action,
                        detail: detail,
                        request: request,
                        username: self.securityController.currentUsername(request: request)
                    )
                }
                return self.jsonResponse(for: response, request: request)
            } catch {
                return self.errorResponse(message: error.localizedDescription, request: request)
            }
        }

        server.POST["/api/agent/hard-restart"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            guard self.securityController.isAuthorized(request: request, requiringScope: "admin") else {
                return self.unauthorizedJSONResponse(request: request)
            }
            self.securityController.recordAuditEvent(
                action: "dashboard.agent.hard_restart_requested",
                detail: "Agent data unavailable",
                request: request,
                username: self.securityController.currentUsername(request: request)
            )
            self.scheduleHardRestart()
            return self.jsonResponse(
                for: WebDashboardMessageResponse(ok: true, message: "Hard restart scheduled. ShipHook should reconnect shortly."),
                request: request
            )
        }

        server["/security"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.securityPageResponse(for: request)
        }

        server["/"] = { [weak self] request in
            guard let self else {
                return .internalServerError
            }
            return self.rootResponse(for: request)
        }

        for name in ["glyph-dark", "glyph-light", "developer-glyph-dark", "developer-glyph-light"] {
            server["/assets/\(name).png"] = { [weak self] request in
                self?.brandGlyphResponse(named: name, request: request) ?? .internalServerError
            }
        }
    }

    private func currentSnapshot() -> WebDashboardSnapshot {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                snapshotProvider()
            }
        }
    }

    private func perform(_ command: WebDashboardCommand) -> WebDashboardCommandResponse {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                commandHandler(command)
            }
        }
    }

    private func scheduleHardRestart() {
        let bundlePath = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let escapedBundlePath = shellEscaped(bundlePath)
        let command = """
        /bin/sleep 1; /usr/bin/open -n \(escapedBundlePath); /bin/sleep 2; /bin/kill -KILL \(pid) 2>/dev/null
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        try? process.run()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
            Darwin.exit(0)
        }
    }

    private func shellEscaped(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func waitForAsync<T>(_ operation: @escaping () async throws -> T) throws -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = WebDashboardAsyncResultBox<T>()
        Task {
            do {
                box.result = .success(try await operation())
            } catch {
                box.result = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return try box.result!.get()
    }

    private func cloneGitHubRepositoryForInspection(_ payload: WebDashboardGitHubCloneRequest, token: String) throws {
        guard let cloneURL = URL(string: payload.cloneURL),
              cloneURL.scheme == "https",
              cloneURL.host?.lowercased() == "github.com" else {
            throw NSError(domain: "ShipHook", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Only https://github.com clone URLs are supported."])
        }

        let owner = payload.owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = payload.repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = payload.branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "main" : payload.branch
        guard cloneURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == "\(owner)/\(repo).git".lowercased() else {
            throw NSError(domain: "ShipHook", code: 1002, userInfo: [NSLocalizedDescriptionKey: "Clone URL does not match the selected GitHub repository."])
        }

        let checkoutPath = (payload.localCheckoutPath as NSString).expandingTildeInPath
        let checkoutURL = URL(fileURLWithPath: checkoutPath).standardizedFileURL
        let developerURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Developer").standardizedFileURL
        guard checkoutURL.path == developerURL.path || checkoutURL.path.hasPrefix(developerURL.path + "/") else {
            throw NSError(domain: "ShipHook", code: 1003, userInfo: [NSLocalizedDescriptionKey: "GitHub repositories can only be cloned under ~/Developer from the webUI."])
        }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: checkoutURL.appendingPathComponent(".git").path) {
            return
        }
        if fileManager.fileExists(atPath: checkoutURL.path) {
            let contents = try fileManager.contentsOfDirectory(atPath: checkoutURL.path)
            guard contents.isEmpty else {
                throw NSError(domain: "ShipHook", code: 1004, userInfo: [NSLocalizedDescriptionKey: "Checkout folder already exists and is not empty. Choose another path or remove the folder first."])
            }
        } else {
            try fileManager.createDirectory(at: checkoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        _ = try processRunner.run(
            "git",
            arguments: [
                "clone",
                "--branch", branch,
                "--single-branch",
                cloneURL.absoluteString,
                checkoutURL.path
            ],
            currentDirectory: developerURL.path,
            environment: [
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": "http.https://github.com/.extraheader",
                "GIT_CONFIG_VALUE_0": "Authorization: Bearer \(token)"
            ]
        )
    }

    private func decodeCommand(from request: HttpRequest) throws -> WebDashboardCommand {
        let data = Data(request.body)
        return try JSONDecoder.webDashboard.decode(WebDashboardCommand.self, from: data)
    }

    private func jsonResponse<T: Encodable>(for value: T, request: HttpRequest) -> HttpResponse {
        let encoder = JSONEncoder.webDashboard
        do {
            let data = try encoder.encode(value)
            return rawResponse(
                statusCode: 200,
                reason: "OK",
                body: data,
                contentType: "application/json; charset=utf-8",
                request: request
            )
        } catch {
            return .internalServerError
        }
    }

    private func errorResponse(message: String, request: HttpRequest) -> HttpResponse {
        let payload = WebDashboardErrorResponse(ok: false, error: message)
        return jsonResponse(for: payload, request: request)
    }

    private func unauthorizedJSONResponse(request: HttpRequest) -> HttpResponse {
        let payload = WebDashboardErrorResponse(ok: false, error: "Authentication required.")
        let encoder = JSONEncoder.webDashboard
        guard let data = try? encoder.encode(payload) else {
            return .unauthorized
        }
        return rawResponse(
            statusCode: 401,
            reason: "Unauthorized",
            body: data,
            contentType: "application/json; charset=utf-8",
            request: request
        )
    }

    private func htmlDocument() -> String {
        Self.htmlTemplate
    }

    #if DEBUG && SHIPHOOK_MEDIA
    static func exportMediaFixture(_ snapshot: WebDashboardSnapshot, to directory: URL) throws {
        // Export render inputs to the capture harness. Production routes and authentication stay in place.
        try htmlTemplate.write(to: directory.appendingPathComponent("dashboard.html"), atomically: true, encoding: .utf8)
        try JSONEncoder.webDashboard.encode(snapshot).write(to: directory.appendingPathComponent("dashboard.json"))
    }
    #endif

    private func apiDocumentationHTML() -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>ShipHook API</title>
          \(WebDashboardBrand.favicon)
          <style>
            \(WebDashboardBrand.css)
            * { box-sizing: border-box; }
            body { margin: 0; background: var(--bg); color: var(--text); font: 14px/1.5 var(--font-body); }
            main { width: min(1180px, calc(100% - 28px)); margin: auto; padding: 18px 0 42px; }
            .masthead { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding-bottom: 12px; border-bottom: 1px solid var(--line); margin-bottom: 12px; }
            .api-brand { display: flex; align-items: center; gap: 8px; margin-bottom: 4px; }
            .api-glyph { display: block; width: 29px; height: 29px; }
            h1, h2, h3 { margin: 0 0 7px; font-family: var(--font-display); letter-spacing: -.035em; }
            h1 { margin: 0; font-size: 28px; line-height: 1.1; }
            h2 { font-size: 19px; }
            h3 { font-size: 16px; }
            p { margin: 0; color: var(--muted); }
            code, pre, input, textarea, select { font: 12px/1.45 var(--font-mono); }
            .grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; }
            .stack, .endpoint { display: grid; gap: 7px; }
            .card { padding: 12px; min-width: 0; border: 1px solid var(--line); border-radius: var(--surface-radius); background: var(--surface); }
            .endpoint { border-top: 1px solid var(--line); padding-top: 8px; margin-top: 8px; overflow-wrap: anywhere; }
            .method { padding: 3px 5px; width: max-content; border: 1px solid var(--line); border-radius: 4px; color: var(--accent-2); background: var(--well); font-weight: 700; }
            .method.post { color: var(--accent); }
            button, a.button { display: inline-flex; justify-content: center; align-items: center; gap: 6px; padding: 7px 9px; border: 1px solid var(--line); border-radius: var(--control-radius); background: var(--selected); color: var(--accent); text-decoration: none; white-space: nowrap; font: inherit; font-weight: 650; cursor: pointer; }
            button:hover, a.button:hover { border-color: var(--accent); }
            :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
            input, textarea, select { width: 100%; padding: 7px 9px; border: 1px solid var(--line-strong); border-radius: var(--control-radius); background: var(--bg); color: var(--text); }
            label { display: grid; gap: 4px; color: var(--muted); }
            pre { white-space: pre-wrap; overflow: auto; overflow-wrap: anywhere; max-height: 420px; padding: 8px; border: 1px solid var(--line); border-radius: var(--control-radius); background: var(--well); }
            .toolbar { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
            .tiny { font-size: 12px; color: var(--muted); }
            .danger { color: var(--danger); }
            @media (max-width: 760px) { .grid, .masthead { grid-template-columns: 1fr; display: grid; } }
          </style>
        </head>
        <body>
          <main>
            <section class="masthead">
              <div>
                <div class="api-brand">\(WebDashboardBrand.glyph(cssClass: "api-glyph"))<h1>ShipHook API</h1></div>
                <p>Authenticated agent API for build orchestration, repository recovery, status, logs, and safe file inspection.</p>
              </div>
              <a class="button" href="/">Back to dashboard</a>
            </section>
            <div class="grid">
              <section class="card">
                <h2>Bearer Tokens</h2>
                <p>Create a token for scripts or services. Tokens are stored hashed and only shown once.</p>
                <label>Token name<input id="token-name" value="automation"></label>
                <div class="toolbar"><button id="create-token">Generate Token</button></div>
                <pre id="token-output">No token generated yet.</pre>
              </section>
              <section class="card">
                <h2>Try It</h2>
                <p>Uses your current web session. For scripts, add <code>Authorization: Bearer shiphook_...</code>.</p>
                <label>Repository ID<input id="repo-id" placeholder="repo-..."></label>
                <label>File path<input id="file-path" placeholder="README.md"></label>
                <div class="toolbar">
                  <button data-try="status">Status</button>
                  <button data-try="check">Check / Build</button>
                  <button data-try="pull">Pull</button>
                  <button data-try="reclone">Reclone</button>
                  <button data-try="log">Log Tail</button>
                  <button data-try="file">Read File</button>
                </div>
                <pre id="try-output">Choose an action.</pre>
              </section>
            </div>
            <section class="card" style="margin-top:16px;">
              <h2>Endpoints</h2>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/repositories</h3><p>List configured repositories with runtime state, recent builds, and releases.</p></div>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/repository?id=REPOSITORY_ID</h3><p>Fetch one repository snapshot.</p></div>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/status?id=REPOSITORY_ID</h3><p>Fetch one runtime status. Omit <code>id</code> for the full dashboard snapshot.</p></div>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/log?id=REPOSITORY_ID&amp;tail=200</h3><p>Return the latest log tail as JSON. Use <code>/api/log?repo=...</code> to download the full log.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/check</h3><p>Body: <code>{"repositoryID":"repo-id"}</code>. Omit repositoryID to check all repositories. This may build if ShipHook sees work to do.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/build</h3><p>Alias for check/manual build trigger.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/pull</h3><p>Pull latest branch state locally without publishing.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/reclone</h3><p>Delete and reclone the configured local checkout. Requires <code>repositoryID</code>.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/restart</h3><p>Soft restart the ShipHook agent.</p></div>
              <div class="endpoint"><span class="method post">POST</span><h3>/api/v1/hard-restart</h3><p>Recovery restart that bypasses the main actor. Use only when the agent is wedged.</p></div>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/files/list?repositoryID=...&amp;path=Sources</h3><p>List visible files inside the checkout. Hidden folders, <code>.git</code>, and <code>.shiphook</code> are blocked.</p></div>
              <div class="endpoint"><span class="method">GET</span><h3>/api/v1/files/read?repositoryID=...&amp;path=README.md</h3><p>Read UTF-8 text files up to 256 KB inside the checkout.</p></div>
            </section>
            <section class="card" style="margin-top:16px;">
              <h2>cURL Example</h2>
              <pre>curl -H 'Authorization: Bearer shiphook_xxx' https://example.com/api/v1/status

        curl -X POST -H 'Authorization: Bearer shiphook_xxx' \\
          -H 'Content-Type: application/json' \\
          -d '{"repositoryID":"repo-abc"}' \\
          https://example.com/api/v1/build</pre>
            </section>
          </main>
          <script>
            const out = document.getElementById('try-output');
            const print = (node, value) => node.textContent = typeof value === 'string' ? value : JSON.stringify(value, null, 2);
            async function jsonFetch(url, options = {}) {
              const response = await fetch(url, { headers: { 'Content-Type': 'application/json', ...(options.headers || {}) }, ...options });
              const text = await response.text();
              try { return JSON.parse(text); } catch { return text; }
            }
            document.getElementById('create-token').onclick = async () => {
              const name = document.getElementById('token-name').value || 'automation';
              print(document.getElementById('token-output'), await jsonFetch('/api/auth/tokens', { method:'POST', body: JSON.stringify({ name }) }));
            };
            document.querySelectorAll('[data-try]').forEach(button => button.onclick = async () => {
              const id = document.getElementById('repo-id').value.trim();
              const path = document.getElementById('file-path').value.trim();
              const action = button.dataset.try;
              let result;
              if (action === 'status') result = await jsonFetch(id ? `/api/v1/status?id=${encodeURIComponent(id)}` : '/api/v1/status');
              if (action === 'log') result = await jsonFetch(`/api/v1/log?id=${encodeURIComponent(id)}&tail=120`);
              if (action === 'file') result = await jsonFetch(`/api/v1/files/read?repositoryID=${encodeURIComponent(id)}&path=${encodeURIComponent(path)}`);
              if (['check','pull','reclone'].includes(action)) result = await jsonFetch(`/api/v1/${action}`, { method:'POST', body: JSON.stringify({ repositoryID: id }) });
              print(out, result);
            });
          </script>
        </body>
        </html>
        """
    }

    private func rootResponse(for request: HttpRequest) -> HttpResponse {
        let inviteToken = request.queryParams.first(where: { $0.0 == "invite" })?.1
        if let inviteToken,
           let inviteUsername = securityController.usernameForPasswordSetupToken(inviteToken) {
            return htmlResponse(
                securityController.inviteAcceptancePageHTML(username: inviteUsername, token: inviteToken),
                request: request
            )
        }
        if securityController.isAuthorized(request: request) {
            if securityController.requiresPasswordChange(request: request) {
                return redirectResponse(to: "/security?force-password=1", request: request)
            }
            return htmlResponse(htmlDocument(), request: request)
        }

        if securityController.requiresBootstrap {
            if securityController.isBootstrapRequestAllowed(request: request) {
                return htmlResponse(securityController.setupPageHTML(), request: request)
            }
            return htmlResponse(
                securityController.bootstrapLockedPageHTML(),
                statusCode: 403,
                reason: "Forbidden",
                request: request
            )
        }

        return htmlResponse(
            securityController.loginPageHTML(passkeysAvailable: securityController.hasRegisteredPasskeys),
            request: request
        )
    }

    private func logDownloadResponse(request: HttpRequest) -> HttpResponse {
        guard let repositoryID = request.queryParams.first(where: { $0.0 == "repo" })?.1,
              !repositoryID.isEmpty else {
            return errorResponse(message: "Missing repository id.", request: request)
        }

        let snapshot = currentSnapshot()
        guard let repository = snapshot.repositories.first(where: { $0.id == repositoryID }),
              let logPath = repository.runtime.lastLogPath,
              !logPath.isEmpty else {
            return errorResponse(message: "No log is available for this repository yet.", request: request)
        }

        let logURL = URL(fileURLWithPath: (logPath as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: logURL.path),
              let data = try? Data(contentsOf: logURL) else {
            return errorResponse(message: "The latest log file could not be read.", request: request)
        }

        let safeName = repository.name
            .replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "\(safeName.isEmpty ? repository.id : safeName)-latest.log"
        return rawResponse(
            statusCode: 200,
            reason: "OK",
            body: data,
            contentType: "text/plain; charset=utf-8",
            request: request,
            extraHeaders: ["Content-Disposition": "attachment; filename=\"\(filename)\""]
        )
    }

    private func securityPageResponse(for request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "admin") else {
            return redirectResponse(to: "/", request: request)
        }
        let forcePassword = request.queryParams.contains { $0.0 == "force-password" && $0.1 == "1" }
        let signInID = queryValue("developerSignIn", in: request).flatMap(UUID.init(uuidString:))
        return htmlResponse(securityController.securityPageHTML(forcePassword: forcePassword, currentUsername: securityController.currentUsername(request: request) ?? "", developerSignInID: signInID), request: request)
    }

    private func handleAuthSetup(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeAuthSetupRequest(from: request)
            let result = try securityController.completeBootstrap(using: payload, request: request)
            if isURLEncodedForm(request) {
                return redirectResponse(to: "/", request: request)
            }
            return jsonResponse(for: result, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handlePasswordLogin(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodePasswordLoginRequest(from: request)
            let result = try securityController.login(using: payload, request: request)
            if isURLEncodedForm(request) {
                let signInID = queryValue("developerSignIn", in: request).flatMap(UUID.init(uuidString:))
                let destinations = DeveloperSignInLinks(id: signInID)
                return redirectResponse(to: result.requiresPasswordChange == true ? destinations.passwordChange : destinations.returnTo, request: request)
            }
            return jsonResponse(for: result, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleLogout(request: HttpRequest) -> HttpResponse {
        securityController.logout(request: request)
        return jsonResponse(for: WebDashboardAuthMessageResponse(ok: true, message: "Signed out."), request: request)
    }

    private func handleSecurityState(request: HttpRequest) -> HttpResponse {
        do {
            let response = try securityController.securityState(request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handlePasswordChange(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodePasswordChangeRequest(from: request)
            try securityController.changePassword(using: payload, request: request)
            if isURLEncodedForm(request) {
                return redirectResponse(to: "/security", request: request)
            }
            return jsonResponse(for: WebDashboardAuthMessageResponse(ok: true, message: "Password updated."), request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleInviteAcceptance(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeInviteAcceptanceRequest(from: request)
            let result = try securityController.acceptInvite(using: payload, request: request)
            if isURLEncodedForm(request) {
                return redirectResponse(to: "/", request: request)
            }
            return jsonResponse(for: result, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAdminInvite(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardAdminInviteRequest.self, from: request)
            let response = try securityController.inviteAdmin(username: payload.username, request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAdminReset(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardAdminResetRequest.self, from: request)
            let response = try securityController.createPasswordResetLink(for: payload.username, request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAdminDelete(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardAdminDeleteRequest.self, from: request)
            try securityController.deleteAdmin(username: payload.username, request: request)
            return jsonResponse(for: WebDashboardAuthMessageResponse(ok: true, message: "Administrator removed."), request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAPITokenCreate(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardAPITokenCreateRequest.self, from: request)
            guard securityController.isAuthorized(request: request, requiringScope: "tokens") else {
                return unauthorizedJSONResponse(request: request)
            }
            if let id = payload.repositoryID {
                _ = try performDeveloper(.project(id, canPublish: false, canImportArchive: false))
            }
            return jsonResponse(for: try securityController.createAPIToken(using: payload, request: request), request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAPITokenRevoke(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardAPITokenDeleteRequest.self, from: request)
            return jsonResponse(for: try securityController.revokeAPIToken(using: payload, request: request), request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleBeginPasskeyRegistration(request: HttpRequest) -> HttpResponse {
        do {
            let response = try securityController.beginPasskeyRegistration(request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleFinishPasskeyRegistration(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardFinishPasskeyRegistrationRequest.self, from: request)
            let response = try securityController.finishPasskeyRegistration(using: payload, request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleBeginPasskeyAuthentication(request: HttpRequest) -> HttpResponse {
        do {
            let response = try securityController.beginPasskeyAuthentication(request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleFinishPasskeyAuthentication(request: HttpRequest) -> HttpResponse {
        do {
            let payload = try decodeRequest(WebDashboardFinishPasskeyAuthenticationRequest.self, from: request)
            let response = try securityController.finishPasskeyAuthentication(using: payload, request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleGitHubLink(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "admin") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let payload = try decodeRequest(WebDashboardGitHubLinkRequest.self, from: request)
            let token = payload.token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                return errorResponse(message: "Enter a GitHub token to link your account.", request: request)
            }
            let profile = try waitForAsync {
                try await GitHubAPI().authenticatedUser(token: token)
            }
            let response = try securityController.linkGitHubProfile(profile, token: token, request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleGitHubUnlink(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "admin") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let response = try securityController.unlinkGitHubProfile(request: request)
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleGitHubRepositories(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "admin") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let token = try securityController.githubTokenForCurrentUser(request: request)
            let repositories = try waitForAsync {
                try await GitHubAPI().listAuthenticatedRepositories(token: token)
            }
            return jsonResponse(for: WebDashboardGitHubRepositoriesResponse(ok: true, repositories: repositories), request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleGitHubCloneInspect(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "admin") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let payload = try decodeRequest(WebDashboardGitHubCloneRequest.self, from: request)
            let token = try securityController.githubTokenForCurrentUser(request: request)
            try cloneGitHubRepositoryForInspection(payload, token: token)
            let response = perform(
                .inspectRepository(
                    WebDashboardRepositoryInspectionRequest(
                        localCheckoutPath: payload.localCheckoutPath,
                        fallbackOwner: payload.owner,
                        fallbackRepo: payload.repo,
                        fallbackBranch: payload.branch
                    )
                )
            )
            securityController.recordAuditEvent(
                action: "repository.github.clone_inspected",
                detail: "\(payload.owner)/\(payload.repo)",
                request: request,
                username: securityController.currentUsername(request: request)
            )
            return jsonResponse(for: response, request: request)
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAPIRepositories(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "status") else {
            return unauthorizedJSONResponse(request: request)
        }
        return jsonResponse(for: currentSnapshot().repositories, request: request)
    }


    private enum DeveloperSignInAction { case start, startSetup, poll, cancel }

    private func developerSignIn(request: HttpRequest, action: DeveloperSignInAction) -> HttpResponse {
        do {
            guard request.body.count <= 4096 else {
                throw WebDashboardSecurityController.SecurityError.invalidInput("The sign-in request is too large.")
            }
            switch action {
            case .start:
                let preferredProjectID = queryValue("project", in: request).flatMap { $0.utf8.count <= 255 ? $0 : nil }
                return jsonResponse(for: try securityController.beginDeveloperSignIn(preferredProjectID: preferredProjectID), request: request)
            case .startSetup:
                let setup = try decodeRequest(DeveloperProjectSetup.self, from: request)
                guard Self.validSetup(setup) else {
                    throw WebDashboardSecurityController.SecurityError.invalidInput("Choose a GitHub checkout with a valid branch and Xcode scheme.")
                }
                return jsonResponse(for: try securityController.beginDeveloperSignIn(setup: setup), request: request)
            case .poll:
                let exchange = try decodeRequest(DeveloperSignInExchange.self, from: request)
                return jsonResponse(for: try securityController.completeDeveloperSignIn(exchange, request: request), request: request)
            case .cancel:
                let exchange = try decodeRequest(DeveloperSignInExchange.self, from: request)
                securityController.cancelDeveloperSignIn(exchange)
                return jsonResponse(for: WebDashboardMessageResponse(ok: true, message: "Sign-in canceled."), request: request)
            }
        } catch let error as WebDashboardSecurityController.SecurityError {
            return authErrorResponse(error, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private static func validSetup(_ setup: DeveloperProjectSetup) -> Bool {
        setup.owner.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"#, options: .regularExpression) != nil
            && setup.repository.range(of: #"^[A-Za-z0-9_.-]{1,100}$"#, options: .regularExpression) != nil
            && setup.repository != "." && setup.repository != ".."
            && !setup.branch.isEmpty && setup.branch.utf8.count <= 255
            && !setup.scheme.isEmpty && setup.scheme.utf8.count <= 255
            && ![setup.owner, setup.repository, setup.branch, setup.scheme].contains(where: {
                $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            })
    }

    private func developerSignInPage(request: HttpRequest) -> HttpResponse {
        guard let value = queryValue("id", in: request), let id = UUID(uuidString: value),
              securityController.isPendingDeveloperSignIn(id) else {
            return htmlResponse(
                securityController.developerSignInMessageHTML(title: "Sign-in request expired", detail: "Start a new sign-in from ShipHook Developer."),
                statusCode: 404, reason: "Not Found", request: request
            )
        }
        guard let username = securityController.developerBrowserUsername(request: request) else {
            return htmlResponse(
                securityController.loginPageHTML(passkeysAvailable: securityController.hasRegisteredPasskeys, developerSignInID: id),
                request: request
            )
        }
        if securityController.requiresPasswordChange(request: request) {
            return redirectResponse(to: DeveloperSignInLinks(id: id).passwordChange, request: request)
        }
        if let setup = securityController.developerProjectSetup(id) {
            let signing = currentSnapshot().global
            return htmlResponse(
                securityController.developerSetupApprovalHTML(id: id, username: username, setup: setup, signing: signing),
                request: request,
                extraHeaders: ["Referrer-Policy": "same-origin"]
            )
        }
        let projects = currentSnapshot().repositories
            .filter { $0.configuration.buildMode == .xcodeArchive }
            .map { (id: $0.id, name: $0.name, slug: $0.runtime.slug) }
        return htmlResponse(
            securityController.developerSignInApprovalHTML(id: id, username: username, projects: projects,
                                                          preferredProjectID: securityController.developerPreferredProjectID(id)),
            request: request,
            // A form navigation under no-referrer can send Origin: null.
            extraHeaders: ["Referrer-Policy": "same-origin"]
        )
    }

    private func approveDeveloperSignIn(request: HttpRequest) -> HttpResponse {
        do {
            guard request.body.count <= 4096, securityController.developerBrowserUsername(request: request) != nil else {
                throw WebDashboardSecurityController.SecurityError.unauthorized
            }
            let form = request.parseUrlencodedForm()
            guard let id = form.first(where: { $0.0 == "id" }).flatMap({ UUID(uuidString: $0.1) }) else {
                throw WebDashboardSecurityController.SecurityError.invalidInput("Start a new sign-in in ShipHook Developer.")
            }
            let publish = form.contains { $0.0 == "publish" && $0.1 == "yes" }
            let archive = form.contains { $0.0 == "archive" && $0.1 == "yes" }
            let workingCopy = form.contains { $0.0 == "workingCopy" && $0.1 == "yes" }
            if let setup = securityController.developerProjectSetup(id) {
                let username = try securityController.reserveDeveloperSetup(id, request: request)
                let identity = form.first(where: { $0.0 == "identity" })?.1
                let profile = form.first(where: { $0.0 == "profile" })?.1
                let sparkle = form.contains { $0.0 == "sparkle" && $0.1 == "yes" }
                Task { @MainActor [self] in
                    do {
                        var project = try await projectSetupHandler(setup, identity, profile, sparkle)
                        project.canPublish = publish
                        project.canImportArchive = archive
                        project.canRunWorkingCopy = workingCopy
                        securityController.finishDeveloperSetup(id, username: username, result: .success(project))
                    } catch {
                        securityController.finishDeveloperSetup(id, username: username, result: .failure(error))
                    }
                }
                return htmlResponse(
                    securityController.developerSignInMessageHTML(title: "Setting up ShipHook project", detail: "Return to ShipHook Developer. The build Mac will clone the branch and verify the Xcode scheme."),
                    request: request
                )
            }
            guard let repositoryID = form.first(where: { $0.0 == "project" })?.1, !repositoryID.isEmpty,
                  case let .project(project) = try performDeveloper(.project(repositoryID, canPublish: publish, canImportArchive: archive, canRunWorkingCopy: workingCopy)) else {
                throw WebDashboardSecurityController.SecurityError.invalidInput("Choose a project to continue.")
            }
            try securityController.approveDeveloperSignIn(id, project: project, request: request)
            return htmlResponse(
                securityController.developerSignInMessageHTML(title: "ShipHook Developer connected", detail: "Return to the Mac app to continue."),
                request: request
            )
        } catch {
            return htmlResponse(
                securityController.developerSignInMessageHTML(title: "Could not connect ShipHook Developer", detail: error.localizedDescription),
                statusCode: 400, reason: "Bad Request", request: request
            )
        }
    }

    private enum DeveloperRoute {
        case project, status, releases, releaseLog, check, list, submit, runWorkingCopy, stopWorkingCopy, log, download
        case beginArchive, archiveChunk, finishArchive, cancelArchive
    }

    private func performDeveloper(_ command: DeveloperServerCommand) throws -> DeveloperServerResponse {
        try DispatchQueue.main.sync {
            try MainActor.assumeIsolated { try developerHandler(command) }
        }
    }

    private func handleReleaseSource(_ request: HttpRequest) -> HttpResponse {
        guard let access = securityController.developerAccess(request: request), access.canPublish else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let source = try waitForAsync { try await self.releaseSourceHandler(access.repositoryID) }
            return jsonResponse(for: source, request: request)
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleDeveloperRequest(_ request: HttpRequest, route: DeveloperRoute) -> HttpResponse {
        guard let access = securityController.developerAccess(request: request) else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let command: DeveloperServerCommand
            switch route {
            case .project:
                command = .project(access.repositoryID, canPublish: access.canPublish, canImportArchive: access.canImportArchive,
                                   canRunWorkingCopy: access.canRunWorkingCopy)
            case .status:
                command = .status(access.repositoryID)
            case .releases:
                command = .releases(access.repositoryID)
            case .releaseLog:
                guard access.canPublish else { return unauthorizedJSONResponse(request: request) }
                command = .releaseLog(access.repositoryID)
            case .check:
                command = .check(access.repositoryID)
            case .list:
                command = .jobs(access.repositoryID, tokenID: access.tokenID)
            case .submit:
                guard request.body.count <= 8192 else { throw DeveloperJobError("The job request is too large.") }
                let input = try decodeRequest(DeveloperJobRequest.self, from: request)
                guard input.repositoryID == access.repositoryID, input.action != .workingCopy,
                      input.action.isPrivateBuild || access.canPublish else {
                    return unauthorizedJSONResponse(request: request)
                }
                command = .submit(input)
            case .runWorkingCopy:
                guard access.canRunWorkingCopy else { return unauthorizedJSONResponse(request: request) }
                guard request.body.count <= DeveloperWorkingCopyBuild.maximumPatchBytes * 4 / 3 + 1024 else {
                    throw DeveloperJobError("The working-copy patch exceeds 12 MiB.")
                }
                command = .runWorkingCopy(access.repositoryID, tokenID: access.tokenID, try decodeRequest(DeveloperWorkingCopyBuild.self, from: request))
            case .stopWorkingCopy:
                guard access.canRunWorkingCopy else { return unauthorizedJSONResponse(request: request) }
                guard let value = queryValue("id", in: request), let id = UUID(uuidString: value) else {
                    throw DeveloperJobError("A run ID is required.")
                }
                command = .stopWorkingCopy(access.repositoryID, tokenID: access.tokenID, id)
            case .log, .download:
                guard let value = queryValue("id", in: request), let id = UUID(uuidString: value) else {
                    throw DeveloperJobError("A build job ID is required.")
                }
                command = .file(access.repositoryID, tokenID: access.tokenID, id, route == .log ? .log : .download)
            case .beginArchive:
                guard access.canImportArchive else { return unauthorizedJSONResponse(request: request) }
                guard request.body.count <= 8192 else { throw DeveloperJobError("The archive request is too large.") }
                command = .beginArchive(access.repositoryID, access.tokenID, try decodeRequest(DeveloperArchiveUpload.self, from: request))
            case .archiveChunk, .finishArchive, .cancelArchive:
                guard access.canImportArchive else { return unauthorizedJSONResponse(request: request) }
                guard let value = queryValue("id", in: request), let id = UUID(uuidString: value) else {
                    throw DeveloperJobError("An archive upload ID is required.")
                }
                switch route {
                case .archiveChunk:
                    guard let value = queryValue("offset", in: request), let offset = Int(value),
                          offset >= 0, !request.body.isEmpty, request.body.count <= DeveloperArchiveUpload.chunkSize else {
                        throw DeveloperJobError("The archive chunk is invalid.")
                    }
                    command = .archiveChunk(access.repositoryID, access.tokenID, id, offset, Data(request.body))
                case .finishArchive: command = .finishArchive(access.repositoryID, access.tokenID, id)
                default: command = .cancelArchive(access.repositoryID, access.tokenID, id)
                }
            }
            switch try performDeveloper(command) {
            case var .project(project):
                project.signedInAs = access.username
                return jsonResponse(for: project, request: request)
            case let .status(status):
                if route == .check {
                    securityController.recordAuditEvent(action: "developer.check", detail: access.repositoryID, request: request, username: access.username)
                }
                return jsonResponse(for: status, request: request)
            case let .jobs(jobs): return jsonResponse(for: jobs, request: request)
            case let .releases(releases): return jsonResponse(for: releases, request: request)
            case let .releaseLog(log): return jsonResponse(for: log, request: request)
            case let .upload(id): return jsonResponse(for: id, request: request)
            case let .offset(offset): return jsonResponse(for: offset, request: request)
            case let .canceled(canceled): return jsonResponse(for: canceled, request: request)
            case let .job(job):
                securityController.recordAuditEvent(action: "developer.job.\(job.request.action.rawValue)", detail: "\(access.repositoryID) \(job.request.archiveName ?? job.request.commit) \(job.id)", request: request, username: access.username)
                return jsonResponse(for: job, request: request)
            case let .file(url, diagnostic):
                guard let handle = try? FileHandle(forReadingFrom: url),
                      let size = try? handle.seekToEnd() else { return .notFound }
                if route == .log {
                    defer { try? handle.close() }
                    try handle.seek(toOffset: size > 128_000 ? size - 128_000 : 0)
                    var data = try handle.read(upToCount: 128_000) ?? Data()
                    if size > 128_000, let diagnostic, !diagnostic.isEmpty {
                        data.insert(contentsOf: Data("Build error\n\(diagnostic)\n\nBuild log tail\n".utf8), at: 0)
                    }
                    return rawResponse(statusCode: 200, reason: "OK", body: data, contentType: "text/plain; charset=utf-8", request: request)
                }
                try handle.seek(toOffset: 0)
                var headers = securityHeaders(for: request)
                headers["Content-Type"] = "application/zip"
                headers["Content-Length"] = "\(size)"
                headers["Content-Disposition"] = "attachment; filename=ShipHook-Build.zip"
                return .raw(200, "OK", headers, { writer in
                    defer { try? handle.close() }
                    while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                        try writer.write(chunk)
                    }
                })
            }
        } catch {
            let data = (try? JSONEncoder.webDashboard.encode(WebDashboardErrorResponse(ok: false, error: error.localizedDescription))) ?? Data()
            return rawResponse(statusCode: 400, reason: "Bad Request", body: data, contentType: "application/json; charset=utf-8", request: request)
        }
    }

    private func handleAPIRepository(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "status") else {
            return unauthorizedJSONResponse(request: request)
        }
        guard let repositoryID = queryValue("id", in: request),
              let repository = currentSnapshot().repositories.first(where: { $0.id == repositoryID }) else {
            return errorResponse(message: "Repository not found.", request: request)
        }
        return jsonResponse(for: repository, request: request)
    }

    private func handleAPIStatus(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "status") else {
            return unauthorizedJSONResponse(request: request)
        }
        let snapshot = currentSnapshot()
        guard let repositoryID = queryValue("id", in: request) else {
            return jsonResponse(for: snapshot, request: request)
        }
        guard let repository = snapshot.repositories.first(where: { $0.id == repositoryID }) else {
            return errorResponse(message: "Repository not found.", request: request)
        }
        return jsonResponse(for: repository.runtime, request: request)
    }

    private func handleAPILog(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "files") else {
            return unauthorizedJSONResponse(request: request)
        }
        guard let repositoryID = queryValue("id", in: request) else {
            return errorResponse(message: "Missing repository id.", request: request)
        }
        let lineLimit = min(max(Int(queryValue("tail", in: request) ?? "200") ?? 200, 1), 2_000)
        guard let repository = currentSnapshot().repositories.first(where: { $0.id == repositoryID }),
              let logPath = repository.runtime.lastLogPath,
              !logPath.isEmpty else {
            return errorResponse(message: "No log is available for this repository yet.", request: request)
        }
        let logURL = URL(fileURLWithPath: (logPath as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: logURL.path),
              let content = try? String(contentsOf: logURL, encoding: .utf8) else {
            return errorResponse(message: "The latest log file could not be read.", request: request)
        }
        let tail = content.split(separator: "\n", omittingEmptySubsequences: false).suffix(lineLimit).map(String.init).joined(separator: "\n")
        return jsonResponse(
            for: WebDashboardAPILogTailResponse(ok: true, repositoryID: repositoryID, path: logURL.path, tail: tail),
            request: request
        )
    }

    private func handleAPICommand(request: HttpRequest, command: String) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: requiredScope(forAPICommand: command)) else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let payload = try decodeRequest(WebDashboardAPIRepositoryActionRequest.self, from: request)
            let repositoryID = payload.repositoryID
            let response: WebDashboardCommandResponse
            switch command {
            case "check", "build":
                if let repositoryID, !repositoryID.isEmpty {
                    response = perform(.pollRepository(repositoryID))
                } else {
                    response = perform(.pollAll)
                }
            case "pull":
                guard let repositoryID, !repositoryID.isEmpty else {
                    return errorResponse(message: "repositoryID is required for pull.", request: request)
                }
                response = perform(.pullRepository(repositoryID))
            case "reclone":
                guard let repositoryID, !repositoryID.isEmpty else {
                    return errorResponse(message: "repositoryID is required for reclone.", request: request)
                }
                response = perform(.recloneRepository(repositoryID))
            default:
                return errorResponse(message: "Unknown API command.", request: request)
            }
            securityController.recordAuditEvent(
                action: "api.repository.\(command)",
                detail: repositoryID,
                request: request,
                username: securityController.currentUsername(request: request)
            )
            return jsonResponse(
                for: WebDashboardAPIRepositoryActionResponse(
                    ok: response.ok,
                    message: response.message ?? response.error ?? "Command submitted.",
                    repositoryID: repositoryID,
                    snapshot: response.snapshot
                ),
                request: request
            )
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAPIFileList(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "files") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let (repository, relativePath, url) = try resolvedAPIFileURL(request: request)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return errorResponse(message: "Path is not a directory.", request: request)
            }
            let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .prefix(200)
                .map { entry -> WebDashboardAPIFileListResponse.Entry in
                    let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    let childRelative = relativePath.isEmpty ? entry.lastPathComponent : "\(relativePath)/\(entry.lastPathComponent)"
                    return WebDashboardAPIFileListResponse.Entry(
                        name: entry.lastPathComponent,
                        path: childRelative,
                        kind: values?.isDirectory == true ? "directory" : "file",
                        size: values?.fileSize.map(Int64.init)
                    )
                }
            return jsonResponse(
                for: WebDashboardAPIFileListResponse(ok: true, repositoryID: repository.id, path: relativePath, entries: Array(entries)),
                request: request
            )
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func handleAPIFileRead(request: HttpRequest) -> HttpResponse {
        guard securityController.isAuthorized(request: request, requiringScope: "files") else {
            return unauthorizedJSONResponse(request: request)
        }
        do {
            let (repository, relativePath, url) = try resolvedAPIFileURL(request: request)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                return errorResponse(message: "Path is not a file.", request: request)
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard size <= 256 * 1024 else {
                return errorResponse(message: "File is too large for API read. Limit is 256 KB.", request: request)
            }
            let data = try Data(contentsOf: url)
            guard let content = String(data: data, encoding: .utf8) else {
                return errorResponse(message: "Only UTF-8 text files can be read through this API.", request: request)
            }
            return jsonResponse(
                for: WebDashboardAPIFileReadResponse(ok: true, repositoryID: repository.id, path: relativePath, encoding: "utf-8", content: content, truncated: false, size: size),
                request: request
            )
        } catch {
            return errorResponse(message: error.localizedDescription, request: request)
        }
    }

    private func authErrorResponse(_ error: WebDashboardSecurityController.SecurityError, request: HttpRequest) -> HttpResponse {
        let response = WebDashboardAuthMessageResponse(ok: false, message: nil, error: error.userMessage, passkeysAvailable: securityController.hasRegisteredPasskeys)
        let encoder = JSONEncoder.webDashboard
        guard let data = try? encoder.encode(response) else {
            return .internalServerError
        }
        return rawResponse(
            statusCode: error.statusCode,
            reason: error.reasonPhrase,
            body: data,
            contentType: "application/json; charset=utf-8",
            request: request
        )
    }

    private func auditDescription(for command: WebDashboardCommand) -> (String, String?) {
        switch command {
        case .saveConfiguration:
            return ("dashboard.configuration.saved", nil)
        case .reloadConfiguration:
            return ("dashboard.configuration.reloaded", nil)
        case .addRepository:
            return ("dashboard.repository.blank_added", nil)
        case let .inspectRepository(request):
            return ("dashboard.repository.inspected", request.localCheckoutPath)
        case let .addRepositoryFromInspection(submission):
            return ("dashboard.repository.added_from_inspection", submission.localCheckoutPath)
        case let .removeRepository(repositoryID):
            return ("dashboard.repository.removed", repositoryID)
        case .pollAll:
            return ("dashboard.poll.all", nil)
        case let .pollRepository(repositoryID):
            return ("dashboard.poll.repository", repositoryID)
        case let .pullRepository(repositoryID):
            return ("dashboard.repository.pulled", repositoryID)
        case let .recloneRepository(repositoryID):
            return ("dashboard.repository.recloned", repositoryID)
        case let .setRepositoryEnabled(repositoryID, enabled):
            return (enabled ? "dashboard.repository.resumed" : "dashboard.repository.paused", repositoryID)
        case let .resetBuildState(repositoryID):
            return ("dashboard.build_state.reset", repositoryID)
        case let .refreshReleases(repositoryID):
            return ("dashboard.releases.refreshed", repositoryID)
        case let .rollbackRelease(repositoryID, tagName):
            return ("dashboard.release.rollback", "\(repositoryID) -> \(tagName)")
        case let .setLaunchAtLogin(enabled):
            return ("dashboard.launch_at_login.\(enabled ? "enabled" : "disabled")", nil)
        case .restartAgent:
            return ("dashboard.agent.restart_requested", nil)
        case .refreshSigningIdentities:
            return ("dashboard.signing_identities.refreshed", nil)
        case let .storeNotarizationProfile(profile):
            return ("dashboard.notarization_profile.stored", profile.profileName)
        }
    }

    private func requiredScope(forAPICommand command: String) -> String {
        switch command {
        case "check", "build":
            return "build"
        case "pull", "reclone":
            return "pull"
        default:
            return "admin"
        }
    }

    private func requiredScope(for command: WebDashboardCommand) -> String {
        switch command {
        case .pollAll, .pollRepository:
            return "build"
        case .pullRepository, .recloneRepository:
            return "pull"
        case .refreshReleases:
            return "status"
        default:
            return "admin"
        }
    }

    private func decodeRequest<T: Decodable>(_ type: T.Type, from request: HttpRequest) throws -> T {
        try JSONDecoder.webDashboard.decode(T.self, from: Data(request.body))
    }

    private func queryValue(_ name: String, in request: HttpRequest) -> String? {
        request.queryParams.first(where: { $0.0 == name })?.1
    }

    private func resolvedAPIFileURL(request: HttpRequest) throws -> (repository: WebDashboardSnapshot.Repository, relativePath: String, url: URL) {
        guard let repositoryID = queryValue("repositoryID", in: request) ?? queryValue("id", in: request) else {
            throw NSError(domain: "ShipHookAPI", code: 100, userInfo: [NSLocalizedDescriptionKey: "Missing repositoryID."])
        }
        let snapshot = currentSnapshot()
        guard let repository = snapshot.repositories.first(where: { $0.id == repositoryID }) else {
            throw NSError(domain: "ShipHookAPI", code: 101, userInfo: [NSLocalizedDescriptionKey: "Repository not found."])
        }

        let rawRelativePath = (queryValue("path", in: request) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawRelativePath.hasPrefix("/") else {
            throw NSError(domain: "ShipHookAPI", code: 102, userInfo: [NSLocalizedDescriptionKey: "Path must be relative to the repository checkout."])
        }
        let relativeComponents = rawRelativePath
            .split(separator: "/")
            .map(String.init)
        guard !relativeComponents.contains(".."),
              !relativeComponents.contains(".git"),
              !relativeComponents.contains(".shiphook") else {
            throw NSError(domain: "ShipHookAPI", code: 103, userInfo: [NSLocalizedDescriptionKey: "Path is not available through the API."])
        }

        let baseURL = URL(fileURLWithPath: (repository.configuration.localCheckoutPath as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        let targetURL = relativeComponents.reduce(baseURL) { $0.appendingPathComponent($1) }.standardizedFileURL.resolvingSymlinksInPath()
        guard targetURL.path == baseURL.path || targetURL.path.hasPrefix(baseURL.path + "/") else {
            throw NSError(domain: "ShipHookAPI", code: 104, userInfo: [NSLocalizedDescriptionKey: "Path escapes the repository checkout."])
        }
        return (repository, relativeComponents.joined(separator: "/"), targetURL)
    }

    private func decodeAuthSetupRequest(from request: HttpRequest) throws -> WebDashboardAuthSetupRequest {
        if isURLEncodedForm(request) {
            let form = Dictionary(uniqueKeysWithValues: request.parseUrlencodedForm())
            return WebDashboardAuthSetupRequest(
                username: form["username"] ?? "",
                password: form["password"] ?? "",
                publicBaseURL: emptyToNil(form["publicBaseURL"]),
                sessionDurationHours: Int(form["sessionDurationHours"] ?? "")
            )
        }
        return try decodeRequest(WebDashboardAuthSetupRequest.self, from: request)
    }

    private func decodePasswordLoginRequest(from request: HttpRequest) throws -> WebDashboardPasswordLoginRequest {
        if isURLEncodedForm(request) {
            let form = Dictionary(uniqueKeysWithValues: request.parseUrlencodedForm())
            return WebDashboardPasswordLoginRequest(
                username: form["username"] ?? "",
                password: form["password"] ?? ""
            )
        }
        return try decodeRequest(WebDashboardPasswordLoginRequest.self, from: request)
    }

    private func decodePasswordChangeRequest(from request: HttpRequest) throws -> WebDashboardPasswordChangeRequest {
        if isURLEncodedForm(request) {
            let form = Dictionary(uniqueKeysWithValues: request.parseUrlencodedForm())
            return WebDashboardPasswordChangeRequest(
                currentPassword: form["currentPassword"] ?? "",
                newPassword: form["newPassword"] ?? ""
            )
        }
        return try decodeRequest(WebDashboardPasswordChangeRequest.self, from: request)
    }

    private func decodeInviteAcceptanceRequest(from request: HttpRequest) throws -> WebDashboardInviteAcceptanceRequest {
        if isURLEncodedForm(request) {
            let form = Dictionary(uniqueKeysWithValues: request.parseUrlencodedForm())
            return WebDashboardInviteAcceptanceRequest(
                token: form["token"] ?? "",
                newPassword: form["newPassword"] ?? ""
            )
        }
        return try decodeRequest(WebDashboardInviteAcceptanceRequest.self, from: request)
    }

    private func isURLEncodedForm(_ request: HttpRequest) -> Bool {
        request.headers["content-type"]?.lowercased().contains("application/x-www-form-urlencoded") == true
    }

    private func emptyToNil(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func htmlResponse(
        _ html: String,
        statusCode: Int = 200,
        reason: String = "OK",
        request: HttpRequest,
        extraHeaders: [String: String] = [:]
    ) -> HttpResponse {
        rawResponse(
            statusCode: statusCode,
            reason: reason,
            body: Data(html.utf8),
            contentType: "text/html; charset=utf-8",
            request: request,
            extraHeaders: extraHeaders
        )
    }

    private func textResponse(
        _ text: String,
        statusCode: Int,
        reason: String,
        request: HttpRequest,
        contentType: String
    ) -> HttpResponse {
        rawResponse(
            statusCode: statusCode,
            reason: reason,
            body: Data(text.utf8),
            contentType: contentType,
            request: request
        )
    }

    private func redirectResponse(to location: String, request: HttpRequest) -> HttpResponse {
        var headers = securityHeaders(for: request)
        headers["Location"] = location
        if let cookie = securityController.pendingCookieHeader(for: request) {
            headers["Set-Cookie"] = cookie
        }
        return .raw(303, "See Other", headers, nil)
    }

    private func rawResponse(
        statusCode: Int,
        reason: String,
        body: Data,
        contentType: String,
        request: HttpRequest,
        extraHeaders: [String: String] = [:]
    ) -> HttpResponse {
        var headers = securityHeaders(for: request)
        headers["Content-Type"] = contentType
        headers["Content-Length"] = "\(body.count)"
        extraHeaders.forEach { headers[$0.key] = $0.value }
        if let cookie = securityController.pendingCookieHeader(for: request) {
            headers["Set-Cookie"] = cookie
        }
        return .raw(statusCode, reason, headers, { writer in
            try writer.write(body)
        })
    }

    private func securityHeaders(for request: HttpRequest) -> [String: String] {
        [
            "X-Robots-Tag": "noindex, nofollow, noarchive",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "X-Frame-Options": "DENY",
            "Cross-Origin-Resource-Policy": "same-origin",
            "Cross-Origin-Opener-Policy": "same-origin",
            "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=(), publickey-credentials-get=(self), publickey-credentials-create=(self)",
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'self'; img-src 'self' data: https:; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; connect-src 'self'; font-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none'"
        ]
    }

    private func brandGlyphResponse(named name: String, request: HttpRequest) -> HttpResponse {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "WebBrand"),
              let data = try? Data(contentsOf: url) else {
            return .notFound
        }
        return rawResponse(
            statusCode: 200,
            reason: "OK",
            body: data,
            contentType: "image/png",
            request: request
        )
    }

    private static let htmlTemplate = """
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>ShipHook Control Room</title>
  \(WebDashboardBrand.favicon)
  <style>
    \(WebDashboardBrand.css)
    :root {
      --content-inset: clamp(16px, 2.25vw, 32px);
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; height: 100%; overflow: hidden; }
    body { font: 14px/1.5 var(--font-body); color: var(--text); background: var(--bg); }
    button, input, textarea, select { font: inherit; }
    button, input, textarea, select { accent-color: var(--accent); }
    a { color: inherit; }
    [hidden] { display: none !important; }
    :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
    h1, h2, h3 { font-family: var(--font-display); }
    .shell {
      max-width: 1760px;
      height: 100dvh;
      margin-inline: auto;
    }
    .main-grid {
      display: grid;
      grid-template-columns: clamp(248px, 22vw, 306px) minmax(0, 1fr);
      grid-template-rows: minmax(0, 1fr);
      height: 100%;
    }
    main { min-width: 0; min-height: 0; }
    .workspace {
      display: grid;
      grid-template-rows: auto minmax(0, 1fr);
      height: 100%;
      min-height: 0;
      overflow: hidden;
    }
    .workspace-sticky { min-width: 0; background: var(--bg); }
    .pane-scroll {
      min-height: 0;
      overflow: auto;
      overscroll-behavior: contain;
      overflow-anchor: none;
      scrollbar-gutter: stable;
      padding: 6px var(--content-inset) 24px;
    }
    .tab-pane { min-width: 0; }
    .hero {
      display: flex;
      align-items: center;
      justify-content: space-between;
      flex-wrap: wrap;
      gap: 8px 18px;
      min-height: 56px;
      padding: 9px var(--content-inset);
      border-bottom: 1px solid var(--line);
    }
    .hero-header, .hero-brand, .hero-stats {
      display: flex;
      align-items: center;
      gap: 8px;
    }
    .hero-brand { flex: none; }
    .hero h1 {
      margin: 0;
      font: 700 24px/1 var(--font-display);
      letter-spacing: -.045em;
    }
    .hero-glyph, .developer-glyph { display: block; object-fit: contain; }
    .hero-glyph { width: 25px; height: 25px; }
    .developer-glyph { width: 19px; height: 19px; }
    .hero-stats { flex-wrap: wrap; margin-left: auto; gap: 5px; }
    .summary-pill {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      padding: 3px 7px;
      font: 11px/1.25 var(--font-mono);
      color: var(--text);
      white-space: nowrap;
    }
    .summary-pill .divider { color: var(--line-strong); }
    .summary-pill:not(button) + .summary-pill:not(button) { border-inline-start: 1px solid var(--line); }
    button.summary-pill {
      justify-content: center;
      min-width: 34px;
      min-height: 34px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--surface);
      cursor: pointer;
    }
    button.summary-pill:hover { background: var(--selected); border-color: var(--line-strong); }
    .summary-pill.danger { color: var(--danger); }
    button.summary-pill.danger {
      border-color: color-mix(in srgb, var(--danger) 32%, var(--line));
      background: color-mix(in srgb, var(--danger) 9%, var(--surface));
    }
    .account-pill { padding: 3px; }

    .stack {
      display: flex;
      flex-direction: column;
      min-height: 0;
      overflow: hidden;
      background: var(--sidebar);
      border-inline-end: 1px solid var(--line);
    }
    .stack-header, .stack-footer {
      flex: none;
      display: flex;
      align-items: center;
      padding: 9px 12px;
      min-height: 56px;
    }
    .stack-header { justify-content: space-between; gap: 8px; border-bottom: 1px solid var(--line); }
    .stack-header .title {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      font: 700 17px/1.1 var(--font-display);
      letter-spacing: -.03em;
    }
    .stack-header .title .icon { color: var(--muted); }
    .stack-actions { margin-left: auto; }
    .stack-footer { justify-content: center; border-top: 1px solid var(--line); }
    .repo-list {
      flex: 1 1 auto;
      min-height: 0;
      overflow: auto;
      overscroll-behavior: contain;
      scrollbar-gutter: stable;
    }
    .repo-list > .empty { margin: 10px; }
    .repo-card {
      display: block;
      width: 100%;
      min-width: 0;
      padding: 8px 11px 7px 9px;
      border: 0;
      border-block-end: 1px solid var(--line);
      border-inline-start: 3px solid transparent;
      background: transparent;
      color: var(--text);
      text-align: left;
      cursor: pointer;
    }
    .repo-card:hover { background: var(--hover); }
    .repo-card.active { background: var(--selected); border-inline-start-color: var(--accent); }
    .repo-card:focus-visible { outline-offset: -3px; }
    .repo-head { display: flex; align-items: center; gap: 8px; }
    .repo-copy { display: grid; gap: 1px; min-width: 0; }
    .repo-icon, .repo-subhead-icon {
      flex: none;
      width: 30px;
      height: 30px;
      object-fit: cover;
      border-radius: 7px;
      background: var(--selected);
      border: 1px solid var(--line);
    }
    .repo-name, .repo-meta, .repo-subhead-copy strong, .repo-subhead-copy .tiny {
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .repo-name { font: 700 14px/1.2 var(--font-display); }
    .repo-meta { color: var(--muted); font-size: 11px; line-height: 1.25; min-width: 0; }
    .repo-status-row { display: flex; align-items: center; gap: 6px; margin-top: 4px; }
    .repo-status-row .repo-meta { flex: 1 1 auto; }
    .repo-card .badge { max-width: 48%; min-width: 0; padding: 3px 5px; font-size: 10px; }
    .repo-status-row .badge span:last-child { min-width: 0; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .repo-card .badge.icon-only { justify-content: center; width: 21px; height: 21px; padding: 2px; }
    .repo-card .badge.icon-only span:last-child { display: none; }

    .repo-subhead {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px 14px;
      padding: 10px var(--content-inset) 6px;
      min-width: 0;
    }
    .repo-subhead-main { display: flex; align-items: center; gap: 9px; min-width: 0; }
    .repo-subhead-copy { display: grid; gap: 2px; min-width: 0; }
    .repo-subhead-copy strong { font: 700 19px/1.15 var(--font-display); letter-spacing: -.035em; }
    .repo-subhead-copy .tiny { line-height: 1.2; }
    .repo-subhead-icon { width: 33px; height: 33px; }
    .repo-subhead-actions { flex: none; display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 5px; }
    .topnav, .settings-tabs {
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      margin-inline: var(--content-inset);
      border-bottom: 1px solid var(--line);
    }
    .tab, .settings-tab {
      display: flex;
      align-items: center;
      justify-content: center;
      gap: 6px;
      padding: 7px 4px;
      min-height: 36px;
      border: 0;
      border-bottom: 2px solid transparent;
      background: transparent;
      color: var(--muted);
      cursor: pointer;
      font-weight: 650;
      font-size: 13px;
      line-height: 1.15;
      text-align: center;
    }
    .tab:hover, .settings-tab:hover { background: var(--hover); color: var(--text); }
    .tab.active, .settings-tab.active { border-bottom-color: var(--accent); color: var(--accent); }
    .tab:focus-visible, .settings-tab:focus-visible { outline-offset: -3px; }

    .section-title, .status-title, .inline-icon {
      display: flex;
      align-items: center;
      gap: 7px;
      color: var(--text);
    }
    .section-title .icon, .status-title .icon { color: var(--muted); }
    .section-title .developer-glyph { flex: none; }
    .status-title { font: 700 22px/1.1 var(--font-display); letter-spacing: -.035em; }
    .status-card-head { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
    .status-metadata {
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 8px 14px;
      margin-block: 12px 0;
    }
    .status-metadata > div { border-top: 1px solid var(--line); padding-top: 7px; min-width: 0; }
    .status-metadata dt { color: var(--muted); font-size: 12px; }
    .status-metadata dd { margin: 1px 0 0; font-weight: 650; overflow-wrap: anywhere; }
    .panel {
      min-width: 0;
      padding: 12px 0 15px;
    }
    .panel + .panel { border-top: 1px solid var(--line); }
    .panel p { margin: 6px 0 0; overflow-wrap: anywhere; }
    .panel h2, .editor-section h3, .settings-card h2, .settings-card h3 {
      margin: 0 0 9px;
      font: 700 19px/1.18 var(--font-display);
      letter-spacing: -.035em;
    }
    .panel-title, .section-header {
      display: flex;
      align-items: center;
      justify-content: space-between;
      flex-wrap: wrap;
      gap: 8px;
      margin-bottom: 8px;
    }
    .panel-title h2, .section-header h3 { margin: 0; }
    .grid, .field-grid, .summary-grid { display: grid; gap: 10px; }
    .grid.two, .field-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    .grid.three { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    .field-grid.single, .settings-pane-grid.single { grid-template-columns: 1fr; }
    .summary-grid { grid-template-columns: 1.1fr .9fr; }
    .editor { display: grid; gap: 14px; }
    .editor-section { padding: 12px 0 0; min-width: 0; border-top: 1px solid var(--line); }
    .editor-section:first-child { border-top: 0; padding-top: 0; }
    .card, .stage-list, .diagnosis-card, .github-profile-card {
      border: 1px solid var(--line);
      border-radius: var(--surface-radius);
      padding: 11px 12px;
      background: var(--surface);
      min-width: 0;
    }
    .card strong { font-size: 18px; }
    .progress { height: 6px; margin-top: 10px; border-radius: 4px; overflow: hidden; background: var(--hover); }
    .progress > span { display: block; height: 100%; background: linear-gradient(90deg, var(--accent), var(--accent-2)); }
    .stage-list, .diagnosis-list { display: grid; gap: 7px; margin-top: 9px; }
    .stage-item { display: grid; grid-template-columns: 18px minmax(0, 1fr); gap: 7px; color: var(--muted); font-size: 13px; }
    .stage-item.current { color: var(--text); font-weight: 700; }
    .diagnosis-card, .agent-unavailable {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr) auto;
      align-items: start;
      gap: 8px;
    }
    .diagnosis-card { border-color: color-mix(in srgb, var(--warning) 35%, var(--line)); }
    .diagnosis-card .icon { color: var(--warning); }
    .diagnosis-card strong { display: block; }
    .agent-unavailable { grid-template-columns: auto minmax(0, 1fr); }
    .agent-unavailable-icon { color: var(--danger); padding-top: 4px; }
    .agent-unavailable-icon .icon { width: 22px; height: 22px; }
    .danger-text { color: var(--danger); }

    .collection, .summary-list, .security-list, .audit-list { display: grid; }
    .item, .summary-row, .security-row, .audit-row {
      min-width: 0;
      padding: 9px 0;
      border-bottom: 1px solid var(--line);
      overflow-wrap: anywhere;
    }
    .item:first-child, .summary-row:first-child, .security-row:first-child, .audit-row:first-child { border-top: 1px solid var(--line); }
    .item h4 { margin: 0 0 2px; font-size: 14px; }
    .item p { margin: 5px 0 0; color: var(--muted); }
    .summary-row { display: grid; gap: 2px; }
    .summary-row-label { color: var(--muted); font-size: 11px; font-weight: 650; }
    .summary-row-value { overflow-wrap: anywhere; }
    .log-panel {
      min-height: 160px;
      max-height: 260px;
      overflow: auto;
      white-space: pre-wrap;
      overflow-wrap: anywhere;
      padding: 10px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--well);
      font: 12px/1.45 var(--font-mono);
    }

    .row, .toolbar, .badges, .metrics, .link-row, .avatar-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: 6px;
    }
    .toolbar { margin-top: 10px; }
    .badges, .link-row { margin-top: 7px; }
    .icon { width: 15px; height: 15px; flex: none; display: inline-block; vertical-align: middle; }
    .icon svg {
      display: block;
      width: 100%;
      height: 100%;
      stroke: currentColor;
      fill: none;
      stroke-width: 1.8;
      stroke-linecap: round;
      stroke-linejoin: round;
    }
    .badge {
      display: inline-flex;
      align-items: center;
      gap: 4px;
      padding: 4px 6px;
      border: 1px solid var(--line);
      border-radius: 4px;
      background: var(--well);
      color: var(--muted);
      font: 11px/1.2 var(--font-mono);
    }
    .badge .icon { width: 12px; height: 12px; }
    .badge.success { color: var(--success); }
    .badge.warning { color: var(--warning); }
    .badge.danger { color: var(--danger); }
    .badge.live { color: var(--accent-2); }
    .badge input { margin: 0; }
    .button, .mobile-sidebar-toggle {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      gap: 6px;
      min-height: 34px;
      padding: 6px 9px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--surface);
      color: var(--text);
      text-decoration: none;
      white-space: nowrap;
      cursor: pointer;
      font-size: 13px;
      font-weight: 650;
      line-height: 1.2;
      transition: background-color 130ms ease, border-color 130ms ease;
    }
    .button:hover, .mobile-sidebar-toggle:hover { background: var(--hover); border-color: var(--line-strong); }
    .button.primary { color: var(--action-ink); background: var(--action); border-color: var(--action); }
    .button.primary:hover { background: var(--action-hover); border-color: var(--action-hover); }
    .button.secondary { color: var(--accent); background: var(--selected); }
    .button.secondary:hover { border-color: var(--accent); }
    .button.warn { color: var(--danger); border-color: color-mix(in srgb, var(--danger) 38%, var(--line)); }
    :is(button, input, textarea, select):disabled { opacity: .58; cursor: default; }
    .section-toggle { min-height: 30px; }
    .avatar { width: 22px; height: 22px; border-radius: 50%; overflow: hidden; background: var(--hover); flex: none; }
    .avatar.large { width: 40px; height: 40px; }
    .avatar.mini { width: 23px; height: 23px; }
    .avatar img { width: 100%; height: 100%; display: block; object-fit: cover; }
    .avatar-row a { text-decoration: none; }
    .github-profile-card { display: flex; align-items: center; gap: 8px; margin-top: 8px; }
    .github-repo-list { display: grid; gap: 4px; margin-top: 8px; max-height: 280px; overflow: auto; }
    .github-repo-option {
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 7px;
      width: 100%;
      padding: 8px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--surface);
      color: var(--text);
      cursor: pointer;
      text-align: left;
    }
    .github-repo-option:hover, .github-repo-option.active { border-color: var(--accent); background: var(--selected); }

    label.field:not(.toggle) { display: grid; align-content: start; gap: 4px; min-width: 0; color: var(--muted); font-size: 12px; font-weight: 650; }
    input[type="text"], input[type="number"], input[type="password"], textarea, select {
      width: 100%;
      min-height: 36px;
      padding: 7px 9px;
      border: 1px solid var(--line-strong);
      border-radius: var(--control-radius);
      background: var(--surface);
      color: var(--text);
      font-weight: 400;
    }
    textarea { min-height: 96px; resize: vertical; font: 12px/1.45 var(--font-mono); }
    .toggle {
      display: flex;
      align-items: center;
      gap: 7px;
      padding: 6px 8px;
      min-height: 36px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--surface);
      color: var(--text);
      font-size: 13px;
    }
    .toggle input { width: 16px; height: 16px; flex: none; }

    .floating-save { position: fixed; right: 20px; bottom: 18px; z-index: 25; }
    .toast-region {
      position: fixed;
      top: 12px;
      right: 12px;
      z-index: 26;
      display: grid;
      gap: 6px;
      width: min(360px, calc(100vw - 24px));
      pointer-events: none;
    }
    .toast {
      padding: 9px 11px;
      border: 1px solid var(--line-strong);
      border-radius: var(--surface-radius);
      background: var(--surface);
      box-shadow: var(--overlay-shadow);
      font-weight: 650;
      pointer-events: auto;
    }
    .toast.ok { color: var(--success); }
    .toast.error { color: var(--danger); }
    .modal-backdrop {
      position: fixed;
      inset: 0;
      z-index: 45;
      display: grid;
      place-items: center;
      padding: 16px;
      background: var(--scrim);
    }
    .modal-card {
      display: flex;
      flex-direction: column;
      width: min(920px, 100%);
      max-height: calc(100dvh - 32px);
      min-height: 0;
      overflow: hidden;
      border-radius: var(--surface-radius);
      border: 1px solid var(--line-strong);
      background: var(--bg);
      box-shadow: var(--overlay-shadow);
    }
    .modal-card.settings-modal { width: min(1110px, 100%); }
    .modal-title { flex: none; display: flex; align-items: center; justify-content: space-between; gap: 8px; padding: 12px 16px; }
    .modal-title h2 { margin: 0; font: 700 24px/1.15 var(--font-display); letter-spacing: -.04em; }
    .modal-content { min-height: 0; overflow: auto; overscroll-behavior: contain; scrollbar-gutter: stable; padding: 0 16px 16px; }
    .release-guide {
      position: fixed;
      inset: 0;
      width: min(540px, calc(100% - 24px));
      max-height: calc(100dvh - 24px);
      margin: auto;
      padding: 0;
      color: var(--text);
    }
    .release-guide:not([open]) { display: none; }
    .release-guide::backdrop { background: var(--scrim); }
    .release-guide-title { display: flex; align-items: center; gap: 8px; }
    .release-guide-logo { display: block; width: 26px; height: 26px; object-fit: contain; }
    .release-guide p { margin: 0; color: var(--muted); }
    .release-guide ul { list-style: none; padding: 0; margin: 10px 0 0; }
    .release-guide li {
      display: grid;
      grid-template-columns: 40px minmax(0, 1fr);
      align-items: start;
      gap: 10px;
      border-top: 1px solid var(--line);
      padding: 8px 0;
    }
    .release-guide-icons { display: flex; align-items: center; gap: 4px; color: var(--accent); padding-top: 3px; }
    .release-guide-icons .icon { width: 16px; height: 16px; }
    .release-guide-footer { flex: none; display: flex; justify-content: flex-end; padding: 9px 16px; border-top: 1px solid var(--line); }
    .settings-tabs {
      flex: none;
      grid-template-columns: repeat(5, minmax(92px, 1fr));
      overflow-x: auto;
      margin: 0 16px 10px;
    }
    .settings-pane-grid { display: grid; grid-template-columns: minmax(0, 1.15fr) minmax(280px, .85fr); gap: 12px; align-items: start; }
    .settings-stack { display: grid; gap: 12px; min-width: 0; }
    .settings-card { padding: 10px 0 3px; min-width: 0; border-top: 1px solid var(--line); }
    .settings-card:first-child { border-top: 0; }
    .settings-note { margin-top: 8px; color: var(--muted); font-size: 12px; }
    .security-row { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 8px; }
    .security-row.compact { align-items: flex-start; }
    .security-row-main, .audit-copy { display: grid; gap: 3px; min-width: 0; }
    .security-row-main strong, .audit-line strong { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .security-row-actions { display: flex; flex-wrap: wrap; gap: 5px; justify-content: flex-end; }
    .audit-card { max-height: min(680px, calc(100dvh - 190px)); overflow: auto; }
    .audit-row { display: grid; grid-template-columns: 20px minmax(0, 1fr); gap: 7px; }
    .audit-icon { display: inline-grid; place-items: center; width: 20px; height: 20px; color: var(--muted); }
    .audit-line { display: flex; align-items: baseline; justify-content: space-between; gap: 6px; min-width: 0; }
    .invite-card {
      display: grid;
      gap: 4px;
      margin-top: 9px;
      padding: 8px 10px;
      border: 1px solid var(--line);
      border-radius: var(--control-radius);
      background: var(--selected);
      overflow-wrap: anywhere;
    }
    .invite-card a, .link-row a { color: var(--accent-2); text-underline-offset: 3px; }
    .dim { opacity: .68; }
    .empty { padding: 15px 10px; text-align: center; color: var(--muted); border: 1px dashed var(--line-strong); border-radius: var(--control-radius); }
    .muted, .tiny { color: var(--muted); }
    .tiny { font-size: 12px; }
    .mono { font-family: var(--font-mono); overflow-wrap: anywhere; }

    .mobile-sidebar-toggle, .mobile-sidebar-overlay { display: none; }
    @media (max-width: 1040px) {
      .main-grid { grid-template-columns: minmax(0, 1fr); }
      .settings-pane-grid { grid-template-columns: 1fr; }
      .stack {
        position: fixed;
        z-index: 40;
        top: 0;
        bottom: 0;
        left: 0;
        width: min(320px, calc(100vw - 45px));
        transform: translateX(-100%);
        visibility: hidden;
        transition: transform 150ms ease, visibility 150ms;
        box-shadow: var(--overlay-shadow);
      }
      body.sidebar-open .stack { visibility: visible; transform: translateX(0); }
      .mobile-sidebar-overlay { position: fixed; z-index: 35; inset: 0; background: var(--scrim); }
      body.sidebar-open .mobile-sidebar-overlay { display: block; }
      .mobile-sidebar-toggle { display: inline-flex; }
    }
    @media (max-width: 620px) {
      :root { --content-inset: 12px; }
      .hero { padding-block: 7px; }
      .hero-header { flex: 1 1 auto; }
      .hero h1 { font-size: 21px; }
      .hero-stats { gap: 4px; margin-left: 0; }
      .hero-stats .summary-pill { padding-inline: 5px; }
      .repo-subhead { flex-wrap: wrap; gap: 7px; }
      .repo-subhead-main { flex: 1 1 140px; }
      .repo-subhead-actions { margin-left: auto; }
      .tab, .settings-tab { font-size: 12px; min-height: 39px; }
      .topnav .icon { display: none; }
      .tab { gap: 4px; }
      .grid.two, .grid.three, .field-grid, .summary-grid { grid-template-columns: 1fr; }
      .status-metadata { gap: 6px; }
      .modal-backdrop { padding: 8px; }
      .modal-card { max-height: calc(100dvh - 16px); }
      .settings-tabs { grid-template-columns: repeat(5, minmax(62px, 1fr)); margin-inline: 10px; }
      .settings-tab { flex-direction: column; gap: 3px; padding-inline: 2px; font-size: 11px; }
      .settings-tab .icon { width: 13px; height: 13px; }
      .modal-title, .modal-content { padding-inline: 10px; }
      .modal-title h2 { font-size: 21px; }
      .diagnosis-card { grid-template-columns: auto minmax(0, 1fr); }
      .diagnosis-card .button { grid-column: 2; justify-self: start; }
    }
    @media (max-height: 500px) {
      .hero { min-height: 0; padding-block: 4px; }
      .repo-subhead { padding-block: 5px; }
      .hero .summary-pill:not(button):not(.danger), .repo-subhead-copy .tiny { display: none; }
    }
    @media (prefers-reduced-motion: reduce) {
      *, *::before, *::after { transition-duration: 0s !important; }
    }
  </style>
</head>
<body>
  <div class="mobile-sidebar-overlay" data-action="close-sidebar"></div>
  <div class="shell">
    <section class="main-grid">
      <aside class="stack" id="repo-sidebar">
        <div class="stack-header">
          <div class="title"><span class="icon"><svg viewBox="0 0 24 24"><path d="M4 6.5A2.5 2.5 0 0 1 6.5 4H20v16H6.5A2.5 2.5 0 0 0 4 22z"/><path d="M8 8h8"/><path d="M8 12h8"/></svg></span><span>Repositories</span></div>
          <div class="stack-actions">
            <button class="button secondary" data-action="poll-all"><span class="icon"><svg viewBox="0 0 24 24"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 3v6h-6"/></svg></span><span>Check All</span></button>
          </div>
        </div>
        <div id="repo-list" class="repo-list"></div>
        <div class="stack-footer">
          <button class="button primary" data-action="open-add-repo"><span class="icon"><svg viewBox="0 0 24 24"><path d="M12 5v14"/><path d="M5 12h14"/></svg></span><span>Add Repository</span></button>
        </div>
      </aside>

      <main>
        <div class="workspace">
          <div class="workspace-sticky">
            <section class="masthead">
              <div class="hero">
                <div class="hero-header">
                  <button class="mobile-sidebar-toggle" type="button" data-action="open-sidebar" aria-controls="repo-sidebar" aria-expanded="false"><span class="icon"><svg viewBox="0 0 24 24"><path d="M4 6.5A2.5 2.5 0 0 1 6.5 4H20v16H6.5A2.5 2.5 0 0 0 4 22z"/><path d="M8 8h8"/><path d="M8 12h8"/></svg></span><span>Repositories</span></button>
                  <div class="hero-brand">
                    \(WebDashboardBrand.glyph(cssClass: "hero-glyph"))
                    <h1>ShipHook</h1>
                  </div>
                </div>
                <div id="overview-stats" class="hero-stats"></div>
              </div>
            </section>
            <div id="repo-subhead" class="repo-subhead"></div>
            <nav class="topnav" id="top-nav" aria-label="Repository views"></nav>
          </div>
          <div class="pane-scroll">
            <section class="tab-pane" id="pane-status"></section>
            <section class="tab-pane" id="pane-builds"></section>
            <section class="tab-pane" id="pane-configuration"></section>
          </div>
        </div>
      </main>
    </section>
  </div>
  <div id="toast-root" class="toast-region"></div>
  <div id="floating-save-root"></div>
  <div id="modal-root"></div>
  <dialog class="modal-card release-guide" id="release-guide" data-version="2.0" aria-labelledby="release-guide-title" aria-describedby="release-guide-intro">
    <div class="modal-title">
      <div class="release-guide-title">
        \(WebDashboardBrand.glyph(cssClass: "release-guide-logo"))
        <h2 id="release-guide-title">What’s new in ShipHook&nbsp;2.0</h2>
      </div>
      <form method="dialog">
        <button class="button" type="submit" aria-label="Close what’s new" data-guide-icon="close"></button>
      </form>
    </div>
    <div class="modal-content">
      <p id="release-guide-intro">The dashboard uses the website’s typography, flatter rows, and tighter spacing.</p>
      <ul>
        <li>
          <span class="release-guide-icons" aria-hidden="true" data-guide-icon="repos"></span>
          <div><strong>Repositories</strong><p>Pick a project in the sidebar. On small screens, tap Repositories in the header.</p></div>
        </li>
        <li>
          <span class="release-guide-icons" aria-hidden="true"><span data-guide-icon="activity"></span><span data-guide-icon="history"></span></span>
          <div><strong>Repository tabs</strong><p>Status, Builds &amp; Releases, and Configuration stay visible as you scroll.</p></div>
        </li>
        <li>
          <span class="release-guide-icons" aria-hidden="true"><span data-guide-icon="user"></span><span data-guide-icon="gear"></span></span>
          <div><strong>Account and Settings</strong><p>The account icon manages access. The gear opens server settings.</p></div>
        </li>
        <li>
          <span class="release-guide-icons" aria-hidden="true">\(WebDashboardBrand.glyph(cssClass: "developer-glyph", developer: true))</span>
          <div><strong>ShipHook Developer</strong><p>The dashed hook marks Developer access under Account &amp; Security.</p></div>
        </li>
      </ul>
    </div>
    <form class="release-guide-footer" method="dialog">
      <button class="button primary" type="submit" autofocus>Got it</button>
    </form>
  </dialog>

  <script>
    const releaseGuide = document.getElementById('release-guide');
    const releaseGuideKey = `shiphook.web-guide.${releaseGuide.dataset.version}`;
    const releaseGuideStores = ['localStorage', 'sessionStorage'];
    let releaseGuideChecked = false;

    releaseGuide.addEventListener('close', () => document.querySelector('#top-nav .active')?.focus());

    const state = {
      snapshot: null,
      draftConfig: null,
      selectedRepoId: null,
      activePane: 'status',
      configSections: {
        repoSetup: false,
        buildAutomation: false,
        sparkle: false,
        webhooks: false,
        advanced: false
      },
      addRepoWizardOpen: false,
      settingsModalOpen: false,
      settingsPane: 'general',
      securityState: null,
      securityLoading: false,
      securityStatus: '',
      securityInviteLink: null,
      securityCreatedToken: '',
      explorerModal: null,
      mobileSidebarOpen: false,
      addRepoInspectionPreview: null,
      githubRepos: [],
      githubReposLoading: false,
      githubReposError: '',
      selectedGitHubRepoId: null,
      toasts: [],
      toastTimerId: null,
      agentUnavailable: false,
      agentUnavailableMessage: '',
      hardRestarting: false,
      saving: false,
      refreshTimerId: null,
      refreshInFlight: false,
      localConfigDirty: false
    };

    const globalDefaults = {
      pollIntervalSeconds: 300,
      githubToken: '',
      githubTokenEnvVar: 'GITHUB_TOKEN',
      generatedDataRetentionCount: 3,
      autoPauseFailureCount: 3,
      webDashboardEnabled: false,
      webDashboardPort: 8787
    };

    const repositoryDefaults = {
      id: '',
      name: 'New Repository',
      isEnabled: true,
      releaseMode: 'automated',
      owner: '',
      repo: '',
      branch: 'main',
      localCheckoutPath: '',
      workingDirectory: '',
      buildOnFirstSeen: false,
      buildMode: 'xcodeArchive',
      xcode: {
        projectPath: '',
        workspacePath: '',
        scheme: '',
        appName: '',
        configuration: 'Release',
        archivePath: '',
        artifactPath: ''
      },
      shell: {
        command: '',
        artifactPath: ''
      },
      publishCommand: '',
      releaseNotesPath: '',
      preferExistingReleaseNotesFile: false,
      githubTokenEnvVar: '',
      environment: {},
      versionStrategy: 'shortSHATimestamp',
      sparkle: {
        appcastURL: '',
        autoIncrementBuild: false,
        skipIfVersionIsNotNewer: true,
        deltaUpdatesEnabled: false,
        betaIconPath: ''
      },
      notifications: {
        discordWebhookURL: '',
        postOnSuccess: false,
        postOnFailure: false
      },
      signing: {
        developmentTeam: '',
        codeSignIdentity: '',
        codeSignStyle: 'automatic',
        notarizationProfile: ''
      }
    };

    const notarizationDraft = {
      profileName: '',
      appleID: '',
      teamID: '',
      appSpecificPassword: ''
    };

    const addRepoDraft = {
      localCheckoutPath: '',
      fallbackOwner: '',
      fallbackRepo: '',
      fallbackBranch: 'main',
      selectedScheme: '',
      bundleIdentifierOverride: '',
      githubCloneURL: ''
    };

    const securityDraft = {
      currentPassword: '',
      newPassword: '',
      inviteUsername: '',
      githubToken: '',
      apiTokenName: 'automation',
      apiTokenScopes: ['status', 'files', 'build'],
      apiTokenExpiresInDays: '',
      developerTokenName: '',
      developerRepositoryID: '',
      developerCanPublish: false,
      developerCanImportArchive: false
    };

    async function fetchWithTimeout(url, options = {}, timeoutMs = 6000) {
      const controller = new AbortController();
      const timer = window.setTimeout(() => controller.abort(), timeoutMs);
      try {
        return await fetch(url, { ...options, signal: controller.signal });
      } finally {
        window.clearTimeout(timer);
      }
    }

    async function fetchState({ preserveDraft = true, clearStatus = true } = {}) {
      const response = await fetchWithTimeout('/api/state');
      if (response.status === 401) {
        window.location.href = '/';
        return;
      }
      if (!response.ok) {
        throw new Error(`Could not fetch agent data (${response.status}).`);
      }
      const snapshot = await response.json();
      state.agentUnavailable = false;
      state.agentUnavailableMessage = '';
      state.hardRestarting = false;
      applySnapshot(snapshot, { preserveDraft });
      if (clearStatus) {
        setStatus(null);
      }
    }

    async function fetchSecurityState() {
      state.securityLoading = true;
      try {
        const response = await fetch('/api/auth/security-state');
        if (response.status === 401) {
          window.location.href = '/';
          return;
        }
        const payload = await response.json();
        if (!response.ok || payload.ok === false) {
          throw new Error(payload.error || 'Could not load account security.');
        }
        state.securityState = payload;
      } finally {
        state.securityLoading = false;
      }
    }

    function applySnapshot(snapshot, { preserveDraft = true } = {}) {
      const shouldPreserveDraft = preserveDraft && (state.localConfigDirty || !!state.snapshot?.global?.hasUnsavedChanges) && !!state.draftConfig;
      state.snapshot = snapshot;
      if (!shouldPreserveDraft) {
        state.draftConfig = makeDraftConfig(snapshot);
      }
      if (!state.selectedRepoId || !state.draftConfig.repositories.some(repo => repo.id === state.selectedRepoId)) {
        state.selectedRepoId = state.draftConfig.repositories[0]?.id ?? null;
      }
      render();
    }

    function makeDraftConfig(snapshot) {
      return {
        pollIntervalSeconds: snapshot.global.pollIntervalSeconds ?? globalDefaults.pollIntervalSeconds,
        githubToken: snapshot.global.githubToken ?? '',
        githubTokenEnvVar: snapshot.global.githubTokenEnvVar ?? globalDefaults.githubTokenEnvVar,
        generatedDataRetentionCount: snapshot.global.generatedDataRetentionCount ?? globalDefaults.generatedDataRetentionCount,
        autoPauseFailureCount: snapshot.global.autoPauseFailureCount ?? globalDefaults.autoPauseFailureCount,
        webDashboardEnabled: !!snapshot.global.webDashboardEnabled,
        webDashboardPort: snapshot.global.webDashboardPort ?? globalDefaults.webDashboardPort,
        repositories: snapshot.repositories.map(repo => normalizeRepository(repo.configuration))
      };
    }

    function normalizeRepository(repository) {
      const merged = structuredClone(repositoryDefaults);
      const next = { ...merged, ...repository };
      next.releaseMode = repository.releaseMode || 'automated';
      next.workingDirectory = repository.workingDirectory ?? '';
      next.releaseNotesPath = repository.releaseNotesPath ?? '';
      next.githubTokenEnvVar = repository.githubTokenEnvVar ?? '';
      next.xcode = { ...merged.xcode, ...(repository.xcode ?? {}) };
      next.shell = { ...merged.shell, ...(repository.shell ?? {}) };
      next.sparkle = { ...merged.sparkle, ...(repository.sparkle ?? {}) };
      next.notifications = { ...merged.notifications, ...(repository.notifications ?? {}) };
      next.signing = { ...merged.signing, ...(repository.signing ?? {}) };
      next.environment = repository.environment ?? {};
      return next;
    }

    function markConfigurationDirty() {
      state.localConfigDirty = true;
    }

    function clearConfigurationDirty() {
      state.localConfigDirty = false;
    }

    async function runCommand(payload, successMessage) {
      const response = await fetchWithTimeout('/api/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      });
      if (response.status === 401) {
        window.location.href = '/';
        return;
      }
      const data = await response.json();
      if (!response.ok || data.ok === false) {
        throw new Error(data.error || 'Request failed.');
      }
      if (payload.type === 'saveConfiguration' || payload.type === 'reloadConfiguration') {
        clearConfigurationDirty();
      }
      if (data.snapshot) {
        applySnapshot(data.snapshot, { preserveDraft: payload.type !== 'saveConfiguration' && payload.type !== 'reloadConfiguration' });
      }
      state.addRepoInspectionPreview = data.inspectionPreview || null;
      setStatus({ kind: 'ok', message: data.message || successMessage || 'Done.' });
      return data;
    }

    function markAgentUnavailable(error) {
      state.agentUnavailable = true;
      state.agentUnavailableMessage = error?.name === 'AbortError'
        ? 'ShipHook did not respond to the dashboard data request in time. The web server is alive, but the main agent may be hung.'
        : (error?.message || String(error) || 'ShipHook could not provide dashboard data.');
      render();
    }

    async function hardRestartAgent() {
      state.hardRestarting = true;
      setStatus({ kind: 'info', message: 'Requesting hard restart. The dashboard may disconnect briefly.' });
      render();
      try {
        const response = await fetchWithTimeout('/api/agent/hard-restart', { method: 'POST' }, 2500);
        if (response.status === 401) {
          window.location.href = '/';
          return;
        }
      } catch {
        // A disconnect is expected if the agent exits before the response completes.
      }
      window.setTimeout(() => runAutoRefresh().catch(() => {}), 3000);
    }

    function refreshIntervalMillis() {
      const snapshot = state.snapshot;
      if (!snapshot) return 2000;
      const busy = snapshot.repositories.some(repo => ['building', 'polling'].includes(repo.runtime.activity));
      return busy ? 1500 : 4000;
    }

    function scheduleAutoRefresh() {
      if (state.refreshTimerId) {
        window.clearTimeout(state.refreshTimerId);
        state.refreshTimerId = null;
      }
      state.refreshTimerId = window.setTimeout(runAutoRefresh, refreshIntervalMillis());
    }

    async function runAutoRefresh() {
      if (document.hidden || state.refreshInFlight) {
        scheduleAutoRefresh();
        return;
      }
      state.refreshInFlight = true;
      try {
        await fetchState({ preserveDraft: true, clearStatus: false });
      } catch (error) {
        markAgentUnavailable(error);
      } finally {
        state.refreshInFlight = false;
        scheduleAutoRefresh();
      }
    }

    function setStatus(status) {
      if (!status) {
        state.toasts = [];
        scheduleToastDismiss();
        renderStatus();
        return;
      }

      const toast = {
        id: `toast-${Date.now()}-${Math.random().toString(16).slice(2)}`,
        kind: status.kind,
        message: status.message,
        hovered: false
      };
      state.toasts = [...state.toasts, toast].slice(-3);
      scheduleToastDismiss();
      renderStatus();
    }

    function render() {
      document.body.classList.toggle('sidebar-open', !!state.mobileSidebarOpen);
      document.querySelector('.mobile-sidebar-toggle').setAttribute('aria-expanded', String(!!state.mobileSidebarOpen));
      if (state.agentUnavailable && !state.snapshot) {
        renderUnavailableLayout();
        wireActionButtons();
        return;
      }
      renderStatus();
      renderOverview();
      renderRepoList();
      renderRepoSubhead();
      renderTopNav();
      renderStatusPane();
      renderBuildsPane();
      renderConfigurationPane();
      renderFloatingSave();
      renderModal();
      wireActionButtons();
      showReleaseGuideIfNeeded();
    }

    function showReleaseGuideIfNeeded() {
      if (releaseGuideChecked || !state.snapshot || state.agentUnavailable ||
          state.settingsModalOpen || state.addRepoWizardOpen || state.explorerModal) return;
      releaseGuideChecked = true;
      if (typeof releaseGuide.showModal !== 'function') return;
      for (const store of releaseGuideStores) {
        try {
          if (window[store].getItem(releaseGuideKey) === 'seen') return;
        } catch {} // Storage can be disabled for this browser context.
      }
      for (const marker of releaseGuide.querySelectorAll('[data-guide-icon]')) {
        marker.innerHTML = icon(marker.dataset.guideIcon);
      }
      releaseGuide.showModal();
      for (const store of releaseGuideStores) {
        try {
          window[store].setItem(releaseGuideKey, 'seen');
          break;
        } catch {} // Use the next store when available.
      }
    }

    function renderUnavailableLayout() {
      renderStatus();
      renderOverview();
      renderRepoList();
      renderRepoSubhead();
      renderTopNav();
      renderAgentUnavailablePane();
      renderFloatingSave();
      renderModal();
    }

    function resetWorkspaceScroll() {
      const workspace = document.querySelector('.pane-scroll');
      if (!workspace) return;
      workspace.scrollTop = 0;
      window.requestAnimationFrame(() => {
        workspace.scrollTop = 0;
      });
    }

    function openSettingsModal(pane = null) {
      state.settingsModalOpen = true;
      state.settingsPane = pane || state.settingsPane || 'general';
      state.addRepoWizardOpen = false;
      state.explorerModal = null;
      render();
      if (state.settingsPane === 'account' && !state.securityState && !state.securityLoading) {
        fetchSecurityState()
          .then(renderModal)
          .catch(error => {
            state.securityStatus = error.message || String(error);
            renderModal();
          });
      }
    }

    function openExplorerModal(kind) {
      state.explorerModal = kind;
      state.settingsModalOpen = false;
      state.addRepoWizardOpen = false;
      render();
    }

    function wireActionButtons() {
      const settingsButton = document.querySelector('[data-action="open-settings"]');
      if (settingsButton) {
        settingsButton.onclick = event => {
          event.preventDefault();
          openSettingsModal();
        };
      }

      const securityButton = document.querySelector('[data-action="open-security"]');
      if (securityButton) {
        securityButton.onclick = event => {
          event.preventDefault();
          openSettingsModal('account');
        };
      }

      document.querySelectorAll('[data-action="open-explorer"]').forEach(button => {
        button.onclick = event => {
          event.preventDefault();
          openExplorerModal(button.dataset.explorer);
        };
      });
    }

    function renderStatus() {
      const node = document.getElementById('toast-root');
      if (!state.toasts.length) {
        node.innerHTML = '';
        return;
      }
      node.innerHTML = state.toasts.map(toast => `
        <div class="toast ${toast.kind}" data-toast-id="${toast.id}">
          ${escapeHtml(toast.message)}
        </div>
      `).join('');
    }

    function renderFloatingSave() {
      const node = document.getElementById('floating-save-root');
      if (!state.localConfigDirty && !state.snapshot?.global?.hasUnsavedChanges) {
        node.innerHTML = '';
        return;
      }

      node.innerHTML = `
        <div class="floating-save">
          <button class="button primary" data-action="save">${icon('save')}<span>Save Changes</span></button>
        </div>
      `;
    }

    function renderOverview() {
      const statsNode = document.getElementById('overview-stats');
      const snapshot = state.snapshot;
      if (!snapshot) {
        statsNode.innerHTML = state.agentUnavailable
          ? [
            `<div class="summary-pill danger">${icon('warning')}<span>Agent unavailable</span><span class="divider">/</span><span class="muted">data offline</span></div>`,
            `<button class="summary-pill danger" type="button" data-action="hard-restart-agent" title="Hard restart ShipHook" aria-label="Hard restart ShipHook">${icon('restart')}<span>${state.hardRestarting ? 'Restarting' : 'Hard Restart'}</span></button>`
          ].join('')
          : '';
        return;
      }

      const total = snapshot.repositories.length;
      const enabled = snapshot.repositories.filter(repo => repo.configuration.isEnabled).length;
      const building = snapshot.repositories.filter(repo => repo.runtime.activity === 'building').length;
      const polling = snapshot.repositories.filter(repo => repo.runtime.activity === 'polling').length;
      const failures = snapshot.repositories.filter(repo => repo.runtime.activity === 'failed').length;
      const queued = snapshot.repositories.filter(repo => repo.runtime.phase === 'queued').length;
      const activeLabel = building > 0
        ? `${building} building`
        : polling > 0
          ? `${polling} checking`
          : failures > 0
            ? `${failures} failing`
            : 'idle';

      const detailParts = [];
      if (queued > 0) detailParts.push(`${queued} queued`);
      if (failures > 0 && building > 0) detailParts.push(`${failures} failing`);

      const github = state.securityState?.currentGitHub;
      const accountPill = github?.avatarURL
        ? `<button class="summary-pill account-pill" type="button" data-action="open-security" title="@${escapeHtmlAttr(github.login)}" aria-label="Open Account & Security"><span class="avatar mini"><img src="${escapeHtmlAttr(github.avatarURL)}" alt=""></span></button>`
        : `<button class="summary-pill" type="button" data-action="open-security" title="Account & Security" aria-label="Open Account & Security">${icon('user')}</button>`;

      statsNode.innerHTML = [
        summaryPill('repos', `Repos ${total}`, `${enabled} enabled`),
        summaryPill('activity', `Activity ${activeLabel}`, detailParts.join(' • ')),
        accountPill,
        `<button class="summary-pill" type="button" data-action="open-settings" title="ShipHook Settings" aria-label="Open ShipHook Settings">${icon('gear')}</button>`
      ].join('');

    }

    function renderRepoList() {
      const node = document.getElementById('repo-list');
      const repositories = state.snapshot?.repositories ?? [];
      if (!repositories.length) {
        node.innerHTML = state.agentUnavailable
          ? '<div class="empty">Repository data is unavailable while the ShipHook agent is not responding.</div>'
          : '<div class="empty">No repositories configured yet.</div>';
        return;
      }

      const focused = node.contains(document.activeElement) ? document.activeElement.dataset.selectRepo : null;
      const scrollTop = node.scrollTop;
      node.innerHTML = repositories.map(repo => {
        const active = repo.id === state.selectedRepoId;
        const icon = repo.iconDataURL ? `<img class="repo-icon" src="${escapeHtmlAttr(repo.iconDataURL)}" alt="">` : '<span class="repo-icon"></span>';
        return `
          <button type="button" class="repo-card ${active ? 'active' : ''}" data-select-repo="${escapeHtmlAttr(repo.id)}" ${active ? 'aria-current="true"' : ''}>
            <span class="repo-head">
              ${icon}
              <span class="repo-copy">
                <span class="repo-name">${escapeHtml(repo.name || repo.id)}</span>
                <span class="repo-meta">${escapeHtml(repo.runtime.slug)} @ ${escapeHtml(repo.runtime.branch)}</span>
              </span>
            </span>
            <span class="repo-status-row">
              ${repoStatusBadge(repo)}
              <span class="repo-meta">${escapeHtml(repo.runtime.summary || 'No summary')}</span>
            </span>
          </button>
        `;
      }).join('');
      node.scrollTop = scrollTop;
      if (focused) {
        Array.from(node.children).find(row => row.dataset.selectRepo === focused)?.focus({preventScroll: true});
      }
    }

    function renderTopNav() {
      const node = document.getElementById('top-nav');
      node.innerHTML = [
        paneTab('status', 'Status'),
        paneTab('builds', 'Builds & Releases'),
        paneTab('configuration', 'Configuration')
      ].join('');

      document.getElementById('pane-status').hidden = state.activePane !== 'status';
      document.getElementById('pane-builds').hidden = state.activePane !== 'builds';
      document.getElementById('pane-configuration').hidden = state.activePane !== 'configuration';
    }

    function renderAgentUnavailablePane() {
      const message = state.agentUnavailableMessage || 'ShipHook could not provide dashboard data.';
      document.getElementById('pane-status').hidden = false;
      document.getElementById('pane-builds').hidden = true;
      document.getElementById('pane-configuration').hidden = true;
      document.getElementById('pane-status').innerHTML = `
        <section class="panel agent-unavailable">
          <div class="agent-unavailable-icon">${icon('warning')}</div>
          <div>
            <h2>Agent data unavailable</h2>
            <p>${escapeHtml(message)}</p>
            <div class="toolbar">
              <button class="button warn" type="button" data-action="hard-restart-agent">${icon('restart')}<span>${state.hardRestarting ? 'Restarting ShipHook...' : 'Hard Restart Agent'}</span></button>
              <button class="button" type="button" data-action="retry-agent-state">${icon('refresh')}<span>Retry</span></button>
            </div>
            <p class="tiny" style="margin-top: 12px;">This restart path bypasses the main app state, so it can still work when SwiftUI or the main actor is wedged.</p>
          </div>
        </section>
      `;
      document.getElementById('pane-builds').innerHTML = '';
      document.getElementById('pane-configuration').innerHTML = '';
    }

    function renderRepoSubhead() {
      const node = document.getElementById('repo-subhead');
      const repo = selectedRepoSnapshot();
      if (!repo) {
        node.innerHTML = '';
        node.hidden = true;
        return;
      }

      const repoIcon = repo.iconDataURL
        ? `<img class="repo-subhead-icon" src="${repo.iconDataURL}" alt="">`
        : '<div class="repo-subhead-icon"></div>';

      node.hidden = false;
      node.innerHTML = `
        <div class="repo-subhead-main">
          ${repoIcon}
          <div class="repo-subhead-copy">
            <strong>${escapeHtml(repo.name || repo.id)}</strong>
            <div class="tiny">${escapeHtml(repo.runtime.slug)} @ ${escapeHtml(repo.runtime.branch)}</div>
          </div>
        </div>
        <div class="repo-subhead-actions">
          <button class="button secondary" data-action="poll-repo" data-repo-id="${repo.id}">${icon('refresh')}<span>Check Now</span></button>
          <button class="button" data-action="reclone-repo" data-repo-id="${repo.id}">${icon('repo-refresh')}<span>Reclone</span></button>
          ${repo.configuration.releaseMode === 'manual' ? '' : `<button class="button" data-action="set-repo-enabled" data-repo-id="${repo.id}" data-enabled="${repo.configuration.isEnabled ? 'false' : 'true'}" title="${repo.configuration.isEnabled ? 'Pause repository' : 'Resume repository'}">${icon(repo.configuration.isEnabled ? 'pause' : 'play')}</button>`}
        </div>
      `;
    }

    function replaceModal(node, key, markup) {
      const previous = node.querySelector('.modal-content');
      const scrollTop = node.dataset.scrollKey === key ? previous?.scrollTop ?? 0 : 0;
      const previousTabs = node.querySelector('.settings-tabs');
      const tabsScroll = previousTabs?.scrollLeft ?? 0;
      node.innerHTML = markup;
      node.dataset.scrollKey = key;
      const content = node.querySelector('.modal-content');
      if (content) content.scrollTop = scrollTop;
      const tabs = node.querySelector('.settings-tabs');
      if (tabs) tabs.scrollLeft = tabsScroll;
    }

    function renderModal() {
      const node = document.getElementById('modal-root');
      if (state.settingsModalOpen) {
        replaceModal(node, `settings:${state.settingsPane}`, `
          <div class="modal-backdrop">
            <div class="modal-card settings-modal">
              <div class="modal-title">
                <h2>ShipHook Settings</h2>
                <button class="button" data-action="close-settings">${icon('close')}<span>Close</span></button>
              </div>
              ${renderSettingsTabs()}
              <div class="modal-content">${renderGlobalForm()}</div>
            </div>
          </div>
        `);
        return;
      }

      if (state.explorerModal) {
        const repo = selectedRepoSnapshot();
        if (!repo) {
          state.explorerModal = null;
          node.innerHTML = '';
          return;
        }

        const builds = repo.recentBuilds.map(build => `
          <div class="item">
            <div class="row" style="justify-content: space-between;">
              <h4>${escapeHtml(build.version)}</h4>
              <div class="tiny">${escapeHtml(formatDate(build.builtAt))}</div>
            </div>
            <div class="tiny">Commit ${escapeHtml(shortSha(build.sha))}</div>
            <p>${escapeHtml(build.summary || 'No summary')}</p>
            ${authorLine(build.authorLogin, build.authorAvatarURL, build.authorProfileURL, 'built this release')}
            ${build.logPath ? `<div class="tiny mono" style="margin-top: 8px;">${escapeHtml(build.logPath)}</div>` : ''}
          </div>
        `).join('');

        const releases = repo.recentReleases.map(release => `
          <div class="item">
            <div class="row" style="justify-content: space-between;">
              <h4>${escapeHtml(release.tagName)}</h4>
              <button class="button ${release.isPrerelease ? '' : 'secondary'}" data-action="rollback" data-repo-id="${repo.id}" data-tag-name="${escapeHtmlAttr(release.tagName)}">Rollback</button>
            </div>
            <div class="tiny">${escapeHtml(release.isPrerelease ? 'Beta' : 'Stable')} · ${escapeHtml(formatDate(release.publishedAt) || 'Unknown date')}</div>
            <p>${escapeHtml(release.name || 'No release title')}</p>
            ${authorLine(release.authorLogin, release.authorAvatarURL, release.authorProfileURL, 'published this release')}
          </div>
        `).join('');

        const isBuilds = state.explorerModal === 'builds';
        replaceModal(node, `explorer:${state.explorerModal}:${repo.id}`, `
          <div class="modal-backdrop">
            <div class="modal-card">
              <div class="modal-title">
                <h2>${isBuilds ? 'Build Explorer' : 'Release Explorer'}</h2>
                <button class="button" data-action="close-explorer">${icon('close')}<span>Close</span></button>
              </div>
              <div class="modal-content">
                <div class="collection">
                  ${isBuilds ? (builds || '<div class="empty">No builds recorded yet.</div>') : (releases || '<div class="empty">No releases loaded yet.</div>')}
                </div>
              </div>
            </div>
          </div>
        `);
        return;
      }

      if (!state.addRepoWizardOpen) {
        node.innerHTML = '';
        return;
      }

      const preview = state.addRepoInspectionPreview;
      const schemes = preview?.inspection?.schemes || [];
      if (!addRepoDraft.selectedScheme && schemes.length) {
        addRepoDraft.selectedScheme = preview.inspection.suggestedScheme || schemes[0];
      }
      const githubLinked = !!state.securityState?.currentGitHub;
      const selectedGitHubRepo = state.githubRepos.find(repo => String(repo.id) === String(state.selectedGitHubRepoId));
      const githubRepoRows = state.githubRepos.length ? state.githubRepos.map(repo => `
        <button class="github-repo-option ${String(repo.id) === String(state.selectedGitHubRepoId) ? 'active' : ''}" data-action="select-github-repo" data-github-repo-id="${repo.id}">
          <span>
            <strong>${escapeHtml(repo.fullName)}</strong>
            <span class="tiny">${escapeHtml(repo.defaultBranch)}${repo.isPrivate ? ' · Private' : ''}${repo.isFork ? ' · Fork' : ''}</span>
          </span>
          ${icon(String(repo.id) === String(state.selectedGitHubRepoId) ? 'check' : 'repo')}
        </button>
      `).join('') : '';

      replaceModal(node, 'add-repository', `
        <div class="modal-backdrop">
          <div class="modal-card">
            <div class="modal-title">
              <h2>Add Repository</h2>
              <button class="button" data-action="close-add-repo">${icon('close')}<span>Close</span></button>
            </div>
            <div class="modal-content">
              <div class="grid two">
                <div class="card">
                  ${sectionTitle('github', 'From GitHub')}
                  ${githubLinked ? `
                    <div class="toolbar">
                      <button class="button secondary" data-action="load-github-repos">${icon('refresh')}<span>${state.githubRepos.length ? 'Reload Repositories' : 'Load My Repositories'}</span></button>
                      ${selectedGitHubRepo ? `<button class="button primary" data-action="clone-inspect-github-repo">${icon('download')}<span>Clone & Inspect</span></button>` : ''}
                    </div>
                    ${state.githubReposLoading ? '<div class="empty">Loading GitHub repositories...</div>' : ''}
                    ${state.githubReposError ? `<p class="danger-text">${escapeHtml(state.githubReposError)}</p>` : ''}
                    ${githubRepoRows ? `<div class="github-repo-list">${githubRepoRows}</div>` : '<div class="empty">Load your GitHub repositories, then choose one to clone and inspect.</div>'}
                  ` : `
                    <div class="empty">Link your GitHub account in Account settings to add repositories from GitHub.</div>
                    <div class="toolbar">
                      <button class="button secondary" data-action="open-settings-pane" data-settings-pane="account">${icon('user')}<span>Open Account Settings</span></button>
                    </div>
                  `}
                </div>
                <div class="card">
                  ${sectionTitle('folder', 'Local Checkout')}
                  <div class="field-grid single">
                    ${textInput('Local Checkout Path', 'addRepo.localCheckoutPath', addRepoDraft.localCheckoutPath)}
                    ${textInput('Fallback Owner', 'addRepo.fallbackOwner', addRepoDraft.fallbackOwner)}
                    ${textInput('Fallback Repo', 'addRepo.fallbackRepo', addRepoDraft.fallbackRepo)}
                    ${textInput('Fallback Branch', 'addRepo.fallbackBranch', addRepoDraft.fallbackBranch)}
                  </div>
                  <div class="toolbar">
                    <button class="button secondary" data-action="inspect-repo">${icon('search')}<span>Inspect Checkout</span></button>
                  </div>
                </div>
              </div>
              <div class="card" style="margin-top: 14px;">
                ${sectionTitle('sparkles', 'Inspection Result')}
                ${preview ? `
                  <div class="tiny">Generated repository configuration</div>
                  <strong>${escapeHtml(preview.suggestedRepository.name || preview.suggestedRepository.id)}</strong>
                  <p>${escapeHtml((preview.inspection.owner || addRepoDraft.fallbackOwner || '') + '/' + (preview.inspection.repo || addRepoDraft.fallbackRepo || ''))}</p>
                  <div class="field-grid single" style="margin-top: 12px;">
                    ${schemes.length ? selectInput('Build Scheme', 'addRepo.selectedScheme', addRepoDraft.selectedScheme, schemes.map(scheme => [scheme, scheme])) : readOnlyInput('Build Scheme', addRepoDraft.selectedScheme || preview.inspection.suggestedScheme || 'None found')}
                    ${textInput('Bundle ID Override (optional)', 'addRepo.bundleIdentifierOverride', addRepoDraft.bundleIdentifierOverride)}
                  </div>
                  <div class="link-row tiny">
                    <span>Workspace: ${escapeHtml(preview.inspection.workspacePath || 'None')}</span>
                    <span>Project: ${escapeHtml(preview.inspection.projectPath || 'None')}</span>
                  </div>
                  <div class="toolbar">
                    <button class="button primary" data-action="confirm-add-repo">${icon('plus')}<span>Add Repository</span></button>
                  </div>
                ` : `
                  <div class="empty">Inspect a local checkout or clone from GitHub to generate the repository configuration.</div>
                `}
              </div>
            </div>
          </div>
        </div>
      `);
    }

    function paneTab(id, label) {
      const iconName = id === 'status' ? 'activity' : (id === 'builds' ? 'history' : 'gear');
      const active = state.activePane === id;
      return `<button class="tab ${active ? 'active' : ''}" data-action="set-pane" data-pane="${id}" aria-controls="pane-${id}" ${active ? 'aria-current="page"' : ''}>${icon(iconName)}<span>${escapeHtml(label)}</span></button>`;
    }

    function sectionTitle(iconName, label, level = 'h3') {
      return `<${level} class="section-title">${icon(iconName)}<span>${escapeHtml(label)}</span></${level}>`;
    }

    function authorLine(login, avatarURL, profileURL, suffix) {
      if (!login) return '';
      const label = `@${login}`;
      const identity = profileURL
        ? `<a href="${escapeHtmlAttr(profileURL)}" target="_blank" rel="noreferrer">${escapeHtml(label)}</a>`
        : `<span>${escapeHtml(label)}</span>`;
      return `
        <div class="avatar-row" style="margin-top: 8px;">
          ${avatarURL ? `<span class="avatar"><img src="${escapeHtmlAttr(avatarURL)}" alt=""></span>` : '<span class="avatar"></span>'}
          ${identity}
          <span class="tiny">${escapeHtml(suffix)}</span>
        </div>
      `;
    }

    function renderSettingsTabs() {
      const tabs = [
        settingsTabButton('general', 'sliders', 'General'),
        settingsTabButton('automation', 'activity', 'Automation'),
        settingsTabButton('account', 'user', 'Account'),
        settingsTabButton('signing', 'shield', 'Signing'),
        settingsTabButton('files', 'folder', 'Files')
      ].join('');
      return `<nav class="settings-tabs" aria-label="Settings views">${tabs}</nav>`;
    }

    function renderGlobalForm() {
      const snapshot = state.snapshot;
      const config = state.draftConfig;
      if (!snapshot || !config) {
        return '';
      }

      const identities = snapshot.global.availableSigningIdentities;
      const identitySummary = identities.length
        ? identities.map(identity => `<span class="badge ${identity.isRecommendedForSparkle ? 'success' : ''}">${escapeHtml(identity.displayName)}</span>`).join('')
        : '<span class="tiny">No signing identities detected.</span>';
      const profileOptions = snapshot.global.availableNotarizationProfiles.length
        ? snapshot.global.availableNotarizationProfiles.map(profile => `<span class="badge">${escapeHtml(profile)}</span>`).join('')
        : '<span class="tiny">No notarization profiles stored yet.</span>';

      const panes = {
        general: `
          <div class="settings-pane-grid">
            <div class="settings-card">
              ${sectionTitle('sliders', 'General', 'h2')}
              <div class="field-grid">
                ${textInput('Poll Interval (Seconds)', 'global.pollIntervalSeconds', config.pollIntervalSeconds, 'number')}
                ${textInput('GitHub Token Env Var', 'global.githubTokenEnvVar', config.githubTokenEnvVar)}
                ${textInput('Builds To Keep', 'global.generatedDataRetentionCount', config.generatedDataRetentionCount, 'number')}
                ${textInput('Auto Pause After Fails', 'global.autoPauseFailureCount', config.autoPauseFailureCount, 'number')}
                ${textInput('GitHub Token', 'global.githubToken', config.githubToken, 'password')}
              </div>
              <p class="settings-note">This is the main agent token for polling, cloning, and publishing. The field is write-only: leave it blank to keep the existing Keychain token, or enter a new token to replace it.</p>
              <div class="toolbar">
                <button class="button primary" data-action="save">${icon('save')}<span>Save Configuration</span></button>
                <button class="button" data-action="reload">${icon('refresh')}<span>Reload From Disk</span></button>
              </div>
            </div>
	            <div class="settings-stack">
	              <div class="settings-card">
	                ${sectionTitle('overview', 'Config File')}
	                <div class="summary-list">
	                  <div class="summary-row">
	                    <div class="summary-row-label">GitHub Token</div>
	                    <div class="summary-row-value">${snapshot.global.githubTokenStored ? 'Stored in Keychain' : 'No Keychain token stored'}</div>
	                  </div>
	                  <div class="summary-row">
	                    <div class="summary-row-label">Location</div>
	                    <div class="summary-row-value">${escapeHtml(snapshot.global.configPath || 'Unknown')}</div>
	                  </div>
	                </div>
	              </div>
            </div>
          </div>
        `,
        account: renderAccountSecurityPane(),
        automation: `
          <div class="settings-pane-grid">
            <div class="settings-card">
              ${sectionTitle('activity', 'Automation', 'h2')}
              <div class="field-grid single">
                <label class="field toggle">
                  <input type="checkbox" ${snapshot.global.launchesAtLogin ? 'checked' : ''} data-launch-toggle>
                  <span>Launch ShipHook at login</span>
                </label>
                <label class="field toggle">
                  <input type="checkbox" data-field="global.webDashboardEnabled" ${config.webDashboardEnabled ? 'checked' : ''}>
                  <span>Serve the local web dashboard</span>
                </label>
              </div>
              <div class="field-grid" style="margin-top: 12px;">
                ${textInput('Web Dashboard Port', 'global.webDashboardPort', config.webDashboardPort, 'number')}
                ${readOnlyInput('Current URL', snapshot.global.webDashboardURLString || 'Not running')}
              </div>
              <p class="settings-note">${escapeHtml(snapshot.global.launchAtLoginStatusMessage || snapshot.global.webDashboardStatusMessage || 'Automation settings are applied locally on this Mac.')}</p>
            </div>
            <div class="settings-stack">
              <div class="settings-card">
                ${sectionTitle('refresh', 'Agent Controls')}
                <p class="settings-note">Restart the ShipHook menu bar agent from the webUI. The dashboard will briefly disconnect while the app relaunches.</p>
                <div class="toolbar">
                  <button class="button warn" data-action="restart-agent">${icon('restart')}<span>Restart Agent</span></button>
                </div>
              </div>
              <div class="settings-card">
                ${sectionTitle('globe', 'Dashboard Status')}
                <div class="summary-list">
                  <div class="summary-row">
                    <div class="summary-row-label">Local Dashboard</div>
                    <div class="summary-row-value">${escapeHtml(snapshot.global.webDashboardStatusMessage || 'Unknown')}</div>
                  </div>
                  <div class="summary-row">
                    <div class="summary-row-label">Open</div>
                    <div class="summary-row-value">${escapeHtml(snapshot.global.webDashboardURLString || 'Not running')}</div>
                  </div>
                </div>
              </div>
            </div>
          </div>
        `,
        signing: `
          <div class="settings-pane-grid">
            <div class="settings-card">
              ${sectionTitle('shield', 'Signing Readiness', 'h2')}
              <div class="summary-list">
                <div class="summary-row">
                  <div class="summary-row-label">Summary</div>
                  <div class="summary-row-value">${escapeHtml(snapshot.global.signingDiagnosticsSummary || 'Refresh identities to inspect this Mac.')}</div>
                </div>
                ${snapshot.global.lastSigningIdentityError ? `
                  <div class="summary-row">
                    <div class="summary-row-label">Last Error</div>
                    <div class="summary-row-value">${escapeHtml(snapshot.global.lastSigningIdentityError)}</div>
                  </div>
                ` : ''}
              </div>
              <div class="badges" style="margin-top: 16px;">${identitySummary}</div>
              <div class="toolbar">
                <button class="button secondary" data-action="refresh-signing">${icon('shield')}<span>Refresh Signing Identities</span></button>
              </div>
              ${snapshot.global.signingDiagnosticsDetails.length ? `<p class="settings-note">${snapshot.global.signingDiagnosticsDetails.map(escapeHtml).join('<br>')}</p>` : ''}
            </div>
            <div class="settings-stack">
              <div class="settings-card">
                ${sectionTitle('key', 'Notarization Profiles')}
                <div class="badges">${profileOptions}</div>
              </div>
              <div class="settings-card">
                ${sectionTitle('key', 'Add Profile')}
                <div class="field-grid">
                  ${textInput('Profile Name', 'notary.profileName', notarizationDraft.profileName)}
                  ${textInput('Apple ID', 'notary.appleID', notarizationDraft.appleID)}
                  ${textInput('Team ID', 'notary.teamID', notarizationDraft.teamID)}
                  ${textInput('App-Specific Password', 'notary.appSpecificPassword', notarizationDraft.appSpecificPassword, 'password')}
                </div>
                <div class="toolbar">
                  <button class="button secondary" data-action="store-profile">${icon('key')}<span>Store Profile</span></button>
                </div>
              </div>
            </div>
          </div>
        `,
        files: `
          <div class="settings-pane-grid single">
            <div class="settings-card">
              ${sectionTitle('folder', 'Files & Storage', 'h2')}
              <div class="summary-list">
                <div class="summary-row">
                  <div class="summary-row-label">Configuration</div>
                  <div class="summary-row-value">${escapeHtml(snapshot.global.configPath || 'Unknown')}</div>
                </div>
                <div class="summary-row">
                  <div class="summary-row-label">Retention</div>
                  <div class="summary-row-value">ShipHook currently keeps ${escapeHtml(String(config.generatedDataRetentionCount))} generated build artifacts per repository.</div>
                </div>
              </div>
              <p class="settings-note">This mirrors the lighter utility-style panes in Safari settings: quick context on the left, details without crowding, and the core actions kept nearby.</p>
            </div>
          </div>
        `
      };

      return panes[state.settingsPane] || panes.general;
    }

    function renderAccountSecurityPane() {
      if (state.securityLoading && !state.securityState) {
        return '<div class="settings-card"><div class="empty">Loading account security...</div></div>';
      }

      const security = state.securityState;
      if (!security) {
        return `
          <div class="settings-pane-grid single">
            <div class="settings-card">
              ${sectionTitle('user', 'Account & Security', 'h2')}
              <div class="empty">Account security has not loaded yet.</div>
            </div>
          </div>
        `;
      }

      const adminRows = security.admins.map(admin => `
        <div class="security-row">
          <div class="security-row-main">
            <strong>@${escapeHtml(admin.username)}</strong>
            <span class="tiny">${admin.isCurrentUser ? 'Signed in' : (admin.mustChangePassword ? 'Password setup pending' : `Created ${formatDate(admin.createdAt)}`)}</span>
          </div>
          <div class="security-row-actions">
            <button class="button" data-action="security-reset-admin" data-username="${escapeHtmlAttr(admin.username)}">${icon('key')}<span>Reset</span></button>
            ${admin.isCurrentUser ? '' : `<button class="button warn" data-action="security-delete-admin" data-username="${escapeHtmlAttr(admin.username)}">${icon('trash')}<span>Delete</span></button>`}
          </div>
        </div>
      `).join('');

      const passkeyRows = security.passkeys.length
        ? security.passkeys.map(passkey => `
          <div class="security-row compact">
            <div class="security-row-main">
              <strong>${escapeHtml(passkey.name || 'Passkey')}</strong>
              <span class="tiny">@${escapeHtml(passkey.username)} · ${escapeHtml(formatDate(passkey.addedAt))}</span>
            </div>
          </div>
        `).join('')
        : '<div class="empty">No passkeys registered yet.</div>';

      const apiTokenRows = (security.apiTokens || []).length
        ? security.apiTokens.map(token => `
          <div class="security-row compact">
            <div class="security-row-main">
              <strong>${escapeHtml(token.name)}${token.repositoryID ? ' · ' + escapeHtml((state.snapshot?.repositories || []).find(repo => repo.id === token.repositoryID)?.name || token.repositoryID) : ''}</strong>
              <span class="tiny">${escapeHtml(token.prefix)}... · ${escapeHtml((token.scopes || []).length ? token.scopes.join(', ') : 'legacy full access')} · created ${escapeHtml(formatDate(token.createdAt))}${token.expiresAt ? ' · expires ' + escapeHtml(formatDate(token.expiresAt)) : ''}${token.lastUsedAt ? ' · last used ' + escapeHtml(formatDate(token.lastUsedAt)) : ''}</span>
            </div>
            <div class="security-row-actions">
              <button class="button warn" data-action="security-revoke-api-token" data-token-id="${escapeHtmlAttr(token.id)}">${icon('trash')}<span>Revoke</span></button>
            </div>
          </div>
        `).join('')
        : '<div class="empty">No API tokens created yet.</div>';

      const auditRows = security.auditEntries.length
        ? security.auditEntries.map(entry => `
          <div class="audit-row">
            <div class="audit-icon">${icon(auditIcon(entry.action))}</div>
            <div class="audit-copy">
              <div class="audit-line">
                <strong>${escapeHtml(formatAuditAction(entry.action))}</strong>
                <span class="tiny">${escapeHtml(formatDate(entry.occurredAt))}</span>
              </div>
              <div class="tiny">${entry.username ? '@' + escapeHtml(entry.username) : 'Unknown user'}${entry.detail ? ' / ' + escapeHtml(entry.detail) : ''}${entry.remoteAddress ? ' / ' + escapeHtml(entry.remoteAddress) : ''}</div>
            </div>
          </div>
        `).join('')
        : '<div class="empty">No audit entries recorded yet.</div>';

      const inviteLink = state.securityInviteLink
        ? `<div class="invite-card"><strong>@${escapeHtml(state.securityInviteLink.username)}</strong><span class="tiny">${escapeHtml(state.securityInviteLink.label)}</span><a href="${escapeHtmlAttr(state.securityInviteLink.url)}">${escapeHtml(state.securityInviteLink.url)}</a></div>`
        : '';
      const github = security.currentGitHub;
      const githubIdentity = github ? `
        <div class="github-profile-card">
          <span class="avatar large">${github.avatarURL ? `<img src="${escapeHtmlAttr(github.avatarURL)}" alt="">` : ''}</span>
          <div>
            <strong>${escapeHtml(github.name || '@' + github.login)}</strong>
            <div class="tiny">@${escapeHtml(github.login)}${github.linkedAt ? ' · linked ' + escapeHtml(formatDate(github.linkedAt)) : ''}</div>
          </div>
        </div>
      ` : '';

      return `
        <div class="settings-pane-grid">
          <div class="settings-stack">
            <div class="settings-card">
              ${sectionTitle('user', 'Account & Security', 'h2')}
              <div class="summary-list">
                <div class="summary-row">
                  <div class="summary-row-label">Signed In</div>
                  <div class="summary-row-value">@${escapeHtml(security.currentUsername || 'Unknown')}</div>
                </div>
              </div>
              <div class="field-grid" style="margin-top: 14px;">
                ${textInput('Current Password', 'security.currentPassword', securityDraft.currentPassword, 'password')}
                ${textInput('New Password', 'security.newPassword', securityDraft.newPassword, 'password')}
              </div>
              <div class="toolbar">
                <button class="button primary" data-action="security-change-password">${icon('save')}<span>Change Password</span></button>
                <button class="button" data-action="security-register-passkey">${icon('key')}<span>Add Passkey</span></button>
              </div>
              ${state.securityStatus ? `<p class="settings-note">${escapeHtml(state.securityStatus)}</p>` : ''}
            </div>
            <div class="settings-card">
              ${sectionTitle('github', 'GitHub Account')}
              ${github ? `
                ${githubIdentity}
                <p class="settings-note">This GitHub link belongs to your webUI account. ShipHook's main agent still uses the global agent token for polling and publishing.</p>
                <div class="toolbar">
                  <button class="button warn" data-action="security-unlink-github">${icon('close')}<span>Unlink GitHub</span></button>
                </div>
              ` : `
                <p class="settings-note">Link your own GitHub account to use your avatar in the webUI and add repositories from your accessible GitHub repos. This does not replace the main ShipHook agent token.</p>
                <div class="field-grid single">
                  ${textInput('Personal GitHub Token', 'security.githubToken', securityDraft.githubToken, 'password')}
                </div>
                <div class="toolbar">
                  <button class="button secondary" data-action="security-link-github">${icon('github')}<span>Link GitHub</span></button>
                </div>
              `}
            </div>
            <div class="settings-card">
              ${sectionTitle('repo', 'Administrators')}
              <div class="security-list">${adminRows || '<div class="empty">No administrators configured.</div>'}</div>
              <div class="field-grid single" style="margin-top: 14px;">
                ${textInput('New Administrator Username', 'security.inviteUsername', securityDraft.inviteUsername)}
              </div>
              <div class="toolbar">
                <button class="button secondary" data-action="security-invite-admin">${icon('plus')}<span>Add Administrator</span></button>
              </div>
              ${inviteLink}
            </div>
          </div>
          <div class="settings-stack">
            <div class="settings-card">
              ${sectionTitle('key', 'Passkeys')}
              <div class="security-list">${passkeyRows}</div>
            </div>
            <div class="settings-card">
              <h3 class="section-title">\(WebDashboardBrand.glyph(cssClass: "developer-glyph", developer: true))<span>ShipHook Developer</span></h3>
              <div class="field-grid single">
                ${textInput('Developer Token Name', 'security.developerTokenName', securityDraft.developerTokenName)}
                <label>Project
                  <select data-field="security.developerRepositoryID">
                    <option value="">Select project</option>
                    ${(state.snapshot?.repositories || []).filter(repo => repo.configuration.buildMode === 'xcodeArchive').map(repo => `<option value="${escapeHtmlAttr(repo.id)}" ${repo.id === securityDraft.developerRepositoryID ? 'selected' : ''}>${escapeHtml(repo.name)}</option>`).join('')}
                  </select>
                </label>
                <label class="badge"><input type="checkbox" data-field="security.developerCanPublish" ${securityDraft.developerCanPublish ? 'checked' : ''}> Allow publishing beta and stable releases</label>
                <label class="badge"><input type="checkbox" data-field="security.developerCanImportArchive" ${securityDraft.developerCanImportArchive ? 'checked' : ''}> Allow uploading Xcode archives</label>
              </div>
              <div class="toolbar">
                <button class="button secondary" data-action="security-create-developer-token">Create Developer Token</button>
              </div>
            </div>
            <div class="settings-card">
              ${sectionTitle('terminal', 'API Access')}
              <p class="settings-note">Create bearer tokens for scripts and external systems. Tokens are only shown once and can be used with <code>Authorization: Bearer ...</code>.</p>
              <div class="security-list">${apiTokenRows}</div>
              <div class="field-grid single" style="margin-top: 14px;">
                ${textInput('New Token Name', 'security.apiTokenName', securityDraft.apiTokenName)}
                ${textInput('Expires In Days', 'security.apiTokenExpiresInDays', securityDraft.apiTokenExpiresInDays, 'number')}
              </div>
              <div class="badges" style="margin-top: 12px;">
                ${apiScopeToggle('status', 'Status')}
                ${apiScopeToggle('files', 'Logs & Files')}
                ${apiScopeToggle('build', 'Build')}
                ${apiScopeToggle('pull', 'Pull/Reclone')}
                ${apiScopeToggle('admin', 'Admin')}
                ${apiScopeToggle('tokens', 'Tokens')}
              </div>
              <div class="toolbar">
                <button class="button secondary" data-action="security-create-api-token">${icon('plus')}<span>Create API Token</span></button>
                <a class="button" href="/api">${icon('terminal')}<span>API Docs</span></a>
              </div>
              ${state.securityCreatedToken ? `<div class="invite-card"><strong>Copy this token now</strong><span class="tiny">ShipHook will not show it again.</span><code>${escapeHtml(state.securityCreatedToken)}</code></div>` : ''}
            </div>
            <div class="settings-card audit-card">
              ${sectionTitle('history', 'Audit Log')}
              <div class="audit-list">${auditRows}</div>
            </div>
          </div>
        </div>
      `;
    }

    function settingsTabButton(id, iconName, label) {
      const active = state.settingsPane === id;
      return `<button class="settings-tab ${active ? 'active' : ''}" data-action="set-settings-pane" data-settings-pane="${id}" ${active ? 'aria-current="page"' : ''}>${icon(iconName)}<span>${escapeHtml(label)}</span></button>`;
    }

    function apiScopeToggle(scope, label) {
      const checked = (securityDraft.apiTokenScopes || []).includes(scope);
      return `<label class="badge"><input type="checkbox" data-api-token-scope="${escapeHtmlAttr(scope)}" ${checked ? 'checked' : ''}> ${escapeHtml(label)}</label>`;
    }

    function renderStatusPane() {
      const node = document.getElementById('pane-status');
      const repo = selectedRepoSnapshot();
      if (!repo) {
        node.innerHTML = '<div class="empty">Select a repository to inspect runtime state.</div>';
        return;
      }

      const progress = repo.progress ? `
        <div class="progress"><span style="width:${Math.max(4, repo.progress.fractionComplete * 100)}%"></span></div>
        <div class="tiny" style="margin-top:8px;">Step ${repo.progress.currentStep} of ${repo.progress.totalSteps}: ${escapeHtml(repo.progress.label)}</div>
      ` : '';
      const isManual = repo.configuration.releaseMode === 'manual';
      const manualIdle = isManual && repo.runtime.activity === 'idle';
      const statusLabel = manualIdle ? 'manual' : (repo.configuration.isEnabled || isManual ? repo.runtime.activity : 'paused');
      const statusTitleLabel = (repo.configuration.isEnabled || isManual) ? statusLabel : 'idle';
      const statusBadge = badge(
        isManual ? 'check' : (repo.configuration.isEnabled ? 'activity' : 'pause'),
        statusLabel,
        isManual ? 'neutral' : activityTone(statusLabel)
      );
      const channelLabel = repo.runtime.releaseChannel === 'beta' ? 'Beta' : 'Stable';
      const stageMessages = repo.runtime.stageMessages || [];
      const stageList = stageMessages.length ? `
        <div class="stage-list">
          ${stageMessages.map((message, index) => `
            <div class="stage-item ${index === stageMessages.length - 1 ? 'current' : ''}">
              ${icon(index === stageMessages.length - 1 ? 'activity' : 'check')}
              <span>${escapeHtml(message)}</span>
            </div>
          `).join('')}
        </div>
      ` : '<div class="empty">No build activity yet.</div>';
      const suggestions = repo.runtime.lastErrorSuggestions || [];
      const suggestionCards = suggestions.length ? `
        <div class="diagnosis-list">
          ${suggestions.map(suggestion => `
            <div class="diagnosis-card">
              ${icon('sparkles')}
              <div>
                <strong>${escapeHtml(suggestion.title)}</strong>
                <div class="tiny">${escapeHtml(suggestion.detail)}</div>
              </div>
              <button class="button" data-action="error-suggestion" data-suggestion-action="${escapeHtmlAttr(suggestion.action)}" data-repo-id="${repo.id}">${escapeHtml(suggestion.buttonLabel)}</button>
            </div>
          `).join('')}
        </div>
      ` : '';
      const logActions = repo.runtime.lastLogPath ? `
        <div class="toolbar" style="margin-top: 12px;">
          <a class="button" href="/api/log?repo=${encodeURIComponent(repo.id)}">${icon('download')}<span>Download Full Log</span></a>
        </div>
        <div class="tiny mono" style="margin-top: 10px;">${escapeHtml(repo.runtime.lastLogPath)}</div>
      ` : '';

      node.innerHTML = `
        <section class="panel">
          <div class="status-card-head">
            <strong class="status-title">${icon(isManual ? 'check' : (repo.configuration.isEnabled ? 'activity' : 'pause'))}<span>${escapeHtml(statusTitleLabel.charAt(0).toUpperCase() + statusTitleLabel.slice(1))}</span></strong>
            ${statusBadge}
          </div>
          <p>${escapeHtml(repo.runtime.summary)}</p>
          ${authorLine(repo.runtime.lastCommitAuthorLogin, repo.runtime.lastCommitAuthorAvatarURL, repo.runtime.lastCommitAuthorProfileURL, 'published this commit')}
          <dl class="status-metadata">
            <div><dt>Current version</dt><dd>${escapeHtml(repo.version || 'Unknown')}</dd></div>
            <div><dt>Channel</dt><dd>${escapeHtml(channelLabel)}</dd></div>
            <div><dt>Published version</dt><dd>${escapeHtml(repo.publishedVersion || 'None')}</dd></div>
          </dl>
          ${progress}
          ${repo.runtime.lastError ? `<p class="danger-text">${escapeHtml(repo.runtime.lastError)}</p>${suggestionCards}` : ''}
          <div class="row tiny" style="margin-top: 10px;">
            ${repo.runtime.buildStartedAt ? `<span>${escapeHtml(formatDate(repo.runtime.buildStartedAt))}</span>` : ''}
          </div>
        </section>
        <section class="panel">
          ${sectionTitle('activity', 'Build Progress', 'h2')}
          ${stageList}
          ${logActions}
        </section>
      `;
    }

    function renderBuildsPane() {
      const node = document.getElementById('pane-builds');
      const draft = selectedRepoDraft();
      const repo = selectedRepoSnapshot();
      if (!draft || !repo) {
        node.innerHTML = '<section class="panel"><div class="empty">Add or select a repository to inspect its details.</div></section>';
        return;
      }

      const releaseOptions = repo.recentReleases.map(release => `
        <div class="item">
          <div class="row" style="justify-content: space-between;">
            <h4>${escapeHtml(release.name || release.tagName)}</h4>
            <button class="button ${release.isPrerelease ? '' : 'secondary'}" data-action="rollback" data-repo-id="${repo.id}" data-tag-name="${escapeHtmlAttr(release.tagName)}">Rollback</button>
          </div>
          <div class="tiny">${escapeHtml(release.tagName)} · ${escapeHtml(formatDate(release.publishedAt) || 'Unknown date')}</div>
          <p>${escapeHtml((release.body || '').trim().slice(0, 240) || 'No release notes.')}</p>
        </div>
      `).join('');

      const buildItems = repo.recentBuilds.map(build => `
        <div class="item">
          <h4>${escapeHtml(build.version)}</h4>
          <div class="tiny">${escapeHtml(shortSha(build.sha))} · ${escapeHtml(formatDate(build.builtAt))}</div>
          <p>${escapeHtml(build.summary || 'No summary')}</p>
          ${build.logPath ? `<p class="tiny mono">${escapeHtml(build.logPath)}</p>` : ''}
        </div>
      `).join('');
      const previewBuilds = repo.recentBuilds.slice(0, 2);
      const previewReleases = repo.recentReleases.slice(0, 2);
      const buildPreviewItems = previewBuilds.map(build => `
        <div class="item">
          <h4>${escapeHtml(build.version)}</h4>
          <div class="tiny">${escapeHtml(shortSha(build.sha))} · ${escapeHtml(formatDate(build.builtAt))}</div>
          <p>${escapeHtml(build.summary || 'No summary')}</p>
          ${authorLine(build.authorLogin, build.authorAvatarURL, build.authorProfileURL, 'built this release')}
        </div>
      `).join('');
      const releasePreviewItems = previewReleases.map(release => `
        <div class="item">
          <h4>${escapeHtml(release.tagName)}</h4>
          <div class="tiny">${escapeHtml(release.isPrerelease ? 'Beta' : 'Stable')} · ${escapeHtml(formatDate(release.publishedAt) || 'Unknown date')}</div>
          <p>${escapeHtml(release.name || 'No release title')}</p>
          ${authorLine(release.authorLogin, release.authorAvatarURL, release.authorProfileURL, 'published this release')}
        </div>
      `).join('');

      node.innerHTML = `
        <section class="panel">
          <div class="editor">
            <section class="editor-section">
              ${sectionTitle('history', 'Build History')}
              <div class="collection">${buildPreviewItems || '<div class="empty">No builds recorded yet.</div>'}</div>
              ${repo.recentBuilds.length > 2 ? `<div class="tiny" style="margin-top: 10px;">${repo.recentBuilds.length - 2} more build${repo.recentBuilds.length - 2 === 1 ? '' : 's'}.</div>` : ''}
              ${repo.recentBuilds.length ? `<div class="toolbar"><button class="button" type="button" data-action="open-explorer" data-explorer="builds">${icon('overview')}<span>Explore Builds</span></button></div>` : ''}
            </section>
            <section class="editor-section">
              ${sectionTitle('releases', 'Release Explorer')}
              <div class="collection">${releasePreviewItems || '<div class="empty">No releases loaded yet.</div>'}</div>
              ${repo.recentReleases.length > 2 ? `<div class="tiny" style="margin-top: 10px;">${repo.recentReleases.length - 2} more release${repo.recentReleases.length - 2 === 1 ? '' : 's'}.</div>` : ''}
              ${repo.recentReleases.length ? `<div class="toolbar"><button class="button" type="button" data-action="open-explorer" data-explorer="releases">${icon('overview')}<span>Explore Releases</span></button></div>` : ''}
            </section>
          </div>
        </section>
      `;
    }

    function renderConfigurationPane() {
      const node = document.getElementById('pane-configuration');
      const draft = selectedRepoDraft();
      const repo = selectedRepoSnapshot();
      if (!draft || !repo) {
        node.innerHTML = `
          <section class="panel">
            <div class="empty">Select a repository to edit its configuration. Use the gear button in the header for ShipHook settings.</div>
          </section>
        `;
        return;
      }

      const repoSummary = summaryList([
        ['Repository', `${draft.owner || 'Unknown'}/${draft.repo || 'Unknown'}`],
        ['Branch', draft.branch || 'main'],
        ['Release Mode', draft.releaseMode === 'manual' ? 'Manual' : 'Automated'],
        ['Checkout', draft.localCheckoutPath || 'Not set']
      ]);

      const buildSummary = draft.buildMode === 'shell'
        ? summaryList([
          ['Build Command', draft.shell.command || 'Not set'],
          ['Artifact Path', draft.shell.artifactPath || 'Not set']
        ])
        : summaryList([
          ['Scheme', draft.xcode.scheme || 'Not set'],
          ['App Name', draft.xcode.appName || 'Not set'],
          ['Configuration', draft.xcode.configuration || 'Release']
        ]);

      const sparkleSummary = summaryList([
        ['Appcast', draft.sparkle.appcastURL || 'Not set'],
        ['Appcast Output', readPublishCommandFlag(draft.publishCommand, 'docs-dir', '$SHIPHOOK_LOCAL_CHECKOUT_PATH/docs') || 'Not set'],
        ['Release Artifacts', readPublishCommandFlag(draft.publishCommand, 'releases-dir', '$SHIPHOOK_LOCAL_CHECKOUT_PATH/release-artifacts') || 'Not set'],
        ['Skip Older Versions', draft.sparkle.skipIfVersionIsNotNewer ? 'Enabled' : 'Disabled'],
        ['Auto Increment Build', draft.sparkle.autoIncrementBuild ? 'Enabled' : 'Disabled'],
        ['Existing Release Notes', draft.preferExistingReleaseNotesFile ? 'Prefer Existing File' : 'Generate From Commits'],
        ['Delta Updates', draft.sparkle.deltaUpdatesEnabled ? 'Enabled' : 'Disabled']
      ]);

      const webhookSummary = summaryList([
        ['Success Notifications', draft.notifications.postOnSuccess ? 'Enabled' : 'Disabled'],
        ['Failure Notifications', draft.notifications.postOnFailure ? 'Enabled' : 'Disabled'],
        ['Webhook URL', draft.notifications.discordWebhookURL || 'Not set']
      ]);

      node.innerHTML = `
        <section class="panel">
          <div class="editor">
            <section class="editor-section">
              <div class="section-header">
                ${sectionTitle('repo', 'Repository Setup')}
                ${sectionToggle('repoSetup', state.configSections.repoSetup)}
              </div>
              ${state.configSections.repoSetup ? `
                <div class="field-grid">
                  ${textInput('Display Name', 'repo.name', draft.name)}
                  ${readOnlyInput('Repository ID', draft.id)}
                  ${textInput('GitHub Owner', 'repo.owner', draft.owner)}
                  ${textInput('Repository', 'repo.repo', draft.repo)}
                  ${textInput('Source Branch', 'repo.branch', draft.branch)}
                  ${textInput('Appcast Publishing Branch', 'repo.feedBranch', draft.feedBranch)}
                  ${textInput('Release Namespace', 'repo.releaseNamespace', draft.releaseNamespace)}
                  ${textInput('Additional Trusted Test Branches', 'repo.developerTestBranches', (draft.developerTestBranches || []).join(', '))}
                  ${textInput('Bundle Identifier for Archive Imports', 'repo.developerArchiveBundleID', draft.developerArchiveBundleID)}
                  ${textInput('Working Directory', 'repo.workingDirectory', draft.workingDirectory)}
                  ${textInput('Local Checkout Path', 'repo.localCheckoutPath', draft.localCheckoutPath)}
                  ${selectInput('Build Mode', 'repo.buildMode', draft.buildMode, [
                    ['xcodeArchive', 'Xcode Archive'],
                    ['shell', 'Shell']
                  ])}
                  ${selectInput('Version Strategy', 'repo.versionStrategy', draft.versionStrategy, [
                    ['shortSHA', 'Short SHA'],
                    ['shortSHATimestamp', 'Short SHA + Timestamp'],
                    ['dateAndShortSHA', 'Date + Short SHA']
                  ])}
                  ${textInput('Repo Token Env Var', 'repo.githubTokenEnvVar', draft.githubTokenEnvVar)}
                  ${textInput('Release Notes Path', 'repo.releaseNotesPath', draft.releaseNotesPath)}
                </div>
                <div class="field-grid" style="margin-top: 12px;">
                  ${draft.releaseMode === 'manual' ? '' : toggleInput('Repository Enabled', 'repo.isEnabled', draft.isEnabled)}
                  ${toggleInput('Build On First Seen Commit', 'repo.buildOnFirstSeen', draft.buildOnFirstSeen)}
                  ${selectInput('Release Mode', 'repo.releaseMode', draft.releaseMode, [
                    ['automated', 'Automated'],
                    ['manual', 'Manual']
                  ])}
                </div>
              ` : repoSummary}
            </section>
            <section class="editor-section">
              <div class="section-header">
                ${sectionTitle('hammer', 'Build Automation')}
                ${sectionToggle('buildAutomation', state.configSections.buildAutomation)}
              </div>
              ${state.configSections.buildAutomation ? `
                <div class="field-grid">
                  ${textInput('Workspace Path', 'repo.xcode.workspacePath', draft.xcode.workspacePath)}
                  ${textInput('Project Path', 'repo.xcode.projectPath', draft.xcode.projectPath)}
                  ${textInput('Scheme', 'repo.xcode.scheme', draft.xcode.scheme)}
                  ${textInput('App Name', 'repo.xcode.appName', draft.xcode.appName)}
                  ${textInput('Bundle ID Override (optional)', 'repo.xcode.bundleIdentifierOverride', draft.xcode.bundleIdentifierOverride)}
                  ${textInput('Configuration', 'repo.xcode.configuration', draft.xcode.configuration)}
                  ${textInput('Archive Path', 'repo.xcode.archivePath', draft.xcode.archivePath)}
                  ${textInput('Artifact Path', 'repo.xcode.artifactPath', draft.xcode.artifactPath)}
                  ${textInput('Shell Artifact Path', 'repo.shell.artifactPath', draft.shell.artifactPath)}
                </div>
                <div class="field-grid single" style="margin-top: 12px;">
                  ${textAreaInput('Shell Command', 'repo.shell.command', draft.shell.command, 6)}
                </div>
              ` : buildSummary}
            </section>
            <section class="editor-section">
              <div class="section-header">
                ${sectionTitle('sparkles', 'Sparkle')}
                ${toggleInput('GitHub Releases only', 'repo.githubOnlyReleases', draft.githubOnlyReleases)}
                ${sectionToggle('sparkle', state.configSections.sparkle)}
              </div>
              ${state.configSections.sparkle ? `
                <div class="field-grid">
                  ${textInput('Appcast URL', 'repo.sparkle.appcastURL', draft.sparkle.appcastURL)}
                  ${publishCommandFlagInput('Appcast & Release Notes Directory', 'docs-dir', readPublishCommandFlag(draft.publishCommand, 'docs-dir', '$SHIPHOOK_LOCAL_CHECKOUT_PATH/docs'))}
                  ${publishCommandFlagInput('Release Artifacts Directory', 'releases-dir', readPublishCommandFlag(draft.publishCommand, 'releases-dir', '$SHIPHOOK_LOCAL_CHECKOUT_PATH/release-artifacts'))}
                  ${textInput('Beta Icon Path', 'repo.sparkle.betaIconPath', draft.sparkle.betaIconPath)}
                  ${toggleInput('Auto Increment Build', 'repo.sparkle.autoIncrementBuild', draft.sparkle.autoIncrementBuild)}
                  ${toggleInput('Skip If Version Not Newer', 'repo.sparkle.skipIfVersionIsNotNewer', draft.sparkle.skipIfVersionIsNotNewer)}
                  ${toggleInput('Prefer Existing Versioned Release Notes File', 'repo.preferExistingReleaseNotesFile', draft.preferExistingReleaseNotesFile)}
                  ${toggleInput('Generate Delta Updates When Supported', 'repo.sparkle.deltaUpdatesEnabled', draft.sparkle.deltaUpdatesEnabled)}
                </div>
              ` : sparkleSummary}
            </section>
            <section class="editor-section">
              ${sectionTitle('shield', 'Signing')}
              <div class="field-grid">
                ${textInput('Development Team', 'repo.signing.developmentTeam', draft.signing.developmentTeam)}
                ${selectInput('Code Sign Style', 'repo.signing.codeSignStyle', draft.signing.codeSignStyle, [
                  ['automatic', 'Automatic'],
                  ['manual', 'Manual']
                ])}
                ${textInput('Signing Identity', 'repo.signing.codeSignIdentity', draft.signing.codeSignIdentity)}
                ${textInput('Notarization Profile', 'repo.signing.notarizationProfile', draft.signing.notarizationProfile)}
              </div>
            </section>
            <section class="editor-section">
              <div class="section-header">
                ${sectionTitle('webhook', 'Webhooks')}
                ${sectionToggle('webhooks', state.configSections.webhooks)}
              </div>
              ${state.configSections.webhooks ? `
                <div class="field-grid">
                  ${textInput('Discord Webhook URL', 'repo.notifications.discordWebhookURL', draft.notifications.discordWebhookURL)}
                  ${toggleInput('Post On Success', 'repo.notifications.postOnSuccess', draft.notifications.postOnSuccess)}
                  ${toggleInput('Post On Failure', 'repo.notifications.postOnFailure', draft.notifications.postOnFailure)}
                </div>
              ` : webhookSummary}
            </section>
            <section class="editor-section">
              <div class="section-header">
                ${sectionTitle('sliders', 'Advanced Build Settings')}
                ${sectionToggle('advanced', state.configSections.advanced)}
              </div>
              ${state.configSections.advanced ? `
                <div class="field-grid single">
                  ${textAreaInput('Publish Command', 'repo.publishCommand', draft.publishCommand, 6)}
                  ${textAreaInput('Environment (JSON object)', 'repo.environment', JSON.stringify(draft.environment, null, 2), 6)}
                </div>
              ` : '<div class="tiny">Project overrides, publish command, and environment live here when needed.</div>'}
            </section>
            <section class="editor-section">
              <div class="toolbar">
                <button class="button warn" data-action="remove-repo" data-repo-id="${repo.id}">${icon('trash')}<span>Delete Repository</span></button>
              </div>
            </section>
          </div>
        </section>
      `;
    }

    function selectedRepoSnapshot() {
      return state.snapshot?.repositories.find(repo => repo.id === state.selectedRepoId) || null;
    }

    function selectedRepoDraft() {
      return state.draftConfig?.repositories.find(repo => repo.id === state.selectedRepoId) || null;
    }

    function summaryPill(iconName, label, detail) {
      const trailing = detail
        ? `<span class="divider">/</span><span class="muted">${escapeHtml(detail)}</span>`
        : '';
      return `<div class="summary-pill">${icon(iconName)}<span>${escapeHtml(label)}</span>${trailing}</div>`;
    }

    function repoStatusBadge(repo) {
      const manualIdle = repo.configuration.releaseMode === 'manual' && repo.runtime.activity === 'idle';
      const status = manualIdle ? 'manual' : (repo.configuration.isEnabled || repo.configuration.releaseMode === 'manual' ? repo.runtime.activity : 'paused');
      const iconName = manualIdle ? 'check' : (repo.configuration.isEnabled || repo.configuration.releaseMode === 'manual' ? 'activity' : 'pause');
      return `<span class="badge icon-only ${activityTone(status)}" title="${escapeHtmlAttr(status)}" aria-label="${escapeHtmlAttr(status)}">${icon(iconName)}<span>${escapeHtml(status)}</span></span>`;
    }

    function badge(iconName, text, tone = '') {
      return `<span class="badge ${tone}">${icon(iconName)}<span>${escapeHtml(text)}</span></span>`;
    }

    function sectionToggle(section, isOpen) {
      return `<button class="button section-toggle" data-action="toggle-config-section" data-section="${section}"><span>${isOpen ? 'Done' : 'Configure'}</span></button>`;
    }

    function summaryList(rows) {
      return `
        <div class="summary-list">
          ${rows.map(([label, value]) => `
            <div class="summary-row">
              <div class="summary-row-label">${escapeHtml(label)}</div>
              <div class="summary-row-value">${escapeHtml(value || 'Not set')}</div>
            </div>
          `).join('')}
        </div>
      `;
    }

    function textInput(label, path, value, type = 'text') {
      return `<label class="field">${escapeHtml(label)}<input type="${type}" value="${escapeHtmlAttr(value ?? '')}" data-field="${path}"></label>`;
    }

    function textAreaInput(label, path, value, rows = 6) {
      return `<label class="field">${escapeHtml(label)}<textarea rows="${rows}" data-field="${path}">${escapeHtml(value ?? '')}</textarea></label>`;
    }

    function readOnlyInput(label, value) {
      return `<label class="field">${escapeHtml(label)}<input type="text" value="${escapeHtmlAttr(value ?? '')}" readonly class="dim"></label>`;
    }

    function publishCommandFlagInput(label, flag, value) {
      return `<label class="field">${escapeHtml(label)}<input type="text" value="${escapeHtmlAttr(value ?? '')}" data-publish-flag="${escapeHtmlAttr(flag)}"></label>`;
    }

    function selectInput(label, path, value, options) {
      return `
        <label class="field">${escapeHtml(label)}
          <select data-field="${path}">
            ${options.map(([optionValue, optionLabel]) => `<option value="${escapeHtmlAttr(optionValue)}" ${optionValue === value ? 'selected' : ''}>${escapeHtml(optionLabel)}</option>`).join('')}
          </select>
        </label>
      `;
    }

    function toggleInput(label, path, checked) {
      return `<label class="field toggle"><input type="checkbox" data-field="${path}" ${checked ? 'checked' : ''}><span>${escapeHtml(label)}</span></label>`;
    }

    function sanitizedPublishFlag(flag) {
      return String(flag || '').replace(/[^A-Za-z0-9_-]/g, '');
    }

    function publishFlagPattern(flag) {
      const safeFlag = sanitizedPublishFlag(flag);
      return new RegExp(`(?:^|\\s)--${safeFlag}\\s+("[^"]*"|'[^']*'|\\S+)`);
    }

    function readPublishCommandFlag(command, flag, fallback = '') {
      const match = String(command || '').match(publishFlagPattern(flag));
      if (!match) return fallback;
      const value = match[1] || '';
      if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
        return value.slice(1, -1);
      }
      return value;
    }

    function shellDoubleQuoted(value) {
      return `"${String(value || '').replace(/(["\\`])/g, '\\$1')}"`;
    }

    function writePublishCommandFlag(command, flag, value) {
      const safeFlag = sanitizedPublishFlag(flag);
      const trimmedValue = String(value || '').trim();
      const current = String(command || '').trim();
      const existingPattern = new RegExp(`\\s*--${safeFlag}\\s+("[^"]*"|'[^']*'|\\S+)`);
      if (!trimmedValue) {
        return current.replace(existingPattern, '').trim();
      }
      const replacement = ` --${safeFlag} ${shellDoubleQuoted(trimmedValue)}`;
      if (existingPattern.test(current)) {
        return current.replace(existingPattern, replacement).trim();
      }
      return `${current}${replacement}`.trim();
    }

    function icon(name) {
      const icons = {
        overview: '<svg viewBox="0 0 24 24"><path d="M4 5h7v6H4z"/><path d="M13 5h7v10h-7z"/><path d="M4 13h7v6H4z"/><path d="M13 17h7v2h-7z"/></svg>',
        repos: '<svg viewBox="0 0 24 24"><path d="M4 6.5A2.5 2.5 0 0 1 6.5 4H20v16H6.5A2.5 2.5 0 0 0 4 22z"/><path d="M8 8h8"/><path d="M8 12h8"/></svg>',
        repo: '<svg viewBox="0 0 24 24"><path d="M4 6.5A2.5 2.5 0 0 1 6.5 4H20v16H6.5A2.5 2.5 0 0 0 4 22z"/><path d="M8 8h8"/><path d="M8 12h8"/></svg>',
        github: '<svg viewBox="0 0 24 24"><path d="M12 2.8a9.2 9.2 0 0 0-2.9 17.94c.46.08.63-.2.63-.44v-1.55c-2.58.56-3.12-1.1-3.12-1.1-.42-1.06-1.03-1.34-1.03-1.34-.84-.58.06-.57.06-.57.93.07 1.42.96 1.42.96.83 1.42 2.17 1.01 2.7.77.08-.6.32-1.01.58-1.24-2.06-.23-4.22-1.03-4.22-4.58 0-1.01.36-1.84.95-2.49-.1-.23-.41-1.18.09-2.45 0 0 .78-.25 2.54.95a8.8 8.8 0 0 1 4.62 0c1.76-1.2 2.54-.95 2.54-.95.5 1.27.19 2.22.09 2.45.59.65.95 1.48.95 2.49 0 3.56-2.17 4.35-4.24 4.58.33.29.63.86.63 1.74v2.58c0 .24.17.52.64.43A9.2 9.2 0 0 0 12 2.8Z"/></svg>',
        'repo-refresh': '<svg viewBox="0 0 24 24"><path d="M4 6.5A2.5 2.5 0 0 1 6.5 4H20v16H6.5A2.5 2.5 0 0 0 4 22z"/><path d="M8 8h6"/><path d="M8 12h5"/><path d="M16 9a3.5 3.5 0 1 1-1 6.86"/><path d="M16 7v2h-2"/></svg>',
        settings: '<svg viewBox="0 0 24 24"><path d="M12 3v4"/><path d="M12 17v4"/><path d="M3 12h4"/><path d="M17 12h4"/><circle cx="12" cy="12" r="4"/></svg>',
        user: '<svg viewBox="0 0 24 24"><path d="M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8Z"/><path d="M4 20a8 8 0 0 1 16 0"/></svg>',
        gear: '<svg viewBox="0 0 24 24"><path d="M10.55 2.52h2.9l.43 2.14a7.92 7.92 0 0 1 1.72.71l1.87-1.14 2.05 2.05-1.14 1.87c.29.55.53 1.13.71 1.72l2.14.43v2.9l-2.14.43a7.92 7.92 0 0 1-.71 1.72l1.14 1.87-2.05 2.05-1.87-1.14a7.92 7.92 0 0 1-1.72.71l-.43 2.14h-2.9l-.43-2.14a7.92 7.92 0 0 1-1.72-.71l-1.87 1.14-2.05-2.05 1.14-1.87a7.92 7.92 0 0 1-.71-1.72L2.52 13.45v-2.9l2.14-.43c.18-.59.42-1.17.71-1.72L4.23 6.53l2.05-2.05 1.87 1.14c.55-.29 1.13-.53 1.72-.71zm1.45 6.23a3.25 3.25 0 1 0 0 6.5 3.25 3.25 0 0 0 0-6.5Z"/></svg>',
        restart: '<svg viewBox="0 0 24 24"><path d="M20 12a8 8 0 1 1-2.34-5.66"/><path d="M20 4v6h-6"/><path d="M12 8v5l3 2"/></svg>',
        refresh: '<svg viewBox="0 0 24 24"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 3v6h-6"/></svg>',
        warning: '<svg viewBox="0 0 24 24"><path d="M12 3 2.8 20h18.4z"/><path d="M12 9v5"/><path d="M12 17h.01"/></svg>',
        check: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="m8 12 3 3 6-7"/></svg>',
        download: '<svg viewBox="0 0 24 24"><path d="M12 4v10"/><path d="m7 9 5 5 5-5"/><path d="M5 20h14"/></svg>',
        save: '<svg viewBox="0 0 24 24"><path d="M5 4h11l3 3v13H5z"/><path d="M8 4v6h8V4"/><path d="M9 18h6"/></svg>',
        play: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="m10 8 6 4-6 4z"/></svg>',
        pause: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M10 9v6"/><path d="M14 9v6"/></svg>',
        activity: '<svg viewBox="0 0 24 24"><path d="M4 12h4l2-4 4 8 2-4h4"/></svg>',
        globe: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3a15 15 0 0 1 0 18"/><path d="M12 3a15 15 0 0 0 0 18"/></svg>',
        shield: '<svg viewBox="0 0 24 24"><path d="M12 3 5 6v6c0 4.5 2.9 7.9 7 9 4.1-1.1 7-4.5 7-9V6z"/></svg>',
        key: '<svg viewBox="0 0 24 24"><circle cx="8.5" cy="15.5" r="3.5"/><path d="M12 15.5h8"/><path d="M17 12.5v3"/><path d="M20 13.5v2"/></svg>',
        sparkles: '<svg viewBox="0 0 24 24"><path d="m12 3 1.4 4.6L18 9l-4.6 1.4L12 15l-1.4-4.6L6 9l4.6-1.4z"/><path d="m19 15 .8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8z"/></svg>',
        history: '<svg viewBox="0 0 24 24"><path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/><path d="M12 8v5l3 2"/></svg>',
        terminal: '<svg viewBox="0 0 24 24"><path d="m5 7 4 5-4 5"/><path d="M12 17h7"/><rect x="3" y="4" width="18" height="16" rx="2"/></svg>',
        releases: '<svg viewBox="0 0 24 24"><path d="M6 8h12"/><path d="M6 12h12"/><path d="M6 16h8"/><path d="M4 5h16v14H4z"/></svg>',
        folder: '<svg viewBox="0 0 24 24"><path d="M3 7.5A2.5 2.5 0 0 1 5.5 5H10l2 2h6.5A2.5 2.5 0 0 1 21 9.5v8A2.5 2.5 0 0 1 18.5 20h-13A2.5 2.5 0 0 1 3 17.5z"/></svg>',
        webhook: '<svg viewBox="0 0 24 24"><path d="M8 12a4 4 0 1 1 4 4"/><path d="M16 12a4 4 0 1 0-4 4"/><circle cx="8" cy="12" r="2"/><circle cx="16" cy="12" r="2"/><circle cx="12" cy="16" r="2"/></svg>',
        hammer: '<svg viewBox="0 0 24 24"><path d="m14 6 4 4"/><path d="m11 9 4-4 4 4-4 4"/><path d="M5 21 13 13"/><path d="m4 20 2 2"/></svg>',
        sliders: '<svg viewBox="0 0 24 24"><path d="M4 6h16"/><path d="M4 12h16"/><path d="M4 18h16"/><circle cx="9" cy="6" r="2"/><circle cx="15" cy="12" r="2"/><circle cx="11" cy="18" r="2"/></svg>',
        trash: '<svg viewBox="0 0 24 24"><path d="M4 7h16"/><path d="M10 11v6"/><path d="M14 11v6"/><path d="M6 7l1 13h10l1-13"/><path d="M9 7V4h6v3"/></svg>',
        plus: '<svg viewBox="0 0 24 24"><path d="M12 5v14"/><path d="M5 12h14"/></svg>',
        search: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="6"/><path d="m20 20-4.2-4.2"/></svg>',
        close: '<svg viewBox="0 0 24 24"><path d="M6 6 18 18"/><path d="M18 6 6 18"/></svg>'
      };
      return `<span class="icon">${icons[name] || icons.overview}</span>`;
    }

    function activityTone(activity) {
      switch (activity) {
        case 'succeeded': return 'success';
        case 'failed': return 'danger';
        case 'building': return 'live';
        case 'polling': return 'warning';
        case 'paused': return 'warning';
        case 'manual': return 'neutral';
        default: return '';
      }
    }

    function scheduleToastDismiss() {
      if (state.toastTimerId) {
        window.clearTimeout(state.toastTimerId);
        state.toastTimerId = null;
      }

      if (!state.toasts.length) {
        return;
      }

      state.toastTimerId = window.setTimeout(() => {
        const nextToast = state.toasts.find(toast => !toast.hovered);
        if (!nextToast) {
          scheduleToastDismiss();
          return;
        }
        state.toasts = state.toasts.filter(toast => toast.id !== nextToast.id);
        renderStatus();
        scheduleToastDismiss();
      }, 3200);
    }

    function shortSha(value) {
      return value ? String(value).slice(0, 7) : '';
    }

    function formatDate(value) {
      if (!value) return '';
      const date = new Date(value);
      if (Number.isNaN(date.getTime())) return String(value);
      return new Intl.DateTimeFormat(undefined, {
        dateStyle: 'medium',
        timeStyle: 'short'
      }).format(date);
    }

    function escapeHtml(value) {
      return String(value ?? '')
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
    }

    function escapeHtmlAttr(value) {
      return escapeHtml(value).replaceAll("'", '&#39;');
    }

    function parseEnvironment(text) {
      const raw = (text || '').trim();
      if (!raw) return {};
      const parsed = JSON.parse(raw);
      if (!parsed || Array.isArray(parsed) || typeof parsed !== 'object') {
        throw new Error('Environment must be a JSON object.');
      }
      const output = {};
      for (const [key, value] of Object.entries(parsed)) {
        output[String(key)] = String(value ?? '');
      }
      return output;
    }

    function coerceNumber(value, fallback) {
      const parsed = Number(value);
      return Number.isFinite(parsed) ? parsed : fallback;
    }

    async function securityRequest(url, payload, successMessage) {
      state.securityStatus = '';
      const response = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      });
      if (response.status === 401) {
        window.location.href = '/';
        return null;
      }
      const result = await response.json();
      if (!response.ok || result.ok === false) {
        throw new Error(result.error || 'Security request failed.');
      }
      state.securityStatus = result.message || successMessage || 'Updated.';
      await fetchSecurityState();
      renderModal();
      return result;
    }

    async function inviteAdminFromSettings() {
      const result = await securityRequest('/api/auth/admins/invite', {
        username: securityDraft.inviteUsername
      }, 'Administrator invite created.');
      if (result?.loginURL) {
        state.securityInviteLink = {
          username: result.username,
          url: result.loginURL,
          label: 'Password setup link'
        };
      }
      securityDraft.inviteUsername = '';
      renderModal();
    }

    async function resetAdminFromSettings(username) {
      const result = await securityRequest('/api/auth/admins/reset', { username }, 'Password reset link created.');
      if (result?.loginURL) {
        state.securityInviteLink = {
          username: result.username,
          url: result.loginURL,
          label: 'Password reset link'
        };
      }
      renderModal();
    }

    async function linkGitHubFromSettings() {
      const token = securityDraft.githubToken.trim();
      if (!token) {
        throw new Error('Enter a GitHub token first.');
      }
      await securityRequest('/api/github/link', { token }, 'GitHub account linked.');
      securityDraft.githubToken = '';
      state.githubRepos = [];
      state.githubReposError = '';
      renderModal();
    }

    async function unlinkGitHubFromSettings() {
      await securityRequest('/api/github/unlink', {}, 'GitHub account unlinked.');
      state.githubRepos = [];
      state.selectedGitHubRepoId = null;
      renderModal();
    }

    async function createAPITokenFromSettings() {
      const name = securityDraft.apiTokenName.trim();
      if (!name) {
        throw new Error('Enter a token name first.');
      }
      const expiresInDays = Number(securityDraft.apiTokenExpiresInDays || 0);
      const requestPayload = {
        name,
        scopes: securityDraft.apiTokenScopes || []
      };
      if (Number.isFinite(expiresInDays) && expiresInDays > 0) {
        requestPayload.expiresInDays = Math.round(expiresInDays);
      }
      const result = await securityRequest('/api/auth/tokens', requestPayload, 'API token created.');
      state.securityCreatedToken = result?.token || '';
      securityDraft.apiTokenName = 'automation';
      securityDraft.apiTokenExpiresInDays = '';
      renderModal();
    }

    async function createDeveloperTokenFromSettings() {
      const name = securityDraft.developerTokenName.trim();
      const repositoryID = securityDraft.developerRepositoryID;
      if (!name || !repositoryID) throw new Error('Enter a token name and select a project.');
      const scopes = ['developer-test'];
      if (securityDraft.developerCanPublish) scopes.push('developer-publish');
      if (securityDraft.developerCanImportArchive) scopes.push('developer-archive');
      const result = await securityRequest('/api/auth/tokens', { name, repositoryID, scopes }, 'Developer token created.');
      state.securityCreatedToken = result?.token || '';
      securityDraft.developerTokenName = '';
      securityDraft.developerCanPublish = false;
      securityDraft.developerCanImportArchive = false;
      renderModal();
    }

    async function revokeAPITokenFromSettings(id) {
      await securityRequest('/api/auth/tokens/revoke', { id }, 'API token revoked.');
      if (state.securityCreatedToken) {
        state.securityCreatedToken = '';
      }
      renderModal();
    }

    async function loadGitHubRepositories() {
      state.githubReposLoading = true;
      state.githubReposError = '';
      renderModal();
      try {
        const response = await fetch('/api/github/repositories');
        if (response.status === 401) {
          window.location.href = '/';
          return;
        }
        const payload = await response.json();
        if (!response.ok || payload.ok === false) {
          throw new Error(payload.error || 'Could not load GitHub repositories.');
        }
        state.githubRepos = payload.repositories || [];
        state.selectedGitHubRepoId = state.selectedGitHubRepoId || state.githubRepos[0]?.id || null;
      } catch (error) {
        state.githubReposError = error.message || String(error);
      } finally {
        state.githubReposLoading = false;
        renderModal();
      }
    }

    async function cloneInspectSelectedGitHubRepository() {
      const repo = state.githubRepos.find(item => String(item.id) === String(state.selectedGitHubRepoId));
      if (!repo) {
        throw new Error('Choose a GitHub repository first.');
      }
      const owner = repo.ownerLogin;
      const name = repo.name;
      addRepoDraft.fallbackOwner = owner;
      addRepoDraft.fallbackRepo = name;
      addRepoDraft.fallbackBranch = repo.defaultBranch || 'main';
      addRepoDraft.githubCloneURL = repo.cloneURL || `https://github.com/${owner}/${name}.git`;
      addRepoDraft.localCheckoutPath = addRepoDraft.localCheckoutPath || `~/Developer/${name}`;

      const response = await fetch('/api/github/clone-inspect', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          owner,
          repo: name,
          branch: addRepoDraft.fallbackBranch,
          cloneURL: addRepoDraft.githubCloneURL,
          localCheckoutPath: addRepoDraft.localCheckoutPath
        })
      });
      if (response.status === 401) {
        window.location.href = '/';
        return;
      }
      const payload = await response.json();
      if (payload.snapshot) {
        applySnapshot(payload.snapshot);
      }
      if (!response.ok || payload.ok === false) {
        throw new Error(payload.error || 'Could not clone and inspect repository.');
      }
      state.addRepoInspectionPreview = payload.inspectionPreview || null;
      setStatus({ kind: 'ok', message: payload.message || 'GitHub repository inspected.' });
      renderModal();
    }

    async function registerPasskeyFromDashboard() {
      if (!window.PublicKeyCredential || !navigator.credentials?.create) {
        throw new Error('This browser does not support passkey creation.');
      }
      state.securityStatus = '';
      const beginResponse = await fetch('/api/auth/passkeys/register/begin', { method: 'POST' });
      if (beginResponse.status === 401) {
        window.location.href = '/';
        return;
      }
      const beginPayload = await beginResponse.json();
      if (!beginResponse.ok || beginPayload.ok === false) {
        throw new Error(beginPayload.error || 'Passkey setup failed.');
      }
      const credential = await navigator.credentials.create({
        publicKey: {
          challenge: base64URLToBuffer(beginPayload.challenge),
          rp: { id: beginPayload.rpID, name: beginPayload.rpName },
          user: {
            id: base64URLToBuffer(beginPayload.userID),
            name: beginPayload.userName,
            displayName: beginPayload.userDisplayName
          },
          pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
          timeout: beginPayload.timeoutMilliseconds,
          attestation: 'none',
          authenticatorSelection: {
            residentKey: 'preferred',
            userVerification: 'required'
          },
          excludeCredentials: beginPayload.excludeCredentialIDs.map(id => ({ id: base64URLToBuffer(id), type: 'public-key' }))
        }
      });
      const finishResponse = await fetch('/api/auth/passkeys/register/finish', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          challengeID: beginPayload.challengeID,
          name: '',
          credentialID: bufferToBase64URL(credential.rawId),
          clientDataJSON: bufferToBase64URL(credential.response.clientDataJSON),
          attestationObject: bufferToBase64URL(credential.response.attestationObject)
        })
      });
      const finishPayload = await finishResponse.json();
      if (!finishResponse.ok || finishPayload.ok === false) {
        throw new Error(finishPayload.error || 'Passkey setup failed.');
      }
      state.securityStatus = finishPayload.message || 'Passkey added.';
      await fetchSecurityState();
      renderModal();
    }

    function formatAuditAction(action) {
      return String(action || '')
        .split('.')
        .filter(Boolean)
        .map(part => part.replaceAll('_', ' '))
        .map(part => part.charAt(0).toUpperCase() + part.slice(1))
        .join(' / ');
    }

    function auditIcon(action) {
      if (action.includes('passkey') || action.includes('password')) return 'key';
      if (action.includes('admin')) return 'user';
      if (action.includes('reclone') || action.includes('repository')) return 'repo';
      if (action.includes('release')) return 'releases';
      if (action.includes('poll')) return 'refresh';
      if (action.includes('signing')) return 'shield';
      return 'history';
    }

    function base64URLToBuffer(value) {
      const base64 = value.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((value.length + 3) % 4);
      const binary = atob(base64);
      return Uint8Array.from(binary, char => char.charCodeAt(0));
    }

    function bufferToBase64URL(buffer) {
      const bytes = new Uint8Array(buffer);
      let binary = '';
      bytes.forEach(byte => binary += String.fromCharCode(byte));
      return btoa(binary).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/g, '');
    }

    function buildPayloadConfig() {
      const config = structuredClone(state.draftConfig);
      config.pollIntervalSeconds = coerceNumber(config.pollIntervalSeconds, globalDefaults.pollIntervalSeconds);
      config.generatedDataRetentionCount = Math.max(1, Math.round(coerceNumber(config.generatedDataRetentionCount, globalDefaults.generatedDataRetentionCount)));
      config.autoPauseFailureCount = Math.max(1, Math.round(coerceNumber(config.autoPauseFailureCount, globalDefaults.autoPauseFailureCount)));
      config.webDashboardPort = Math.round(coerceNumber(config.webDashboardPort, globalDefaults.webDashboardPort));
      config.repositories = config.repositories.map(repository => {
        const next = normalizeRepository(repository);
        next.workingDirectory = next.workingDirectory || null;
        next.releaseNotesPath = next.releaseNotesPath || null;
        next.githubTokenEnvVar = next.githubTokenEnvVar || null;
        next.xcode.projectPath = next.xcode.projectPath || null;
        next.xcode.workspacePath = next.xcode.workspacePath || null;
        next.sparkle.appcastURL = next.sparkle.appcastURL || null;
        next.sparkle.betaIconPath = next.sparkle.betaIconPath || null;
        next.notifications.discordWebhookURL = next.notifications.discordWebhookURL || null;
        next.signing.developmentTeam = next.signing.developmentTeam || null;
        next.signing.codeSignIdentity = next.signing.codeSignIdentity || null;
        next.signing.notarizationProfile = next.signing.notarizationProfile || null;
        return next;
      });
      return config;
    }

    async function performErrorSuggestion(action, repoId) {
      switch (action) {
        case 'recloneRepository':
          if (window.confirm('Reclone this repository locally? ShipHook will delete the current checkout folder and clone it again.')) {
            await runCommand({ type: 'recloneRepository', repositoryID: repoId }, 'Repository recloned.');
          }
          break;
        case 'openSigningSettings':
          state.settingsPane = 'signing';
          openSettingsModal();
          break;
        case 'openGeneralSettings':
          state.settingsPane = 'general';
          openSettingsModal();
          break;
        case 'openRepositoryConfiguration':
          state.activePane = 'configuration';
          render();
          resetWorkspaceScroll();
          break;
        default:
          setStatus({ kind: 'info', message: 'No automatic recovery action is available for this suggestion yet.' });
      }
    }

    document.addEventListener('click', async event => {
      const target = event.target.closest('[data-action], [data-select-repo]');
      if (!target) return;
      event.preventDefault();

      const selectedRepo = target.getAttribute('data-select-repo');
      if (selectedRepo) {
        const drawerWasOpen = state.mobileSidebarOpen;
        state.selectedRepoId = selectedRepo;
        state.mobileSidebarOpen = false;
        render();
        if (drawerWasOpen) document.querySelector('.mobile-sidebar-toggle').focus();
        resetWorkspaceScroll();
        return;
      }

      const action = target.getAttribute('data-action');
      try {
        switch (action) {
          case 'set-pane':
            state.activePane = target.dataset.pane;
            render();
            resetWorkspaceScroll();
            break;
          case 'toggle-config-section':
            state.configSections[target.dataset.section] = !state.configSections[target.dataset.section];
            renderConfigurationPane();
            break;
          case 'open-sidebar':
            state.mobileSidebarOpen = true;
            render();
            (document.querySelector('.repo-card.active') ?? document.querySelector('.repo-card'))?.focus();
            break;
          case 'close-sidebar':
            state.mobileSidebarOpen = false;
            render();
            document.querySelector('.mobile-sidebar-toggle').focus();
            break;
          case 'open-settings':
            openSettingsModal();
            break;
          case 'open-settings-pane':
            openSettingsModal(target.dataset.settingsPane || 'general');
            break;
          case 'set-settings-pane':
            state.settingsPane = target.dataset.settingsPane || 'general';
            renderModal();
            if (state.settingsPane === 'account' && !state.securityState && !state.securityLoading) {
              await fetchSecurityState();
              renderModal();
            }
            break;
          case 'close-settings':
            state.settingsModalOpen = false;
            renderModal();
            break;
          case 'open-explorer':
            openExplorerModal(target.dataset.explorer);
            break;
          case 'close-explorer':
            state.explorerModal = null;
            renderModal();
            break;
          case 'open-add-repo':
            state.addRepoWizardOpen = true;
            state.addRepoInspectionPreview = null;
            state.explorerModal = null;
            state.settingsModalOpen = false;
            if (!state.securityState && !state.securityLoading) {
              await fetchSecurityState().catch(() => {});
            }
            renderModal();
            break;
          case 'close-add-repo':
            state.addRepoWizardOpen = false;
            state.addRepoInspectionPreview = null;
            renderModal();
            break;
          case 'inspect-repo':
            await runCommand({
              type: 'inspectRepository',
              inspectionRequest: {
                localCheckoutPath: addRepoDraft.localCheckoutPath,
                fallbackOwner: addRepoDraft.fallbackOwner,
                fallbackRepo: addRepoDraft.fallbackRepo,
                fallbackBranch: addRepoDraft.fallbackBranch
              }
            }, 'Inspection succeeded.');
            renderModal();
            break;
          case 'load-github-repos':
            await loadGitHubRepositories();
            break;
          case 'select-github-repo':
            state.selectedGitHubRepoId = target.dataset.githubRepoId;
            {
              const repo = state.githubRepos.find(item => String(item.id) === String(state.selectedGitHubRepoId));
              if (repo) {
                addRepoDraft.fallbackOwner = repo.ownerLogin;
                addRepoDraft.fallbackRepo = repo.name;
                addRepoDraft.fallbackBranch = repo.defaultBranch || 'main';
                addRepoDraft.githubCloneURL = repo.cloneURL || `https://github.com/${repo.ownerLogin}/${repo.name}.git`;
                addRepoDraft.localCheckoutPath = `~/Developer/${repo.name}`;
              }
            }
            renderModal();
            break;
          case 'clone-inspect-github-repo':
            await cloneInspectSelectedGitHubRepository();
            break;
          case 'confirm-add-repo':
            await runCommand({
              type: 'addRepositoryFromInspection',
              inspectionSubmission: {
                localCheckoutPath: addRepoDraft.localCheckoutPath,
                fallbackOwner: addRepoDraft.fallbackOwner,
                fallbackRepo: addRepoDraft.fallbackRepo,
                fallbackBranch: addRepoDraft.fallbackBranch,
                selectedScheme: addRepoDraft.selectedScheme || null,
                bundleIdentifierOverride: addRepoDraft.bundleIdentifierOverride || null
              }
            }, 'Repository added.');
            state.addRepoWizardOpen = false;
            state.activePane = 'configuration';
            state.addRepoInspectionPreview = null;
            if (state.snapshot?.repositories?.length) {
              state.selectedRepoId = state.snapshot.repositories[state.snapshot.repositories.length - 1].id;
            }
            render();
            break;
          case 'save':
            await runCommand({ type: 'saveConfiguration', configuration: buildPayloadConfig() }, 'Configuration saved.');
            break;
          case 'reload':
            await runCommand({ type: 'reloadConfiguration' }, 'Configuration reloaded.');
            break;
          case 'restart-agent':
            if (window.confirm('Restart the ShipHook agent? The web dashboard will briefly disconnect while the app relaunches.')) {
              await runCommand({ type: 'restartAgent' }, 'Restarting ShipHook.');
            }
            break;
          case 'hard-restart-agent':
            if (window.confirm('Hard restart ShipHook? Use this when the dashboard cannot fetch agent data. The web dashboard will briefly disconnect.')) {
              await hardRestartAgent();
            }
            break;
          case 'retry-agent-state':
            await fetchState({ preserveDraft: true, clearStatus: false });
            break;
          case 'poll-all':
            await runCommand({ type: 'pollAll' }, 'Polling all repositories.');
            break;
          case 'poll-repo':
            await runCommand({ type: 'pollRepository', repositoryID: target.dataset.repoId }, 'Polling repository.');
            break;
          case 'reclone-repo':
            if (window.confirm('Reclone this repository locally? ShipHook will delete the current checkout folder and clone it again.')) {
              await runCommand({ type: 'recloneRepository', repositoryID: target.dataset.repoId }, 'Repository recloned.');
            }
            break;
          case 'error-suggestion':
            await performErrorSuggestion(target.dataset.suggestionAction, target.dataset.repoId);
            break;
          case 'set-repo-enabled':
            await runCommand({
              type: 'setRepositoryEnabled',
              repositoryID: target.dataset.repoId,
              enabled: target.dataset.enabled === 'true'
            }, target.dataset.enabled === 'true' ? 'Repository resumed.' : 'Repository paused.');
            break;
          case 'reset-build':
            await runCommand({ type: 'resetBuildState', repositoryID: target.dataset.repoId }, 'Build state reset.');
            break;
          case 'refresh-releases':
            await runCommand({ type: 'refreshReleases', repositoryID: target.dataset.repoId }, 'Refreshing releases.');
            break;
          case 'remove-repo':
            if (window.confirm('Remove this repository from ShipHook?')) {
              await runCommand({ type: 'removeRepository', repositoryID: target.dataset.repoId }, 'Repository removed.');
            }
            break;
          case 'rollback':
            if (window.confirm(`Rollback to ${target.dataset.tagName}?`)) {
              await runCommand({
                type: 'rollbackRelease',
                repositoryID: target.dataset.repoId,
                tagName: target.dataset.tagName
              }, 'Rollback started.');
            }
            break;
          case 'refresh-signing':
            await runCommand({ type: 'refreshSigningIdentities' }, 'Signing identities refreshed.');
            break;
          case 'store-profile':
            await runCommand({
              type: 'storeNotarizationProfile',
              notarizationProfile: structuredClone(notarizationDraft)
            }, 'Notarization profile stored.');
            notarizationDraft.profileName = '';
            notarizationDraft.appleID = '';
            notarizationDraft.teamID = '';
            notarizationDraft.appSpecificPassword = '';
            render();
            break;
          case 'security-change-password':
            await securityRequest('/api/auth/change-password', {
              currentPassword: securityDraft.currentPassword,
              newPassword: securityDraft.newPassword
            }, 'Password updated.');
            securityDraft.currentPassword = '';
            securityDraft.newPassword = '';
            break;
          case 'security-register-passkey':
            await registerPasskeyFromDashboard();
            break;
          case 'security-link-github':
            await linkGitHubFromSettings();
            break;
          case 'security-unlink-github':
            if (window.confirm('Unlink GitHub from your webUI account?')) {
              await unlinkGitHubFromSettings();
            }
            break;
          case 'security-create-api-token':
            await createAPITokenFromSettings();
            break;
          case 'security-create-developer-token':
            await createDeveloperTokenFromSettings();
            break;
          case 'security-revoke-api-token':
            if (window.confirm('Revoke this API token? Any scripts using it will stop working immediately.')) {
              await revokeAPITokenFromSettings(target.dataset.tokenId);
            }
            break;
          case 'security-invite-admin':
            await inviteAdminFromSettings();
            break;
          case 'security-reset-admin':
            await resetAdminFromSettings(target.dataset.username);
            break;
          case 'security-delete-admin':
            if (window.confirm(`Delete administrator @${target.dataset.username}?`)) {
              await securityRequest('/api/auth/admins/delete', { username: target.dataset.username }, 'Administrator removed.');
            }
            break;
        }
      } catch (error) {
        setStatus({ kind: 'error', message: error.message || String(error) });
        if (state.settingsModalOpen && state.settingsPane === 'account') {
          state.securityStatus = error.message || String(error);
          renderModal();
        }
      }
    });

    document.addEventListener('input', event => {
      const target = event.target;
      const publishFlag = target.getAttribute('data-publish-flag');
      if (publishFlag) {
        const repo = selectedRepoDraft();
        if (!repo) return;
        repo.publishCommand = writePublishCommandFlag(repo.publishCommand, publishFlag, target.value);
        markConfigurationDirty();
        renderOverview();
        renderRepoList();
        renderStatusPane();
        renderBuildsPane();
        renderFloatingSave();
        return;
      }

      if (target.hasAttribute('data-api-token-scope')) {
        const scope = target.getAttribute('data-api-token-scope');
        const scopes = new Set(securityDraft.apiTokenScopes || []);
        if (target.checked) {
          scopes.add(scope);
        } else {
          scopes.delete(scope);
        }
        securityDraft.apiTokenScopes = Array.from(scopes);
        return;
      }

      const field = target.getAttribute('data-field');
      if (!field) return;

      const value = target.type === 'checkbox' ? target.checked : target.value;
      let changedConfiguration = false;

      if (field.startsWith('global.')) {
        updateByPath(state.draftConfig, field.replace('global.', ''), value);
        changedConfiguration = true;
      } else if (field.startsWith('repo.')) {
        const repo = selectedRepoDraft();
        if (!repo) return;
        if (field === 'repo.environment') {
          try {
            repo.environment = parseEnvironment(value);
            target.style.borderColor = '';
          } catch {
            target.style.borderColor = 'rgba(255,109,122,0.8)';
            return;
          }
        } else if (field === 'repo.developerTestBranches') {
          repo.developerTestBranches = value.split(',').map(branch => branch.trim()).filter(Boolean);
        } else if (field === 'repo.releaseNamespace') {
          const defaultFeed = namespace => `https://${repo.owner}.github.io/${repo.repo}${namespace ? '/apps/' + namespace : ''}/appcast.xml`;
          const previous = repo.releaseNamespace || '';
          repo.releaseNamespace = value.trim();
          if (repo.sparkle && (!repo.sparkle.appcastURL || repo.sparkle.appcastURL === defaultFeed(previous))) {
            repo.sparkle.appcastURL = defaultFeed(repo.releaseNamespace);
          }
        } else {
          updateByPath(repo, field.replace('repo.', ''), value);
        }
        changedConfiguration = true;
      } else if (field.startsWith('notary.')) {
        updateByPath(notarizationDraft, field.replace('notary.', ''), value);
      } else if (field.startsWith('addRepo.')) {
        updateByPath(addRepoDraft, field.replace('addRepo.', ''), value);
      } else if (field.startsWith('security.')) {
        updateByPath(securityDraft, field.replace('security.', ''), value);
        return;
      }

      if (changedConfiguration) {
        markConfigurationDirty();
      }
      renderOverview();
      renderRepoList();
      renderStatusPane();
      renderBuildsPane();
      renderConfigurationPane();
      renderFloatingSave();
      renderModal();
    });

    document.addEventListener('change', async event => {
      const target = event.target;
      if (target.hasAttribute('data-field') || target.hasAttribute('data-publish-flag') || target.hasAttribute('data-api-token-scope')) {
        target.dispatchEvent(new Event('input', { bubbles: true }));
      }
      if (target.hasAttribute('data-launch-toggle')) {
        try {
          await runCommand({
            type: 'setLaunchAtLogin',
            enabled: !!target.checked
          }, 'Launch at login updated.');
        } catch (error) {
          setStatus({ kind: 'error', message: error.message || String(error) });
        }
      }
    });

    document.addEventListener('mouseenter', event => {
      const toast = event.target.closest('[data-toast-id]');
      if (!toast) return;
      const targetToast = state.toasts.find(item => item.id === toast.dataset.toastId);
      if (!targetToast) return;
      targetToast.hovered = true;
      scheduleToastDismiss();
    }, true);

    document.addEventListener('mouseleave', event => {
      const toast = event.target.closest('[data-toast-id]');
      if (!toast) return;
      const targetToast = state.toasts.find(item => item.id === toast.dataset.toastId);
      if (!targetToast) return;
      targetToast.hovered = false;
      scheduleToastDismiss();
    }, true);

    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) {
        runAutoRefresh().catch(() => {});
      }
    });

    function updateByPath(root, path, value) {
      const segments = path.split('.');
      let target = root;
      for (let index = 0; index < segments.length - 1; index += 1) {
        const key = segments[index];
        if (target[key] == null || typeof target[key] !== 'object') {
          target[key] = {};
        }
        target = target[key];
      }
      target[segments.at(-1)] = value;
    }

    fetchState({ preserveDraft: false }).then(async () => {
      await fetchSecurityState().catch(() => {});
      renderOverview();
      scheduleAutoRefresh();
    }).catch(error => {
      markAgentUnavailable(error);
      setStatus({ kind: 'error', message: error.message || String(error) });
      scheduleAutoRefresh();
    });
  </script>
</body>
</html>
"""
}

private extension JSONEncoder {
    static var webDashboard: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var webDashboard: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private struct WebDashboardAuthSetupRequest: Codable {
    var username: String
    var password: String
    var publicBaseURL: String?
    var sessionDurationHours: Int?
}

private struct WebDashboardPasswordLoginRequest: Codable {
    var username: String
    var password: String
}

private struct WebDashboardPasswordChangeRequest: Codable {
    var currentPassword: String
    var newPassword: String
}

private struct WebDashboardInviteAcceptanceRequest: Codable {
    var token: String
    var newPassword: String
}

private struct WebDashboardAdminInviteRequest: Codable {
    var username: String
}

private struct WebDashboardAdminResetRequest: Codable {
    var username: String
}

private struct WebDashboardAdminDeleteRequest: Codable {
    var username: String
}

private struct WebDashboardAuthMessageResponse: Codable {
    var ok: Bool
    var message: String?
    var error: String?
    var passkeysAvailable: Bool?
    var requiresPasswordChange: Bool?

    init(ok: Bool, message: String? = nil, error: String? = nil, passkeysAvailable: Bool? = nil, requiresPasswordChange: Bool? = nil) {
        self.ok = ok
        self.message = message
        self.error = error
        self.passkeysAvailable = passkeysAvailable
        self.requiresPasswordChange = requiresPasswordChange
    }
}

private struct WebDashboardAdminLinkResponse: Codable {
    var ok: Bool
    var username: String
    var loginURL: String
    var message: String
}

private struct WebDashboardPasskeyRegistrationOptionsResponse: Codable {
    var ok: Bool
    var challengeID: String
    var challenge: String
    var rpID: String
    var rpName: String
    var userID: String
    var userName: String
    var userDisplayName: String
    var excludeCredentialIDs: [String]
    var timeoutMilliseconds: Int
}

private struct WebDashboardPasskeyAuthenticationOptionsResponse: Codable {
    var ok: Bool
    var challengeID: String
    var challenge: String
    var rpID: String
    var credentialIDs: [String]
    var timeoutMilliseconds: Int
}

private struct WebDashboardFinishPasskeyRegistrationRequest: Codable {
    var challengeID: String
    var name: String?
    var credentialID: String
    var clientDataJSON: String
    var attestationObject: String
}

private struct WebDashboardFinishPasskeyAuthenticationRequest: Codable {
    var challengeID: String
    var credentialID: String
    var clientDataJSON: String
    var authenticatorData: String
    var signature: String
    var userHandle: String?
}

private final class WebDashboardAsyncResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

private final class WebDashboardSecurityController {
    private enum PasswordAlgorithm: String, Codable {
        case legacyIteratedSHA256 = "iterated-sha256"
        case pbkdf2SHA256 = "pbkdf2-sha256"
    }

    enum SecurityError: LocalizedError {
        case bootstrapUnavailable
        case invalidInput(String)
        case weakPassword
        case unauthorized
        case rateLimited
        case passkeysUnavailable(String)
        case invalidCredential

        var errorDescription: String? { userMessage }

        var userMessage: String {
            switch self {
            case .bootstrapUnavailable:
                return "Initial setup is only available from localhost."
            case let .invalidInput(message):
                return message
            case .weakPassword:
                return "Password must be at least 14 characters long."
            case .unauthorized:
                return "Authentication required."
            case .rateLimited:
                return "Too many failed attempts. Try again shortly."
            case let .passkeysUnavailable(message):
                return message
            case .invalidCredential:
                return "The supplied credential could not be verified."
            }
        }

        var statusCode: Int {
            switch self {
            case .rateLimited:
                return 429
            case .bootstrapUnavailable:
                return 403
            case .unauthorized:
                return 401
            default:
                return 400
            }
        }

        var reasonPhrase: String {
            switch self {
            case .rateLimited:
                return "Too Many Requests"
            case .bootstrapUnavailable:
                return "Forbidden"
            case .unauthorized:
                return "Unauthorized"
            default:
                return "Bad Request"
            }
        }
    }

    struct StoredSettings: Codable {
        struct Passkey: Codable {
            var username: String
            var credentialID: String
            var name: String
            var publicKeyX963: String
            var signCount: UInt32
            var addedAt: Date

            enum CodingKeys: String, CodingKey {
                case username
                case credentialID
                case name
                case publicKeyX963
                case signCount
                case addedAt
            }

            init(username: String, credentialID: String, name: String, publicKeyX963: String, signCount: UInt32, addedAt: Date) {
                self.username = username
                self.credentialID = credentialID
                self.name = name
                self.publicKeyX963 = publicKeyX963
                self.signCount = signCount
                self.addedAt = addedAt
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
                credentialID = try container.decode(String.self, forKey: .credentialID)
                name = try container.decode(String.self, forKey: .name)
                publicKeyX963 = try container.decode(String.self, forKey: .publicKeyX963)
                signCount = try container.decode(UInt32.self, forKey: .signCount)
                addedAt = try container.decode(Date.self, forKey: .addedAt)
            }
        }

        struct Admin: Codable {
            var username: String
            var passwordSalt: String?
            var passwordHash: String?
            var passwordIterations: Int?
            var passwordAlgorithm: String?
            var mustChangePassword: Bool
            var passwordSetupToken: String?
            var createdAt: Date
            var githubLogin: String?
            var githubName: String?
            var githubAvatarURL: String?
            var githubProfileURL: String?
            var githubLinkedAt: Date?
        }

        struct APIToken: Codable {
            var id: String
            var username: String
            var name: String
            var prefix: String
            var tokenHash: String
            var scopes: [String]?
            var repositoryID: String?
            var createdAt: Date
            var expiresAt: Date?
            var lastUsedAt: Date?
        }

        var username: String
        var publicBaseURL: String?
        var sessionDurationHours: Int
        var passwordConfigured: Bool
        var passwordSalt: String?
        var passwordHash: String?
        var passwordIterations: Int?
        var passwordAlgorithm: String?
        var admins: [Admin]
        var passkeys: [Passkey]
        var apiTokens: [APIToken]

        enum CodingKeys: String, CodingKey {
            case username
            case publicBaseURL
            case sessionDurationHours
            case passwordConfigured
            case passwordSalt
            case passwordHash
            case passwordIterations
            case passwordAlgorithm
            case admins
            case passkeys
            case apiTokens
        }

        static let empty = StoredSettings(
            username: "admin",
            publicBaseURL: nil,
            sessionDurationHours: 12,
            passwordConfigured: false,
            passwordSalt: nil,
            passwordHash: nil,
            passwordIterations: nil,
            passwordAlgorithm: nil,
            admins: [],
            passkeys: [],
            apiTokens: []
        )

        init(
            username: String,
            publicBaseURL: String?,
            sessionDurationHours: Int,
            passwordConfigured: Bool,
            passwordSalt: String?,
            passwordHash: String?,
            passwordIterations: Int?,
            passwordAlgorithm: String?,
            admins: [Admin],
            passkeys: [Passkey],
            apiTokens: [APIToken]
        ) {
            self.username = username
            self.publicBaseURL = publicBaseURL
            self.sessionDurationHours = sessionDurationHours
            self.passwordConfigured = passwordConfigured
            self.passwordSalt = passwordSalt
            self.passwordHash = passwordHash
            self.passwordIterations = passwordIterations
            self.passwordAlgorithm = passwordAlgorithm
            self.admins = admins
            self.passkeys = passkeys
            self.apiTokens = apiTokens
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedUsername = try container.decodeIfPresent(String.self, forKey: .username) ?? "admin"
            let decodedPasskeys = (try container.decodeIfPresent([Passkey].self, forKey: .passkeys) ?? []).map { passkey in
                var passkey = passkey
                if passkey.username.isEmpty {
                    passkey.username = decodedUsername
                }
                return passkey
            }
            username = decodedUsername
            publicBaseURL = try container.decodeIfPresent(String.self, forKey: .publicBaseURL)
            sessionDurationHours = try container.decodeIfPresent(Int.self, forKey: .sessionDurationHours) ?? 12
            passwordConfigured = try container.decodeIfPresent(Bool.self, forKey: .passwordConfigured) ?? false
            passwordSalt = try container.decodeIfPresent(String.self, forKey: .passwordSalt)
            passwordHash = try container.decodeIfPresent(String.self, forKey: .passwordHash)
            passwordIterations = try container.decodeIfPresent(Int.self, forKey: .passwordIterations)
            passwordAlgorithm = try container.decodeIfPresent(String.self, forKey: .passwordAlgorithm)
            admins = try container.decodeIfPresent([Admin].self, forKey: .admins) ?? []
            passkeys = decodedPasskeys
            apiTokens = try container.decodeIfPresent([APIToken].self, forKey: .apiTokens) ?? []
        }
    }

    private struct PasswordRecord: Codable {
        var salt: String
        var hash: String
        var iterations: Int
        var algorithm: PasswordAlgorithm
    }

    private struct Session {
        var id: String
        var username: String
        var expiresAt: Date
    }

    private struct PendingDeveloperSignIn {
        struct Approval {
            let username: String
            let repositoryID: String
            let name: String
            let scopes: [String]
        }

        let secretHash: String
        let expiresAt: Date
        let setup: DeveloperProjectSetup?
        let preferredProjectID: String?
        var approval: Approval?
        var preparingProject = false
        var setupError: String?
    }

    struct AuditEntry: Codable {
        var id: String
        var occurredAt: Date
        var username: String?
        var action: String
        var detail: String?
        var remoteAddress: String?
        var userAgent: String?
    }

    private enum ChallengeKind {
        case register(sessionID: String, username: String)
        case authenticate
    }

    private struct PendingChallenge {
        var id: String
        var bytes: Data
        var createdAt: Date
        var rpID: String
        var origin: String
        var kind: ChallengeKind
    }

    private let queue = DispatchQueue(label: "ShipHook.WebDashboardSecurity")
    private let settingsURL: URL
    private let auditLogURL: URL
    private let sessionCookieName = "shiphook_session"
    private let defaultsKey = "ShipHook.WebDashboardSecuritySettings"
    private var settings: StoredSettings
    private var didBootstrapThisLaunch = false
    private var sessions: [String: Session] = [:]
    private var developerSignIns: [UUID: PendingDeveloperSignIn] = [:]
    private var challenges: [String: PendingChallenge] = [:]
    private var failuresByKey: [String: [Date]] = [:]
    private var pendingCookieHeaders: [ObjectIdentifier: String] = [:]
    private var auditEntries: [AuditEntry] = []

    init() {
        let baseURL = ConfigStore().appSupportDirectory
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true, attributes: nil)
        settingsURL = baseURL.appendingPathComponent("web-dashboard-security.json")
        auditLogURL = baseURL.appendingPathComponent("web-dashboard-audit-log.json")
        settings = (try? Self.loadSettings(from: settingsURL))
            ?? Self.loadSettingsFromDefaults(defaultsKey: defaultsKey)
            ?? .empty
        auditEntries = (try? Self.loadAuditEntries(from: auditLogURL)) ?? []
        migrateLegacySettingsLocked()
        didBootstrapThisLaunch = settings.passwordConfigured || !settings.admins.isEmpty || !settings.passkeys.isEmpty
    }

    var requiresBootstrap: Bool {
        queue.sync {
            !(didBootstrapThisLaunch || settings.passwordConfigured || !settings.admins.isEmpty || !settings.passkeys.isEmpty)
        }
    }

    var hasRegisteredPasskeys: Bool {
        queue.sync { !settings.passkeys.isEmpty }
    }

    func recentAuditEntries(limit: Int = 80) -> [AuditEntry] {
        queue.sync {
            Array(auditEntries.prefix(max(0, limit)))
        }
    }

    func recordAuditEvent(action: String, detail: String? = nil, request: HttpRequest, username: String? = nil) {
        queue.sync {
            appendAuditEntryLocked(
                username: username,
                action: action,
                detail: detail,
                request: request
            )
        }
    }

    func securityState(request: HttpRequest) throws -> WebDashboardSecurityStateResponse {
        guard isAuthorized(request: request, requiringScope: "tokens") else {
            throw SecurityError.unauthorized
        }
        return queue.sync {
            let currentUsername = currentUsernameUnlocked(request: request) ?? ""
            let admins = settings.admins
                .sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
                .map { admin in
                    WebDashboardSecurityStateResponse.Admin(
                        username: admin.username,
                        mustChangePassword: admin.mustChangePassword,
                        createdAt: admin.createdAt,
                        isCurrentUser: admin.username.caseInsensitiveCompare(currentUsername) == .orderedSame,
                        github: Self.githubProfile(from: admin)
                    )
                }
            let passkeys = settings.passkeys
                .sorted {
                    if $0.username.caseInsensitiveCompare($1.username) == .orderedSame {
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                    return $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending
                }
                .map { passkey in
                    WebDashboardSecurityStateResponse.Passkey(
                        username: passkey.username,
                        name: passkey.name,
                        addedAt: passkey.addedAt
                    )
                }
            let audit = Array(auditEntries.prefix(120)).map { entry in
                WebDashboardSecurityStateResponse.AuditEntry(
                    id: entry.id,
                    occurredAt: entry.occurredAt,
                    username: entry.username,
                    action: entry.action,
                    detail: entry.detail,
                    remoteAddress: entry.remoteAddress
                )
            }
            let apiTokens = settings.apiTokens
                .filter { $0.username.caseInsensitiveCompare(currentUsername) == .orderedSame }
                .sorted { $0.createdAt > $1.createdAt }
                .map { token in
                    WebDashboardSecurityStateResponse.APIToken(
                        id: token.id,
                        name: token.name,
                        prefix: token.prefix,
                        scopes: token.scopes,
                        repositoryID: token.repositoryID,
                        createdAt: token.createdAt,
                        expiresAt: token.expiresAt,
                        lastUsedAt: token.lastUsedAt
                    )
                }
            return WebDashboardSecurityStateResponse(
                ok: true,
                currentUsername: currentUsername,
                currentGitHub: adminLocked(username: currentUsername).flatMap(Self.githubProfile(from:)),
                admins: admins,
                passkeys: passkeys,
                apiTokens: apiTokens,
                auditEntries: audit
            )
        }
    }

    func isBootstrapRequestAllowed(request: HttpRequest) -> Bool {
        let host = header("host", in: request)?.split(separator: ":").first.map(String.init)?.lowercased()
        let address = request.address?.lowercased() ?? ""
        return (host == "localhost" || host == "127.0.0.1") && (address == "127.0.0.1" || address == "::1" || address == "localhost")
    }

    func isAuthorized(request: HttpRequest, requiringScope scope: String? = nil) -> Bool {
        queue.sync {
            pruneExpiredSessionsLocked()
            if bearerUsernameLocked(request: request, requiringScope: scope) != nil {
                return true
            }
            guard let sessionID = sessionID(from: request),
                  let session = sessions[sessionID],
                  session.expiresAt > Date() else {
                return false
            }
            guard isSafeMethod(request) || hasSameOriginMutationHeader(request) else {
                appendAuditEntryLocked(
                    username: session.username,
                    action: "security.csrf.rejected",
                    detail: "\(request.method) \(request.path)",
                    request: request
                )
                return false
            }
            sessions[sessionID]?.expiresAt = Date().addingTimeInterval(TimeInterval(max(1, settings.sessionDurationHours)) * 3600)
            return true
        }
    }

    func createAPIToken(using payload: WebDashboardAPITokenCreateRequest, request: HttpRequest) throws -> WebDashboardAPITokenCreateResponse {
        guard isAuthorized(request: request, requiringScope: "tokens") else {
            throw SecurityError.unauthorized
        }
        let name = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw SecurityError.invalidInput("Token name is required.")
        }
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request) else {
                throw SecurityError.unauthorized
            }
            let scopes = Self.normalizedTokenScopes(payload.scopes)
            if payload.scopes != nil, scopes?.isEmpty != false {
                throw SecurityError.invalidInput("Select at least one valid token permission.")
            }
            let developerScopes = Set(["developer-test", "developer-publish", "developer-archive", "developer-worktree"])
            let selected = Set(scopes ?? [])
            if payload.repositoryID != nil {
                guard selected.contains("developer-test"), selected.isSubset(of: developerScopes) else {
                    throw SecurityError.invalidInput("Project tokens can only be used for developer builds and releases.")
                }
            } else if !selected.isDisjoint(with: developerScopes) {
                throw SecurityError.invalidInput("Select a project for this developer token.")
            }
            let expiresAt = Self.expiryDate(explicit: payload.expiresAt, days: payload.expiresInDays)
            return try issueAPITokenLocked(
                name: name, username: username, scopes: scopes, repositoryID: payload.repositoryID,
                expiresAt: expiresAt, request: request
            )
        }
    }

    private func issueAPITokenLocked(name: String, username: String, scopes: [String]?, repositoryID: String?, expiresAt: Date?, request: HttpRequest) throws -> WebDashboardAPITokenCreateResponse {
        let token = "shiphook_\(randomData(length: 32).base64URLEncodedString())"
        let record = StoredSettings.APIToken(
            id: UUID().uuidString,
            username: username,
            name: name,
            prefix: String(token.prefix(18)),
            tokenHash: Self.apiTokenHash(token),
            scopes: scopes,
            repositoryID: repositoryID,
            createdAt: Date(),
            expiresAt: expiresAt,
            lastUsedAt: nil
        )
        settings.apiTokens.append(record)
        do {
            try persistSettingsLocked()
        } catch {
            settings.apiTokens.removeLast()
            throw error
        }
        appendAuditEntryLocked(username: username, action: "api_token.created", detail: name, request: request)
        return WebDashboardAPITokenCreateResponse(
            ok: true,
            id: record.id,
            name: record.name,
            prefix: record.prefix,
            token: token,
            message: "API token created. Copy it now; ShipHook will not show it again."
        )
    }

    func beginDeveloperSignIn(setup: DeveloperProjectSetup? = nil, preferredProjectID: String? = nil) throws -> DeveloperSignInChallenge {
        try queue.sync {
            guard !settings.admins.isEmpty else {
                throw SecurityError.invalidInput("Create a web account in ShipHook → Settings → Automation → Web Accounts on the build Mac, then try again.")
            }
            let now = Date()
            developerSignIns = developerSignIns.filter { $0.value.expiresAt > now }
            guard developerSignIns.count < 64 else { throw SecurityError.rateLimited }
            let id = UUID()
            let secret = UUID().uuidString + UUID().uuidString
            developerSignIns[id] = PendingDeveloperSignIn(
                secretHash: Self.apiTokenHash(secret), expiresAt: now.addingTimeInterval(600), setup: setup,
                preferredProjectID: preferredProjectID
            )
            return DeveloperSignInChallenge(id: id, secret: secret, verificationCode: String(id.uuidString.prefix(6)))
        }
    }

    func isPendingDeveloperSignIn(_ id: UUID) -> Bool {
        queue.sync {
            guard let signIn = developerSignIns[id] else { return false }
            return signIn.expiresAt > Date() && signIn.approval == nil && !signIn.preparingProject && signIn.setupError == nil
        }
    }

    func developerProjectSetup(_ id: UUID) -> DeveloperProjectSetup? {
        queue.sync { developerSignIns[id]?.setup }
    }

    func developerPreferredProjectID(_ id: UUID) -> String? {
        queue.sync { developerSignIns[id]?.preferredProjectID }
    }

    func reserveDeveloperSetup(_ id: UUID, request: HttpRequest) throws -> String {
        try queue.sync {
            guard let username = developerBrowserUsernameLocked(request: request),
                  adminLocked(username: username)?.mustChangePassword == false else { throw SecurityError.unauthorized }
            guard var signIn = developerSignIns[id], signIn.setup != nil, signIn.expiresAt > Date(),
                  signIn.approval == nil, !signIn.preparingProject, signIn.setupError == nil else {
                throw SecurityError.invalidInput("Project setup was already started or expired. Return to ShipHook Developer.")
            }
            signIn.preparingProject = true
            developerSignIns[id] = signIn
            appendAuditEntryLocked(username: username, action: "developer.setup.approved", detail: signIn.setup?.slug, request: request)
            return username
        }
    }

    func finishDeveloperSetup(_ id: UUID, username: String, result: Result<DeveloperProject, Error>) {
        queue.sync {
            guard var signIn = developerSignIns[id], signIn.preparingProject else { return }
            signIn.preparingProject = false
            switch result {
            case let .success(project):
                signIn.approval = projectApproval(project, username: username)
            case let .failure(error):
                signIn.setupError = error.localizedDescription
            }
            developerSignIns[id] = signIn
        }
    }

    private func projectApproval(_ project: DeveloperProject, username: String) -> PendingDeveloperSignIn.Approval {
        var scopes = ["developer-test"]
        if project.canPublish { scopes.append("developer-publish") }
        if project.canImportArchive { scopes.append("developer-archive") }
        if project.canRunWorkingCopy == true { scopes.append("developer-worktree") }
        return .init(username: username, repositoryID: project.id, name: "ShipHook Developer · \(project.name)", scopes: scopes)
    }

    func developerBrowserUsername(request: HttpRequest) -> String? {
        queue.sync { developerBrowserUsernameLocked(request: request) }
    }

    private func developerBrowserUsernameLocked(request: HttpRequest) -> String? {
        guard let id = sessionID(from: request), let session = sessions[id], session.expiresAt > Date(),
              adminLocked(username: session.username) != nil,
              isSafeMethod(request) || hasSameOriginMutationHeader(request) else { return nil }
        return session.username
    }

    func approveDeveloperSignIn(_ id: UUID, project: DeveloperProject, request: HttpRequest) throws {
        try queue.sync {
            guard let username = developerBrowserUsernameLocked(request: request),
                  adminLocked(username: username)?.mustChangePassword == false else {
                throw SecurityError.unauthorized
            }
            guard var signIn = developerSignIns[id], signIn.expiresAt > Date(), signIn.approval == nil else {
                throw SecurityError.invalidInput("This sign-in request has expired. Start again in ShipHook Developer.")
            }
            guard signIn.setup == nil else { throw SecurityError.unauthorized }
            signIn.approval = projectApproval(project, username: username)
            developerSignIns[id] = signIn
            appendAuditEntryLocked(username: username, action: "developer.sign_in.approved", detail: project.id, request: request)
        }
    }

    func completeDeveloperSignIn(_ exchange: DeveloperSignInExchange, request: HttpRequest) throws -> DeveloperSignInResult {
        try queue.sync {
            guard let signIn = matchingDeveloperSignInLocked(exchange) else {
                throw SecurityError.invalidInput("This sign-in request has expired. Start again in ShipHook Developer.")
            }
            if let message = signIn.setupError {
                developerSignIns.removeValue(forKey: exchange.id)
                throw SecurityError.invalidInput(message)
            }
            guard let approval = signIn.approval else {
                return DeveloperSignInResult(token: nil, message: signIn.preparingProject ? "Preparing the build Mac checkout…" : nil)
            }
            guard adminLocked(username: approval.username)?.mustChangePassword == false else {
                developerSignIns.removeValue(forKey: exchange.id)
                throw SecurityError.unauthorized
            }
            let token = try issueAPITokenLocked(
                name: approval.name, username: approval.username, scopes: approval.scopes,
                repositoryID: approval.repositoryID, expiresAt: Self.expiryDate(explicit: nil, days: 90), request: request
            ).token
            developerSignIns.removeValue(forKey: exchange.id)
            return DeveloperSignInResult(token: token)
        }
    }

    func cancelDeveloperSignIn(_ exchange: DeveloperSignInExchange) {
        queue.sync {
            guard matchingDeveloperSignInLocked(exchange) != nil else { return }
            developerSignIns.removeValue(forKey: exchange.id)
        }
    }

    private func matchingDeveloperSignInLocked(_ exchange: DeveloperSignInExchange) -> PendingDeveloperSignIn? {
        guard let signIn = developerSignIns[exchange.id], signIn.expiresAt > Date(),
              constantTimeEquals(Data(signIn.secretHash.utf8), Data(Self.apiTokenHash(exchange.secret).utf8)) else { return nil }
        return signIn
    }

    func revokeAPIToken(using payload: WebDashboardAPITokenDeleteRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        guard isAuthorized(request: request, requiringScope: "tokens") else {
            throw SecurityError.unauthorized
        }
        let tokenID = payload.id.trimmingCharacters(in: .whitespacesAndNewlines)
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request) else {
                throw SecurityError.unauthorized
            }
            guard let token = settings.apiTokens.first(where: { $0.id == tokenID && $0.username.caseInsensitiveCompare(username) == .orderedSame }) else {
                throw SecurityError.invalidInput("API token not found.")
            }
            settings.apiTokens.removeAll { $0.id == tokenID && $0.username.caseInsensitiveCompare(username) == .orderedSame }
            try persistSettingsLocked()
            appendAuditEntryLocked(username: username, action: "api_token.revoked", detail: token.name, request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "API token revoked.", passkeysAvailable: !settings.passkeys.isEmpty)
        }
    }

    func pendingCookieHeader(for request: HttpRequest) -> String? {
        queue.sync {
            pendingCookieHeaders.removeValue(forKey: ObjectIdentifier(request))
        }
    }

    func logout(request: HttpRequest) {
        queue.sync {
            let username = currentUsernameUnlocked(request: request)
            if let sessionID = sessionID(from: request) {
                sessions.removeValue(forKey: sessionID)
            }
            pendingCookieHeaders[ObjectIdentifier(request)] = cookieHeader(value: "", expiresAt: Date(timeIntervalSince1970: 0), secure: isSecureRequest(request))
            appendAuditEntryLocked(username: username, action: "auth.logout", detail: nil, request: request)
        }
    }

    func completeBootstrap(using payload: WebDashboardAuthSetupRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        guard isBootstrapRequestAllowed(request: request) else {
            throw SecurityError.bootstrapUnavailable
        }

        let username = payload.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = payload.password
        guard !username.isEmpty else {
            throw SecurityError.invalidInput("Username is required.")
        }
        guard password.count >= 14 else {
            throw SecurityError.weakPassword
        }

        return try queue.sync {
            guard !didBootstrapThisLaunch, settings.admins.isEmpty, !settings.passwordConfigured else {
                throw SecurityError.bootstrapUnavailable
            }
            settings.username = username
            settings.publicBaseURL = normalizedBaseURL(payload.publicBaseURL)
            settings.sessionDurationHours = max(1, payload.sessionDurationHours ?? 12)
            try storePasswordLocked(password, for: username, mustChangePassword: false, passwordSetupToken: nil)
            settings.passwordConfigured = true
            try persistSettingsLocked()
            didBootstrapThisLaunch = true
            let sessionID = createSessionLocked(username: username, request: request)
            _ = sessionID
            appendAuditEntryLocked(username: username, action: "bootstrap.completed", detail: "Initial administrator created.", request: request)
            return WebDashboardAuthMessageResponse(
                ok: true,
                message: "Administrator account created.",
                passkeysAvailable: !settings.passkeys.isEmpty
            )
        }
    }

    func login(using payload: WebDashboardPasswordLoginRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        let username = payload.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(username.lowercased())|\(request.address ?? "")"
        return try queue.sync {
            guard !isRateLimitedLocked(for: key) else {
                appendAuditEntryLocked(username: username.isEmpty ? nil : username, action: "auth.login.rate_limited", detail: nil, request: request)
                throw SecurityError.rateLimited
            }
            guard let admin = adminLocked(username: username),
                  let record = try? loadPasswordRecordLocked(for: username),
                  verifyPassword(payload.password, record: record) else {
                registerFailureLocked(for: key)
                appendAuditEntryLocked(username: username.isEmpty ? nil : username, action: "auth.login.failed", detail: nil, request: request)
                throw SecurityError.invalidCredential
            }
            failuresByKey.removeValue(forKey: key)
            _ = createSessionLocked(username: username, request: request)
            appendAuditEntryLocked(username: username, action: "auth.login.password", detail: nil, request: request)
            return WebDashboardAuthMessageResponse(
                ok: true,
                message: "Signed in.",
                passkeysAvailable: !settings.passkeys.isEmpty,
                requiresPasswordChange: admin.mustChangePassword
            )
        }
    }

    func changePassword(using payload: WebDashboardPasswordChangeRequest, request: HttpRequest) throws {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        guard payload.newPassword.count >= 14 else {
            throw SecurityError.weakPassword
        }
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request),
                  let record = try? loadPasswordRecordLocked(for: username),
                  verifyPassword(payload.currentPassword, record: record) else {
                throw SecurityError.invalidCredential
            }
            try storePasswordLocked(payload.newPassword, for: username, mustChangePassword: false, passwordSetupToken: nil)
            settings.passwordConfigured = true
            try persistSettingsLocked()
            appendAuditEntryLocked(username: username, action: "auth.password.changed", detail: nil, request: request)
        }
    }

    func acceptInvite(using payload: WebDashboardInviteAcceptanceRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        let token = payload.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw SecurityError.invalidCredential
        }
        guard payload.newPassword.count >= 14 else {
            throw SecurityError.weakPassword
        }
        return try queue.sync {
            guard let admin = settings.admins.first(where: { $0.passwordSetupToken == token }) else {
                throw SecurityError.invalidCredential
            }
            try storePasswordLocked(payload.newPassword, for: admin.username, mustChangePassword: false, passwordSetupToken: nil)
            settings.passwordConfigured = true
            try persistSettingsLocked()
            _ = createSessionLocked(username: admin.username, request: request)
            appendAuditEntryLocked(username: admin.username, action: "auth.invite.accepted", detail: "Password set from invite/reset link.", request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "Password set. Signed in.", passkeysAvailable: !settings.passkeys.isEmpty)
        }
    }

    func inviteAdmin(username rawUsername: String, request: HttpRequest) throws -> WebDashboardAdminLinkResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        return try queue.sync {
            let (username, setupToken) = try createAdminInviteLocked(rawUsername)
            appendAuditEntryLocked(username: currentUsernameUnlocked(request: request), action: "admin.invited", detail: "@\(username)", request: request)
            return WebDashboardAdminLinkResponse(
                ok: true,
                username: username,
                loginURL: inviteURLLocked(for: setupToken, request: request),
                message: "Administrator invite created."
            )
        }
    }

    func desktopWebAccounts() -> [DesktopWebAccount] {
        queue.sync {
            settings.admins.map {
                DesktopWebAccount(username: $0.username, needsSetup: $0.mustChangePassword || $0.passwordHash == nil)
            }.sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
        }
    }

    func inviteDesktopWebAccount(username: String, baseURL: String?, localURL: String) throws -> URL {
        try queue.sync {
            let supplied = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = supplied.flatMap { $0.isEmpty ? nil : $0 } ?? settings.publicBaseURL ?? localURL
            guard let url = ShipHookServerAddress.url(address),
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw SecurityError.invalidInput("Enter the dashboard’s HTTPS URL or its local HTTP address.")
            }
            let (name, setupToken) = try createAdminInviteLocked(username)
            components.queryItems = [URLQueryItem(name: "invite", value: setupToken)]
            appendAuditEntryLocked(username: nil, action: "admin.invited", detail: "@\(name) from the Mac app", request: nil)
            guard let url = components.url else {
                throw SecurityError.invalidInput("The dashboard URL is invalid.")
            }
            return url
        }
    }

    private func createAdminInviteLocked(_ rawUsername: String) throws -> (String, String) {
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else {
            throw SecurityError.invalidInput("Username is required.")
        }
        guard adminLocked(username: username) == nil else {
            throw SecurityError.invalidInput("That username already exists.")
        }
        let setupToken = randomData(length: 24).base64URLEncodedString()
        let previous = settings
        try storePasswordLocked("", for: username, mustChangePassword: true, passwordSetupToken: setupToken, generatePasswordHash: false)
        do {
            try persistSettingsLocked()
        } catch {
            settings = previous
            throw error
        }
        return (username, setupToken)
    }

    func createPasswordResetLink(for rawUsername: String, request: HttpRequest) throws -> WebDashboardAdminLinkResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return try queue.sync {
            guard adminLocked(username: username) != nil else {
                throw SecurityError.invalidInput("That administrator does not exist.")
            }
            let setupToken = randomData(length: 24).base64URLEncodedString()
            try storePasswordSetupTokenLocked(setupToken, for: username, mustChangePassword: true)
            sessions = sessions.filter { $0.value.username.caseInsensitiveCompare(username) != .orderedSame }
            try persistSettingsLocked()
            appendAuditEntryLocked(username: currentUsernameUnlocked(request: request), action: "admin.password_reset_link.created", detail: "@\(username)", request: request)
            return WebDashboardAdminLinkResponse(
                ok: true,
                username: username,
                loginURL: inviteURLLocked(for: setupToken, request: request),
                message: "Password reset link created."
            )
        }
    }

    func deleteAdmin(username rawUsername: String, request: HttpRequest) throws {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return try queue.sync {
            guard let currentUsername = currentUsernameUnlocked(request: request) else {
                throw SecurityError.unauthorized
            }
            guard currentUsername.caseInsensitiveCompare(username) != .orderedSame else {
                throw SecurityError.invalidInput("You cannot delete the currently signed-in administrator.")
            }
            guard settings.admins.contains(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) else {
                throw SecurityError.invalidInput("That administrator does not exist.")
            }
            guard settings.admins.count > 1 else {
                throw SecurityError.invalidInput("ShipHook must keep at least one administrator.")
            }
            settings.admins.removeAll { $0.username.caseInsensitiveCompare(username) == .orderedSame }
            settings.passkeys.removeAll { $0.username.caseInsensitiveCompare(username) == .orderedSame }
            sessions = sessions.filter { $0.value.username.caseInsensitiveCompare(username) != .orderedSame }
            try persistSettingsLocked()
            appendAuditEntryLocked(username: currentUsername, action: "admin.deleted", detail: "@\(username)", request: request)
        }
    }

    func linkGitHubProfile(_ profile: GitHubAuthenticatedUser, token: String, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request),
                  let index = settings.admins.firstIndex(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) else {
                throw SecurityError.unauthorized
            }
            try Self.storeGitHubToken(token, for: username)
            settings.admins[index].githubLogin = profile.login
            settings.admins[index].githubName = profile.name
            settings.admins[index].githubAvatarURL = profile.avatarURL?.absoluteString
            settings.admins[index].githubProfileURL = profile.profileURL?.absoluteString
            settings.admins[index].githubLinkedAt = Date()
            try persistSettingsLocked()
            appendAuditEntryLocked(username: username, action: "account.github.linked", detail: "@\(profile.login)", request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "Linked GitHub account @\(profile.login).")
        }
    }

    func unlinkGitHubProfile(request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request),
                  let index = settings.admins.firstIndex(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) else {
                throw SecurityError.unauthorized
            }
            let oldLogin = settings.admins[index].githubLogin
            settings.admins[index].githubLogin = nil
            settings.admins[index].githubName = nil
            settings.admins[index].githubAvatarURL = nil
            settings.admins[index].githubProfileURL = nil
            settings.admins[index].githubLinkedAt = nil
            try Self.deleteGitHubToken(for: username)
            try persistSettingsLocked()
            appendAuditEntryLocked(username: username, action: "account.github.unlinked", detail: oldLogin.map { "@\($0)" }, request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "GitHub account unlinked.")
        }
    }

    func githubTokenForCurrentUser(request: HttpRequest) throws -> String {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        return try queue.sync {
            guard let username = currentUsernameUnlocked(request: request) else {
                throw SecurityError.unauthorized
            }
            guard let token = try Self.loadGitHubToken(for: username), !token.isEmpty else {
                throw SecurityError.invalidInput("Link your GitHub account first.")
            }
            return token
        }
    }

    func beginPasskeyRegistration(request: HttpRequest) throws -> WebDashboardPasskeyRegistrationOptionsResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        let rp = try relyingParty(for: request)
        return try queue.sync {
            guard let sessionID = sessionID(from: request),
                  let username = currentUsernameUnlocked(request: request),
                  let admin = adminLocked(username: username) else {
                throw SecurityError.unauthorized
            }
            let challenge = randomData(length: 32)
            let challengeID = UUID().uuidString.lowercased()
            challenges[challengeID] = PendingChallenge(
                id: challengeID,
                bytes: challenge,
                createdAt: Date(),
                rpID: rp.id,
                origin: rp.origin,
                kind: .register(sessionID: sessionID, username: username)
            )
            return WebDashboardPasskeyRegistrationOptionsResponse(
                ok: true,
                challengeID: challengeID,
                challenge: challenge.base64URLEncodedString(),
                rpID: rp.id,
                rpName: "ShipHook",
                userID: Data(admin.username.utf8).base64URLEncodedString(),
                userName: admin.username,
                userDisplayName: admin.username,
                excludeCredentialIDs: settings.passkeys.filter { $0.username.caseInsensitiveCompare(username) == .orderedSame }.map(\.credentialID),
                timeoutMilliseconds: 60_000
            )
        }
    }

    func finishPasskeyRegistration(using payload: WebDashboardFinishPasskeyRegistrationRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        guard isAuthorized(request: request, requiringScope: "admin") else {
            throw SecurityError.unauthorized
        }
        return try queue.sync {
            guard let challenge = challenges.removeValue(forKey: payload.challengeID) else {
                throw SecurityError.invalidCredential
            }
            guard case let .register(expectedSessionID, username) = challenge.kind,
                  expectedSessionID == sessionID(from: request) else {
                throw SecurityError.invalidCredential
            }

            let clientData = try decodeClientData(from: payload.clientDataJSON, expectedType: "webauthn.create", challenge: challenge)
            _ = clientData
            let attestation = try Data(base64URLString: payload.attestationObject)
            let registration = try parseRegistration(attestationObject: attestation, expectedRPID: challenge.rpID)
            settings.passkeys.removeAll { $0.credentialID == registration.credentialID.base64URLEncodedString() }
            settings.passkeys.append(
                StoredSettings.Passkey(
                    username: username,
                    credentialID: registration.credentialID.base64URLEncodedString(),
                    name: (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? payload.name! : "Passkey"),
                    publicKeyX963: registration.publicKeyX963.base64URLEncodedString(),
                    signCount: registration.signCount,
                    addedAt: Date()
                )
            )
            try persistSettingsLocked()
            appendAuditEntryLocked(username: username, action: "auth.passkey.added", detail: payload.name?.trimmingCharacters(in: .whitespacesAndNewlines), request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "Passkey added.", passkeysAvailable: true)
        }
    }

    func beginPasskeyAuthentication(request: HttpRequest) throws -> WebDashboardPasskeyAuthenticationOptionsResponse {
        let rp = try relyingParty(for: request)
        return try queue.sync {
            guard !settings.passkeys.isEmpty else {
                throw SecurityError.passkeysUnavailable("No passkeys are registered yet.")
            }
            let challengeBytes = randomData(length: 32)
            let challengeID = UUID().uuidString.lowercased()
            challenges[challengeID] = PendingChallenge(
                id: challengeID,
                bytes: challengeBytes,
                createdAt: Date(),
                rpID: rp.id,
                origin: rp.origin,
                kind: .authenticate
            )
            return WebDashboardPasskeyAuthenticationOptionsResponse(
                ok: true,
                challengeID: challengeID,
                challenge: challengeBytes.base64URLEncodedString(),
                rpID: rp.id,
                credentialIDs: settings.passkeys.map(\.credentialID),
                timeoutMilliseconds: 60_000
            )
        }
    }

    func finishPasskeyAuthentication(using payload: WebDashboardFinishPasskeyAuthenticationRequest, request: HttpRequest) throws -> WebDashboardAuthMessageResponse {
        try queue.sync {
            guard let challenge = challenges.removeValue(forKey: payload.challengeID) else {
                throw SecurityError.invalidCredential
            }
            _ = try decodeClientData(from: payload.clientDataJSON, expectedType: "webauthn.get", challenge: challenge)
            guard let index = settings.passkeys.firstIndex(where: { $0.credentialID == payload.credentialID }) else {
                throw SecurityError.invalidCredential
            }
            let authenticatorData = try Data(base64URLString: payload.authenticatorData)
            let signature = try Data(base64URLString: payload.signature)
            try verifyAssertion(
                authenticatorData: authenticatorData,
                clientDataJSONBase64URL: payload.clientDataJSON,
                signatureDER: signature,
                expectedRPID: challenge.rpID,
                passkey: settings.passkeys[index]
            )
            let signCount = readAssertionSignCount(authenticatorData)
            if signCount > settings.passkeys[index].signCount {
                settings.passkeys[index].signCount = signCount
                try persistSettingsLocked()
            }
            _ = createSessionLocked(username: settings.passkeys[index].username, request: request)
            appendAuditEntryLocked(username: settings.passkeys[index].username, action: "auth.login.passkey", detail: settings.passkeys[index].name, request: request)
            return WebDashboardAuthMessageResponse(ok: true, message: "Signed in with passkey.", passkeysAvailable: true)
        }
    }

    func setupPageHTML() -> String {
        pageHTML(
            title: "ShipHook Setup",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <div class="auth-eyebrow">Initial Setup</div>
                <h1>Create admin access</h1>
                <p class="auth-lead">Set up the first administrator from localhost. After this, every dashboard request requires authentication.</p>
              </div>
              <section class="auth-section auth-section-accent">
                <form id="setup-form" method="post" action="/api/auth/setup">
                  <label>Username<input name="username" value="admin" autocomplete="username"></label>
                  <label>Password<input type="password" name="password" autocomplete="new-password"></label>
                  <label>Public Base URL<input name="publicBaseURL" placeholder="https://shiphook.example.com"></label>
                  <label>Session Duration (Hours)<input name="sessionDurationHours" type="number" min="1" max="168" value="12"></label>
                  <button type="submit">Create Administrator</button>
                </form>
              </section>
              <p class="note auth-footnote">Passwords are stored as salted hashes. Passkeys can be added afterwards from Account &amp; Security.</p>
              <div id="status" class="status"></div>
            </div>
            <script>
              document.getElementById('setup-form').addEventListener('submit', async event => {
                event.preventDefault();
                const form = new FormData(event.currentTarget);
                const requestPayload = Object.fromEntries(form.entries());
                requestPayload.sessionDurationHours = Number(requestPayload.sessionDurationHours || 12);
                const response = await fetch('/api/auth/setup', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify(requestPayload)
                });
                const responsePayload = await response.json();
                if (!response.ok || responsePayload.ok === false) {
                  document.getElementById('status').textContent = responsePayload.error || 'Setup failed.';
                  return;
                }
                window.location.href = '/';
              });
            </script>
            """
        )
    }

    func bootstrapLockedPageHTML() -> String {
        pageHTML(
            title: "ShipHook Setup Locked",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <div class="auth-eyebrow">Local Access Required</div>
                <h1>Finish setup on this Mac</h1>
                <p class="auth-lead">Authentication has not been configured yet. Open the dashboard from <code>http://localhost</code> on this machine to complete the initial setup.</p>
              </div>
            </div>
            """
        )
    }

    func inviteAcceptancePageHTML(username: String, token: String) -> String {
        pageHTML(
            title: "ShipHook Invite",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <div class="auth-eyebrow">Administrator Invite</div>
                <h1>Set your password</h1>
                <p class="auth-lead">Finish account setup for @\(escapeHTML(username)) and continue straight to the dashboard.</p>
              </div>
              <section class="auth-section auth-section-accent">
                <form id="invite-accept-form" method="post" action="/api/auth/invite/accept">
                  <input type="hidden" name="token" value="\(escapeHTML(token))">
                  <label>Username<input value="\(escapeHTML(username))" disabled></label>
                  <label>New Password<input type="password" name="newPassword" autocomplete="new-password"></label>
                  <button type="submit">Set Password</button>
                </form>
              </section>
              <div id="status" class="status"></div>
            </div>
            <script>
              const statusNode = document.getElementById('status');
              document.getElementById('invite-accept-form').addEventListener('submit', async event => {
                event.preventDefault();
                const payload = Object.fromEntries(new FormData(event.currentTarget).entries());
                const response = await fetch('/api/auth/invite/accept', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify(payload)
                });
                const result = await response.json();
                if (!response.ok || result.ok === false) {
                  statusNode.textContent = result.error || 'Could not complete setup.';
                  return;
                }
                window.location.href = '/';
              });
            </script>
            """
        )
    }

    func loginPageHTML(passkeysAvailable: Bool, developerSignInID: UUID? = nil) -> String {
        let destinations = DeveloperSignInLinks(id: developerSignInID)
        let passkeyButton = passkeysAvailable ? "<button type=\"button\" id=\"passkey-button\" class=\"secondary\">Sign In With Passkey</button>" : ""
        return pageHTML(
            title: "ShipHook Login",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <div class="auth-eyebrow">Authentication</div>
                <h1>Login</h1>
                <p class="auth-lead">\(developerSignInID == nil ? "Sign in to manage repositories, releases, and build automation." : "Sign in with your ShipHook account to connect the Mac app.")</p>
              </div>
              <section class="auth-section auth-section-accent">
                <form id="login-form" method="post" action="\(destinations.login)">
                  <label>Username<input name="username" value="" autocomplete="username"></label>
                  <label>Password<input type="password" name="password" autocomplete="current-password"></label>
                  <div class="auth-actions">
                    <button type="submit">Sign In</button>
                    \(passkeyButton)
                  </div>
                </form>
              </section>
              <div id="status" class="status"></div>
            </div>
            <script>
              const statusNode = document.getElementById('status');
              document.getElementById('login-form').addEventListener('submit', async event => {
                event.preventDefault();
                const form = event.currentTarget;
                const button = form.querySelector('button[type="submit"]');
                if (button.disabled) return;
                button.disabled = true;
                statusNode.textContent = 'Signing in…';
                try {
                  const response = await fetch('/api/auth/login', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(Object.fromEntries(new FormData(form).entries()))
                  });
                  const payload = await response.json();
                  if (!response.ok || payload.ok === false) {
                    statusNode.textContent = payload.error || 'Login failed.';
                    return;
                  }
                  window.location.href = payload.requiresPasswordChange ? '\(destinations.passwordChange)' : '\(destinations.returnTo)';
                } catch {
                  statusNode.textContent = 'Could not reach ShipHook. Try signing in again.';
                } finally {
                  button.disabled = false;
                }
              });
              const passkeyButton = document.getElementById('passkey-button');
              if (passkeyButton) {
                passkeyButton.addEventListener('click', async () => {
                  statusNode.textContent = '';
                  const beginResponse = await fetch('/api/auth/passkeys/authenticate/begin', { method: 'POST' });
                  const beginPayload = await beginResponse.json();
                  if (!beginResponse.ok || beginPayload.ok === false) {
                    statusNode.textContent = beginPayload.error || 'Passkey login failed.';
                    return;
                  }
                  const assertion = await navigator.credentials.get({
                    publicKey: {
                      challenge: base64URLToBuffer(beginPayload.challenge),
                      rpId: beginPayload.rpID,
                      allowCredentials: beginPayload.credentialIDs.map(id => ({ id: base64URLToBuffer(id), type: 'public-key' })),
                      timeout: beginPayload.timeoutMilliseconds,
                      userVerification: 'required'
                    }
                  });
                  const finishResponse = await fetch('/api/auth/passkeys/authenticate/finish', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                      challengeID: beginPayload.challengeID,
                      credentialID: bufferToBase64URL(assertion.rawId),
                      clientDataJSON: bufferToBase64URL(assertion.response.clientDataJSON),
                      authenticatorData: bufferToBase64URL(assertion.response.authenticatorData),
                      signature: bufferToBase64URL(assertion.response.signature),
                      userHandle: assertion.response.userHandle ? bufferToBase64URL(assertion.response.userHandle) : null
                    })
                  });
                  const finishPayload = await finishResponse.json();
                  if (!finishResponse.ok || finishPayload.ok === false) {
                    statusNode.textContent = finishPayload.error || 'Passkey login failed.';
                    return;
                  }
                  window.location.href = '\(destinations.returnTo)';
                });
              }
              function base64URLToBuffer(value) {
                const base64 = value.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((value.length + 3) % 4);
                const binary = atob(base64);
                return Uint8Array.from(binary, char => char.charCodeAt(0));
              }
              function bufferToBase64URL(buffer) {
                const bytes = new Uint8Array(buffer);
                let binary = '';
                bytes.forEach(byte => binary += String.fromCharCode(byte));
                return btoa(binary).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/g, '');
              }
            </script>
            """
        )
    }

    func developerSetupApprovalHTML(id: UUID, username: String, setup: DeveloperProjectSetup, signing: WebDashboardSnapshot.Global) -> String {
        let identities = signing.availableSigningIdentities.filter(\.isRecommendedForSparkle).map(\.commonName)
        func options(_ values: [String], automatic: String) -> String {
            "<option value=\"\">\(automatic)</option>" + values.map {
                "<option value=\"\(escapeHTML($0))\">\(escapeHTML($0))</option>"
            }.joined()
        }
        return pageHTML(title: "Add project to ShipHook", body: """
        <div class="card auth-card">
          \(mastheadHTML())
          <div class="auth-copy">
            <h1>Add project to ShipHook</h1>
            <p class="auth-lead">Signed in as @\(escapeHTML(username)). Match <strong>\(id.uuidString.prefix(6))</strong> with the code in the Mac app.</p>
          </div>
          <section class="auth-section auth-section-accent">
            <p><strong>\(escapeHTML(setup.slug))</strong> · \(escapeHTML(setup.branch)) · \(escapeHTML(setup.scheme))</p>
            <p class="note">Allow ShipHook to clone this branch, inspect its Xcode project, and run its build steps on the build Mac when you request a build.</p>
            <form method="post" action="/developer/connect/approve">
              <input type="hidden" name="id" value="\(id.uuidString)">
              <p class="note">You can build a private preview as soon as setup finishes. Distribution uses the build Mac’s Developer ID and notarization credentials.</p>
              <details>
                <summary>Build and release options</summary>
                <label>Signing identity <select name="identity">\(options(identities, automatic: "Choose automatically"))</select></label>
                <label>Notarization profile <select name="profile">\(options(signing.availableNotarizationProfiles, automatic: "Choose automatically"))</select></label>
                <label><input type="checkbox" name="publish" value="yes" checked style="width:auto"> Allow manual GitHub releases</label>
                <label><input type="checkbox" name="sparkle" value="yes" style="width:auto"> Publish Sparkle feeds for this app</label>
                <label><input type="checkbox" name="archive" value="yes" checked style="width:auto"> Allow private Xcode archive uploads when signing is ready</label>
                <label><input type="checkbox" name="workingCopy" value="yes" style="width:auto"> Allow running uncommitted source on the build Mac</label>
              </details>
              <div class="auth-actions"><button type="submit">Add Project</button></div>
            </form>
          </section>
        </div>
        """)
    }

    func developerSignInApprovalHTML(
        id: UUID, username: String, projects: [(id: String, name: String, slug: String)], preferredProjectID: String?
    ) -> String {
        guard !projects.isEmpty else {
            return developerSignInMessageHTML(
                title: "Add a project to ShipHook",
                detail: "Add an Xcode app on the build Mac, then reload this page to choose it."
            )
        }
        let options = projects.map { project in
            let selected = project.id == preferredProjectID ? " selected" : ""
            return "<option value=\"\(escapeHTML(project.id))\"\(selected)>\(escapeHTML(project.name)) · \(escapeHTML(project.slug))</option>"
        }.joined()
        let needsChoice = projects.count > 1 && !projects.contains { $0.id == preferredProjectID }
        let placeholder = needsChoice ? "<option value=\"\" disabled selected>Choose a project</option>" : ""
        return pageHTML(
            title: "Connect ShipHook Developer",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <h1>Connect ShipHook Developer</h1>
                <p class="auth-lead">Signed in as @\(escapeHTML(username)). Match <strong>\(id.uuidString.prefix(6))</strong> with the code in the Mac app.</p>
              </div>
              <section class="auth-section auth-section-accent">
                <form method="post" action="/developer/connect/approve">
                  <input type="hidden" name="id" value="\(id.uuidString)">
                  <label>Project <select name="project" required>\(placeholder)\(options)</select></label>
                  <p class="note">This connection can request private test builds and download their results for the selected project.</p>
                  <label><input type="checkbox" name="publish" value="yes" style="width:auto"> Allow publishing beta and stable releases</label>
                  <label><input type="checkbox" name="archive" value="yes" style="width:auto"> Allow archive uploads when enabled for this project</label>
                  <label><input type="checkbox" name="workingCopy" value="yes" style="width:auto"> Allow running uncommitted source on the build Mac</label>
                  <div class="auth-actions"><button type="submit">Connect App</button></div>
                </form>
              </section>
            </div>
            """
        )
    }

    func developerSignInMessageHTML(title: String, detail: String) -> String {
        pageHTML(
            title: title,
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="auth-copy">
                <h1>\(escapeHTML(title))</h1>
                <p class="auth-lead">\(escapeHTML(detail))</p>
              </div>
            </div>
            """
        )
    }

    private func auditLogHTML() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium

        let entries = recentAuditEntries()
        guard !entries.isEmpty else {
            return "<p class=\"note\">No audit entries recorded yet.</p>"
        }

        let items = entries.map { entry in
            let timestamp = formatter.string(from: entry.occurredAt)
            let username = entry.username.map { "@\(escapeHTML($0))" } ?? "Unknown user"
            let detail = entry.detail.map { "<div class=\"tiny\">\(escapeHTML($0))</div>" } ?? ""
            let remote = entry.remoteAddress.map { "<div class=\"tiny\">IP \(escapeHTML($0))</div>" } ?? ""
            return """
            <div class="audit-entry">
              <div class="audit-entry-main">
                <strong>\(escapeHTML(entry.action))</strong>
                <span class="note">\(username)</span>
              </div>
              <div class="tiny">\(escapeHTML(timestamp))</div>
              \(detail)
              \(remote)
            </div>
            """
        }.joined()

        return "<div class=\"audit-list\">\(items)</div>"
    }

    func securityPageHTML(forcePassword: Bool, currentUsername: String, developerSignInID: UUID? = nil) -> String {
        let destinations = DeveloperSignInLinks(id: developerSignInID)
        let passkeyList = settings.passkeys.isEmpty
            ? "<p class=\"note\">No passkeys registered yet.</p>"
            : "<ul>" + settings.passkeys
                .sorted {
                    if $0.username.caseInsensitiveCompare($1.username) == .orderedSame {
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                    return $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending
                }
                .map { "<li>@\(escapeHTML($0.username)) <span class=\"note\">· \(escapeHTML($0.name))</span></li>" }
                .joined() + "</ul>"
        let adminList = settings.admins
            .sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
            .map { admin in
                let resetButton = "<button type=\"button\" class=\"secondary\" data-admin-reset=\"\(escapeHTML(admin.username))\">Reset Password</button>"
                let deleteButton = currentUsername.caseInsensitiveCompare(admin.username) == .orderedSame
                    ? ""
                    : "<button type=\"button\" class=\"secondary warn\" data-admin-delete=\"\(escapeHTML(admin.username))\">Delete</button>"
                return """
                <li class="admin-row">
                  <div class="admin-row-copy">
                    <strong>@\(escapeHTML(admin.username))</strong>
                    \(admin.mustChangePassword ? "<span class=\"note\">needs password setup</span>" : "")
                  </div>
                  <div class="admin-row-actions">\(resetButton)\(deleteButton)</div>
                </li>
                """
            }
            .joined()
        let forceNote = forcePassword ? "<p class=\"note strong\">This account must set a new password before returning to the dashboard.</p>" : ""
        return pageHTML(
            title: "ShipHook Security",
            body: """
            <div class="card auth-card">
              \(mastheadHTML())
              <div class="toolbar"><a href=\"/\">Dashboard</a><button type=\"button\" id=\"logout\" class=\"secondary\">Sign Out</button></div>
              <div class="auth-copy">
                <div class="auth-eyebrow">Account</div>
                <h1>Security</h1>
                <p class="auth-lead">Signed in as @\(escapeHTML(currentUsername)). Manage password access, administrators, and passkeys.</p>
                \(forceNote)
              </div>
              <section class="auth-section">
                <h2>Password</h2>
                <form id="password-form" method="post" action="/api/auth/change-password">
                  <label>Current Password<input type="password" name="currentPassword" autocomplete="current-password"></label>
                  <label>New Password<input type="password" name="newPassword" autocomplete="new-password"></label>
                  <button type="submit">Change Password</button>
                </form>
              </section>
              <section class="auth-section">
                <h2>Passkeys</h2>
                \(passkeyList)
                <button type="button" id="register-passkey">Register Passkey</button>
                <p class="note">Passkeys work with platform authenticators such as iCloud Keychain when the browser and origin support WebAuthn.</p>
              </section>
              <section class="auth-section">
                <h2>Administrators</h2>
                <ul class="admin-list">\(adminList)</ul>
                <form id="invite-admin-form">
                  <label>Username<input name="username" autocomplete="off" placeholder="teammate"></label>
                  <button type="submit">Add Administrator</button>
                </form>
                <div id="invite-output" class="invite-output"></div>
              </section>
              <section class="auth-section">
                <h2>Audit Log</h2>
                \(auditLogHTML())
              </section>
              <div id="status" class="status"></div>
            </div>
            <script>
              const statusNode = document.getElementById('status');
              const inviteOutputNode = document.getElementById('invite-output');
              document.getElementById('logout').addEventListener('click', async () => {
                await fetch('/api/auth/logout', { method: 'POST' });
                window.location.href = '/';
              });
              document.getElementById('password-form').addEventListener('submit', async event => {
                event.preventDefault();
                const payload = Object.fromEntries(new FormData(event.currentTarget).entries());
                const response = await fetch('/api/auth/change-password', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify(payload)
                });
                const result = await response.json();
                statusNode.textContent = result.message || result.error || '';
                if (response.ok && result.ok && \(forcePassword ? "true" : "false")) {
                  window.location.href = '\(destinations.returnTo)';
                }
              });
              document.getElementById('invite-admin-form').addEventListener('submit', async event => {
                event.preventDefault();
                const payload = Object.fromEntries(new FormData(event.currentTarget).entries());
                const response = await fetch('/api/auth/admins/invite', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify(payload)
                });
                const result = await response.json();
                if (!response.ok || result.ok === false) {
                  statusNode.textContent = result.error || 'Failed to create administrator.';
                  return;
                }
                inviteOutputNode.innerHTML = `
                  <div class="invite-card">
                    <div><strong>@${escapeHTML(result.username)}</strong></div>
                    <div>Password setup link: <a href="${escapeAttribute(result.loginURL)}">${escapeHTML(result.loginURL)}</a></div>
                  </div>
                `;
                event.currentTarget.reset();
                statusNode.textContent = result.message || '';
              });
              document.querySelectorAll('[data-admin-reset]').forEach(button => {
                button.addEventListener('click', async event => {
                  const username = event.currentTarget.dataset.adminReset;
                  const response = await fetch('/api/auth/admins/reset', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ username })
                  });
                  const result = await response.json();
                  if (!response.ok || result.ok === false) {
                    statusNode.textContent = result.error || 'Failed to create reset link.';
                    return;
                  }
                  inviteOutputNode.innerHTML = `
                    <div class="invite-card">
                      <div><strong>@${escapeHTML(result.username)}</strong></div>
                      <div>Password reset link: <a href="${escapeAttribute(result.loginURL)}">${escapeHTML(result.loginURL)}</a></div>
                    </div>
                  `;
                  statusNode.textContent = result.message || '';
                });
              });
              document.querySelectorAll('[data-admin-delete]').forEach(button => {
                button.addEventListener('click', async event => {
                  const username = event.currentTarget.dataset.adminDelete;
                  if (!window.confirm(`Delete administrator @${username}?`)) {
                    return;
                  }
                  const response = await fetch('/api/auth/admins/delete', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ username })
                  });
                  const result = await response.json();
                  if (!response.ok || result.ok === false) {
                    statusNode.textContent = result.error || 'Failed to delete administrator.';
                    return;
                  }
                  window.location.reload();
                });
              });
              document.getElementById('register-passkey').addEventListener('click', async () => {
                if (!window.PublicKeyCredential || !navigator.credentials?.create) {
                  statusNode.textContent = 'This browser does not support passkey creation.';
                  return;
                }
                try {
                  const beginResponse = await fetch('/api/auth/passkeys/register/begin', { method: 'POST' });
                  const beginPayload = await beginResponse.json();
                  if (!beginResponse.ok || beginPayload.ok === false) {
                    statusNode.textContent = beginPayload.error || 'Passkey setup failed.';
                    return;
                  }
                  const credential = await navigator.credentials.create({
                    publicKey: {
                      challenge: base64URLToBuffer(beginPayload.challenge),
                      rp: { id: beginPayload.rpID, name: beginPayload.rpName },
                      user: {
                        id: base64URLToBuffer(beginPayload.userID),
                        name: beginPayload.userName,
                        displayName: beginPayload.userDisplayName
                      },
                      pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
                      timeout: beginPayload.timeoutMilliseconds,
                      attestation: 'none',
                      authenticatorSelection: {
                        residentKey: 'preferred',
                        userVerification: 'required'
                      },
                      excludeCredentials: beginPayload.excludeCredentialIDs.map(id => ({ id: base64URLToBuffer(id), type: 'public-key' }))
                    }
                  });
                  const finishResponse = await fetch('/api/auth/passkeys/register/finish', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                      challengeID: beginPayload.challengeID,
                      name: '',
                      credentialID: bufferToBase64URL(credential.rawId),
                      clientDataJSON: bufferToBase64URL(credential.response.clientDataJSON),
                      attestationObject: bufferToBase64URL(credential.response.attestationObject)
                    })
                  });
                  const finishPayload = await finishResponse.json();
                  if (!finishResponse.ok || finishPayload.ok === false) {
                    statusNode.textContent = finishPayload.error || 'Passkey setup failed.';
                    return;
                  }
                  window.location.reload();
                } catch (error) {
                  statusNode.textContent = error?.message || 'Passkey setup failed.';
                }
              });
              function base64URLToBuffer(value) {
                const base64 = value.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((value.length + 3) % 4);
                const binary = atob(base64);
                return Uint8Array.from(binary, char => char.charCodeAt(0));
              }
              function bufferToBase64URL(buffer) {
                const bytes = new Uint8Array(buffer);
                let binary = '';
                bytes.forEach(byte => binary += String.fromCharCode(byte));
                return btoa(binary).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/g, '');
              }
              function escapeHTML(value) {
                return String(value ?? '')
                  .replace(/&/g, '&amp;')
                  .replace(/</g, '&lt;')
                  .replace(/>/g, '&gt;')
                  .replace(/"/g, '&quot;');
              }
              function escapeAttribute(value) {
                return escapeHTML(value);
              }
            </script>
            """
        )
    }

    private func authPageVersionLabel() -> String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

        switch (shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines), buildVersion?.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case let (short?, build?) where !short.isEmpty && !build.isEmpty && short != build:
            return "v\(short) (\(ShipHookVersion.displayBuild(build)))"
        case let (short?, _) where !short.isEmpty:
            return "v\(short)"
        case let (_, build?) where !build.isEmpty:
            return "v\(build)"
        default:
            return ""
        }
    }

    private func mastheadHTML() -> String {
        let versionLabel = authPageVersionLabel()
        let versionHTML = versionLabel.isEmpty ? "" : "<div class=\"auth-masthead-version\">\(escapeHTML(versionLabel))</div>"
        return """
        <div class="auth-masthead">
          <div class="auth-masthead-brand">
            \(WebDashboardBrand.glyph(cssClass: "auth-glyph"))
            <h1 class="auth-wordmark">ShipHook</h1>
          </div>
          \(versionHTML)
        </div>
        """
    }

    private func pageHTML(title: String, body: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="robots" content="noindex,nofollow,noarchive">
          <title>\(title)</title>
          \(WebDashboardBrand.favicon)
          <style>
            \(WebDashboardBrand.css)
            * { box-sizing: border-box; }
            :root { font: 14px/1.5 var(--font-body); }
            body { margin: 0; min-height: 100dvh; display: grid; place-items: center; background: var(--bg); color: var(--text); padding: 16px; }
            .card { width: min(680px, 100%); padding: 20px; border-radius: var(--surface-radius); border: 1px solid var(--line); background: var(--surface); }
            .auth-card { display: grid; gap: 14px; }
            .auth-masthead { display: flex; align-items: center; justify-content: space-between; gap: 12px; border-bottom: 1px solid var(--line); padding-bottom: 12px; margin-bottom: 5px; }
            .auth-masthead-brand { display: flex; align-items: center; gap: 8px; }
            .auth-glyph { display: block; width: 26px; height: 26px; object-fit: contain; }
            .auth-wordmark { margin: 0; font: 700 24px/1 var(--font-display); letter-spacing: -.04em; }
            .auth-masthead-version { flex: none; color: var(--muted); font-size: 12px; white-space: nowrap; }
            .auth-copy { display: grid; gap: 6px; }
            .auth-eyebrow { margin: 0; color: var(--muted); font: 12px/1.2 var(--font-mono); }
            .auth-copy h1 { margin: 0; font: 700 31px/1.08 var(--font-display); letter-spacing: -.045em; }
            .auth-lead { margin: 0; max-width: 50ch; }
            h1, h2 { margin: 0 0 10px; font-family: var(--font-display); }
            p, li, .note, code { color: var(--muted); overflow-wrap: anywhere; }
            .note.strong { color: var(--text); }
            form, section { display: grid; gap: 10px; margin: 0; }
            label { display: grid; gap: 4px; font-weight: 650; }
            button, input { font: inherit; accent-color: var(--accent); }
            input { min-width: 0; border-radius: var(--control-radius); border: 1px solid var(--line-strong); background: var(--bg); color: var(--text); padding: 8px 9px; }
            :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
            button, a { display: inline-flex; align-items: center; justify-content: center; border-radius: var(--control-radius); border: 1px solid var(--line); background: var(--surface); color: var(--text); padding: 8px 10px; text-decoration: none; font-weight: 650; cursor: pointer; }
            button[type="submit"] { background: var(--action); border-color: var(--action); color: var(--action-ink); }
            button[type="submit"]:hover { background: var(--action-hover); border-color: var(--action-hover); }
            button.secondary, a.secondary { background: var(--well); color: var(--text); }
            button.warn, a.warn { color: var(--danger); border-color: color-mix(in srgb, var(--danger) 36%, var(--line)); background: var(--surface); }
            button:disabled { opacity: .58; cursor: default; }
            .toolbar, .auth-actions, .admin-row-actions { display: flex; flex-wrap: wrap; gap: 6px; }
            .auth-section { padding-top: 11px; border-top: 1px solid var(--line); }
            .auth-section h2 { margin: 0; font: 700 19px/1.15 var(--font-display); letter-spacing: -.035em; }
            .auth-footnote { margin: 0; }
            .status { min-height: 1.4em; margin: 0; color: var(--warning); font-weight: 650; }
            .invite-output, .admin-list, .audit-list { display: grid; gap: 4px; }
            .invite-card { padding: 8px 10px; border-radius: var(--control-radius); border: 1px solid var(--line); background: var(--selected); display: grid; gap: 4px; overflow-wrap: anywhere; }
            .admin-list { list-style: none; padding: 0; margin: 0; }
            .admin-row { display: flex; align-items: center; justify-content: space-between; gap: 7px; }
            .admin-row, .audit-entry { padding: 8px 0; border-top: 1px solid var(--line); }
            .admin-row-copy, .audit-entry { display: grid; gap: 3px; min-width: 0; }
            .audit-entry-main { display: flex; align-items: center; justify-content: space-between; gap: 7px; }
            ul { padding-left: 18px; }
            @media (max-width: 540px) {
              body { padding: 10px; }
              .card { padding: 14px; }
              .auth-copy h1 { font-size: 26px; }
              .admin-row { align-items: stretch; flex-direction: column; }
              .admin-row-actions { width: 100%; }
            }
          </style>
        </head>
        <body>\(body)</body>
        </html>
        """
    }

    private func normalizedBaseURL(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), scheme == "https" || host == "localhost" else {
            return nil
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.string
    }

    private func relyingParty(for request: HttpRequest) throws -> (id: String, origin: String) {
        if let requestOrigin = resolvedRequestOrigin(for: request),
           let requestHost = requestHost(for: request) {
            if requestHost == "localhost" || requestHost == "127.0.0.1" {
                return ("localhost", requestOrigin.replacingOccurrences(of: "127.0.0.1", with: "localhost"))
            }
            if let baseURL = queue.sync(execute: { settings.publicBaseURL }),
               let url = URL(string: baseURL),
               let host = url.host?.lowercased(),
               host == requestHost {
                return (host, baseURL)
            }
            if isSecureRequest(request) {
                return (requestHost, requestOrigin)
            }
        }
        if let baseURL = queue.sync(execute: { settings.publicBaseURL }),
           let url = URL(string: baseURL),
           let host = url.host?.lowercased() {
            return (host, baseURL)
        }
        throw SecurityError.passkeysUnavailable("Passkeys require localhost access or a matching HTTPS public base URL.")
    }

    func usernameForPasswordSetupToken(_ token: String?) -> String? {
        guard let token, !token.isEmpty else { return nil }
        return queue.sync {
            settings.admins.first(where: { $0.passwordSetupToken == token })?.username
        }
    }

    private func requestHost(for request: HttpRequest) -> String? {
        header("host", in: request)?.split(separator: ":").first.map(String.init)?.lowercased()
    }

    private func header(_ name: String, in request: HttpRequest) -> String? {
        request.headers.first { key, _ in
            key.caseInsensitiveCompare(name) == .orderedSame
        }?.value
    }

    private func isSafeMethod(_ request: HttpRequest) -> Bool {
        let method = request.method.uppercased()
        return method == "GET" || method == "HEAD" || method == "OPTIONS"
    }

    private func hasSameOriginMutationHeader(_ request: HttpRequest) -> Bool {
        guard let expectedOrigin = resolvedRequestOrigin(for: request) else {
            return false
        }
        if let origin = header("origin", in: request), !origin.isEmpty {
            return originsMatch(origin, expectedOrigin)
        }
        if let referer = header("referer", in: request), !referer.isEmpty {
            return originsMatch(referer, expectedOrigin)
        }
        return false
    }

    private func originsMatch(_ candidate: String, _ expected: String) -> Bool {
        guard let candidate = URLComponents(string: candidate),
              let expected = URLComponents(string: expected),
              let candidateScheme = candidate.scheme?.lowercased(),
              let expectedScheme = expected.scheme?.lowercased(),
              let candidateHost = candidate.host?.lowercased(),
              let expectedHost = expected.host?.lowercased() else {
            return false
        }
        return candidateScheme == expectedScheme
            && candidateHost == expectedHost
            && effectivePort(candidate) == effectivePort(expected)
    }

    private func effectivePort(_ components: URLComponents) -> Int {
        if let port = components.port {
            return port
        }
        return components.scheme?.lowercased() == "https" ? 443 : 80
    }

    private func resolvedRequestOrigin(for request: HttpRequest) -> String? {
        guard let host = header("host", in: request) else {
            return nil
        }
        let scheme = isSecureRequest(request) ? "https" : "http"
        return "\(scheme)://\(host)"
    }

    private func createSessionLocked(username: String, request: HttpRequest) -> String {
        pruneExpiredSessionsLocked()
        let token = randomData(length: 32).base64URLEncodedString()
        let expiry = Date().addingTimeInterval(TimeInterval(max(1, settings.sessionDurationHours)) * 3600)
        sessions[token] = Session(id: token, username: username, expiresAt: expiry)
        pendingCookieHeaders[ObjectIdentifier(request)] = cookieHeader(value: token, expiresAt: expiry, secure: isSecureRequest(request))
        return token
    }

    private func cookieHeader(value: String, expiresAt: Date, secure: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        var attributes = [
            "\(sessionCookieName)=\(value)",
            "Path=/",
            "HttpOnly",
            "SameSite=Strict",
            "Expires=\(formatter.string(from: expiresAt))"
        ]
        if secure {
            attributes.append("Secure")
        }
        return attributes.joined(separator: "; ")
    }

    private func sessionID(from request: HttpRequest) -> String? {
        request.headers["cookie"]?
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("\(sessionCookieName)=") }
            .map { String($0.dropFirst(sessionCookieName.count + 1)) }
    }

    private func pruneExpiredSessionsLocked() {
        let now = Date()
        sessions = sessions.filter { $0.value.expiresAt > now }
        challenges = challenges.filter { now.timeIntervalSince($0.value.createdAt) < 300 }
    }

    private func isSecureRequest(_ request: HttpRequest) -> Bool {
        if request.headers["x-forwarded-proto"]?.lowercased() == "https" {
            return true
        }
        if request.headers["cf-visitor"]?.contains("\"https\"") == true {
            return true
        }
        if let host = request.headers["host"]?.lowercased(), host.hasPrefix("localhost") {
            return false
        }
        return false
    }

    private func isRateLimitedLocked(for key: String) -> Bool {
        let cutoff = Date().addingTimeInterval(-900)
        let attempts = failuresByKey[key, default: []].filter { $0 > cutoff }
        failuresByKey[key] = attempts
        return attempts.count >= 8
    }

    private func registerFailureLocked(for key: String) {
        failuresByKey[key, default: []].append(Date())
    }

    private func persistSettingsLocked() throws {
        let encoder = JSONEncoder.webDashboard
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: .atomic)
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private static func loadSettings(from url: URL) throws -> StoredSettings {
        let data = try Data(contentsOf: url)
        return try JSONDecoder.webDashboard.decode(StoredSettings.self, from: data)
    }

    private func persistAuditEntriesLocked() throws {
        let encoder = JSONEncoder.webDashboard
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Array(auditEntries.prefix(500)))
        try data.write(to: auditLogURL, options: .atomic)
    }

    private static func loadAuditEntries(from url: URL) throws -> [AuditEntry] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder.webDashboard.decode([AuditEntry].self, from: data)
    }

    private static func loadSettingsFromDefaults(defaultsKey: String) -> StoredSettings? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else {
            return nil
        }
        return try? JSONDecoder.webDashboard.decode(StoredSettings.self, from: data)
    }

    private func appendAuditEntryLocked(username: String?, action: String, detail: String?, request: HttpRequest?) {
        let entry = AuditEntry(
            id: UUID().uuidString.lowercased(),
            occurredAt: Date(),
            username: username,
            action: action,
            detail: detail,
            remoteAddress: request.flatMap { remoteAddress(for: $0) },
            userAgent: request?.headers["user-agent"]
        )
        auditEntries.insert(entry, at: 0)
        if auditEntries.count > 500 {
            auditEntries.removeLast(auditEntries.count - 500)
        }
        try? persistAuditEntriesLocked()
    }

    private func remoteAddress(for request: HttpRequest) -> String? {
        if let cf = request.headers["cf-connecting-ip"], !cf.isEmpty {
            return cf
        }
        if let forwarded = request.headers["x-forwarded-for"]?
            .split(separator: ",")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !forwarded.isEmpty {
            return forwarded
        }
        return request.address
    }

    private func storePasswordLocked(_ password: String) throws {
        try storePasswordLocked(password, for: settings.username, mustChangePassword: false, passwordSetupToken: nil)
    }

    private func loadPasswordRecordLocked() throws -> PasswordRecord {
        try loadPasswordRecordLocked(for: settings.username)
    }

    private func storePasswordLocked(_ password: String, for username: String, mustChangePassword: Bool, passwordSetupToken: String?, generatePasswordHash: Bool = true) throws {
        let salt = randomData(length: 16)
        let iterations = 310_000
        let saltString = salt.base64URLEncodedString()
        let hashString: String?
        if generatePasswordHash {
            guard let hash = Self.derivePasswordHash(password: password, salt: salt, iterations: iterations, algorithm: .pbkdf2SHA256) else {
                throw SecurityError.invalidInput("The password could not be stored. Try again.")
            }
            hashString = hash.base64URLEncodedString()
        } else {
            hashString = nil
        }

        if let index = settings.admins.firstIndex(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) {
            settings.admins[index].passwordSalt = generatePasswordHash ? saltString : nil
            settings.admins[index].passwordHash = hashString
            settings.admins[index].passwordIterations = generatePasswordHash ? iterations : nil
            settings.admins[index].passwordAlgorithm = generatePasswordHash ? PasswordAlgorithm.pbkdf2SHA256.rawValue : nil
            settings.admins[index].mustChangePassword = mustChangePassword
            settings.admins[index].passwordSetupToken = passwordSetupToken
        } else {
            settings.admins.append(
                StoredSettings.Admin(
                    username: username,
                    passwordSalt: generatePasswordHash ? saltString : nil,
                    passwordHash: hashString,
                    passwordIterations: generatePasswordHash ? iterations : nil,
                    passwordAlgorithm: generatePasswordHash ? PasswordAlgorithm.pbkdf2SHA256.rawValue : nil,
                    mustChangePassword: mustChangePassword,
                    passwordSetupToken: passwordSetupToken,
                    createdAt: Date(),
                    githubLogin: nil,
                    githubName: nil,
                    githubAvatarURL: nil,
                    githubProfileURL: nil,
                    githubLinkedAt: nil
                )
            )
        }

        if settings.username.caseInsensitiveCompare(username) == .orderedSame, generatePasswordHash {
            settings.passwordSalt = saltString
            settings.passwordHash = hashString
            settings.passwordIterations = iterations
            settings.passwordAlgorithm = PasswordAlgorithm.pbkdf2SHA256.rawValue
            settings.passwordConfigured = true
        }
    }

    private func storePasswordSetupTokenLocked(_ token: String, for username: String, mustChangePassword: Bool) throws {
        guard let index = settings.admins.firstIndex(where: { $0.username.caseInsensitiveCompare(username) == .orderedSame }) else {
            throw SecurityError.invalidInput("That administrator does not exist.")
        }
        settings.admins[index].passwordSetupToken = token
        settings.admins[index].mustChangePassword = mustChangePassword
    }

    private func loadPasswordRecordLocked(for username: String) throws -> PasswordRecord {
        guard let admin = adminLocked(username: username),
              let salt = admin.passwordSalt,
              let hash = admin.passwordHash,
              let iterations = admin.passwordIterations else {
            throw SecurityError.invalidCredential
        }
        let algorithm = PasswordAlgorithm(rawValue: admin.passwordAlgorithm ?? settings.passwordAlgorithm ?? "") ?? .legacyIteratedSHA256
        return PasswordRecord(salt: salt, hash: hash, iterations: iterations, algorithm: algorithm)
    }

    private func adminLocked(username: String) -> StoredSettings.Admin? {
        settings.admins.first { $0.username.caseInsensitiveCompare(username) == .orderedSame }
    }

    private static func githubProfile(from admin: StoredSettings.Admin) -> WebDashboardSecurityStateResponse.GitHubProfile? {
        guard let login = admin.githubLogin, !login.isEmpty else {
            return nil
        }
        return WebDashboardSecurityStateResponse.GitHubProfile(
            login: login,
            name: admin.githubName,
            avatarURL: admin.githubAvatarURL,
            profileURL: admin.githubProfileURL,
            linkedAt: admin.githubLinkedAt
        )
    }

    private static func githubKeychainAccount(for username: String) -> String {
        "webui:\(username.lowercased())"
    }

    private static func storeGitHubToken(_ token: String, for username: String) throws {
        let account = githubKeychainAccount(for: username)
        let data = Data(token.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ShipHook.WebDashboard.GitHubToken",
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecurityError.invalidInput("Could not store GitHub token in Keychain.")
        }
    }

    private static func loadGitHubToken(for username: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ShipHook.WebDashboard.GitHubToken",
            kSecAttrAccount as String: githubKeychainAccount(for: username),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SecurityError.invalidInput("Could not read GitHub token from Keychain.")
        }
        return String(data: data, encoding: .utf8)
    }

    private static func deleteGitHubToken(for username: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "ShipHook.WebDashboard.GitHubToken",
            kSecAttrAccount as String: githubKeychainAccount(for: username)
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecurityError.invalidInput("Could not remove GitHub token from Keychain.")
        }
    }

    func currentUsername(request: HttpRequest) -> String? {
        queue.sync {
            if let username = bearerUsernameLocked(request: request, requiringScope: nil) {
                return username
            }
            guard let sessionID = sessionID(from: request) else { return nil }
            return sessions[sessionID]?.username
        }
    }

    func requiresPasswordChange(request: HttpRequest) -> Bool {
        queue.sync {
            guard let username = currentUsernameUnlocked(request: request),
                  let admin = adminLocked(username: username) else {
                return false
            }
            return admin.mustChangePassword
        }
    }

    private func currentUsernameUnlocked(request: HttpRequest) -> String? {
        if let username = bearerUsernameLocked(request: request, requiringScope: nil) {
            return username
        }
        guard let sessionID = sessionID(from: request) else { return nil }
        return sessions[sessionID]?.username
    }

    private func bearerUsernameLocked(request: HttpRequest, requiringScope scope: String?) -> String? {
        guard let index = bearerTokenIndexLocked(request: request) else { return nil }
        let token = settings.apiTokens[index]
        guard token.repositoryID == nil else { return nil }
        if let scope, !Self.token(token, allows: scope) { return nil }
        markTokenUsedLocked(index)
        return token.username
    }

    func developerAccess(request: HttpRequest) -> (repositoryID: String, canPublish: Bool, canImportArchive: Bool, canRunWorkingCopy: Bool, tokenID: String, username: String)? {
        queue.sync {
            guard let index = bearerTokenIndexLocked(request: request) else { return nil }
            let token = settings.apiTokens[index]
            guard let repositoryID = token.repositoryID, let scopes = token.scopes,
                  scopes.contains("developer-test") else { return nil }
            markTokenUsedLocked(index)
            return (repositoryID, scopes.contains("developer-publish"), scopes.contains("developer-archive"), scopes.contains("developer-worktree"), token.id, token.username)
        }
    }

    private func bearerTokenIndexLocked(request: HttpRequest) -> Int? {
        guard let header = request.headers["authorization"] ?? request.headers["Authorization"] else {
            return nil
        }
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else {
            return nil
        }
        let rawToken = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawToken.hasPrefix("shiphook_") else {
            return nil
        }
        let hash = Self.apiTokenHash(rawToken)
        guard let index = settings.apiTokens.firstIndex(where: { $0.tokenHash == hash }) else {
            return nil
        }
        let token = settings.apiTokens[index]
        if let expiresAt = token.expiresAt, expiresAt <= Date() {
            return nil
        }
        return index
    }

    private func markTokenUsedLocked(_ index: Int) {
        let now = Date()
        if let last = settings.apiTokens[index].lastUsedAt, now.timeIntervalSince(last) < 60 { return }
        settings.apiTokens[index].lastUsedAt = now
        try? persistSettingsLocked()
    }

    private static func normalizedTokenScopes(_ rawScopes: [String]?) -> [String]? {
        guard let rawScopes else {
            return nil
        }
        let allowedScopes = Set(["status", "files", "build", "pull", "admin", "tokens", "developer-test", "developer-publish", "developer-archive", "developer-worktree"])
        let scopes = Set(
            rawScopes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { allowedScopes.contains($0) }
        )
        return scopes.sorted()
    }

    private static func expiryDate(explicit: Date?, days: Int?) -> Date? {
        if let explicit {
            return explicit
        }
        guard let days, days > 0 else {
            return nil
        }
        return Calendar(identifier: .gregorian).date(byAdding: .day, value: min(days, 3650), to: Date())
    }

    private static func token(_ token: StoredSettings.APIToken, allows scope: String) -> Bool {
        guard let scopes = token.scopes, !scopes.isEmpty else {
            return true
        }
        return scopes.contains(scope)
    }

    private func migrateLegacySettingsLocked() {
        if settings.admins.isEmpty,
           let salt = settings.passwordSalt,
           let hash = settings.passwordHash,
           let iterations = settings.passwordIterations {
            settings.admins = [
                StoredSettings.Admin(
                    username: settings.username,
                    passwordSalt: salt,
                    passwordHash: hash,
                    passwordIterations: iterations,
                    passwordAlgorithm: settings.passwordAlgorithm ?? PasswordAlgorithm.legacyIteratedSHA256.rawValue,
                    mustChangePassword: false,
                    passwordSetupToken: nil,
                    createdAt: Date(),
                    githubLogin: nil,
                    githubName: nil,
                    githubAvatarURL: nil,
                    githubProfileURL: nil,
                    githubLinkedAt: nil
                )
            ]
            settings.passwordConfigured = true
            try? persistSettingsLocked()
        }
        if settings.passwordAlgorithm == nil, settings.passwordHash != nil {
            settings.passwordAlgorithm = PasswordAlgorithm.legacyIteratedSHA256.rawValue
        }
        for index in settings.admins.indices {
            if settings.admins[index].passwordAlgorithm == nil, settings.admins[index].passwordHash != nil {
                settings.admins[index].passwordAlgorithm = settings.passwordAlgorithm ?? PasswordAlgorithm.legacyIteratedSHA256.rawValue
            }
            if settings.passkeys.isEmpty == false, settings.admins[index].passwordSetupToken == "" {
                settings.admins[index].passwordSetupToken = nil
            }
        }
        for index in settings.passkeys.indices where settings.passkeys[index].username.isEmpty {
            settings.passkeys[index].username = settings.username
        }
    }

    private func inviteURLLocked(for token: String, request: HttpRequest) -> String {
        let origin = resolvedRequestOrigin(for: request) ?? settings.publicBaseURL ?? "http://localhost"
        return "\(origin)/?invite=\(token)"
    }

    private static func derivePasswordHash(password: String, salt: Data, iterations: Int, algorithm: PasswordAlgorithm) -> Data? {
        guard iterations > 0 else { return nil }
        switch algorithm {
        case .legacyIteratedSHA256:
            var input = Data(password.utf8) + salt
            for _ in 0..<iterations {
                input = Data(SHA256.hash(data: input))
            }
            return input
        case .pbkdf2SHA256:
            return pbkdf2SHA256(password: password, salt: salt, iterations: iterations)
        }
    }

    private func verifyPassword(_ password: String, record: PasswordRecord) -> Bool {
        guard let salt = try? Data(base64URLString: record.salt),
              let stored = try? Data(base64URLString: record.hash),
              let candidate = Self.derivePasswordHash(password: password, salt: salt, iterations: record.iterations, algorithm: record.algorithm) else {
            return false
        }
        return constantTimeEquals(candidate, stored)
    }

    private static func pbkdf2SHA256(password: String, salt: Data, iterations: Int) -> Data? {
        guard let rounds = UInt32(exactly: iterations), !salt.isEmpty else { return nil }
        let passwordBytes = password.utf8CString
        let keyLength = 32
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status = passwordBytes.withUnsafeBufferPointer { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress, passwordBuffer.count - 1,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &derived, keyLength
                )
            }
        }
        return status == kCCSuccess ? Data(derived) : nil
    }

    private func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func randomData(length: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return Data(bytes)
    }

    private static func apiTokenHash(_ token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        return Data(digest).base64EncodedString()
    }

    private func decodeClientData(from base64URL: String, expectedType: String, challenge: PendingChallenge) throws -> [String: String] {
        let data = try Data(base64URLString: base64URL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              let challengeValue = object["challenge"] as? String,
              let origin = object["origin"] as? String,
              type == expectedType,
              challengeValue == challenge.bytes.base64URLEncodedString(),
              origin == challenge.origin else {
            throw SecurityError.invalidCredential
        }
        return ["challenge": challengeValue, "origin": origin]
    }

    private func parseRegistration(attestationObject: Data, expectedRPID: String) throws -> (credentialID: Data, publicKeyX963: Data, signCount: UInt32) {
        var decoder = WebDashboardCBORDecoder(data: attestationObject)
        let cbor = try decoder.decodeItem()
        guard let map = cbor.mapValue,
              let authData = map[string: "authData"]?.bytesValue else {
            throw SecurityError.invalidCredential
        }
        let parsed = try parseAuthenticatorData(authData, expectedRPID: expectedRPID, requireAttestedCredentialData: true)
        return (parsed.credentialID ?? Data(), parsed.publicKeyX963 ?? Data(), parsed.signCount)
    }

    private func verifyAssertion(
        authenticatorData: Data,
        clientDataJSONBase64URL: String,
        signatureDER: Data,
        expectedRPID: String,
        passkey: StoredSettings.Passkey
    ) throws {
        _ = try parseAuthenticatorData(authenticatorData, expectedRPID: expectedRPID, requireAttestedCredentialData: false)
        let clientDataJSON = try Data(base64URLString: clientDataJSONBase64URL)
        let clientHash = Data(SHA256.hash(data: clientDataJSON))
        var signedData = authenticatorData
        signedData.append(clientHash)
        let publicKey = try P256.Signing.PublicKey(x963Representation: Data(base64URLString: passkey.publicKeyX963))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: signatureDER)
        guard publicKey.isValidSignature(signature, for: signedData) else {
            throw SecurityError.invalidCredential
        }
    }

    private func readAssertionSignCount(_ authenticatorData: Data) -> UInt32 {
        guard authenticatorData.count >= 37 else { return 0 }
        return authenticatorData.subdata(in: 33..<37).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
    }

    private func parseAuthenticatorData(
        _ data: Data,
        expectedRPID: String,
        requireAttestedCredentialData: Bool
    ) throws -> (signCount: UInt32, credentialID: Data?, publicKeyX963: Data?) {
        guard data.count >= 37 else {
            throw SecurityError.invalidCredential
        }
        let rpHash = Data(SHA256.hash(data: Data(expectedRPID.utf8)))
        let hash = data.prefix(32)
        guard Data(hash) == rpHash else {
            throw SecurityError.invalidCredential
        }
        let flags = data[data.startIndex.advanced(by: 32)]
        guard (flags & 0x01) == 0x01, (flags & 0x04) == 0x04 else {
            throw SecurityError.invalidCredential
        }
        let signCount = data.subdata(in: 33..<37).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        if !requireAttestedCredentialData {
            return (signCount, nil, nil)
        }
        guard (flags & 0x40) == 0x40 else {
            throw SecurityError.invalidCredential
        }
        var index = 37 + 16
        let credentialLength = Int(data.subdata(in: index..<(index + 2)).withUnsafeBytes { $0.load(as: UInt16.self).bigEndian })
        index += 2
        let credentialID = data.subdata(in: index..<(index + credentialLength))
        index += credentialLength
        var decoder = WebDashboardCBORDecoder(data: data.subdata(in: index..<data.count))
        let cbor = try decoder.decodeItem()
        guard let coseKey = cbor.mapValue,
              let x = coseKey[int: -2]?.bytesValue,
              let y = coseKey[int: -3]?.bytesValue else {
            throw SecurityError.invalidCredential
        }
        let x963 = Data([0x04]) + x + y
        return (signCount, credentialID, x963)
    }

    private func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private extension Data {
    init(base64URLString: String) throws {
        let base64 = base64URLString
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .padding(toLength: ((base64URLString.count + 3) / 4) * 4, withPad: "=", startingAt: 0)
        guard let data = Data(base64Encoded: base64) else {
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
        self = data
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private struct WebDashboardCBOR {
    struct MapValue {
        var entries: [(WebDashboardCBOR, WebDashboardCBOR)]

        subscript(string key: String) -> WebDashboardCBOR? {
            entries.first(where: { $0.0.stringValue == key })?.1
        }

        subscript(int key: Int) -> WebDashboardCBOR? {
            entries.first(where: { $0.0.integerValue == key })?.1
        }
    }

    var integerValue: Int? {
        switch storage {
        case let .unsigned(value): return Int(value)
        case let .negative(value): return value
        default: return nil
        }
    }

    var stringValue: String? {
        if case let .string(value) = storage { return value }
        return nil
    }

    var bytesValue: Data? {
        if case let .bytes(value) = storage { return value }
        return nil
    }

    var mapValue: MapValue? {
        if case let .map(entries) = storage { return MapValue(entries: entries) }
        return nil
    }

    enum Storage {
        case unsigned(UInt64)
        case negative(Int)
        case bytes(Data)
        case string(String)
        case array([WebDashboardCBOR])
        case map([(WebDashboardCBOR, WebDashboardCBOR)])
    }

    var storage: Storage
}

private struct WebDashboardCBORDecoder {
    private let data: Data
    private var index: Data.Index

    init(data: Data) {
        self.data = data
        self.index = data.startIndex
    }

    mutating func decodeItem() throws -> WebDashboardCBOR {
        guard index < data.endIndex else {
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
        let initial = data[index]
        index += 1
        let major = initial >> 5
        let info = initial & 0x1f
        switch major {
        case 0:
            return WebDashboardCBOR(storage: .unsigned(try readUInt(info)))
        case 1:
            return WebDashboardCBOR(storage: .negative(-1 - Int(try readUInt(info))))
        case 2:
            let count = Int(try readUInt(info))
            let value = try readData(count)
            return WebDashboardCBOR(storage: .bytes(value))
        case 3:
            let count = Int(try readUInt(info))
            let value = try readData(count)
            guard let string = String(data: value, encoding: .utf8) else {
                throw WebDashboardSecurityController.SecurityError.invalidCredential
            }
            return WebDashboardCBOR(storage: .string(string))
        case 4:
            let count = Int(try readUInt(info))
            let values = try (0..<count).map { _ in try decodeItem() }
            return WebDashboardCBOR(storage: .array(values))
        case 5:
            let count = Int(try readUInt(info))
            let entries = try (0..<count).map { _ in
                (try decodeItem(), try decodeItem())
            }
            return WebDashboardCBOR(storage: .map(entries))
        default:
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
    }

    private mutating func readUInt(_ info: UInt8) throws -> UInt64 {
        switch info {
        case 0...23:
            return UInt64(info)
        case 24:
            return UInt64(try readByte())
        case 25:
            return UInt64(try readFixed(UInt16.self))
        case 26:
            return UInt64(try readFixed(UInt32.self))
        case 27:
            return try readFixed(UInt64.self)
        default:
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
    }

    private mutating func readByte() throws -> UInt8 {
        guard index < data.endIndex else {
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
        let value = data[index]
        index += 1
        return value
    }

    private mutating func readFixed<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let count = MemoryLayout<T>.size
        let value = try readData(count)
        return value.withUnsafeBytes { $0.load(as: T.self).bigEndian }
    }

    private mutating func readData(_ count: Int) throws -> Data {
        guard data.distance(from: index, to: data.endIndex) >= count else {
            throw WebDashboardSecurityController.SecurityError.invalidCredential
        }
        let range = index..<(index + count)
        index += count
        return data.subdata(in: range)
    }
}
