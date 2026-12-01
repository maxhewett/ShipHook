import AppKit
import Foundation
import Security
import ServiceManagement
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    let menuBarStatus = MenuBarStatus(style: .shipHook)

    @Published var configuration: AppConfiguration = .default {
        didSet {
            refreshDirtyState()
            #if !(DEBUG && SHIPHOOK_MEDIA)
            refreshNotarizationProfiles()
            if oldValue.pollIntervalSeconds != configuration.pollIntervalSeconds {
                startPollingLoop()
            }
            if oldValue.webDashboardEnabled != configuration.webDashboardEnabled
                || oldValue.webDashboardPort != configuration.webDashboardPort
                || oldValue.webDashboardLocalAddress != configuration.webDashboardLocalAddress {
                applyWebDashboardConfiguration()
            }
            #endif
        }
    }
    @Published private(set) var repoStates: [String: RepositoryRuntimeState] = [:] {
        didSet { updateMenuBarActivity() }
    }
    @Published private(set) var configPath: String = ""
    @Published private(set) var lastGlobalError: String?
    @Published private(set) var availableSigningIdentities: [SigningIdentity] = []
    @Published private(set) var availableNotarizationProfiles: [String] = []
    @Published private(set) var lastSigningIdentityError: String?
    @Published private(set) var signingDiagnostics: SigningDiagnostics?
    @Published private(set) var hasUnsavedChanges = false
    @Published private(set) var hasStoredGlobalGitHubToken = false
    @Published private(set) var buildHistory: [BuildRecord] = []
    @Published private(set) var buildCommitAuthors: [String: String] = [:]
    @Published private(set) var buildCommitAuthorAvatarURLs: [String: URL] = [:]
    @Published private(set) var buildCommitAuthorProfileURLs: [String: URL] = [:]
    @Published private(set) var latestPublishedVersions: [String: AppcastVersion] = [:]
    private var latestPublishedBetaVersions: [String: AppcastVersion] = [:]
    private var publishedFeedUpdates: [String: [String: (update: DeveloperFeedUpdate, date: Date)]] = [:]
    private var rollbackFeedUpdates: [String: (update: DeveloperFeedUpdate, date: Date)] = [:]
    private var publishedVersionsRefresh: UUID?
    @Published private(set) var releasesByRepository: [String: [GitHubReleaseSummary]] = [:]
    @Published private(set) var releaseExplorerErrors: [String: String] = [:]
    @Published private(set) var releaseExplorerLoadingRepositoryIDs: Set<String> = []
    @Published private(set) var releaseExplorerLastRefreshedAt: [String: Date] = [:]
    @Published private(set) var launchesAtLogin = false
    @Published private(set) var launchAtLoginStatusMessage: String?
    @Published private(set) var webDashboardStatusMessage = "Local web dashboard is turned off."
    @Published private(set) var webDashboardURLString: String?

    private var configStore = ConfigStore()
    private let buildHistoryStore = BuildHistoryStore()
    private let githubAPI = GitHubAPI()
    private let pipelineRunner = PipelineRunner()
    private lazy var developerJobs = DeveloperJobStore()
    private var activeWorkingCopyCancellation: CommandCancellation?
    private var activeDeveloperJob: DeveloperJob? {
        didSet { updateMenuBarActivity() }
    }
    private let projectInspector = ProjectInspector()
    private let releasePlanner = ReleasePlanner()
    private let signingInspector = SigningInspector()
    private let processRunner = ProcessCommandRunner()
    private let repositoryIconResolver = RepositoryIconResolver()
    private var buildHistoryByRepository: [String: [BuildRecord]] = [:]
    private var latestBuildByRepository: [String: BuildRecord] = [:]
    private var pollCheckpoints: [String: RepositoryPollCheckpoint] = [:]
    private var webIconDataByRepositoryID: [String: String] = [:]
    private var buildCommitAuthorLookupInFlight: Set<String> = []
    private var buildCommitAuthorLookupInFlightKeys: Set<String> = []
    private var pollingTask: Task<Void, Never>?
    private var inFlightBuilds: Set<String> = []
    private var checkingRepositoryIDs: Set<String> = []
    private var queuedBuilds: [String: Bool] = [:]
    private var queuedBuildOrder: [String] = []
    private var activeBuildRepositoryID: String? {
        didSet { updateMenuBarActivity() }
    }
    private var buildVersionsInFlight: [String: AppVersion] = [:]
    private var logBuffers: [String: String] = [:]
    private var logFlushTasks: [String: Task<Void, Never>] = [:]
    private var consecutiveBuildFailures: [String: Int] = [:]
    private var isIntentionalShutdown = false
    private var terminationObserver: NSObjectProtocol?
    private let ignoredCommitMarkers = ["[shiphook skip]", "[skip shiphook]"]
    private let notarizationProfilesDefaultsKey = "ShipHookKnownNotarizationProfiles"
    private var lastSavedConfiguration: AppConfiguration = .default
    private lazy var webDashboardServer = WebDashboardServer(
        snapshotProvider: { [weak self] in
            self?.makeWebDashboardSnapshot()
                ?? WebDashboardSnapshot(
                    generatedAt: Date(),
                    global: .empty,
                    repositories: []
                )
        },
        commandHandler: { [weak self] command in
            self?.handleWebDashboardCommand(command)
                ?? WebDashboardCommandResponse(
                    ok: false,
                    message: nil,
                    error: "ShipHook is no longer available.",
                    snapshot: WebDashboardSnapshot(
                        generatedAt: Date(),
                        global: .empty,
                        repositories: []
                    ),
                    inspectionPreview: nil
                )
        },
        developerHandler: { [weak self] command in
            guard let self else { throw DeveloperJobError("The build Mac is unavailable.") }
            return try self.handleDeveloperCommand(command)
        },
        releaseSourceHandler: { [weak self] id in
            guard let self else { throw DeveloperJobError("The build Mac is unavailable.") }
            return try await self.developerReleaseSource(for: id)
        },
        projectSetupHandler: { [weak self] setup, identity, profile, sparkle in
            guard let self else { throw DeveloperJobError("The build Mac is unavailable.") }
            return try await self.registerDeveloperProject(setup, identity: identity, profile: profile, sparkle: sparkle)
        }
    )

    init() {
        #if DEBUG && SHIPHOOK_MEDIA
        loadMediaFixture()
        #else
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.prepareForIntentionalShutdown()
            }
        }
        loadConfiguration()
        loadBuildHistory()
        do {
            pollCheckpoints = try buildHistoryStore.loadPollCheckpoints()
        } catch {
            lastGlobalError = "Could not load monitoring checkpoints. \(error.localizedDescription)"
        }
        refreshSigningIdentities()
        refreshNotarizationProfiles()
        refreshLaunchAtLoginStatus()
        refreshPublishedVersions()
        applyWebDashboardConfiguration()
        startPollingLoop()
        #endif
    }

    #if DEBUG && SHIPHOOK_MEDIA
    private func loadMediaFixture() {
        let projects = [
            ("Tidal Notes", "tidal-notes", "2.4.0", "8f3c2a1", "Polish Quick Capture and keyboard navigation"),
            ("Fieldwork", "fieldwork", "1.8.2", "63a50bd", "Improve offline project sync"),
            ("Relay Studio", "relay-studio", "3.1.0", "e2179f4", "Add per-device export presets"),
            ("Papertrail", "papertrail", "1.2.1", "5c9a422", "Improve document search")
        ]
        let now = Date()
        let repositories = projects.enumerated().map { index, project in
            let (name, id, version, sha, summary) = project
            let checkout = "~/Builds/\(id)"
            let xcode = XcodeBuildConfiguration(
                projectPath: "\(checkout)/\(name).xcodeproj", workspacePath: nil,
                scheme: name, appName: name, configuration: "Release",
                archivePath: "\(checkout)/.shiphook/\(name).xcarchive",
                artifactPath: "\(checkout)/.shiphook/\(name).zip"
            )
            var sparkle = SparkleConfiguration.default
            sparkle.appcastURL = "https://updates.example.com/\(id)/appcast.xml"
            sparkle.autoIncrementBuild = true
            var repo = RepositoryConfiguration(
                id: id, name: name, isEnabled: index < 3, releaseMode: index == 1 ? .manual : .automated,
                owner: "northstar-labs", repo: id, branch: "main", localCheckoutPath: checkout, workingDirectory: nil,
                buildOnFirstSeen: false, buildMode: .xcodeArchive, xcode: xcode, shell: nil,
                publishCommand: #"bash "$SHIPHOOK_BUNDLED_PUBLISH_SCRIPT""#,
                releaseNotesPath: nil, preferExistingReleaseNotesFile: true, githubTokenEnvVar: nil,
                environment: [:], versionStrategy: .shortSHA, sparkle: sparkle, notifications: nil,
                signing: SigningConfiguration(developmentTeam: "NORTHSTAR1",
                    codeSignIdentity: "Developer ID Application: Northstar Labs", codeSignStyle: .manual,
                    notarizationProfile: "northstar-notary")
            )
            repo.developerTestBranches = ["develop"]
            repo.developerArchiveBundleID = "com.example.\(id)"
            let builtAt = now.addingTimeInterval(-3_600 * Double(index + 1))
            let commit = sha + String(repeating: "0", count: 33)
            var state = RepositoryRuntimeState.initial(id: id)
            state.lastSeenSHA = commit
            state.lastBuiltSHA = commit
            state.lastCheckDate = now.addingTimeInterval(-60)
            state.lastSuccessDate = builtAt
            state.activity = .succeeded
            state.summary = "Published \(version) to Stable"
            state.releaseChannel = .stable
            state.lastCommitAuthorLogin = "maya"
            state.stageMessages = ["Checked out main", "Archived \(name)", "Notarization accepted", "Published v\(version)"]
            state.lastLog = """
            [git] Checked out main at \(sha)
            [archive] Archived \(name) \(version)
            [sign] Developer ID Application · Northstar Labs
            [notary] Accepted · stapled ticket
            [release] Published v\(version) to GitHub Releases
            [sparkle] Updated the stable appcast
            """
            repoStates[id] = state
            latestPublishedVersions[id] = AppcastVersion(marketingVersion: version, buildVersion: version.replacingOccurrences(of: ".", with: ""))
            let record = BuildRecord(id: id, repositoryID: id, repositoryName: name, version: version, sha: commit,
                builtAt: builtAt, releaseChannel: .stable, authorLogin: "maya", summary: summary)
            buildHistory.append(record)
            latestBuildByRepository[id] = record
            buildHistoryByRepository[id] = [record]
            releasesByRepository[id] = [
                GitHubReleaseSummary(id: index, tagName: "v\(version)", name: "\(name) \(version)",
                    body: summary, isPrerelease: false, publishedAt: builtAt, htmlURL: nil,
                    author: .init(login: "maya", avatarURL: nil, profileURL: nil))
            ]
            return repo
        }
        var fixture = AppConfiguration.default
        fixture.repositories = repositories
        fixture.webDashboardEnabled = true
        lastSavedConfiguration = fixture
        configuration = fixture
        configPath = "~/Library/Application Support/ShipHook/config.json"
        webDashboardURLString = "http://localhost:8787"
        webDashboardStatusMessage = "Local web dashboard is available at http://localhost:8787"
        launchAtLoginStatusMessage = "ShipHook starts when you log in."
        launchesAtLogin = true
        availableNotarizationProfiles = ["northstar-notary"]
    }

    func exportWebsiteDashboard() throws {
        try WebDashboardServer.exportMediaFixture(makeWebDashboardSnapshot(), to: MediaCapture.output)
    }

    func captureWebsiteMedia() async {
        await MediaCapture.finish {
            try await MediaCapture.settle()
            try MediaCapture.screenshot("shiphook")
            try exportWebsiteDashboard()
            let id = configuration.repositories[0].id
            let original = repoStates[id]
            repoStates[id]?.activity = .building
            repoStates[id]?.buildStartedAt = Date()
            repoStates[id]?.buildPhase = .notarizing
            repoStates[id]?.summary = "Notarizing Tidal Notes 2.4.1"
            repoStates[id]?.stageMessages = ["Checked out main", "Archived Tidal Notes", "Signed with Developer ID"]
            try await MediaCapture.settle()
            try MediaCapture.screenshot("shiphook-running")
            repoStates[id] = original
        }
    }
    #endif

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        pollingTask?.cancel()
    }

    private func updateMenuBarActivity() {
        let building = activeBuildRepositoryID != nil || activeDeveloperJob != nil
            || repoStates.values.contains { $0.activity == .building && $0.buildPhase != .queued }
        if building {
            menuBarStatus.setActivity("Build in progress")
        } else if repoStates.values.contains(where: { $0.activity == .polling }) {
            menuBarStatus.setActivity("Checking repositories")
        } else {
            menuBarStatus.setActivity(nil)
        }
    }

    func loadConfiguration() {
        do {
            configuration = try configStore.loadConfiguration()
            normalizeConfiguration()
            let migrationError: Error?
            do {
                try migrateInlineGitHubTokenToKeychainIfNeeded()
                migrationError = nil
            } catch {
                migrationError = error
            }
            configPath = configStore.configURL.path
            refreshStoredGlobalGitHubTokenStatus()
            lastSavedConfiguration = configuration
            synchronizeRuntimeState()
            refreshDirtyState()
            refreshNotarizationProfiles()
            refreshPublishedVersions()
            lastGlobalError = migrationError.map { "Could not migrate inline GitHub token to Keychain: \($0.localizedDescription)" }
        } catch {
            lastGlobalError = error.localizedDescription
        }
    }

    func saveConfiguration() {
        do {
            normalizeConfiguration()
            for repository in configuration.repositories where !repository.owner.isEmpty && !repository.repo.isEmpty {
                try validateReleaseDestination(repository)
            }
            try persistGlobalGitHubTokenIfNeeded()
            configuration.repositories = configuration.repositories.map { repository in
                var repository = repository
                if repository.buildMode == .xcodeArchive && repository.xcode == nil {
                    repository.xcode = .default
                }
                if repository.buildMode == .shell && repository.shell == nil {
                    repository.shell = .default
                }
                if repository.sparkle == nil {
                    repository.sparkle = .default
                }
                if repository.notifications == nil {
                    repository.notifications = .default
                }
                if repository.signing == nil {
                    repository.signing = .default
                }
                return repository
            }
            try configStore.saveConfiguration(configuration)
            lastSavedConfiguration = configuration
            refreshStoredGlobalGitHubTokenStatus()
            synchronizeRuntimeState()
            refreshDirtyState()
            refreshNotarizationProfiles()
            refreshPublishedVersions()
            lastGlobalError = nil
        } catch {
            lastGlobalError = error.localizedDescription
        }
    }

    func addRepository() -> String {
        let repository = RepositoryConfiguration.blank()
        configuration.repositories.append(repository)
        repoStates[repository.id] = .initial(id: repository.id)
        return repository.id
    }

    func removeRepositories(atOffsets offsets: IndexSet) {
        let idsToRemove = offsets.map { configuration.repositories[$0].id }
        configuration.repositories.remove(atOffsets: offsets)
        idsToRemove.forEach { repositoryID in
            repoStates.removeValue(forKey: repositoryID)
            inFlightBuilds.remove(repositoryID)
            queuedBuilds.removeValue(forKey: repositoryID)
            queuedBuildOrder.removeAll { queuedID in queuedID == repositoryID }
            buildHistoryByRepository.removeValue(forKey: repositoryID)
            latestBuildByRepository.removeValue(forKey: repositoryID)
            latestPublishedVersions.removeValue(forKey: repositoryID)
            latestPublishedBetaVersions.removeValue(forKey: repositoryID)
            publishedFeedUpdates.removeValue(forKey: repositoryID)
            rollbackFeedUpdates.removeValue(forKey: repositoryID)
            releasesByRepository.removeValue(forKey: repositoryID)
            webIconDataByRepositoryID.removeValue(forKey: repositoryID)
            releaseExplorerErrors.removeValue(forKey: repositoryID)
            releaseExplorerLoadingRepositoryIDs.remove(repositoryID)
            releaseExplorerLastRefreshedAt.removeValue(forKey: repositoryID)
            buildCommitAuthors = buildCommitAuthors.filter { key, _ in
                !key.hasPrefix("\(repositoryID)|")
            }
            buildCommitAuthorAvatarURLs = buildCommitAuthorAvatarURLs.filter { key, _ in
                !key.hasPrefix("\(repositoryID)|")
            }
            buildCommitAuthorProfileURLs = buildCommitAuthorProfileURLs.filter { key, _ in
                !key.hasPrefix("\(repositoryID)|")
            }
            buildCommitAuthorLookupInFlight.remove(repositoryID)
            buildCommitAuthorLookupInFlightKeys = buildCommitAuthorLookupInFlightKeys.filter { key in
                !key.hasPrefix("\(repositoryID)|")
            }
            logBuffers.removeValue(forKey: repositoryID)
            logFlushTasks[repositoryID]?.cancel()
            logFlushTasks.removeValue(forKey: repositoryID)
        }
    }

    func makeRepositoryFromInspection(
        localCheckoutPath: String,
        fallbackOwner: String,
        fallbackRepo: String,
        fallbackBranch: String,
        selectedScheme: String?,
        inspection cachedInspection: ProjectInspectionResult? = nil,
        sourceBranch: String? = nil,
        feedBranch: String? = nil,
        useReleaseNamespace: Bool = false,
        alsoAdding: [RepositoryConfiguration] = []
    ) throws -> RepositoryConfiguration {
        let inspection = try cachedInspection ?? inspectCheckout(localCheckoutPath: localCheckoutPath)
        let scheme = selectedScheme ?? inspection.suggestedScheme ?? ""
        let owner = !(inspection.owner ?? "").isEmpty ? inspection.owner! : fallbackOwner
        let checkoutFolderName = URL(fileURLWithPath: (localCheckoutPath as NSString).expandingTildeInPath).lastPathComponent
        let repo = !(inspection.repo ?? "").isEmpty ? inspection.repo! : (fallbackRepo.isEmpty ? checkoutFolderName : fallbackRepo)
        let detectedBranch = inspection.branch.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 } ?? fallbackBranch
        let branch = sourceBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? detectedBranch
        let appName = inspection.appProductsByScheme?[scheme] ?? (scheme.isEmpty ? repo : scheme)
        let safeName = appName.replacingOccurrences(of: " ", with: "-")
        let archivePath = defaultArchivePath(appName: safeName)
        let artifactPath = "\(archivePath)/Products/Applications/\(appName).app"

        var repository = RepositoryConfiguration(
            id: "repo-\(UUID().uuidString.prefix(8).lowercased())",
            name: appName.isEmpty ? repo : appName,
            isEnabled: true,
            releaseMode: .automated,
            owner: owner,
            repo: repo,
            branch: branch.isEmpty ? "main" : branch,
            localCheckoutPath: localCheckoutPath,
            workingDirectory: localCheckoutPath,
            buildOnFirstSeen: false,
            buildMode: .xcodeArchive,
            xcode: XcodeBuildConfiguration(
                projectPath: inspection.projectPath,
                workspacePath: inspection.workspacePath,
                scheme: scheme,
                appName: appName,
                configuration: "Release",
                archivePath: archivePath,
                artifactPath: artifactPath
            ),
            shell: .default,
            publishCommand: """
            bash "$SHIPHOOK_BUNDLED_PUBLISH_SCRIPT" --version "$SHIPHOOK_VERSION" --artifact "$SHIPHOOK_ARTIFACT_PATH" --app-name "$SHIPHOOK_APP_NAME" --repo-owner "$SHIPHOOK_GITHUB_OWNER" --repo-name "$SHIPHOOK_GITHUB_REPO" --channel "$SHIPHOOK_RELEASE_CHANNEL" --release-notes "$SHIPHOOK_RELEASE_NOTES_PATH" --docs-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH/docs" --releases-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH/release-artifacts" --working-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH"
            """,
            releaseNotesPath: inspection.releaseNotesPath,
            preferExistingReleaseNotesFile: false,
            githubTokenEnvVar: nil,
            environment: [:],
            versionStrategy: .shortSHATimestamp,
            sparkle: SparkleConfiguration(
                appcastURL: defaultAppcastURL(owner: owner, repo: repo),
                autoIncrementBuild: false,
                skipIfVersionIsNotNewer: true,
                deltaUpdatesEnabled: false,
                betaIconPath: nil
            ),
            notifications: .default,
            signing: .default
        )
        let siblings = (configuration.repositories + alsoAdding).filter {
            $0.owner.caseInsensitiveCompare(owner) == .orderedSame && $0.repo.caseInsensitiveCompare(repo) == .orderedSame
        }
        let isShipHookRepository = "\(owner)/\(repo)".caseInsensitiveCompare("maxhewett/ShipHook") == .orderedSame
        let isShipHookServer = isShipHookRepository && scheme == "ShipHook"
        let isShipHookDeveloper = isShipHookRepository && scheme == "ShipHook Developer"
        if isShipHookDeveloper || (!isShipHookServer && (useReleaseNamespace || !siblings.isEmpty)) {
            let base = RepositoryConfiguration.suggestedReleaseNamespace(for: scheme)
            let suggested = base.isEmpty ? "app" : base
            let taken = Set(siblings.compactMap(\.releaseNamespace))
            var namespace = suggested
            if !isShipHookDeveloper {
                var suffix = 2
                while taken.contains(namespace) {
                    namespace = "\(suggested)-\(suffix)"
                    suffix += 1
                }
            }
            repository.releaseNamespace = namespace
            let archive = defaultArchivePath(appName: "\(safeName)-\(namespace)")
            repository.xcode?.archivePath = archive
            repository.xcode?.artifactPath = "\(archive)/Products/Applications/\(appName).app"
            let feedURL = isShipHookDeveloper ? "https://maxhewett.github.io/ShipHook/apps/shiphook-developer/appcast.xml"
                : repository.defaultFeedURL()
            repository.sparkle?.appcastURL = feedURL
            repository.releaseNotesPath = nil
        }
        let publishingBranch = feedBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        repository.feedBranch = publishingBranch.isEmpty
            ? siblings.first(where: { $0.githubOnlyReleases != true })?.publishingBranch ?? (isShipHookRepository ? "main" : nil)
            : publishingBranch
        if isShipHookDeveloper {
            repository.releaseMode = .manual
            repository.developerArchiveBundleID = "com.example.ShipHookDeveloper"
        }
        return repository
    }

    func configuredApp(
        scheme: String, owner: String, repo: String, branch: String
    ) -> RepositoryConfiguration? {
        configuration.repositories.first {
            $0.owner.caseInsensitiveCompare(owner) == .orderedSame
                && $0.repo.caseInsensitiveCompare(repo) == .orderedSame
                && $0.branch == branch && $0.buildMode == .xcodeArchive && $0.xcode?.scheme == scheme
        }
    }

    func validateReleaseDestination(_ repository: RepositoryConfiguration, alsoAdding: [RepositoryConfiguration] = []) throws {
        if repository.buildMode == .xcodeArchive {
            _ = try BundleIdentifierOverride.validated(repository.xcode?.bundleIdentifierOverride)
        }
        if let namespace = repository.releaseNamespace, !RepositoryConfiguration.isValidReleaseNamespace(namespace) {
            throw DeveloperJobError("Release namespaces must use lowercase letters, numbers, and hyphens.")
        }
        for branch in Set([repository.branch, repository.publishingBranch]) {
            do {
                _ = try processRunner.run("/usr/bin/git", arguments: ["check-ref-format", "refs/heads/\(branch)"], currentDirectory: "/")
            } catch {
                throw DeveloperJobError("“\(branch)” is not a valid Git branch.")
            }
        }
        let siblings = (configuration.repositories + alsoAdding).filter {
            $0.id != repository.id && $0.owner.caseInsensitiveCompare(repository.owner) == .orderedSame
                && $0.repo.caseInsensitiveCompare(repository.repo) == .orderedSame
        }
        if let sibling = siblings.first(where: { $0.releaseTagPrefix == repository.releaseTagPrefix }) {
            throw DeveloperJobError("“\(repository.name)” and “\(sibling.name)” share the same release tags. Give each app its own release namespace.")
        }
        func feed(_ config: RepositoryConfiguration) -> String? {
            let configured = config.sparkle?.appcastURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return configured.isEmpty ? config.defaultFeedURL() : configured
        }
        if repository.githubOnlyReleases != true, let feedURL = feed(repository),
           let sibling = siblings.first(where: { $0.githubOnlyReleases != true && feed($0) == feedURL }) {
            throw DeveloperJobError("“\(repository.name)” and “\(sibling.name)” point to the same Sparkle feed.")
        }
    }

    func addRepository(_ repository: RepositoryConfiguration) -> String {
        configuration.repositories.append(repository)
        repoStates[repository.id] = .initial(id: repository.id)
        return repository.id
    }

    func inspectCheckout(localCheckoutPath: String) throws -> ProjectInspectionResult {
        try projectInspector.inspect(localCheckoutPath: localCheckoutPath)
    }

    func inspectCheckoutInBackground(localCheckoutPath: String) async throws -> ProjectInspectionResult {
        let inspector = projectInspector
        return try await Task.detached(priority: .userInitiated) {
            try inspector.inspect(localCheckoutPath: localCheckoutPath)
        }.value
    }

    func inspectReleaseStateInBackground(for repository: RepositoryConfiguration) async throws -> ReleaseInspection? {
        let planner = releasePlanner
        return try await Task.detached(priority: .utility) {
            try planner.inspectReleaseState(for: repository)
        }.value
    }

    func defaultAppcastURL(owner: String, repo: String) -> String? {
        guard !owner.isEmpty, !repo.isEmpty else {
            return nil
        }
        return "https://\(owner).github.io/\(repo)/appcast.xml"
    }

    func defaultArchivePath(appName: String, now: Date = Date()) -> String {
        let archivesRoot = ("~/Library/Developer/Xcode/Archives" as NSString).expandingTildeInPath

        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.timeZone = .current
        dayFormatter.dateFormat = "yyyy-MM-dd"

        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = .current
        timeFormatter.dateFormat = "HH.mm.ss"

        let safeAppName = appName.isEmpty ? "App" : appName
        return "\(archivesRoot)/\(dayFormatter.string(from: now))/\(safeAppName) \(timeFormatter.string(from: now)).xcarchive"
    }

    func refreshSigningIdentities() {
        do {
            let inspection = try signingInspector.inspectAvailableIdentities()
            availableSigningIdentities = inspection.identities
            lastSigningIdentityError = nil
            signingDiagnostics = try signingInspector.diagnostics()
        } catch {
            availableSigningIdentities = []
            lastSigningIdentityError = error.localizedDescription
            signingDiagnostics = nil
        }
    }

    func storeNotarizationProfile(
        profileName: String,
        appleID: String,
        teamID: String,
        appSpecificPassword: String
    ) throws {
        let trimmedProfileName = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAppleID = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTeamID = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = appSpecificPassword.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedProfileName.isEmpty,
              !trimmedAppleID.isEmpty,
              !trimmedTeamID.isEmpty,
              !trimmedPassword.isEmpty else {
            throw NSError(
                domain: "ShipHook",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: "Profile name, Apple ID, Team ID, and app-specific password are all required."]
            )
        }

        _ = try XcodeTools().run(
            .xcrun,
            arguments: [
                "notarytool", "store-credentials", trimmedProfileName,
                "--apple-id", trimmedAppleID,
                "--team-id", trimmedTeamID,
                "--password", trimmedPassword
            ],
            currentDirectory: NSHomeDirectory(),
            environment: [:]
        )
        registerNotarizationProfile(trimmedProfileName)
    }

    func triggerManualPoll(for repositoryID: String) {
        Task {
            await checkRepositories(force: true, repositoryID: repositoryID)
        }
    }

    func triggerManualPollAll() {
        Task {
            await checkRepositories(force: true, repositoryID: nil)
        }
    }

    func isRepositoryBusy(_ id: String) -> Bool {
        checkingRepositoryIDs.contains(id) || inFlightBuilds.contains(id)
            || queuedBuilds[id] != nil || activeDeveloperJob?.request.repositoryID == id
    }

    func triggerRepositoryInspection(for id: String? = nil, in project: ShipHookXcodeProject? = nil) {
        Task {
            for repository in configuration.repositories where id == nil || repository.id == id {
                guard (project == nil || project == repository.xcodeProjectGroup), !isRepositoryBusy(repository.id) else { continue }
                await check(repository: repository, force: true, inspectOnly: true)
            }
        }
    }

    func refreshReleaseExplorer(for repositoryID: String) {
        refreshReleaseExplorer(for: repositoryID, force: true)
    }

    func refreshReleaseExplorer(for repositoryID: String, force: Bool) {
        #if DEBUG && SHIPHOOK_MEDIA
        return
        #else
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            return
        }
        if releaseExplorerLoadingRepositoryIDs.contains(repositoryID) {
            return
        }
        if !force,
           let lastRefresh = releaseExplorerLastRefreshedAt[repositoryID],
           Date().timeIntervalSince(lastRefresh) < 120,
           releasesByRepository[repositoryID] != nil {
            return
        }

        let token = githubToken(for: repository)
        let githubAPI = self.githubAPI
        releaseExplorerLoadingRepositoryIDs.insert(repositoryID)
        releaseExplorerErrors.removeValue(forKey: repositoryID)

        Task.detached(priority: .utility) {
            do {
                let releases = try await githubAPI.listReleases(
                    owner: repository.owner,
                    repo: repository.repo,
                    token: token,
                    perPage: 30,
                    tagPrefix: repository.releaseTagPrefix
                )
                await MainActor.run {
                    self.releasesByRepository[repositoryID] = releases
                    self.releaseExplorerLastRefreshedAt[repositoryID] = Date()
                    self.releaseExplorerLoadingRepositoryIDs.remove(repositoryID)
                }
            } catch {
                await MainActor.run {
                    self.releaseExplorerErrors[repositoryID] = error.localizedDescription
                    self.releaseExplorerLoadingRepositoryIDs.remove(repositoryID)
                }
            }
        }
        #endif
    }

    func rollbackRelease(repositoryID: String, release: GitHubReleaseSummary) {
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            return
        }

        let token = githubToken(for: repository)
        let githubAPI = self.githubAPI
        releaseExplorerLoadingRepositoryIDs.insert(repositoryID)
        releaseExplorerErrors.removeValue(forKey: repositoryID)

        Task.detached(priority: .userInitiated) {
            do {
                let summary = try await Self.performReleaseRollback(
                    repository: repository,
                    release: release,
                    token: token,
                    githubAPI: githubAPI,
                    onFeedPush: { update in
                        await MainActor.run {
                            self.rollbackFeedUpdates[repositoryID] = (update, Date())
                        }
                    }
                )

                let releases = try await githubAPI.listReleases(
                    owner: repository.owner,
                    repo: repository.repo,
                    token: token,
                    perPage: 30,
                    tagPrefix: repository.releaseTagPrefix
                )

                await MainActor.run {
                    self.releasesByRepository[repositoryID] = releases
                    self.releaseExplorerLastRefreshedAt[repositoryID] = Date()
                    self.releaseExplorerLoadingRepositoryIDs.remove(repositoryID)
                    self.releaseExplorerErrors.removeValue(forKey: repositoryID)
                    self.updateState(for: repositoryID) {
                        $0.summary = summary
                    }
                    self.refreshPublishedVersions()
                }
            } catch {
                await MainActor.run {
                    self.releaseExplorerErrors[repositoryID] = error.localizedDescription
                    self.releaseExplorerLoadingRepositoryIDs.remove(repositoryID)
                }
            }
        }
    }

    func openConfigInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configPath)])
    }

    func openWebDashboard() {
        guard let webDashboardURLString,
              let url = URL(string: webDashboardURLString) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func desktopWebAccounts() -> [DesktopWebAccount] {
        webDashboardServer.desktopWebAccounts()
    }

    func inviteDesktopWebAccount(username: String, baseURL: String?) throws -> URL {
        let host = configuration.webDashboardLocalAddress ?? "localhost"
        return try webDashboardServer.inviteDesktopWebAccount(
            username: username,
            baseURL: baseURL,
            localURL: "http://\(host):\(configuration.webDashboardPort)"
        )
    }

    func refreshLaunchAtLoginStatus() {
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            launchesAtLogin = status == .enabled
            switch status {
            case .enabled:
                launchAtLoginStatusMessage = "ShipHook will open automatically when you log in."
            case .requiresApproval:
                launchAtLoginStatusMessage = "Login launch is waiting for approval in System Settings."
            case .notFound:
                launchAtLoginStatusMessage = "Install ShipHook in Applications before enabling launch at login."
            case .notRegistered:
                launchAtLoginStatusMessage = "Launch at login is turned off."
            @unknown default:
                launchAtLoginStatusMessage = nil
            }
        } else {
            launchesAtLogin = false
            launchAtLoginStatusMessage = "Launch at login requires a newer version of macOS."
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        guard #available(macOS 13.0, *) else {
            throw NSError(
                domain: "ShipHook",
                code: 501,
                userInfo: [NSLocalizedDescriptionKey: "Launch at login requires a newer version of macOS."]
            )
        }

        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }

        refreshLaunchAtLoginStatus()
    }

    func handleWebDashboardCommand(_ command: WebDashboardCommand) -> WebDashboardCommandResponse {
        switch command {
        case let .saveConfiguration(configuration):
            var nextConfiguration = configuration
            nextConfiguration.webDashboardLocalAddress = self.configuration.webDashboardLocalAddress
            if nextConfiguration.githubToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                || Self.normalizedGitHubToken(nextConfiguration.githubToken) == nil {
                nextConfiguration.githubToken = self.configuration.githubToken
            }
            self.configuration = nextConfiguration
            saveConfiguration()
            if let lastGlobalError {
                return webDashboardResponse(error: lastGlobalError)
            }
            return webDashboardResponse(message: "Configuration saved.")

        case .reloadConfiguration:
            loadConfiguration()
            if let lastGlobalError {
                return webDashboardResponse(error: lastGlobalError)
            }
            return webDashboardResponse(message: "Configuration reloaded from disk.")

        case .addRepository:
            _ = addRepository()
            saveConfiguration()
            if let lastGlobalError {
                return webDashboardResponse(error: lastGlobalError)
            }
            return webDashboardResponse(message: "Repository added.")

        case let .inspectRepository(request):
            do {
                let inspection = try inspectCheckout(localCheckoutPath: request.localCheckoutPath)
                let preview = try makeRepositoryFromInspection(
                    localCheckoutPath: request.localCheckoutPath,
                    fallbackOwner: request.fallbackOwner,
                    fallbackRepo: request.fallbackRepo,
                    fallbackBranch: request.fallbackBranch,
                    selectedScheme: inspection.suggestedScheme ?? inspection.schemes.first
                )
                return webDashboardResponse(
                    message: "Inspection succeeded.",
                    inspectionPreview: WebDashboardRepositoryInspectionPreview(
                        inspection: inspection,
                        suggestedRepository: preview
                    )
                )
            } catch {
                return webDashboardResponse(error: error.localizedDescription)
            }

        case let .addRepositoryFromInspection(submission):
            do {
                var repository = try makeRepositoryFromInspection(
                    localCheckoutPath: submission.localCheckoutPath,
                    fallbackOwner: submission.fallbackOwner,
                    fallbackRepo: submission.fallbackRepo,
                    fallbackBranch: submission.fallbackBranch,
                    selectedScheme: submission.selectedScheme
                )
                if configuredApp(scheme: repository.xcode?.scheme ?? "", owner: repository.owner,
                                 repo: repository.repo, branch: repository.branch) != nil {
                    throw DeveloperJobError("This Xcode scheme and branch are already configured. Open the existing project to change its release settings.")
                }
                repository.xcode?.bundleIdentifierOverride = try BundleIdentifierOverride.validated(submission.bundleIdentifierOverride)
                try validateReleaseDestination(repository)
                _ = addRepository(repository)
                saveConfiguration()
                if let lastGlobalError {
                    return webDashboardResponse(error: lastGlobalError)
                }
                return webDashboardResponse(message: "Repository added from inspection.")
            } catch {
                return webDashboardResponse(error: error.localizedDescription)
            }

        case let .removeRepository(repositoryID):
            guard let index = configuration.repositories.firstIndex(where: { $0.id == repositoryID }) else {
                return webDashboardResponse(error: "Repository not found.")
            }
            removeRepositories(atOffsets: IndexSet(integer: index))
            saveConfiguration()
            if let lastGlobalError {
                return webDashboardResponse(error: lastGlobalError)
            }
            return webDashboardResponse(message: "Repository removed.")

        case .pollAll:
            triggerManualPollAll()
            return webDashboardResponse(message: "Polling all repositories.")

        case let .pollRepository(repositoryID):
            triggerManualPoll(for: repositoryID)
            return webDashboardResponse(message: "Polling repository.")

        case let .pullRepository(repositoryID):
            do {
                try pullRepository(repositoryID)
                return webDashboardResponse(message: "Repository pulled.")
            } catch {
                return webDashboardResponse(error: error.localizedDescription)
            }

        case let .recloneRepository(repositoryID):
            do {
                try recloneRepository(repositoryID)
                return webDashboardResponse(message: "Repository recloned. Checking branch state.")
            } catch {
                return webDashboardResponse(error: error.localizedDescription)
            }

        case let .setRepositoryEnabled(repositoryID, enabled):
            guard configuration.repositories.contains(where: { $0.id == repositoryID }) else {
                return webDashboardResponse(error: "Repository not found.")
            }
            setRepositoryEnabled(repositoryID, enabled: enabled)
            updateState(for: repositoryID) {
                $0.activity = .idle
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.lastCheckDate = Date()
                $0.summary = enabled ? "Waiting for next check" : "Repository is paused"
            }
            persistConfigurationQuietly()
            if let lastGlobalError {
                return webDashboardResponse(error: lastGlobalError)
            }
            return webDashboardResponse(
                message: enabled ? "Repository resumed." : "Repository paused."
            )

        case let .resetBuildState(repositoryID):
            resetBuildState(for: repositoryID)
            return webDashboardResponse(message: "Build state reset.")

        case let .refreshReleases(repositoryID):
            refreshReleaseExplorer(for: repositoryID, force: true)
            return webDashboardResponse(message: "Refreshing releases.")

        case let .rollbackRelease(repositoryID, tagName):
            guard let release = releasesByRepository[repositoryID]?.first(where: { $0.tagName == tagName }) else {
                return webDashboardResponse(error: "Release \(tagName) is not loaded. Refresh releases and try again.")
            }
            rollbackRelease(repositoryID: repositoryID, release: release)
            return webDashboardResponse(message: "Rolling back to \(tagName).")

        case let .setLaunchAtLogin(enabled):
            do {
                try setLaunchAtLogin(enabled)
                return webDashboardResponse(
                    message: enabled
                        ? "Launch at login enabled."
                        : "Launch at login disabled."
                )
            } catch {
                refreshLaunchAtLoginStatus()
                return webDashboardResponse(error: error.localizedDescription)
            }

        case .restartAgent:
            prepareForIntentionalShutdown()
            restartAgentFromWebDashboard()
            return webDashboardResponse(message: "Restarting ShipHook. The dashboard will reconnect after the app relaunches.")

        case .refreshSigningIdentities:
            refreshSigningIdentities()
            if let lastSigningIdentityError {
                return webDashboardResponse(error: lastSigningIdentityError)
            }
            return webDashboardResponse(message: "Signing identities refreshed.")

        case let .storeNotarizationProfile(profile):
            do {
                try storeNotarizationProfile(
                    profileName: profile.profileName,
                    appleID: profile.appleID,
                    teamID: profile.teamID,
                    appSpecificPassword: profile.appSpecificPassword
                )
                return webDashboardResponse(message: "Notarization profile stored.")
            } catch {
                return webDashboardResponse(error: error.localizedDescription)
            }
        }
    }

    private func restartAgentFromWebDashboard() {
        let bundleURL = Bundle.main.bundleURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
                NSApp.terminate(nil)
            }
        }
    }

    private func prepareForIntentionalShutdown() {
        isIntentionalShutdown = true
        pollingTask?.cancel()
    }

    func publishedVersion(for repository: RepositoryConfiguration) -> String? {
        guard let published = latestPublishedVersions[repository.id] else {
            return nil
        }

        if let marketingVersion = published.marketingVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !marketingVersion.isEmpty {
            return marketingVersion
        }

        let buildVersion = published.buildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return buildVersion.isEmpty ? nil : buildVersion
    }

    func history(for repositoryID: String) -> [BuildRecord] {
        buildHistoryByRepository[repositoryID] ?? []
    }

    func latestBuildRecord(for repositoryID: String) -> BuildRecord? {
        latestBuildByRepository[repositoryID]
    }

    func buildCommitAuthor(for repositoryID: String, sha: String) -> String? {
        buildCommitAuthors["\(repositoryID)|\(sha.lowercased())"]
    }

    func buildCommitAuthorAvatarURL(for repositoryID: String, sha: String) -> URL? {
        buildCommitAuthorAvatarURLs["\(repositoryID)|\(sha.lowercased())"]
    }

    func buildCommitAuthorProfileURL(for repositoryID: String, sha: String) -> URL? {
        buildCommitAuthorProfileURLs["\(repositoryID)|\(sha.lowercased())"]
    }

    func ensureBuildCommitAuthor(for repositoryID: String, sha: String) {
        #if !(DEBUG && SHIPHOOK_MEDIA)
        let key = "\(repositoryID)|\(sha.lowercased())"
        if buildCommitAuthors[key] != nil || buildCommitAuthorLookupInFlightKeys.contains(key) {
            return
        }
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            return
        }

        buildCommitAuthorLookupInFlightKeys.insert(key)
        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        let token = githubToken(for: repository)
        let githubAPI = self.githubAPI

        Task.detached(priority: .utility) {
            var resolvedDisplayName: String?
            var resolvedAvatarURL: URL?
            var resolvedProfileURL: URL?

            if let remoteAuthor = try? await githubAPI.commitAuthor(
                owner: repository.owner,
                repo: repository.repo,
                sha: sha,
                token: token
            ) {
                resolvedDisplayName = remoteAuthor.displayName
                resolvedAvatarURL = remoteAuthor.avatarURL
                resolvedProfileURL = remoteAuthor.profileURL
            } else if let author = Self.resolveGitCommitAuthor(checkoutPath: checkoutPath, sha: sha),
                      !author.isEmpty {
                resolvedDisplayName = author
            }
            let finalDisplayName = resolvedDisplayName
            let finalAvatarURL = resolvedAvatarURL
            let finalProfileURL = resolvedProfileURL

            await MainActor.run {
                self.buildCommitAuthorLookupInFlightKeys.remove(key)
                if let finalDisplayName, !finalDisplayName.isEmpty {
                    self.buildCommitAuthors[key] = finalDisplayName
                }
                if let finalAvatarURL {
                    self.buildCommitAuthorAvatarURLs[key] = finalAvatarURL
                }
                if let finalProfileURL {
                    self.buildCommitAuthorProfileURLs[key] = finalProfileURL
                }
            }
        }
        #endif
    }

    func preloadBuildCommitAuthors(for repositoryID: String) {
        #if !(DEBUG && SHIPHOOK_MEDIA)
        guard !buildCommitAuthorLookupInFlight.contains(repositoryID) else {
            return
        }
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            return
        }
        let records = Array((buildHistoryByRepository[repositoryID] ?? []).prefix(36))
        guard !records.isEmpty else {
            return
        }

        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        let token = githubToken(for: repository)
        let githubAPI = self.githubAPI
        let unresolved = records.filter { record in
            let key = "\(repositoryID)|\(record.sha.lowercased())"
            if buildCommitAuthors[key] != nil {
                return false
            }
            return true
        }

        guard !unresolved.isEmpty else {
            return
        }
        buildCommitAuthorLookupInFlight.insert(repositoryID)

        Task.detached(priority: .utility) {
            var resolved: [String: String] = [:]
            var avatars: [String: URL] = [:]
            var profiles: [String: URL] = [:]
            let unresolvedKeys = unresolved.map { "\(repositoryID)|\($0.sha.lowercased())" }

            await MainActor.run {
                for key in unresolvedKeys {
                    self.buildCommitAuthorLookupInFlightKeys.insert(key)
                }
            }

            for record in unresolved {
                let key = "\(repositoryID)|\(record.sha.lowercased())"

                if let login = record.authorLogin, !login.isEmpty {
                    resolved[key] = "@\(login)"
                    if let avatar = record.authorAvatarURL {
                        avatars[key] = avatar
                    }
                    if let profile = record.authorProfileURL {
                        profiles[key] = profile
                    }
                    continue
                }

                if let remoteAuthor = try? await githubAPI.commitAuthor(
                    owner: repository.owner,
                    repo: repository.repo,
                    sha: record.sha,
                    token: token
                ) {
                    resolved[key] = remoteAuthor.displayName
                    if let avatar = remoteAuthor.avatarURL {
                        avatars[key] = avatar
                    }
                    if let profile = remoteAuthor.profileURL {
                        profiles[key] = profile
                    }
                    continue
                }

                if let author = Self.resolveGitCommitAuthor(checkoutPath: checkoutPath, sha: record.sha),
                   !author.isEmpty {
                    resolved[key] = author
                }
            }
            let resolvedAuthors = resolved
            let resolvedAvatars = avatars
            let resolvedProfiles = profiles

            await MainActor.run {
                self.buildCommitAuthorLookupInFlight.remove(repositoryID)
                self.buildCommitAuthors.merge(resolvedAuthors) { current, _ in current }
                self.buildCommitAuthorAvatarURLs.merge(resolvedAvatars) { current, _ in current }
                self.buildCommitAuthorProfileURLs.merge(resolvedProfiles) { current, _ in current }
                for record in unresolved {
                    let key = "\(repositoryID)|\(record.sha.lowercased())"
                    self.buildCommitAuthorLookupInFlightKeys.remove(key)
                }
            }
        }
        #endif
    }

    func displayedVersion(for repository: RepositoryConfiguration) -> String? {
        if let localVersion = latestBuildRecord(for: repository.id)?.version, !localVersion.isEmpty {
            return localVersion
        }

        guard let published = latestPublishedVersions[repository.id] else {
            return nil
        }

        if let marketingVersion = published.marketingVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !marketingVersion.isEmpty {
            return marketingVersion
        }

        let buildVersion = published.buildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return buildVersion.isEmpty ? nil : buildVersion
    }

    func resetBuildState(for repositoryID: String) {
        guard activeDeveloperJob?.request.repositoryID != repositoryID else { return }
        inFlightBuilds.remove(repositoryID)
        queuedBuilds.removeValue(forKey: repositoryID)
        queuedBuildOrder.removeAll { $0 == repositoryID }
        buildVersionsInFlight.removeValue(forKey: repositoryID)
        logBuffers.removeValue(forKey: repositoryID)
        logFlushTasks[repositoryID]?.cancel()
        logFlushTasks.removeValue(forKey: repositoryID)
        consecutiveBuildFailures[repositoryID] = 0
        if activeBuildRepositoryID == repositoryID {
            activeBuildRepositoryID = nil
        }
        updateState(for: repositoryID) {
            $0.activity = .idle
            $0.buildStartedAt = nil
            $0.buildPhase = .idle
            $0.buildDetail = nil
            $0.summary = "Build state reset. Ready to check again."
        }
        startNextQueuedBuildIfPossible()
    }

    func recloneRepository(_ repositoryID: String) throws {
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            throw NSError(domain: "ShipHook", code: 910, userInfo: [NSLocalizedDescriptionKey: "Repository not found."])
        }
        if activeCheckoutMatches(repository) || inFlightBuilds.contains(repositoryID)
            || queuedBuilds[repositoryID] != nil {
            throw NSError(domain: "ShipHook", code: 911, userInfo: [NSLocalizedDescriptionKey: "This repository is currently being checked or built. Let that finish before recloning."])
        }

        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        let checkoutURL = URL(fileURLWithPath: checkoutPath)
        try validateSafeReclonePath(checkoutURL)

        let remoteURL = try resolvedRemoteURL(for: repository, checkoutPath: checkoutPath)
        let parentURL = checkoutURL.deletingLastPathComponent()
        let fileManager = FileManager.default

        updateState(for: repositoryID) {
            $0.activity = .polling
            $0.buildStartedAt = nil
            $0.buildPhase = .syncing
            $0.buildDetail = nil
            $0.lastError = nil
            $0.lastCheckDate = Date()
            $0.summary = "Recloning local checkout"
            $0.lastLog = "Preparing to reclone \(repository.name)...\n"
            $0.lastLogPath = nil
        }

        releaseExplorerErrors.removeValue(forKey: repositoryID)
        releaseExplorerLastRefreshedAt.removeValue(forKey: repositoryID)
        releasesByRepository.removeValue(forKey: repositoryID)
        buildVersionsInFlight.removeValue(forKey: repositoryID)
        logBuffers.removeValue(forKey: repositoryID)
        logFlushTasks[repositoryID]?.cancel()
        logFlushTasks.removeValue(forKey: repositoryID)
        do {
            if fileManager.fileExists(atPath: checkoutPath) {
                try fileManager.removeItem(at: checkoutURL)
            }
            try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true, attributes: nil)

            let result = try processRunner.run(
                "git",
                arguments: ["clone", "--branch", repository.branch, "--single-branch", remoteURL, checkoutPath],
                currentDirectory: parentURL.path,
                environment: repository.usesManagedCheckout
                    ? GitHubGitAuthentication.environment(owner: repository.owner, repository: repository.repo, token: githubToken(for: repository))
                    : [:]
            )

            updateState(for: repositoryID) {
                $0.activity = .idle
                $0.buildStartedAt = nil
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.summary = "Repository recloned. Waiting for branch check."
                $0.lastLog = tailLines(from: result.output, limit: 120)
                $0.lastError = nil
                $0.lastSeenSHA = nil
                $0.lastBuiltSHA = nil
            }

            triggerManualPoll(for: repositoryID)
        } catch {
            updateState(for: repositoryID) {
                $0.activity = .idle
                $0.buildStartedAt = nil
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.summary = "Reclone failed"
                $0.lastError = error.localizedDescription
            }
            throw error
        }
    }

    func pullRepository(_ repositoryID: String) throws {
        guard let repository = configuration.repositories.first(where: { $0.id == repositoryID }) else {
            throw NSError(domain: "ShipHook", code: 920, userInfo: [NSLocalizedDescriptionKey: "Repository not found."])
        }
        if activeCheckoutMatches(repository) || inFlightBuilds.contains(repositoryID)
            || queuedBuilds[repositoryID] != nil {
            throw NSError(domain: "ShipHook", code: 921, userInfo: [NSLocalizedDescriptionKey: "This repository is currently being checked or built. Let that finish before pulling."])
        }

        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: checkoutPath + "/.git") else {
            throw NSError(domain: "ShipHook", code: 922, userInfo: [NSLocalizedDescriptionKey: "Local checkout is missing or is not a Git repository."])
        }

        updateState(for: repositoryID) {
            $0.activity = .polling
            $0.buildStartedAt = nil
            $0.buildPhase = .syncing
            $0.buildDetail = nil
            $0.lastError = nil
            $0.lastCheckDate = Date()
            $0.summary = "Pulling latest \(repository.branch)"
            $0.stageMessages = ["Pulling latest repository state"]
        }

        do {
            var combinedOutput = ""
            let environment = repository.usesManagedCheckout
                ? GitHubGitAuthentication.environment(owner: repository.owner, repository: repository.repo, token: githubToken(for: repository))
                : [:]
            let sha = try pipelineRunner.syncRepository(repository, checkoutPath: checkoutPath, environment: environment, onOutput: {
                combinedOutput += $0
            })
            updateState(for: repositoryID) {
                $0.activity = .idle
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.lastLog = tailLines(from: combinedOutput, limit: 120)
                $0.lastLogPath = "\(checkoutPath)/.shiphook/logs/\(repositoryID)-latest.log"
                $0.lastError = nil
                $0.lastSeenSHA = sha
                $0.summary = "Pulled latest commit \(sha.prefix(7))"
                $0.stageMessages = ["Repository pulled locally"]
            }
        } catch {
            updateState(for: repositoryID) {
                $0.activity = .failed
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.lastError = Self.conciseErrorDescription(error)
                $0.summary = "Pull failed"
                appendStageMessage("Pull failed: \($0.lastError ?? error.localizedDescription)", to: &$0.stageMessages)
            }
            throw error
        }
    }

    private func activeCheckoutMatches(_ repository: RepositoryConfiguration) -> Bool {
        guard let activeID = activeBuildRepositoryID ?? activeDeveloperJob?.request.repositoryID,
              let active = configuration.repositories.first(where: { $0.id == activeID }) else { return false }
        func checkout(for config: RepositoryConfiguration) -> URL {
            URL(fileURLWithPath: (config.localCheckoutPath as NSString).expandingTildeInPath)
                .standardizedFileURL.resolvingSymlinksInPath()
        }
        return activeID == repository.id || checkout(for: active) == checkout(for: repository)
    }

    private func normalizeConfiguration() {
        configuration.generatedDataRetentionCount = max(1, configuration.generatedDataRetentionCount)
        configuration.autoPauseFailureCount = max(1, configuration.autoPauseFailureCount)
        configuration.repositories = configuration.repositories.map { repository in
            var repository = repository
            if repository.buildMode == .xcodeArchive && repository.xcode == nil {
                repository.xcode = .default
            }
            if repository.buildMode == .shell && repository.shell == nil {
                repository.shell = .default
            }
            if repository.sparkle == nil {
                repository.sparkle = .default
            }
            if repository.notifications == nil {
                repository.notifications = .default
            }
            if repository.signing == nil {
                repository.signing = .default
            }
            if var xcode = repository.xcode {
                xcode.workspacePath = xcode.sanitizedWorkspacePath
                let bundleID = xcode.bundleIdentifierOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
                xcode.bundleIdentifierOverride = bundleID?.isEmpty == false ? bundleID : nil
                repository.xcode = xcode
            }
            let namespace = repository.releaseNamespace?.trimmingCharacters(in: .whitespacesAndNewlines)
            repository.releaseNamespace = namespace?.isEmpty == false ? namespace : nil
            let feedBranch = repository.feedBranch?.trimmingCharacters(in: .whitespacesAndNewlines)
            repository.feedBranch = feedBranch?.isEmpty == false ? feedBranch : nil
            let archiveBundleID = repository.developerArchiveBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
            repository.developerArchiveBundleID = archiveBundleID?.isEmpty == false ? archiveBundleID : nil
            repository.publishCommand = normalizedPublishCommand(repository.publishCommand)
            return repository
        }
    }

    private func normalizedPublishCommand(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return command
        }
        guard trimmed.contains("$SHIPHOOK_BUNDLED_PUBLISH_SCRIPT") else {
            return command
        }
        guard !trimmed.contains("--channel \"$SHIPHOOK_RELEASE_CHANNEL\""),
              !trimmed.contains("--channel '$SHIPHOOK_RELEASE_CHANNEL'"),
              !trimmed.contains("--channel=") else {
            return command
        }
        return "\(command) --channel \"$SHIPHOOK_RELEASE_CHANNEL\""
    }

    private func refreshDirtyState() {
        hasUnsavedChanges = configuration != lastSavedConfiguration
    }

    private func applyWebDashboardConfiguration() {
        let status = webDashboardServer.configure(
            enabled: configuration.webDashboardEnabled,
            port: configuration.webDashboardPort,
            localAddress: configuration.webDashboardLocalAddress
        )
        webDashboardStatusMessage = status.message
        webDashboardURLString = status.urlString
    }

    private func refreshNotarizationProfiles() {
        let storedProfiles = UserDefaults.standard.stringArray(forKey: notarizationProfilesDefaultsKey) ?? []
        let configuredProfiles = configuration.repositories.compactMap { repository in
            repository.signing?.notarizationProfile?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let profiles = Set(
            (storedProfiles + configuredProfiles)
                .filter { !$0.isEmpty }
        )
        availableNotarizationProfiles = profiles.sorted()
    }

    private func registerNotarizationProfile(_ profileName: String) {
        let trimmedProfileName = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProfileName.isEmpty else {
            return
        }
        var profiles = Set(UserDefaults.standard.stringArray(forKey: notarizationProfilesDefaultsKey) ?? [])
        profiles.insert(trimmedProfileName)
        UserDefaults.standard.set(Array(profiles).sorted(), forKey: notarizationProfilesDefaultsKey)
        refreshNotarizationProfiles()
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task {
            while !Task.isCancelled {
                let cycleStartedAt = Date()
                await checkRepositories(force: false)
                let interval = max(60, configuration.pollIntervalSeconds)
                let elapsed = Date().timeIntervalSince(cycleStartedAt)
                let remaining = max(0, interval - elapsed)
                try? await Task.sleep(for: .seconds(remaining))
            }
        }
    }

    private func checkRepositories(force: Bool, repositoryID: String? = nil) async {
        for repository in configuration.repositories {
            if let repositoryID, repository.id != repositoryID {
                continue
            }
            await check(repository: repository, force: force)
        }
    }

    private func check(repository: RepositoryConfiguration, force requestedForce: Bool, inspectOnly: Bool = false) async {
        guard checkingRepositoryIDs.insert(repository.id).inserted else { return }
        defer {
            checkingRepositoryIDs.remove(repository.id)
            if !queuedBuildOrder.isEmpty { startNextQueuedBuildIfPossible() }
        }
        var force = requestedForce
        if !inspectOnly, activeBuildRepositoryID == nil, activeDeveloperJob == nil,
           let queuedForce = queuedBuilds.removeValue(forKey: repository.id) {
            queuedBuildOrder.removeAll { $0 == repository.id }
            force = force || queuedForce
        }
        if !inspectOnly && !force && repository.releaseMode == .manual {
            updateState(for: repository.id) {
                $0.activity = .idle
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.summary = "Automatic releases are off. Start a manual release when you’re ready to publish."
            }
            return
        }

        if !inspectOnly && repository.releaseMode == .automated && !repository.isEnabled {
            updateState(for: repository.id) {
                $0.activity = .idle
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.summary = "Repository is paused"
            }
            return
        }

        if inspectOnly && (inFlightBuilds.contains(repository.id) || queuedBuilds[repository.id] != nil) { return }
        if inFlightBuilds.contains(repository.id) {
            updateState(for: repository.id) { state in
                state.lastCheckDate = Date()
                if activeBuildRepositoryID != repository.id {
                    state.activity = .building
                    state.buildPhase = .queued
                    state.buildDetail = nil
                    if state.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        state.summary = "Build already in progress"
                    }
                }
            }
            return
        }

        updateState(for: repository.id) {
            $0.activity = .polling
            $0.buildPhase = .idle
            $0.buildDetail = nil
            $0.summary = "Checking GitHub branch \(repository.branch)"
            $0.lastCheckDate = Date()
            $0.lastActionWasDeveloperCheck = inspectOnly
        }

        do {
            if !inspectOnly { try validateReleaseDestination(repository) }
            let token = githubToken(for: repository)
            let snapshot = try await githubAPI.latestBranchSnapshot(
                owner: repository.owner,
                repo: repository.repo,
                branch: repository.branch,
                token: token
            )

            if inspectOnly {
                updateState(for: repository.id) {
                    $0.activity = .idle
                    $0.summary = "Checked GitHub: \(repository.branch) is at \(snapshot.sha.prefix(7))"
                    $0.lastError = nil
                }
                return
            }

            let currentState = repoStates[repository.id] ?? .initial(id: repository.id)
            updateState(for: repository.id) {
                $0.lastSeenSHA = snapshot.sha
                $0.summary = "Latest GitHub commit \(snapshot.sha.prefix(7))"
                $0.activity = .idle
                $0.buildDetail = nil
                $0.lastError = nil
                $0.lastCommitAuthorLogin = snapshot.authorLogin
                $0.lastCommitAuthorAvatarURL = snapshot.authorAvatarURL
                $0.lastCommitAuthorProfileURL = snapshot.authorProfileURL
            }
            let sawNewCommit = currentState.lastSeenSHA != snapshot.sha
            let shouldForceReleaseRefresh = force || sawNewCommit
            maybeRefreshReleaseExplorer(for: repository.id, force: shouldForceReleaseRefresh)

            if shouldIgnore(snapshot: snapshot) {
                recordPollCheckpoint(for: repository, sha: snapshot.sha)
                updateState(for: repository.id) {
                    $0.activity = .idle
                    $0.buildPhase = .idle
                    $0.buildDetail = nil
                    $0.summary = "Ignoring ShipHook-managed commit \(snapshot.sha.prefix(7))"
                    $0.lastError = nil
                }
                return
            }

            if !force {
                let decision = RepositoryPollDecision.evaluate(
                    sha: snapshot.sha, repository: repository, checkpoint: pollCheckpoints[repository.id],
                    runtime: currentState, history: buildHistoryByRepository[repository.id, default: []]
                )
                switch decision {
                case .alreadyPublished:
                    recordPollCheckpoint(for: repository, sha: snapshot.sha)
                    updateState(for: repository.id) { $0.summary = "Commit \(snapshot.sha.prefix(7)) was already released" }
                    return
                case .unchanged:
                    updateState(for: repository.id) { $0.summary = "No new source commits since \(snapshot.sha.prefix(7))" }
                    return
                case .setBaseline:
                    recordPollCheckpoint(for: repository, sha: snapshot.sha)
                    updateState(for: repository.id) {
                        $0.summary = "Baseline set to \(snapshot.sha.prefix(7)); waiting for the next push"
                    }
                    return
                case .build:
                    break
                }
            }

            if let activeRepositoryID = activeBuildRepositoryID ?? activeDeveloperJob?.request.repositoryID {
                queuedBuilds[repository.id] = force || queuedBuilds[repository.id] == true
                if !queuedBuildOrder.contains(repository.id) {
                    queuedBuildOrder.append(repository.id)
                }
                let activeName = configuration.repositories.first(where: { $0.id == activeRepositoryID })?.name ?? activeRepositoryID
                updateState(for: repository.id) {
                    $0.activity = .building
                    $0.buildPhase = .queued
                    $0.buildDetail = nil
                    $0.summary = "Queued behind \(activeName)"
                    $0.stageMessages = ["Queued behind \(activeName)"]
                    $0.lastSeenSHA = snapshot.sha
                    $0.lastCommitAuthorLogin = snapshot.authorLogin
                    $0.lastCommitAuthorAvatarURL = snapshot.authorAvatarURL
                    $0.lastCommitAuthorProfileURL = snapshot.authorProfileURL
                }
                return
            }

            inFlightBuilds.insert(repository.id)
            activeBuildRepositoryID = repository.id
            let releaseChannel = releaseChannel(for: snapshot)
            buildVersionsInFlight.removeValue(forKey: repository.id)
            logBuffers[repository.id] = ""
            logFlushTasks[repository.id]?.cancel()
            logFlushTasks.removeValue(forKey: repository.id)
            updateState(for: repository.id) {
                $0.activity = .building
                $0.buildStartedAt = Date()
                $0.buildPhase = .syncing
                $0.buildDetail = nil
                $0.summary = "Building commit \(snapshot.sha.prefix(7))"
                $0.stageMessages = ["Preparing checkout for \(snapshot.sha.prefix(7))"]
                $0.lastLogPath = "\((repository.localCheckoutPath as NSString).expandingTildeInPath)/.shiphook/logs/\(repository.id)-latest.log"
                $0.lastLog = ""
                $0.lastError = nil
                $0.lastErrorSuggestions = []
                $0.releaseChannel = releaseChannel
                $0.lastCommitAuthorLogin = snapshot.authorLogin
                $0.lastCommitAuthorAvatarURL = snapshot.authorAvatarURL
                $0.lastCommitAuthorProfileURL = snapshot.authorProfileURL
            }

            let runner = pipelineRunner
            Task.detached { [weak self] in
                let result: Result<PipelineOutcome, Error> = Result {
                    try runner.run(repository: repository, snapshot: snapshot, githubToken: token, onStageChange: { stage in
                        Task { @MainActor [weak self] in
                            self?.updateBuildStage(stage, for: repository.id, sha: snapshot.sha)
                        }
                    }, onVersionResolved: { version in
                        Task { @MainActor [weak self] in
                            self?.updateResolvedBuildVersion(version, for: repository.id, sha: snapshot.sha)
                        }
                    }, onOutput: { chunk in
                        Task { @MainActor [weak self] in
                            self?.appendLog(chunk, for: repository.id)
                        }
                    })
                }
                await self?.finishBuild(for: repository, snapshot: snapshot, result: result)
            }
        } catch {
            if inspectOnly {
                updateState(for: repository.id) {
                    $0.activity = .failed
                    $0.summary = "GitHub check failed: \(error.localizedDescription)"
                    $0.lastError = error.localizedDescription
                }
                return
            }
            handleFailure(
                for: repository,
                snapshot: nil,
                error: error,
                summary: "GitHub poll failed: \(error.localizedDescription)",
                incrementsFailureStreak: false
            )
        }
    }

    private func finishBuild(
        for repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot,
        result: Result<PipelineOutcome, Error>
    ) {
        inFlightBuilds.remove(repository.id)
        buildVersionsInFlight.removeValue(forKey: repository.id)
        flushLogBuffer(for: repository.id)
        logBuffers.removeValue(forKey: repository.id)
        logFlushTasks[repository.id]?.cancel()
        logFlushTasks.removeValue(forKey: repository.id)
        if activeBuildRepositoryID == repository.id {
            activeBuildRepositoryID = nil
        }

        switch result {
        case let .success(outcome):
            recordPollCheckpoint(for: repository, sha: outcome.builtSHA)
            if outcome.skippedPublish {
                updateState(for: repository.id) {
                    $0.activity = .idle
                    $0.lastBuiltSHA = outcome.builtSHA
                    $0.buildStartedAt = nil
                    $0.buildPhase = .idle
                    $0.buildDetail = nil
                    $0.lastLog = tailLines(from: outcome.log, limit: 120)
                    $0.lastLogPath = outcome.logPath
                    $0.lastError = nil
                    $0.lastErrorSuggestions = []
                    $0.stageMessages = ["Repository updated locally", outcome.summary]
                    $0.summary = outcome.summary
                    $0.releaseChannel = outcome.releaseChannel
                }
                consecutiveBuildFailures[repository.id] = 0
                startNextQueuedBuildIfPossible()
                return
            }
            let historyRecord = BuildRecord(
                id: UUID().uuidString,
                repositoryID: repository.id,
                repositoryName: repository.name,
                version: outcome.version,
                sha: outcome.builtSHA,
                builtAt: Date(),
                releaseChannel: outcome.releaseChannel,
                authorLogin: snapshot.authorLogin,
                authorAvatarURL: snapshot.authorAvatarURL,
                authorProfileURL: snapshot.authorProfileURL,
                summary: outcome.summary,
                logPath: outcome.logPath,
                feedUpdate: outcome.feedUpdate
            )
            appendBuildRecord(historyRecord)
            recordPublishedVersion(outcome, repository: repository)
            updateState(for: repository.id) {
                $0.activity = .succeeded
                $0.lastBuiltSHA = outcome.builtSHA
                $0.lastSuccessDate = historyRecord.builtAt
                $0.buildStartedAt = nil
                $0.buildPhase = .idle
                $0.buildDetail = nil
                $0.lastLog = tailLines(from: outcome.log, limit: 120)
                $0.lastLogPath = outcome.logPath
                $0.lastError = nil
                $0.lastErrorSuggestions = []
                $0.stageMessages = ["Release published successfully", outcome.summary]
                $0.summary = outcome.summary
                $0.releaseChannel = outcome.releaseChannel
            }
            consecutiveBuildFailures[repository.id] = 0
            refreshReleaseExplorer(for: repository.id, force: true)
        case let .failure(error):
            handleFailure(
                for: repository,
                snapshot: snapshot,
                error: error,
                summary: "Build or publish failed",
                incrementsFailureStreak: true
            )
        }

        pruneGeneratedData(for: repository)
        startNextQueuedBuildIfPossible()
    }

    private func maybeRefreshReleaseExplorer(for repositoryID: String, force: Bool) {
        if force || releasesByRepository[repositoryID] == nil {
            refreshReleaseExplorer(for: repositoryID, force: true)
            return
        }

        if let lastRefresh = releaseExplorerLastRefreshedAt[repositoryID],
           Date().timeIntervalSince(lastRefresh) > 15 * 60 {
            refreshReleaseExplorer(for: repositoryID, force: true)
        }
    }

    private func updateBuildStage(_ stage: PipelineStage, for repositoryID: String, sha: String) {
        updateState(for: repositoryID) {
            $0.activity = .building
            switch stage {
            case let .syncing(message):
                $0.buildPhase = .syncing
                $0.buildDetail = message
                $0.summary = stageSummary(for: .syncing, sha: sha, detail: message, repositoryID: repositoryID)
            case .planningRelease:
                $0.buildPhase = .planningRelease
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .planningRelease, sha: sha, detail: nil, repositoryID: repositoryID)
            case .building:
                $0.buildPhase = .building
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .building, sha: sha, detail: nil, repositoryID: repositoryID)
            case .archiving:
                $0.buildPhase = .archiving
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .archiving, sha: sha, detail: nil, repositoryID: repositoryID)
            case .signing:
                $0.buildPhase = .signing
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .signing, sha: sha, detail: nil, repositoryID: repositoryID)
            case .notarizing:
                $0.buildPhase = .notarizing
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .notarizing, sha: sha, detail: nil, repositoryID: repositoryID)
            case .publishing:
                $0.buildPhase = .publishing
                $0.buildDetail = nil
                $0.summary = stageSummary(for: .publishing, sha: sha, detail: nil, repositoryID: repositoryID)
            }
            appendStageMessage(stageMessage(for: $0.buildPhase, detail: $0.buildDetail), to: &$0.stageMessages)
        }
    }

    private func updateResolvedBuildVersion(_ version: AppVersion, for repositoryID: String, sha: String) {
        buildVersionsInFlight[repositoryID] = version
        updateState(for: repositoryID) { state in
            guard state.activity == .building else {
                return
            }
            state.summary = stageSummary(for: state.buildPhase, sha: sha, detail: state.buildDetail, repositoryID: repositoryID)
        }
    }

    private func stageSummary(for phase: RepositoryBuildPhase, sha: String, detail: String?, repositoryID: String) -> String {
        let shortSHA = String(sha.prefix(7))
        let buildContext = buildContextSuffix(for: repositoryID)
        switch phase {
        case .idle:
            return "Building commit \(shortSHA)\(buildContext)"
        case .queued:
            return "Queued for build \(shortSHA)\(buildContext)"
        case .syncing:
            if let detail, !detail.isEmpty {
                return "Syncing \(shortSHA)\(buildContext): \(detail)"
            }
            return "Syncing \(shortSHA)\(buildContext)"
        case .planningRelease:
            return "Planning release for \(shortSHA)\(buildContext)"
        case .building:
            return "Building app for \(shortSHA)\(buildContext)"
        case .archiving:
            return "Archiving app for \(shortSHA)\(buildContext)"
        case .signing:
            return "Signing app for \(shortSHA)\(buildContext)"
        case .notarizing:
            return "\(ShipHookLocale.notarising) app for \(shortSHA)\(buildContext)"
        case .publishing:
            return "Publishing update for \(shortSHA)\(buildContext)"
        }
    }

    private func buildContextSuffix(for repositoryID: String) -> String {
        guard let version = buildVersionsInFlight[repositoryID] else {
            return ""
        }
        let marketing = version.marketingVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = version.buildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if marketing.isEmpty && build.isEmpty {
            return ""
        }
        if build.isEmpty {
            return " (\(marketing))"
        }
        if marketing.isEmpty {
            return " (build \(build))"
        }
        return " (\(marketing) • build \(build))"
    }

    private func appendLog(_ chunk: String, for repositoryID: String) {
        logBuffers[repositoryID, default: ""].append(chunk)
        updateBuildDetailFromLogChunk(chunk, for: repositoryID)
        guard logFlushTasks[repositoryID] == nil else {
            return
        }

        logFlushTasks[repositoryID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.flushLogBuffer(for: repositoryID)
            self?.logFlushTasks.removeValue(forKey: repositoryID)
        }
    }

    private func updateBuildDetailFromLogChunk(_ chunk: String, for repositoryID: String) {
        let lines = chunk.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let detail = lines.reversed().compactMap(Self.derivedBuildDetail(from:)).first else {
            return
        }

        updateState(for: repositoryID) { state in
            guard state.activity == .building else {
                return
            }

            switch detail {
            case let .archive(label):
                if state.buildPhase != .archiving {
                    state.buildPhase = .archiving
                }
                state.buildDetail = label
                appendStageMessage(label, to: &state.stageMessages)
                if let sha = state.lastSeenSHA {
                    state.summary = stageSummary(for: .archiving, sha: sha, detail: label, repositoryID: repositoryID)
                }
            case let .notarize(label):
                state.buildPhase = .notarizing
                state.buildDetail = label
                appendStageMessage(label, to: &state.stageMessages)
                if let sha = state.lastSeenSHA {
                    state.summary = stageSummary(for: .notarizing, sha: sha, detail: label, repositoryID: repositoryID)
                }
            case let .publish(label):
                state.buildPhase = .publishing
                state.buildDetail = label
                appendStageMessage(label, to: &state.stageMessages)
                if let sha = state.lastSeenSHA {
                    state.summary = stageSummary(for: .publishing, sha: sha, detail: label, repositoryID: repositoryID)
                }
            }
        }
    }

    private static func derivedBuildDetail(from line: String) -> DerivedBuildDetail? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let archivePrefixes: [(String, String)] = [
            ("SwiftCompile ", "Compiling Swift"),
            ("CompileSwift ", "Compiling Swift"),
            ("CompileC ", "Compiling Sources"),
            ("CompileAssetCatalog ", "Compiling Assets"),
            ("Ld ", "Linking"),
            ("Libtool ", "Linking Libraries"),
            ("ProcessInfoPlistFile ", "Processing Info.plist"),
            ("CopySwiftLibs ", "Copying Swift Libraries"),
            ("ExtractAppIntentsMetadata ", "Extracting App Intents Metadata"),
            ("Strip ", "Stripping Binary"),
            ("CodeSign ", "Code Signing"),
            ("Validate ", "Validating Archive"),
            ("RegisterWithLaunchServices ", "Registering with Launch Services"),
            ("Touch ", "Finalizing App Bundle"),
        ]

        for (prefix, label) in archivePrefixes where trimmed.hasPrefix(prefix) {
            return .archive(label)
        }

        if trimmed == "** ARCHIVE SUCCEEDED **" {
            return .archive("Archive Succeeded")
        }

        if trimmed.contains("notary service")
            || trimmed.hasPrefix("Conducting pre-submission checks")
            || trimmed.hasPrefix("Waiting for processing to complete")
            || trimmed.hasPrefix("Current status:")
            || trimmed.hasPrefix("The staple and validate action worked")
            || trimmed.hasPrefix("The validate action worked")
            || (trimmed.hasPrefix("Processing:") && trimmed.contains(".app")) {
            return .notarize("Submitting for \(ShipHookLocale.notarising)")
        }

        if trimmed.hasPrefix("Packaging exported app into ") {
            return .publish("Packaging Release Artifact")
        }
        if trimmed.hasPrefix("Wrote ")
            || trimmed.hasPrefix("Creating GitHub Release ")
            || trimmed.hasPrefix("Uploading ")
            || trimmed.hasPrefix("Updated appcast:")
            || trimmed.hasPrefix("Release asset URL:")
            || trimmed.hasPrefix("Posted Discord webhook notification") {
            return .publish("Publishing Release")
        }

        return nil
    }

    private enum DerivedBuildDetail {
        case archive(String)
        case notarize(String)
        case publish(String)
    }

    private func stageMessage(for phase: RepositoryBuildPhase, detail: String?) -> String {
        if let detail, !detail.isEmpty {
            return detail
        }

        switch phase {
        case .idle:
            return "Build idle"
        case .queued:
            return "Queued for the build agent"
        case .syncing:
            return "Pulling latest repository state"
        case .planningRelease:
            return "Planning release metadata"
        case .building:
            return "Running build"
        case .archiving:
            return "Archiving the app"
        case .signing:
            return "Signing and verifying the app"
        case .notarizing:
            return "\(ShipHookLocale.notarising) with Apple"
        case .publishing:
            return "Publishing release assets"
        }
    }

    private func flushLogBuffer(for repositoryID: String) {
        guard let chunk = logBuffers[repositoryID], !chunk.isEmpty else {
            return
        }
        logBuffers[repositoryID] = ""
        updateState(for: repositoryID) {
            $0.lastLog = tailLines(from: $0.lastLog + chunk, limit: 120)
        }
    }

    private func appendStageMessage(_ message: String, to messages: inout [String]) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, messages.last != trimmed else {
            return
        }
        messages.append(trimmed)
        if messages.count > 5 {
            messages = Array(messages.suffix(5))
        }
    }

    private func tailLines(from string: String, limit: Int) -> String {
        let lines = string.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(limit).map(String.init).joined(separator: "\n")
    }

    private static func errorSuggestions(for error: String, log: String) -> [BuildErrorSuggestion] {
        let context = "\(error)\n\(log)".lowercased()
        var suggestions: [BuildErrorSuggestion] = []

        if context.contains("could not read from remote repository")
            || context.contains("permission denied (publickey)")
            || context.contains("authentication failed")
            || context.contains("repository not found") {
            suggestions.append(
                BuildErrorSuggestion(
                    id: "github-auth",
                    title: "Check GitHub access",
                    detail: "ShipHook could not authenticate with the remote repository. Confirm the token, SSH key, or repository permissions used by this Mac.",
                    buttonLabel: "Open Settings",
                    action: .openGeneralSettings
                )
            )
        }

        if context.contains("not a git repository")
            || context.contains("would be overwritten by checkout")
            || context.contains("you have unstaged changes")
            || context.contains("cannot lock ref")
            || context.contains("bad object") {
            suggestions.append(
                BuildErrorSuggestion(
                    id: "reclone",
                    title: "Refresh the local checkout",
                    detail: "The local Git checkout looks out of sync or damaged. Reclone deletes the local checkout and pulls it fresh from GitHub.",
                    buttonLabel: "Reclone Repository",
                    action: .recloneRepository
                )
            )
        }

        if context.contains("no signing certificate")
            || context.contains("code signing")
            || context.contains("codesign")
            || context.contains("signing identity")
            || context.contains("development team") {
            suggestions.append(
                BuildErrorSuggestion(
                    id: "signing",
                    title: "Review signing settings",
                    detail: "The archive or export step could not use a valid signing identity. Refresh signing identities and confirm the selected team/certificate.",
                    buttonLabel: "Open Signing",
                    action: .openSigningSettings
                )
            )
        }

        if context.contains("notarytool")
            || context.contains("notarization")
            || context.contains("notarisation")
            || context.contains("keychain-profile") {
            suggestions.append(
                BuildErrorSuggestion(
                    id: "notarization",
                    title: "Check notarization profile",
                    detail: "Apple notarization failed or the keychain profile is missing. Confirm the stored profile and Apple credentials.",
                    buttonLabel: "Open Signing",
                    action: .openSigningSettings
                )
            )
        }

        if context.contains("scheme")
            || context.contains("workspacepath")
            || context.contains("projectpath")
            || context.contains("xcodebuild: error") {
            suggestions.append(
                BuildErrorSuggestion(
                    id: "xcode-config",
                    title: "Review build configuration",
                    detail: "xcodebuild could not use the configured project, workspace, or scheme. Inspect the repository build automation settings.",
                    buttonLabel: "Open Configuration",
                    action: .openRepositoryConfiguration
                )
            )
        }

        var seen = Set<String>()
        return suggestions.filter { seen.insert($0.id).inserted }
    }

    private func startNextQueuedBuildIfPossible() {
        guard activeBuildRepositoryID == nil, activeDeveloperJob == nil else { return }
        if startNextDeveloperJobIfPossible() { return }
        guard let nextID = queuedBuildOrder.first, queuedBuilds[nextID] != nil,
              !checkingRepositoryIDs.contains(nextID) else { return }

        Task {
            guard activeBuildRepositoryID == nil, activeDeveloperJob == nil, queuedBuilds[nextID] != nil else { return }
            if let repository = configuration.repositories.first(where: { $0.id == nextID }) {
                await check(repository: repository, force: false)
            } else {
                queuedBuilds.removeValue(forKey: nextID)
                queuedBuildOrder.removeAll { $0 == nextID }
                startNextQueuedBuildIfPossible()
            }
        }
    }

    private func registerDeveloperProject(
        _ setup: DeveloperProjectSetup,
        identity: String?,
        profile: String?,
        sparkle: Bool
    ) async throws -> DeveloperProject {
        func existingProject() -> RepositoryConfiguration? {
            configuration.repositories.first {
                "\($0.owner)/\($0.repo)".caseInsensitiveCompare(setup.slug) == .orderedSame
                    && $0.branch == setup.branch && $0.buildMode == .xcodeArchive && $0.xcode?.scheme == setup.scheme
            }
        }

        if let existing = existingProject() {
            return developerProject(existing, canPublish: true, canImportArchive: true)
        }
        let parent = configStore.managedCheckoutsDirectory
        let checkout = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let remote = "https://github.com/\(setup.slug).git"
        let token = githubToken()
        let inspector = projectInspector
        var keepCheckout = false
        defer {
            if !keepCheckout { try? FileManager.default.removeItem(at: checkout) }
        }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let runner = ProcessCommandRunner()
            _ = try runner.run("/usr/bin/git", arguments: ["check-ref-format", "refs/heads/\(setup.branch)"], currentDirectory: parent.path)
            do {
                _ = try runner.run("/usr/bin/git", arguments: [
                    "clone", "--branch", setup.branch, "--single-branch", "--recurse-submodules", "--", remote, checkout.path
                ], currentDirectory: parent.path, environment: GitHubGitAuthentication.environment(owner: setup.owner, repository: setup.repository, token: token))
            } catch {
                throw DeveloperJobError("The build Mac could not clone \(setup.slug) at \(setup.branch). Push the branch to GitHub and check the build Mac’s GitHub access.\n\(error.localizedDescription)")
            }
            let inspection = try inspector.inspect(localCheckoutPath: checkout.path)
            guard inspection.branch == setup.branch else {
                throw DeveloperJobError("Push the Git branch \(setup.branch) before adding this project.")
            }
            guard inspection.schemes.contains(setup.scheme) else {
                throw DeveloperJobError("The scheme “\(setup.scheme)” is missing from the build Mac checkout. Share the scheme in Xcode, then commit and push it to \(setup.branch).")
            }
            let root = checkout.resolvingSymlinksInPath().path
            for path in [inspection.workspacePath, inspection.projectPath].compactMap({ $0 }) {
                guard URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(root + "/") else {
                    throw DeveloperJobError("The Xcode project must be inside the GitHub checkout.")
                }
            }
            return inspection
        }.value
        let candidate = try makeRepositoryFromInspection(
            localCheckoutPath: checkout.path, fallbackOwner: setup.owner, fallbackRepo: setup.repository,
            fallbackBranch: setup.branch, selectedScheme: setup.scheme, inspection: inspection,
            sourceBranch: setup.branch, alsoAdding: lastSavedConfiguration.repositories
        )
        guard let xcode = candidate.xcode else { throw DeveloperJobError("No Xcode scheme was configured.") }
        let releasePlanner = releasePlanner
        let metadata = try await Task.detached(priority: .userInitiated) {
            try releasePlanner.inspectProject(xcode: xcode, environment: [:], macOSOnly: true)
        }.value

        if let existing = existingProject() {
            return developerProject(existing, canPublish: true, canImportArchive: true)
        }
        var repository = try makeRepositoryFromInspection(
            localCheckoutPath: checkout.path, fallbackOwner: setup.owner, fallbackRepo: setup.repository,
            fallbackBranch: setup.branch, selectedScheme: setup.scheme, inspection: inspection,
            sourceBranch: setup.branch, alsoAdding: lastSavedConfiguration.repositories
        )
        repository.owner = setup.owner
        repository.repo = setup.repository
        repository.releaseMode = .manual
        repository.githubOnlyReleases = !sparkle
        if let name = metadata.appName {
            repository.name = name
            repository.xcode?.appName = name
            if let archive = repository.xcode?.archivePath {
                repository.xcode?.artifactPath = "\(archive)/Products/Applications/\(name).app"
            }
        }
        repository.developerArchiveBundleID = metadata.bundleIdentifier
        repository.signing = try developerSetupSigning(setup, identity: identity, profile: profile, projectTeam: metadata.teamID)
        try validateReleaseDestination(repository, alsoAdding: lastSavedConfiguration.repositories)

        var persisted = lastSavedConfiguration
        persisted.repositories.append(repository)
        try configStore.saveConfiguration(persisted)
        lastSavedConfiguration = persisted
        _ = addRepository(repository)
        keepCheckout = true
        return developerProject(repository, canPublish: true, canImportArchive: true)
    }

    private func developerSetupSigning(
        _ setup: DeveloperProjectSetup,
        identity: String?,
        profile: String?,
        projectTeam: String?
    ) throws -> SigningConfiguration {
        let reusable = configuration.repositories.first {
            "\($0.owner)/\($0.repo)".caseInsensitiveCompare(setup.slug) == .orderedSame
                && $0.signing?.notarizationProfile?.isEmpty == false
        }?.signing
        let identities = availableSigningIdentities.filter(\.isRecommendedForSparkle)
        let teamMatches = identities.filter { $0.teamID == projectTeam }
        let selectedIdentity: SigningIdentity?
        if let identity, !identity.isEmpty {
            guard let match = identities.first(where: { $0.commonName == identity }) else {
                throw DeveloperJobError("That signing identity is no longer available on the build Mac.")
            }
            selectedIdentity = match
        } else {
            selectedIdentity = identities.first(where: { $0.commonName == reusable?.codeSignIdentity })
                ?? (teamMatches.count == 1 ? teamMatches.first : nil)
                ?? (identities.count == 1 ? identities.first : nil)
        }
        let selectedProfile: String?
        if let profile, !profile.isEmpty {
            guard availableNotarizationProfiles.contains(profile) else {
                throw DeveloperJobError("That notarization profile is no longer available on the build Mac.")
            }
            selectedProfile = profile
        } else {
            selectedProfile = reusable?.notarizationProfile
                ?? (availableNotarizationProfiles.count == 1 ? availableNotarizationProfiles.first : nil)
        }
        return SigningConfiguration(
            developmentTeam: selectedIdentity?.teamID,
            codeSignIdentity: selectedIdentity?.commonName,
            codeSignStyle: selectedIdentity == nil ? .automatic : .manual,
            notarizationProfile: selectedProfile
        )
    }

    private func developerSigningSetupNotice(_ repository: RepositoryConfiguration) -> String? {
        guard repository.usesManagedCheckout else { return nil }
        if repository.signing?.developmentTeam?.isEmpty != false || repository.signing?.notarizationProfile?.isEmpty != false {
            return "Choose a Developer ID Application identity and notarization profile on the build Mac for distribution builds."
        }
        return nil
    }

    private func developerProject(
        _ repository: RepositoryConfiguration, canPublish: Bool, canImportArchive: Bool, canRunWorkingCopy: Bool = false
    ) -> DeveloperProject {
        let iconDataURL = repository.xcode.map { ($0.artifactPath as NSString).expandingTildeInPath }.flatMap { path in
            FileManager.default.fileExists(atPath: path) && URL(fileURLWithPath: path).pathExtension == "app"
                ? Self.pngDataURL(from: NSWorkspace.shared.icon(forFile: path)) : nil
        }
        let configuredApps = configuration.repositories.filter {
            $0.owner.caseInsensitiveCompare(repository.owner) == .orderedSame &&
                $0.repo.caseInsensitiveCompare(repository.repo) == .orderedSame
        }
        let pushTargets = configuredApps.map { app in
            let published = latestPublishedVersions[app.id]
            let beta = latestPublishedBetaVersions[app.id]
            return DeveloperPushTarget(name: app.name, branch: app.branch,
                                       monitored: app.releaseMode == .automated && app.isEnabled,
                                       scheme: app.xcode?.scheme, product: app.xcode?.appName, configuration: app.xcode?.configuration,
                                       publishedVersion: published?.marketingVersion, publishedBuild: published?.buildVersion,
                                       autoIncrementBuild: app.sparkle?.autoIncrementBuild ?? true,
                                       skipsUnchangedBuild: app.githubOnlyReleases != true && (app.sparkle?.skipIfVersionIsNotNewer ?? true),
                                       publishedBetaVersion: beta?.marketingVersion, publishedBetaBuild: beta?.buildVersion)
        }
        let xcodeGroup = repository.xcodeProjectGroup
        let configuredNotes = (repository.releaseNotesPath?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        // Only expose a checkout-relative path. The server can also use a file outside the checkout.
        let localNotes = configuredNotes.flatMap(repository.checkoutRelativePath)
        let buildContainer = (repository.xcode?.sanitizedWorkspacePath ?? repository.xcode?.projectPath)
            .flatMap(repository.checkoutRelativePath)
        let siblings = xcodeGroup.map { group in
            configuredApps.compactMap { app -> DeveloperXcodeSibling? in
                guard app.id != repository.id, app.xcodeProjectGroup == group, let scheme = app.xcode?.scheme else { return nil }
                return DeveloperXcodeSibling(id: app.id, name: app.name, scheme: scheme, branch: app.branch)
            }
        }
        return DeveloperProject(
            id: repository.id, name: repository.name, owner: repository.owner, repository: repository.repo,
            releaseBranch: repository.branch, testBranches: developerBranches(for: repository), canPublish: canPublish,
            canImportArchive: canImportArchive && (try? validateArchiveConfiguration(repository)) != nil,
            releaseTagPrefix: repository.releaseTagPrefix,
            setupNotice: developerSigningSetupNotice(repository),
            publishesSparkleFeed: repository.githubOnlyReleases != true,
            supportsPreviewBuilds: true, canRunWorkingCopy: canRunWorkingCopy, iconDataURL: iconDataURL,
            serverStatus: developerServerStatus(for: repository), xcodeScheme: repository.xcode?.scheme,
            xcodeProductName: repository.xcode?.appName, supportsServerCheck: true, pushTargets: pushTargets,
            supportsReleaseQueries: true, xcodeProject: xcodeGroup, xcodeSiblings: siblings, xcodeBuildContainer: buildContainer,
            prefersCuratedReleaseNotes: repository.preferExistingReleaseNotesFile,
            customReleaseNotesPath: localNotes, usesCustomServerReleaseNotes: configuredNotes != nil,
            supportsReleaseSource: true
        )
    }

    private func developerReleaseSource(for id: String) async throws -> DeveloperReleaseSource {
        guard let repository = configuration.repositories.first(where: { $0.id == id }), repository.buildMode == .xcodeArchive else {
            throw DeveloperJobError("This project has no Xcode archive configuration.")
        }
        let snapshot = try await githubAPI.latestBranchSnapshot(owner: repository.owner, repo: repository.repo,
                                                                branch: repository.branch, token: githubToken(for: repository))
        guard configuration.repositories.contains(repository) else {
            throw DeveloperJobError("The project settings changed. Open a new release review.")
        }
        return DeveloperReleaseSource(branch: repository.branch, commit: snapshot.sha,
                                      subject: String((snapshot.message.split(whereSeparator: \.isNewline).first ?? "").prefix(500)))
    }

    private func developerServerStatus(for repository: RepositoryConfiguration) -> DeveloperProjectServerStatus {
        let state = repoStates[repository.id]
        let mode: DeveloperProjectServerStatus.Mode = repository.releaseMode == .manual
            ? .manual : (repository.isEnabled ? .monitoring : .paused)
        let siblingIDs = configuration.repositories.filter {
            $0.owner.caseInsensitiveCompare(repository.owner) == .orderedSame &&
                $0.repo.caseInsensitiveCompare(repository.repo) == .orderedSame
        }.map(\.id)
        var seenBranches: Set<String> = []
        let publishedUpdates = siblingIDs.flatMap { id in
            publishedFeedUpdates[id].map { Array($0.values) } ?? []
        }
        let feedUpdates = (publishedUpdates + siblingIDs.compactMap { rollbackFeedUpdates[$0] })
            .sorted { $0.date > $1.date }.map(\.update)
            .filter { seenBranches.insert($0.branch).inserted }
            .sorted { $0.branch < $1.branch }
        return DeveloperProjectServerStatus(
            mode: mode, activity: state?.activity.rawValue, summary: state?.buildDetail ?? state?.summary,
            lastCheck: state?.lastCheckDate, lastBuild: state?.lastSuccessDate, lastBuiltCommit: state?.lastBuiltSHA,
            buildPhase: state?.buildPhase.rawValue, lastActionWasCheck: state?.lastActionWasDeveloperCheck,
            feedUpdates: feedUpdates
        )
    }

    private func handleDeveloperCommand(_ command: DeveloperServerCommand) throws -> DeveloperServerResponse {
        guard let repository = configuration.repositories.first(where: { $0.id == command.repositoryID }),
              repository.buildMode == .xcodeArchive else {
            throw DeveloperJobError("This project is unavailable or has no Xcode archive configuration.")
        }
        switch command {
        case let .project(_, canPublish, canImportArchive, canRunWorkingCopy):
            return .project(developerProject(repository, canPublish: canPublish, canImportArchive: canImportArchive,
                                             canRunWorkingCopy: canRunWorkingCopy))
        case .status:
            return .status(developerServerStatus(for: repository))
        case .releases:
            return .releases(history(for: repository.id).prefix(50).map { record in
                DeveloperReleaseBuild(id: record.id, version: record.version, commit: record.sha, builtAt: record.builtAt,
                                      channel: record.releaseChannel?.rawValue, summary: record.summary)
            })
        case .releaseLog:
            let log = repoStates[repository.id]?.lastLog ?? ""
            return .releaseLog(DeveloperReleaseLog(status: developerServerStatus(for: repository), log: String(log.suffix(128_000))))
        case .check:
            guard !isRepositoryBusy(repository.id) else {
                throw DeveloperJobError("The build Mac is already working on this project.")
            }
            Task { await check(repository: repository, force: true, inspectOnly: true) }
            return .status(developerServerStatus(for: repository))
        case let .submit(request):
            let sha = request.commit
            guard request.archiveName == nil, request.action != .workingCopy, sha.utf8.count == 40,
                  sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw DeveloperJobError("Send the full Git commit SHA.")
            }
            if !request.action.isPrivateBuild { try validateReleaseDestination(repository) }
            guard developerRequestAllowed(request, for: repository) else {
                throw DeveloperJobError("This branch is not enabled for the requested action.")
            }
            if request.action != .preview, let notice = developerSigningSetupNotice(repository) {
                throw DeveloperJobError(notice)
            }
            let job = try developerJobs.enqueue(request)
            startNextQueuedBuildIfPossible()
            return .job(job)
        case let .runWorkingCopy(_, tokenID, input):
            guard developerBranches(for: repository).contains(input.branch),
                  input.baseCommit.utf8.count == 40, input.baseCommit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  input.patch.count <= DeveloperWorkingCopyBuild.maximumPatchBytes else {
                throw DeveloperJobError("Send a working copy based on a pushed commit on an enabled branch, up to 12 MiB of changes.")
            }
            guard repository.signing?.notarizationProfile?.isEmpty == false else {
                throw DeveloperJobError("Configure a Developer ID signing identity and notarization profile on the build Mac.")
            }
            let job = try developerJobs.enqueueWorkingCopy(input, repositoryID: repository.id, tokenID: tokenID)
            startNextQueuedBuildIfPossible()
            return .job(job)
        case let .stopWorkingCopy(_, tokenID, id):
            guard var job = developerJobs.jobs(for: repository.id).first(where: { $0.id == id }),
                  job.request.action == .workingCopy, developerJobs.canAccess(job, tokenID: tokenID) else {
                throw DeveloperJobError("The working-copy run is unavailable.")
            }
            if job.state == .queued {
                job.state = .cancelled
                job.detail = "Stopped"
                developerJobs.removeSource(for: job.id)
                developerJobs.update(job)
                developerJobs.prune(repositoryID: repository.id, keep: configuration.generatedDataRetentionCount)
            } else if activeDeveloperJob?.id == id {
                activeWorkingCopyCancellation?.cancel()
                job.detail = "Stopping the build"
                activeDeveloperJob = job
                developerJobs.update(job)
            }
            return .job(job)
        case let .jobs(_, tokenID):
            return .jobs(developerJobs.jobs(for: repository.id).filter { developerJobs.canAccess($0, tokenID: tokenID) })
        case let .file(_, tokenID, id, file):
            guard let job = developerJobs.jobs(for: repository.id).first(where: { $0.id == id }),
                  developerJobs.canAccess(job, tokenID: tokenID), file != .download || job.hasDownload else {
                throw DeveloperJobError("The requested build file is unavailable.")
            }
            let path = developerJobs.directory(for: job.id).appendingPathComponent(file.rawValue)
            return .file(path, diagnostic: file == .log && job.state == .failed ? job.detail : nil)
        case let .beginArchive(_, tokenID, input):
            try validateArchiveConfiguration(repository)
            return .upload(try developerJobs.beginUpload(input, repositoryID: repository.id, tokenID: tokenID))
        case let .archiveChunk(_, tokenID, id, offset, data):
            return .offset(try developerJobs.writeChunk(id: id, tokenID: tokenID, offset: offset, data: data))
        case let .finishArchive(_, tokenID, id):
            try validateArchiveConfiguration(repository)
            let job = try developerJobs.finishUpload(id: id, tokenID: tokenID)
            startNextQueuedBuildIfPossible()
            return .job(job)
        case let .cancelArchive(_, tokenID, id):
            developerJobs.cancelUpload(id: id, tokenID: tokenID)
            return .canceled(true)
        }
    }

    private func validateArchiveConfiguration(_ repository: RepositoryConfiguration) throws {
        guard repository.developerArchiveBundleID?.isEmpty == false,
              repository.signing?.developmentTeam?.isEmpty == false,
              repository.signing?.notarizationProfile?.isEmpty == false else {
            throw DeveloperJobError("Archive imports require a bundle identifier, Developer ID team, and notarization profile on the build Mac.")
        }
    }

    private func startNextDeveloperJobIfPossible() -> Bool {
        while var job = developerJobs.jobs.filter({ $0.state == .queued }).min(by: { $0.createdAt < $1.createdAt }) {
            guard let repository = configuration.repositories.first(where: { $0.id == job.request.repositoryID }),
                  repository.buildMode == .xcodeArchive,
                  developerRequestAllowed(job.request, for: repository) else {
                job.state = .failed
                job.detail = "The project or branch configuration changed while the job was queued."
                developerJobs.removeSource(for: job.id)
                developerJobs.update(job)
                continue
            }
            job.state = .running
            job.detail = "Preparing the requested commit"
            developerJobs.update(job)
            activeDeveloperJob = job
            activeWorkingCopyCancellation = job.request.action == .workingCopy ? CommandCancellation() : nil
            runDeveloperJob(job, repository: repository)
            return true
        }
        return false
    }

    private func developerBranches(for repository: RepositoryConfiguration) -> [String] {
        let branches = ([repository.branch] + repository.developerTestBranches)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(branches)).sorted()
    }

    private func developerRequestAllowed(_ request: DeveloperJobRequest, for repository: RepositoryConfiguration) -> Bool {
        if request.archiveName != nil {
            return request.action == .test && (try? validateArchiveConfiguration(repository)) != nil
        }
        if request.action.isPrivateBuild { return developerBranches(for: repository).contains(request.branch) }
        return request.branch == repository.branch && (repository.releaseMode == .manual || repository.isEnabled)
    }

    private func runDeveloperJob(_ job: DeveloperJob, repository: RepositoryConfiguration) {
        let request = job.request
        let id = job.id
        let directory = developerJobs.directory(for: id)
        let token = githubToken(for: repository)
        let cancellation = activeWorkingCopyCancellation
        let runner = cancellation.map { PipelineRunner(cancellation: $0) } ?? pipelineRunner
        let github = githubAPI
        Task.detached { [weak self] in
            var finished = job
            var release: (GitHubBranchSnapshot, PipelineOutcome)?
            do {
                let path = directory.appendingPathComponent(DeveloperServerFile.log.rawValue)
                try Data().write(to: path)
                let handle = try FileHandle(forWritingTo: path)
                defer { try? handle.close() }
                let output: (String) -> Void = { chunk in
                    try? handle.write(contentsOf: Data(chunk.utf8))
                }
                let stage: (String) -> Void = { [weak self] detail in
                    Task { @MainActor [weak self] in self?.updateDeveloperStage(id: id, detail: detail) }
                }
                let privateStage: (DeveloperBuildStage) -> Void = { [weak self] stage in
                    Task { @MainActor [weak self] in
                        self?.updateDeveloperStage(id: id, detail: stage.title, stage: stage)
                    }
                }
                if request.action.isPrivateBuild {
                    if request.archiveName != nil {
                        finished.version = try runner.exportPrivateArchive(repository: repository, directory: directory, onStageChange: privateStage, onOutput: output)
                    } else {
                        finished.version = try runner.runPrivateBuild(repository: repository, request: request, directory: directory, githubToken: token, onStageChange: privateStage, onOutput: output)
                    }
                    finished.state = .completed
                    finished.hasDownload = true
                    finished.detail = request.action == .preview
                        ? "Private preview ready to download. Signed ad hoc for development."
                        : "Signed and notarized app ready to download."
                } else {
                    let snapshot = try await github.latestBranchSnapshot(owner: repository.owner, repo: repository.repo, branch: request.branch, token: token)
                    guard snapshot.sha == request.commit else {
                        throw DeveloperJobError("The release branch moved. Review its current commit and submit a new release.")
                    }
                    let channel: ReleaseChannel = request.action == .beta ? .beta : .stable
                    let result = try runner.run(repository: repository, snapshot: snapshot, githubToken: token, pinnedChannel: channel, onStageChange: { stage($0.developerDescription) }, onOutput: output)
                    release = (snapshot, result)
                    finished.version = result.version
                    finished.state = result.skippedPublish ? .skipped : .completed
                    finished.detail = result.summary
                }
            } catch {
                finished.state = .failed
                if case CommandError.nonZeroExit = error {
                    finished.detail = error.localizedDescription
                } else {
                    finished.detail = Self.conciseErrorDescription(error)
                }
            }
            await self?.finishDeveloperJob(finished, repository: repository, release: release)
        }
    }

    private func updateDeveloperStage(id: UUID, detail: String, stage: DeveloperBuildStage? = nil) {
        guard var job = activeDeveloperJob, job.id == id, activeWorkingCopyCancellation?.isCancelled != true else { return }
        job.detail = detail
        job.stage = stage
        activeDeveloperJob = job
        developerJobs.update(job)
    }

    private func finishDeveloperJob(_ result: DeveloperJob, repository: RepositoryConfiguration, release: (GitHubBranchSnapshot, PipelineOutcome)?) {
        var job = result
        if activeWorkingCopyCancellation?.isCancelled == true {
            job.state = .cancelled
            job.detail = "Stopped"
            job.hasDownload = false
            try? FileManager.default.removeItem(at: developerJobs.directory(for: job.id).appendingPathComponent("app.zip"))
        }
        activeWorkingCopyCancellation = nil
        activeDeveloperJob = nil
        developerJobs.removeSource(for: job.id)
        developerJobs.update(job)
        developerJobs.prune(repositoryID: repository.id, keep: configuration.generatedDataRetentionCount)
        if let (snapshot, outcome) = release, !outcome.skippedPublish {
            recordPublishedVersion(outcome, repository: repository)
            appendBuildRecord(BuildRecord(
                id: job.id.uuidString, repositoryID: repository.id, repositoryName: repository.name,
                version: outcome.version, sha: outcome.builtSHA, builtAt: Date(), releaseChannel: outcome.releaseChannel,
                authorLogin: snapshot.authorLogin, authorAvatarURL: snapshot.authorAvatarURL,
                authorProfileURL: snapshot.authorProfileURL, summary: outcome.summary, logPath: outcome.logPath, feedUpdate: outcome.feedUpdate
            ))
            updateState(for: repository.id) {
                $0.lastBuiltSHA = outcome.builtSHA
                $0.lastSuccessDate = Date()
                $0.summary = outcome.summary
                $0.releaseChannel = outcome.releaseChannel
            }
            refreshReleaseExplorer(for: repository.id, force: true)
        }
        startNextQueuedBuildIfPossible()
    }

    private func shouldIgnore(snapshot: GitHubBranchSnapshot) -> Bool {
        let message = snapshot.message.lowercased()
        return ignoredCommitMarkers.contains(where: { message.contains($0) })
    }

    nonisolated private static func resolveGitCommitAuthor(checkoutPath: String, sha: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "git",
            "-C",
            checkoutPath,
            "show",
            "-s",
            "--format=%an <%ae>",
            sha
        ]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output?.isEmpty == false ? output : nil
    }

    private func releaseChannel(for snapshot: GitHubBranchSnapshot) -> ReleaseChannel {
        let lowercasedMessage = snapshot.message.lowercased()
        let betaMarkers = ["[beta]", "[shiphook beta]", "[pre-release]", "[prerelease]"]
        return betaMarkers.contains(where: { lowercasedMessage.contains($0) }) ? .beta : .stable
    }

    private func handleFailure(
        for repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot?,
        error: Error,
        summary: String,
        incrementsFailureStreak: Bool
    ) {
        let errorDescription = Self.conciseErrorDescription(error)
        let shouldCountFailure = incrementsFailureStreak && !isIntentionalShutdown
        var streak = consecutiveBuildFailures[repository.id] ?? 0
        if shouldCountFailure {
            streak += 1
            consecutiveBuildFailures[repository.id] = streak
        }

        let autoPauseThreshold = max(1, configuration.autoPauseFailureCount)
        let shouldAutoPause = shouldCountFailure && streak >= autoPauseThreshold
        if shouldAutoPause {
            setRepositoryEnabled(repository.id, enabled: false)
            persistConfigurationQuietly()
        }

        updateState(for: repository.id) {
            $0.activity = .failed
            $0.buildStartedAt = nil
            $0.buildPhase = .idle
            $0.buildDetail = nil
            $0.lastError = errorDescription
            $0.lastErrorSuggestions = Self.errorSuggestions(for: errorDescription, log: $0.lastLog)
            if let snapshot {
                $0.releaseChannel = releaseChannel(for: snapshot)
            }
            if $0.lastLog.isEmpty {
                $0.lastLog = errorDescription
            }
            appendStageMessage("Build failed: \(errorDescription)", to: &$0.stageMessages)
            if shouldAutoPause {
                $0.summary = "Build paused after \(streak) consecutive failures. Last error: \(errorDescription)"
            } else {
                $0.summary = summary
            }
        }

        if shouldCountFailure {
            postFailureDiscordWebhookIfNeeded(
                repository: repository,
                snapshot: snapshot,
                error: error,
                failureCount: streak,
                autoPaused: shouldAutoPause
            )
        }

        if shouldAutoPause {
            postAutoPauseDiscordWebhookIfNeeded(
                repository: repository,
                snapshot: snapshot,
                error: error,
                failureCount: streak
            )
        }
    }

    nonisolated private static func conciseErrorDescription(_ error: Error) -> String {
        let raw = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return "The command failed."
        }

        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        let interestingLines = lines.filter { line in
            let lowercased = line.lowercased()
            return lowercased.contains("error:")
                || lowercased.contains("fatal:")
                || lowercased.contains("failed")
                || lowercased.contains("exit code")
                || lowercased.contains("permission denied")
                || lowercased.contains("could not")
        }
        let selectedLines = (interestingLines.isEmpty ? Array(lines.suffix(12)) : Array(interestingLines.suffix(8)))
        let summary = selectedLines
            .map { line in
                let text = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count > 360 {
                    return "\(text.prefix(360))..."
                }
                return text
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if !summary.isEmpty {
            return summary
        }
        if raw.count > 360 {
            return "\(raw.prefix(360))..."
        }
        return raw
    }

    private func setRepositoryEnabled(_ repositoryID: String, enabled: Bool) {
        guard let index = configuration.repositories.firstIndex(where: { $0.id == repositoryID }) else {
            return
        }
        configuration.repositories[index].isEnabled = enabled
    }

    private func persistConfigurationQuietly() {
        do {
            try configStore.saveConfiguration(configuration)
            lastSavedConfiguration = configuration
            refreshDirtyState()
            lastGlobalError = nil
        } catch {
            lastGlobalError = error.localizedDescription
        }
    }

    private func updateState(for repositoryID: String, mutate: (inout RepositoryRuntimeState) -> Void) {
        var state = repoStates[repositoryID] ?? .initial(id: repositoryID)
        mutate(&state)
        repoStates[repositoryID] = state
    }

    private func recordPollCheckpoint(for repository: RepositoryConfiguration, sha: String) {
        let checkpoint = RepositoryPollCheckpoint(repository: repository, sha: sha)
        guard pollCheckpoints[repository.id] != checkpoint else { return }
        pollCheckpoints[repository.id] = checkpoint
        do {
            try buildHistoryStore.savePollCheckpoints(pollCheckpoints)
        } catch {
            lastGlobalError = "Could not save monitoring checkpoints. \(error.localizedDescription)"
        }
    }

    private func loadBuildHistory() {
        do {
            buildHistory = try buildHistoryStore.loadHistory().sorted { $0.builtAt > $1.builtAt }
            rebuildBuildHistoryIndex()
        } catch {
            buildHistory = []
            buildHistoryByRepository = [:]
            latestBuildByRepository = [:]
            publishedFeedUpdates = [:]
            lastGlobalError = error.localizedDescription
        }
    }

    private func appendBuildRecord(_ record: BuildRecord) {
        buildHistory.insert(record, at: 0)
        indexFeedUpdate(for: record)
        var records = buildHistoryByRepository[record.repositoryID] ?? []
        records.insert(record, at: 0)
        buildHistoryByRepository[record.repositoryID] = records
        latestBuildByRepository[record.repositoryID] = records.first
        do {
            try buildHistoryStore.saveHistory(buildHistory)
        } catch {
            lastGlobalError = error.localizedDescription
        }
    }

    private func rebuildBuildHistoryIndex() {
        var grouped: [String: [BuildRecord]] = [:]
        publishedFeedUpdates = [:]
        for record in buildHistory {
            grouped[record.repositoryID, default: []].append(record)
            indexFeedUpdate(for: record)
        }

        for key in grouped.keys {
            grouped[key]?.sort { $0.builtAt > $1.builtAt }
        }

        buildHistoryByRepository = grouped
        latestBuildByRepository = grouped.compactMapValues { $0.first }
    }

    private func indexFeedUpdate(for record: BuildRecord) {
        guard let update = record.feedUpdate,
              publishedFeedUpdates[record.repositoryID]?[update.branch].map({ $0.date > record.builtAt }) != true else { return }
        publishedFeedUpdates[record.repositoryID, default: [:]][update.branch] = (update, record.builtAt)
    }

    private func pruneGeneratedData(for repository: RepositoryConfiguration) {
        let retentionCount = max(1, configuration.generatedDataRetentionCount)
        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        let appName = (repository.xcode?.appName.isEmpty == false ? repository.xcode?.appName : repository.name) ?? repository.name
        let fileManager = FileManager.default

        do {
            try pruneItems(
                atDirectory: "\(checkoutPath)/.shiphook/release-notes",
                retentionCount: retentionCount,
                include: { item in
                    item.lastPathComponent.hasPrefix("\(repository.id)-") && item.pathExtension.lowercased() == "html"
                }
            )

            try pruneItems(
                atDirectory: "\(checkoutPath)/.shiphook/logs",
                retentionCount: retentionCount,
                include: { item in
                    item.lastPathComponent.hasPrefix("\(repository.id)-") && item.pathExtension.lowercased() == "log"
                }
            )

            try pruneItems(
                atDirectory: "\(checkoutPath)/.shiphook/notarization",
                retentionCount: retentionCount,
                include: { item in
                    let name = item.lastPathComponent
                    return name.hasSuffix("-notary.zip")
                        || (!appName.isEmpty && name.hasPrefix(appName) && name.hasSuffix(".zip"))
                }
            )

            try pruneItems(
                atDirectory: "\(checkoutPath)/.shiphook/archive",
                retentionCount: retentionCount,
                include: { $0.pathExtension.lowercased() == "xcarchive" }
            )

            try pruneItems(
                atDirectory: "\(checkoutPath)/release-artifacts",
                retentionCount: retentionCount,
                include: { item in
                    let name = item.lastPathComponent
                    let ext = item.pathExtension.lowercased()
                    guard ["zip", "dmg", "pkg"].contains(ext) else {
                        return false
                    }
                    if appName.isEmpty {
                        return true
                    }
                    return name.hasPrefix(appName + "-") || name.hasPrefix(appName + "_")
                }
            )

            try pruneXcodeArchivesIfNeeded(for: repository, appName: appName, retentionCount: retentionCount, fileManager: fileManager)
        } catch {
            lastGlobalError = "Cleanup warning for \(repository.name): \(error.localizedDescription)"
        }
    }

    private func pruneItems(
        atDirectory directoryPath: String,
        retentionCount: Int,
        include: (URL) -> Bool
    ) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directoryPath) else {
            return
        }

        let directoryURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
        let urls = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let matching = urls.filter(include)
        let sorted = matching.sorted { lhs, rhs in
            modificationDate(for: lhs) > modificationDate(for: rhs)
        }

        guard sorted.count > retentionCount else {
            return
        }

        for url in sorted.dropFirst(retentionCount) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func pruneXcodeArchivesIfNeeded(
        for repository: RepositoryConfiguration,
        appName: String,
        retentionCount: Int,
        fileManager: FileManager
    ) throws {
        guard let archivePath = repository.xcode?.archivePath, !archivePath.isEmpty else {
            return
        }

        let expandedArchivePath = (archivePath as NSString).expandingTildeInPath
        let archivesRoot = ("~/Library/Developer/Xcode/Archives" as NSString).expandingTildeInPath
        guard expandedArchivePath.hasPrefix(archivesRoot), !appName.isEmpty else {
            return
        }

        let rootURL = URL(fileURLWithPath: archivesRoot, isDirectory: true)
        guard fileManager.fileExists(atPath: rootURL.path) else {
            return
        }

        var matchingArchives: [URL] = []
        let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        while let item = enumerator?.nextObject() as? URL {
            guard item.pathExtension.lowercased() == "xcarchive" else {
                continue
            }
            let name = item.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("\(appName) ") else {
                continue
            }
            matchingArchives.append(item)
        }

        let sorted = matchingArchives.sorted { lhs, rhs in
            modificationDate(for: lhs) > modificationDate(for: rhs)
        }

        guard sorted.count > retentionCount else {
            return
        }

        for url in sorted.dropFirst(retentionCount) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func modificationDate(for url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private func validateSafeReclonePath(_ checkoutURL: URL) throws {
        let path = checkoutURL.standardizedFileURL.path
        let protectedPaths = Set([
            "/",
            NSHomeDirectory(),
            (NSHomeDirectory() as NSString).expandingTildeInPath,
            URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent().path,
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Developer").path
        ])

        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              checkoutURL.lastPathComponent.isEmpty == false,
              checkoutURL.pathComponents.count > 3,
              !protectedPaths.contains(path) else {
            throw NSError(
                domain: "ShipHook",
                code: 912,
                userInfo: [NSLocalizedDescriptionKey: "Refusing to reclone an unsafe checkout path: \(path)"]
            )
        }
    }

    private func resolvedRemoteURL(for repository: RepositoryConfiguration, checkoutPath: String) throws -> String {
        if FileManager.default.fileExists(atPath: checkoutPath + "/.git"),
           let existing = try? processRunner
            .run("git", arguments: ["remote", "get-url", "origin"], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }

        guard !repository.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !repository.repo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(
                domain: "ShipHook",
                code: 913,
                userInfo: [NSLocalizedDescriptionKey: "Could not resolve the repository remote URL for recloning."]
            )
        }

        return "https://github.com/\(repository.owner)/\(repository.repo).git"
    }

    private func githubToken(for repository: RepositoryConfiguration? = nil) -> String? {
        let keychainToken = (try? GlobalGitHubTokenStore.loadToken()) ?? nil
        if let normalizedToken = Self.normalizedGitHubToken(keychainToken) {
            return normalizedToken
        }

        if let inlineToken = Self.normalizedGitHubToken(configuration.githubToken) {
            return inlineToken
        }

        let tokenEnvVar = repository?.githubTokenEnvVar ?? configuration.githubTokenEnvVar
        return tokenEnvVar.flatMap { Self.normalizedGitHubToken(ProcessInfo.processInfo.environment[$0]) }
    }

    private func refreshStoredGlobalGitHubTokenStatus() {
        let token = (try? GlobalGitHubTokenStore.loadToken()) ?? nil
        hasStoredGlobalGitHubToken = Self.normalizedGitHubToken(token) != nil
    }

    private func migrateInlineGitHubTokenToKeychainIfNeeded() throws {
        guard let inlineToken = Self.normalizedGitHubToken(configuration.githubToken) else {
            configuration.githubToken = nil
            return
        }
        try GlobalGitHubTokenStore.storeToken(inlineToken)
        configuration.githubToken = nil
        try configStore.saveConfiguration(configuration)
    }

    private func persistGlobalGitHubTokenIfNeeded() throws {
        guard let rawToken = configuration.githubToken else {
            return
        }
        guard let token = Self.normalizedGitHubToken(rawToken) else {
            configuration.githubToken = nil
            return
        }
        try GlobalGitHubTokenStore.storeToken(token)
        configuration.githubToken = nil
    }

    private static func normalizedGitHubToken(_ token: String?) -> String? {
        guard var token = token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }

        let lowercased = token.lowercased()
        if lowercased.hasPrefix("bearer ") {
            token.removeFirst("bearer ".count)
        } else if lowercased.hasPrefix("token ") {
            token.removeFirst("token ".count)
        }

        token.removeAll(where: { $0.isWhitespace || $0.isNewline })
        guard !token.isEmpty, !isMaskedGitHubTokenPlaceholder(token) else {
            return nil
        }
        return token
    }

    private static func isMaskedGitHubTokenPlaceholder(_ token: String) -> Bool {
        let placeholderScalars = CharacterSet(charactersIn: "-*•●")
        return token.count >= 6 && token.unicodeScalars.allSatisfy { placeholderScalars.contains($0) }
    }

    private nonisolated static func performReleaseRollback(
        repository: RepositoryConfiguration,
        release: GitHubReleaseSummary,
        token: String?,
        githubAPI: GitHubAPI,
        onFeedPush: @Sendable (DeveloperFeedUpdate) async -> Void
    ) async throws -> String {
        guard let token, !token.isEmpty else {
            throw NSError(
                domain: "ShipHook",
                code: 900,
                userInfo: [NSLocalizedDescriptionKey: "A GitHub token is required to roll back releases. Configure your token environment variable in Settings."]
            )
        }

        let sourceCheckout = (repository.localCheckoutPath as NSString).expandingTildeInPath
        let branch = repository.publishingBranch
        let ref = "refs/heads/\(branch)"
        let processRunner = ProcessCommandRunner()
        _ = try processRunner.run("git", arguments: ["check-ref-format", ref], currentDirectory: sourceCheckout)
        let remoteRef = "refs/remotes/origin/\(branch)"
        _ = try processRunner.run("git", arguments: ["fetch", "--no-tags", "origin", "+\(ref):\(remoteRef)"], currentDirectory: sourceCheckout)
        let worktree = FileManager.default.temporaryDirectory.appendingPathComponent("shiphook-rollback-\(UUID().uuidString)")
        let checkoutPath = worktree.path
        _ = try processRunner.run("git", arguments: ["worktree", "add", "--detach", checkoutPath, remoteRef], currentDirectory: sourceCheckout)
        defer {
            _ = try? processRunner.run("git", arguments: ["worktree", "remove", "--force", checkoutPath], currentDirectory: sourceCheckout)
        }
        let channel: ReleaseChannel = release.isBeta ? .beta : .stable
        let docsRoot = "\(checkoutPath)/\(repository.channelDirectory(channel))"
        let appcastPath = "\(docsRoot)/appcast.xml"
        let releaseNotesPath = "\(docsRoot)/release-notes/\(release.versionLabel).html"

        guard FileManager.default.fileExists(atPath: appcastPath) else {
            throw NSError(
                domain: "ShipHook",
                code: 901,
                userInfo: [NSLocalizedDescriptionKey: "Could not find appcast file at \(appcastPath)."]
            )
        }

        let originalAppcast = try String(contentsOfFile: appcastPath, encoding: .utf8)
        let updatedAppcast = removeReleaseItemFromAppcast(
            originalAppcast,
            version: release.versionLabel,
            tagName: release.tagName
        )

        guard updatedAppcast != originalAppcast else {
            throw NSError(
                domain: "ShipHook",
                code: 902,
                userInfo: [NSLocalizedDescriptionKey: "Could not find release \(release.tagName) in \(URL(fileURLWithPath: appcastPath).lastPathComponent)."]
            )
        }

        try updatedAppcast.write(toFile: appcastPath, atomically: true, encoding: String.Encoding.utf8)
        if FileManager.default.fileExists(atPath: releaseNotesPath) {
            try? FileManager.default.removeItem(atPath: releaseNotesPath)
        }

        var gitTargets = [appcastPath]
        if (try? processRunner.run("git", arguments: ["ls-files", "--error-unmatch", "--", releaseNotesPath], currentDirectory: checkoutPath)) != nil {
            gitTargets.append(releaseNotesPath)
        }
        _ = try processRunner.run("git", arguments: ["add", "-A", "--"] + gitTargets, currentDirectory: checkoutPath)

        let staged = try processRunner
            .run("git", arguments: ["diff", "--cached", "--name-only", "--"] + gitTargets, currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if staged.isEmpty {
            throw NSError(
                domain: "ShipHook",
                code: 903,
                userInfo: [NSLocalizedDescriptionKey: "No appcast changes were staged for rollback."]
            )
        }

        let channelPrefix = channel == .beta ? "beta " : ""
        let commitMessage = "chore(shiphook): rollback \(channelPrefix)release \(release.versionLabel) [shiphook skip]"
        _ = try processRunner.run("git", arguments: ["commit", "-m", commitMessage], currentDirectory: checkoutPath)
        _ = try processRunner.run("git", arguments: ["push", "origin", "HEAD:\(ref)"], currentDirectory: checkoutPath)
        if let tip = try? processRunner.run("git", arguments: ["rev-parse", "HEAD"], currentDirectory: checkoutPath).output {
            await onFeedPush(DeveloperFeedUpdate(branch: branch, commit: tip.trimmingCharacters(in: .whitespacesAndNewlines)))
        }

        try await githubAPI.deleteRelease(
            owner: repository.owner,
            repo: repository.repo,
            releaseID: release.id,
            token: token
        )
        try await githubAPI.deleteTagReference(
            owner: repository.owner,
            repo: repository.repo,
            tagName: release.tagName,
            token: token
        )

        return "Rolled back \(release.tagName) on the \(channel.rawValue) channel."
    }

    private nonisolated static func removeReleaseItemFromAppcast(_ appcast: String, version: String, tagName: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?s)<item>.*?</item>", options: []) else {
            return appcast
        }

        let ns = appcast as NSString
        let matches = regex.matches(in: appcast, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return appcast
        }

        let normalizedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedTag = "/\(tagName)/"
        let updated = NSMutableString(string: appcast)
        var removed = false

        for match in matches.reversed() {
            let item = ns.substring(with: match.range)
            let hasVersion = item.contains("<sparkle:shortVersionString>\(normalizedVersion)</sparkle:shortVersionString>")
                || item.contains("<title>\(normalizedVersion)</title>")
            let hasTag = item.contains(quotedTag)

            if hasVersion || hasTag {
                updated.replaceCharacters(in: match.range, with: "")
                removed = true
                break
            }
        }

        guard removed else {
            return appcast
        }

        return String(updated)
    }

    private func refreshPublishedVersions() {
        let repositories = configuration.repositories
        let previousStable = latestPublishedVersions
        let previousBeta = latestPublishedBetaVersions
        let refresh = UUID()
        publishedVersionsRefresh = refresh
        Task.detached(priority: .utility) { [releasePlanner] in
            var stable: [String: AppcastVersion] = [:]
            var beta: [String: AppcastVersion] = [:]
            for repository in repositories {
                stable[repository.id] = try? releasePlanner.fetchLatestAppcastVersion(for: repository, channel: .stable)
                beta[repository.id] = try? releasePlanner.fetchLatestAppcastVersion(for: repository, channel: .beta)
            }
            let resolvedStable = stable
            let resolvedBeta = beta
            await MainActor.run {
                guard self.publishedVersionsRefresh == refresh else { return }
                for repository in repositories where self.configuration.repositories.contains(repository) {
                    let id = repository.id
                    if self.latestPublishedVersions[id] == previousStable[id] {
                        self.latestPublishedVersions[id] = resolvedStable[id] ?? previousStable[id]
                    }
                    if self.latestPublishedBetaVersions[id] == previousBeta[id] {
                        self.latestPublishedBetaVersions[id] = resolvedBeta[id] ?? previousBeta[id]
                    }
                }
            }
        }
    }

    private func recordPublishedVersion(_ outcome: PipelineOutcome, repository: RepositoryConfiguration) {
        guard repository.githubOnlyReleases != true, let build = outcome.publishedBuildVersion else { return }
        let version = AppcastVersion(marketingVersion: outcome.version, buildVersion: build)
        switch outcome.releaseChannel {
        case .stable: latestPublishedVersions[repository.id] = version
        case .beta: latestPublishedBetaVersions[repository.id] = version
        }
    }

    private func synchronizeRuntimeState() {
        let validIDs = Set(configuration.repositories.map(\.id))
        repoStates = repoStates.filter { validIDs.contains($0.key) }
        configuration.repositories.forEach { repo in
            repoStates[repo.id] = repoStates[repo.id] ?? .initial(id: repo.id)
        }
    }

    private func postFailureDiscordWebhookIfNeeded(
        repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot?,
        error: Error,
        failureCount: Int,
        autoPaused: Bool
    ) {
        guard let notifications = repository.notifications,
              notifications.postOnFailure,
              let webhookURL = notifications.discordWebhookURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !webhookURL.isEmpty else {
            return
        }
        guard let url = URL(string: webhookURL) else {
            appendLog("Skipping Discord failure webhook: invalid URL.\n", for: repository.id)
            return
        }

        let fields: [[String: Any]] = [
            ["name": "Repository", "value": "\(repository.owner)/\(repository.repo)", "inline": true],
            ["name": "Commit", "value": snapshot.map { String($0.sha.prefix(7)) } ?? "N/A", "inline": true],
            ["name": "Branch", "value": repository.branch, "inline": true],
            ["name": "Failure Count", "value": String(max(1, failureCount)), "inline": true],
            ["name": "Auto-paused", "value": autoPaused ? "Yes" : "No", "inline": true],
            ["name": "Error", "value": error.localizedDescription, "inline": false],
        ]
        let embed: [String: Any] = [
            "title": "\(repository.name) build failed",
            "description": snapshot?.message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Build failed",
            "url": snapshot?.htmlURL?.absoluteString ?? "",
            "color": 15_704_317,
            "fields": fields,
        ]
        let payload: [String: Any] = [
            "content": "ShipHook failure for **\(repository.name)**: \(autoPaused ? "Build paused" : "Build failed").",
            "embeds": [embed],
        ]
        sendDiscordWebhook(url: url, payload: payload, repositoryIDForLogging: repository.id, successLogLine: "Posted Discord failure webhook notification.\n")
    }

    private func postAutoPauseDiscordWebhookIfNeeded(
        repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot?,
        error: Error,
        failureCount: Int
    ) {
        guard let notifications = repository.notifications,
              notifications.postOnFailure,
              let webhookURL = notifications.discordWebhookURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !webhookURL.isEmpty,
              let url = URL(string: webhookURL) else {
            return
        }

        let fields: [[String: Any]] = [
            ["name": "Repository", "value": "\(repository.owner)/\(repository.repo)", "inline": true],
            ["name": "Branch", "value": repository.branch, "inline": true],
            ["name": "Last Commit", "value": snapshot.map { String($0.sha.prefix(7)) } ?? "N/A", "inline": true],
            ["name": "Last Error", "value": error.localizedDescription, "inline": false],
        ]
        let embed: [String: Any] = [
            "title": "\(repository.name) build paused",
            "description": "Builds paused after \(failureCount) consecutive failures.",
            "url": snapshot?.htmlURL?.absoluteString ?? "",
            "color": 16_667_136,
            "fields": fields,
        ]
        let payload: [String: Any] = [
            "content": "ShipHook paused **\(repository.name)** after repeated failures.",
            "embeds": [embed],
        ]
        sendDiscordWebhook(url: url, payload: payload, repositoryIDForLogging: repository.id, successLogLine: "Posted Discord auto-pause webhook notification.\n")
    }

    private func sendDiscordWebhook(
        url: URL,
        payload: [String: Any],
        repositoryIDForLogging: String? = nil,
        successLogLine: String? = nil
    ) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            if let repositoryIDForLogging {
                appendLog("Skipping Discord webhook: could not encode payload.\n", for: repositoryIDForLogging)
            }
            return
        }

        Task.detached(priority: .utility) {
            var lastFailureLogLine: String?
            var attempt = 0
            while attempt < 2 {
                attempt += 1
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = data

                do {
                    let (_, response) = try await URLSession.shared.data(for: request)
                    if let httpResponse = response as? HTTPURLResponse,
                       (200..<300).contains(httpResponse.statusCode) {
                        if let repositoryIDForLogging,
                           let successLogLine {
                            await MainActor.run {
                                self.appendLog(successLogLine, for: repositoryIDForLogging)
                            }
                        }
                        return
                    }
                    if let httpResponse = response as? HTTPURLResponse {
                        lastFailureLogLine = "Discord webhook failed with HTTP \(httpResponse.statusCode).\n"
                    } else {
                        lastFailureLogLine = "Discord webhook failed: no HTTP response.\n"
                    }
                } catch {
                    lastFailureLogLine = "Discord webhook failed: \(error.localizedDescription)\n"
                }

                if attempt < 2 {
                    try? await Task.sleep(for: .seconds(1))
                }
            }

            if let repositoryIDForLogging,
               let lastFailureLogLine {
                await MainActor.run {
                    self.appendLog(lastFailureLogLine, for: repositoryIDForLogging)
                }
            }
        }
    }

    private func makeWebDashboardSnapshot() -> WebDashboardSnapshot {
        let repositories = configuration.repositories.map { repository in
            let state = repoStates[repository.id] ?? .initial(id: repository.id)
            let recentBuilds = Array(history(for: repository.id).prefix(6)).map { record in
                WebDashboardSnapshot.Build(
                    version: record.version,
                    sha: record.sha,
                    builtAt: record.builtAt,
                    releaseChannel: record.releaseChannel?.rawValue,
                    authorLogin: record.authorLogin ?? buildCommitAuthor(for: repository.id, sha: record.sha),
                    authorAvatarURL: (record.authorAvatarURL ?? buildCommitAuthorAvatarURL(for: repository.id, sha: record.sha))?.absoluteString,
                    authorProfileURL: (record.authorProfileURL ?? buildCommitAuthorProfileURL(for: repository.id, sha: record.sha))?.absoluteString,
                    summary: record.summary,
                    logPath: record.logPath
                )
            }
            let recentReleases = Array((releasesByRepository[repository.id] ?? []).prefix(20)).map { release in
                WebDashboardSnapshot.Release(
                    tagName: release.tagName,
                    name: release.name,
                    body: release.body,
                    isPrerelease: release.isPrerelease,
                    publishedAt: release.publishedAt,
                    htmlURL: release.htmlURL?.absoluteString,
                    authorLogin: release.author?.login,
                    authorAvatarURL: release.author?.avatarURL?.absoluteString,
                    authorProfileURL: release.author?.profileURL?.absoluteString
                )
            }
            let latestBuild = recentBuilds.first

            return WebDashboardSnapshot.Repository(
                id: repository.id,
                name: repository.name,
                iconDataURL: webRepositoryIconDataURL(for: repository),
                configuration: repository,
                runtime: WebDashboardSnapshot.Repository.Runtime(
                    isEnabled: repository.isEnabled,
                    slug: "\(repository.owner)/\(repository.repo)",
                    branch: repository.branch,
                    activity: state.activity.rawValue,
                    phase: state.buildPhase.rawValue,
                    summary: state.summary,
                    stageMessages: state.stageMessages,
                    releaseChannel: state.releaseChannel?.rawValue ?? latestBuild?.releaseChannel,
                    version: displayedVersion(for: repository),
                    publishedVersion: publishedVersion(for: repository),
                    lastSeenSHA: state.lastSeenSHA,
                    lastBuiltSHA: state.lastBuiltSHA ?? latestBuild?.sha,
                    lastCheckDate: state.lastCheckDate,
                    lastSuccessDate: state.lastSuccessDate ?? latestBuild?.builtAt,
                    buildStartedAt: state.buildStartedAt,
                    lastCommitAuthorLogin: state.lastCommitAuthorLogin,
                    lastCommitAuthorAvatarURL: state.lastCommitAuthorAvatarURL?.absoluteString,
                    lastCommitAuthorProfileURL: state.lastCommitAuthorProfileURL?.absoluteString,
                    lastLog: state.lastLog,
                    lastLogPath: state.lastLogPath,
                    lastError: state.lastError,
                    lastErrorSuggestions: state.lastErrorSuggestions
                ),
                version: displayedVersion(for: repository),
                publishedVersion: publishedVersion(for: repository),
                latestBuild: latestBuild,
                recentBuilds: recentBuilds,
                recentReleases: recentReleases,
                progress: progressSnapshot(for: state)
            )
        }

        return WebDashboardSnapshot(
            generatedAt: Date(),
            global: WebDashboardSnapshot.Global(
                pollIntervalSeconds: configuration.pollIntervalSeconds,
                githubToken: nil,
                githubTokenStored: hasStoredGlobalGitHubToken,
                githubTokenEnvVar: configuration.githubTokenEnvVar,
                generatedDataRetentionCount: configuration.generatedDataRetentionCount,
                autoPauseFailureCount: configuration.autoPauseFailureCount,
                webDashboardEnabled: configuration.webDashboardEnabled,
                webDashboardPort: configuration.webDashboardPort,
                configPath: configPath,
                hasUnsavedChanges: hasUnsavedChanges,
                lastGlobalError: lastGlobalError,
                launchesAtLogin: launchesAtLogin,
                launchAtLoginStatusMessage: launchAtLoginStatusMessage,
                webDashboardStatusMessage: webDashboardStatusMessage,
                webDashboardURLString: webDashboardURLString,
                availableNotarizationProfiles: availableNotarizationProfiles,
                lastSigningIdentityError: lastSigningIdentityError,
                signingDiagnosticsSummary: signingDiagnostics?.summary,
                signingDiagnosticsDetails: signingDiagnostics?.details ?? [],
                availableSigningIdentities: availableSigningIdentities.map { identity in
                    WebDashboardSnapshot.SigningIdentityOption(
                        fingerprint: identity.fingerprint,
                        commonName: identity.commonName,
                        teamID: identity.teamID,
                        kind: identity.kind.rawValue,
                        displayName: identity.displayName,
                        isRecommendedForSparkle: identity.isRecommendedForSparkle
                    )
                }
            ),
            repositories: repositories
        )
    }

    private func webDashboardResponse(
        message: String? = nil,
        error: String? = nil,
        inspectionPreview: WebDashboardRepositoryInspectionPreview? = nil
    ) -> WebDashboardCommandResponse {
        WebDashboardCommandResponse(
            ok: error == nil,
            message: message,
            error: error,
            snapshot: makeWebDashboardSnapshot(),
            inspectionPreview: inspectionPreview
        )
    }

    private func progressSnapshot(for state: RepositoryRuntimeState) -> WebDashboardSnapshot.Progress? {
        let steps = progressStep(for: state.buildPhase, detail: state.buildDetail)
        guard let steps else {
            return nil
        }

        return WebDashboardSnapshot.Progress(
            currentStep: steps.current,
            totalSteps: steps.total,
            label: steps.label,
            fractionComplete: Double(steps.current) / Double(steps.total)
        )
    }

    private func progressStep(for phase: RepositoryBuildPhase, detail: String?) -> (current: Int, total: Int, label: String)? {
        switch phase {
        case .idle:
            return nil
        case .queued:
            return (1, 5, "Queued")
        case .syncing:
            return (2, 5, "Syncing")
        case .planningRelease:
            return (3, 7, "Planning Release")
        case .building:
            return (4, 7, detail ?? "Building")
        case .archiving:
            return (5, 7, detail ?? "Archiving")
        case .signing:
            return (6, 7, detail ?? "Signing")
        case .notarizing:
            return (7, 8, detail ?? ShipHookLocale.notarising)
        case .publishing:
            return (8, 8, detail ?? "Publishing")
        }
    }

    private func webRepositoryIconDataURL(for repository: RepositoryConfiguration) -> String? {
        if let cached = webIconDataByRepositoryID[repository.id] {
            return cached
        }

        let icon = repositoryIconResolver.resolveIcon(for: repository)
        guard let dataURL = Self.pngDataURL(from: icon) else {
            return nil
        }
        webIconDataByRepositoryID[repository.id] = dataURL
        return dataURL
    }

    nonisolated private static func pngDataURL(from image: NSImage) -> String? {
        let targetSize = NSSize(width: 48, height: 48)
        let resized = NSImage(size: targetSize)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1)
        resized.unlockFocus()

        guard let tiffData = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }
        return "data:image/png;base64,\(pngData.base64EncodedString())"
    }
}

private enum GlobalGitHubTokenStore {
    private static let service = "ShipHook.GlobalGitHubToken"
    private static let account = "global"

    static func storeToken(_ token: String) throws {
        let data = Data(token.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(
                domain: "ShipHook",
                code: 430,
                userInfo: [NSLocalizedDescriptionKey: "Could not store GitHub token in Keychain."]
            )
        }
    }

    static func loadToken() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(
                domain: "ShipHook",
                code: 431,
                userInfo: [NSLocalizedDescriptionKey: "Could not read GitHub token from Keychain."]
            )
        }
        return String(data: data, encoding: .utf8)
    }
}

struct RepositoryIconResolver {
    private let fileManager = FileManager.default

    func resolveIcon(for repository: RepositoryConfiguration) -> NSImage {
        #if DEBUG && SHIPHOOK_MEDIA
        let icons: [String: (String, NSColor)] = [
            "tidal-notes": ("water.waves", .systemIndigo),
            "fieldwork": ("map.fill", .systemTeal),
            "relay-studio": ("waveform", .systemOrange),
            "papertrail": ("document.fill", .systemPurple)
        ]
        if let (symbol, color) = icons[repository.id] {
            return NSImage(size: NSSize(width: 56, height: 56), flipped: false) { rect in
                color.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13).fill()
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [.white]))?
                    .draw(in: rect.insetBy(dx: 13, dy: 13))
                return true
            }
        }
        #endif
        if let artifactPath = repository.xcode?.artifactPath {
            let expandedPath = (artifactPath as NSString).expandingTildeInPath
            if fileManager.fileExists(atPath: expandedPath) {
                return NSWorkspace.shared.icon(forFile: expandedPath)
            }
        }

        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        if fileManager.fileExists(atPath: checkoutPath) {
            return NSWorkspace.shared.icon(forFile: checkoutPath)
        }

        if let projectPath = repository.xcode?.projectPath {
            let expandedProjectPath = (projectPath as NSString).expandingTildeInPath
            if fileManager.fileExists(atPath: expandedProjectPath) {
                return NSWorkspace.shared.icon(forFile: expandedProjectPath)
            }
        }

        if let workspacePath = repository.xcode?.workspacePath {
            let expandedWorkspacePath = (workspacePath as NSString).expandingTildeInPath
            if fileManager.fileExists(atPath: expandedWorkspacePath) {
                return NSWorkspace.shared.icon(forFile: expandedWorkspacePath)
            }
        }

        if #available(macOS 12.0, *) {
            return NSWorkspace.shared.icon(for: .application)
        }

        if let image = NSImage(named: NSImage.applicationIconName) {
            return image
        }

        return NSImage(size: NSSize(width: 64, height: 64))
    }

}
