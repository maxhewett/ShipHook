import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct ShipHookDeveloperApp: App {
    @NSApplicationDelegateAdaptor(ArchiveHandoffDelegate.self) private var handoff
    @StateObject private var session = DeveloperSession()
    @StateObject private var githubAccounts = DeveloperGitHubAccounts()
    @StateObject private var updater = AppUpdater()

    #if DEBUG && SHIPHOOK_MEDIA
    init() { NSApplication.shared.appearance = NSAppearance(named: .aqua) }
    #endif

    var body: some Scene {
        Window("ShipHook Developer", id: "developer") {
            DeveloperView(handoff: handoff, session: session, githubAccounts: githubAccounts)
                .frame(minWidth: 830, minHeight: 570)
                #if DEBUG && SHIPHOOK_MEDIA
                .preferredColorScheme(.light)
                #endif
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { DeveloperAppCommands(updater: updater) }
        #if DEBUG && SHIPHOOK_MEDIA
        .defaultSize(width: 1050, height: 730)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        #else
        .defaultSize(width: 1050, height: 685)
        #endif

        Settings {
            DeveloperPushSettings(session: session, githubAccounts: githubAccounts)
        }

        #if !(DEBUG && SHIPHOOK_MEDIA)
        ShipHookMenuBar(status: session.menuBarStatus) { activity in
            DeveloperMenu(activity: activity)
        }
        #endif
    }
}

private struct DeveloperPushSettings: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var session: DeveloperSession
    @ObservedObject var githubAccounts: DeveloperGitHubAccounts
    @AppStorage(DeveloperPushOptions.versionKey) private var checkVersions = true
    @AppStorage(DeveloperPushOptions.monitoringKey) private var warnAboutMonitoring = true
    @AppStorage(DeveloperPushOptions.integrateKey) private var integrateFeedCommits = true
    @AppStorage(DeveloperPushOptions.syncFeedKey) private var syncAppcastUpdates = true

    var body: some View {
        Form {
            Section("Connection") {
                if let project = session.project, let server = session.api?.server {
                    LabeledContent("Project", value: project.name)
                    LabeledContent("Server", value: server.absoluteString)
                    if let account = project.signedInAs { LabeledContent("Signed in as", value: account) }
                }
                Button("Manage Connections…") {
                    session.showConnections = true
                    openWindow(id: "developer")
                }
                Button("Enable Release Notifications…") {
                    Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
                }
            }
            Section("GitHub") {
                LabeledContent("Account", value: githubAccounts.activeLabel)
                Button("Manage GitHub Accounts…") {
                    session.showGitHubAccounts = true
                    openWindow(id: "developer")
                }
            }
            Section("Push") {
                Toggle("Check app versions and build numbers", isOn: $checkVersions)
                Toggle("Warn before pushing to a monitored branch", isOn: $warnAboutMonitoring)
                Toggle("Integrate ShipHook appcast commits before pushing", isOn: $integrateFeedCommits)
                Toggle("Sync appcast updates from the build Mac", isOn: $syncAppcastUpdates)
                Text("When only ShipHook appcast updates are incoming, Developer can replay your unpushed commits over them as part of a push.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 550)
    }
}

@MainActor
final class DeveloperGitHubAccounts: ObservableObject {
    @Published private(set) var stored = DeveloperGitHubCredentials.accounts()
    @Published private(set) var systemProfile: DeveloperGitHubProfile?
    @Published private(set) var hasLegacyToken = DeveloperGitHubCredentials.legacyToken() != nil
    @Published private(set) var isAdding = false
    @Published var error: String?

    private var checkingSystemProfile = false
    private var migrating = false

    var activeProfile: DeveloperGitHubProfile? {
        switch stored.selection {
        case .legacy: hasLegacyToken ? nil : systemProfile
        case .system: systemProfile
        case .account: stored.activeProfile
        }
    }

    var activeLabel: String {
        if let activeProfile { return "@\(activeProfile.login)" }
        return stored.selection == .legacy && hasLegacyToken ? "Previously Saved Token" : "Local Git Credentials"
    }

    var usesSystemCredentials: Bool {
        stored.selection == .system || (stored.selection == .legacy && !hasLegacyToken)
    }

    func refreshSystemProfile() async {
        guard !checkingSystemProfile else { return }
        checkingSystemProfile = true
        defer { checkingSystemProfile = false }
        systemProfile = await Task.detached(priority: .utility) { DeveloperGit.systemGitHubProfile() }.value
    }

    func migrateLegacyToken() async {
        guard !migrating, !isAdding, stored.selection == .legacy,
              let token = DeveloperGitHubCredentials.legacyToken() else { return }
        migrating = true
        defer { migrating = false }
        do {
            let profile = try await DeveloperGitHubCredentials.profile(for: token)
            guard !Task.isCancelled, !isAdding, stored.selection == .legacy,
                  DeveloperGitHubCredentials.legacyToken() == token else { return }
            stored = try DeveloperGitHubCredentials.save(token, for: profile, in: stored)
            hasLegacyToken = DeveloperGitHubCredentials.legacyToken() != nil
        } catch {
            // Keep the saved token usable if GitHub or Keychain is temporarily unavailable.
            if !Task.isCancelled, stored.selection == .legacy {
                self.error = "Couldn’t look up the previous account. \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    func add(_ token: String, session: DeveloperSession) async -> Bool {
        guard !isAdding else { return false }
        isAdding = true
        defer { isAdding = false }
        error = nil
        do {
            let token = try DeveloperGitHubCredentials.validatedToken(token)
            let profile = try await DeveloperGitHubCredentials.profile(for: token)
            guard !session.gitBusy else { throw DeveloperJobError("Wait for the current Git operation to finish, then try again.") }
            stored = try DeveloperGitHubCredentials.save(token, for: profile, in: stored)
            hasLegacyToken = DeveloperGitHubCredentials.legacyToken() != nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func select(_ selection: DeveloperGitHubCredentials.Selection) {
        if stored.selection != selection {
            do {
                stored = try DeveloperGitHubCredentials.select(selection, in: stored)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        if selection == .legacy {
            Task { await migrateLegacyToken() }
        }
    }

    func forget(_ profile: DeveloperGitHubProfile? = nil) {
        do {
            if let profile {
                stored = try DeveloperGitHubCredentials.forget(profile, in: stored)
            } else {
                stored = try DeveloperGitHubCredentials.forgetLegacy(in: stored)
                hasLegacyToken = false
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct DeveloperGitHubAccountButton: View {
    @ObservedObject var accounts: DeveloperGitHubAccounts
    @ObservedObject var session: DeveloperSession
    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            DeveloperAuthorAvatar(url: accounts.activeProfile?.avatarURL, size: 24)
                .frame(width: 28, height: 28)
                .background(isHovered || isPresented ? Color.primary.opacity(0.08) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("GitHub Accounts")
        .accessibilityValue(accounts.activeLabel)
        .help("GitHub Accounts · \(accounts.activeLabel)")
        .onChange(of: session.showGitHubAccounts, initial: true) { _, requested in
            if requested {
                isPresented = true
                session.showGitHubAccounts = false
            }
        }
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            DeveloperGitHubAccountPicker(accounts: accounts, session: session)
        }
    }
}

private struct DeveloperGitHubAccountPicker: View {
    @ObservedObject var accounts: DeveloperGitHubAccounts
    @ObservedObject var session: DeveloperSession
    @State private var addingToken = false
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GitHub Accounts").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(accounts.stored.profiles) { profile in
                        HStack(spacing: 4) {
                            accountRow(profile.displayName, detail: "@\(profile.login)", avatar: profile.avatarURL,
                                       selected: accounts.stored.selection == .account(profile.id)) {
                                accounts.select(.account(profile.id))
                            }
                            Menu {
                                Button("Remove Account", role: .destructive) { accounts.forget(profile) }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Manage @\(profile.login)")
                        }
                    }
                    if accounts.hasLegacyToken {
                        HStack(spacing: 4) {
                            accountRow("Previously Saved Token", detail: nil, avatar: nil,
                                       selected: accounts.stored.selection == .legacy) {
                                accounts.select(.legacy)
                            }
                            Menu {
                                Button("Remove Token", role: .destructive) { accounts.forget() }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Manage Previously Saved Token")
                        }
                    }
                    accountRow("Local Git Credentials", detail: accounts.systemProfile.map { "GitHub CLI · @\($0.login)" },
                               avatar: accounts.systemProfile?.avatarURL, selected: accounts.usesSystemCredentials) {
                        accounts.select(.system)
                    }
                }
                .disabled(accounts.isAdding || session.gitBusy)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(5, accounts.stored.profiles.count + (accounts.hasLegacyToken ? 2 : 1))) * 42)
            Divider()
            if addingToken {
                SecureField("Personal access token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addToken)
                HStack {
                    Link("Create a token", destination: URL(string: "https://github.com/settings/tokens")!)
                        .font(.caption)
                    Spacer()
                    Button("Cancel") { addingToken = false; token = ""; accounts.error = nil }
                        .disabled(accounts.isAdding)
                    Button("Add Account", action: addToken)
                        .buttonStyle(.borderedProminent)
                        .disabled(token.isEmpty || accounts.isAdding || session.gitBusy)
                }
                if accounts.isAdding {
                    ProgressView("Checking account…").controlSize(.small)
                }
            } else {
                Button("Add GitHub Account…", systemImage: "plus", action: { addingToken = true })
                    .disabled(session.gitBusy)
            }
            if let error = accounts.error {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 310)
        .task { await accounts.refreshSystemProfile() }
    }

    private func accountRow(_ title: String, detail: String?, avatar: URL?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                DeveloperAuthorAvatar(url: avatar, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.medium)).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 2)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.10) : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func addToken() {
        guard !token.isEmpty, !accounts.isAdding, !session.gitBusy else { return }
        Task {
            if await accounts.add(token, session: session) {
                token = ""
                addingToken = false
            }
        }
    }
}

private enum DeveloperProductAction: String, CaseIterable, Identifiable {
    case run = "Run Working Copy on Build Mac"
    case preview = "Build Preview"
    case test = "Build for Testing"
    case check = "Check Server"
    case beta = "Publish Beta…"
    case stable = "Publish Stable…"
    case refresh = "Refresh Project Status"

    var id: Self { self }
}

private struct DeveloperProductCommands: FocusedValueKey {
    typealias Value = [DeveloperProductAction: () -> Void]
}

private extension FocusedValues {
    var developerProduct: DeveloperProductCommands.Value? {
        get { self[DeveloperProductCommands.self] }
        set { self[DeveloperProductCommands.self] = newValue }
    }
}

private struct DeveloperAppCommands: Commands {
    @ObservedObject var updater: AppUpdater
    @FocusedValue(\.developerProduct) private var actions

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About ShipHook Developer", action: ShipHookVersion.showAboutPanel)
            Button("Check for Updates…", action: updater.checkForUpdates)
                .disabled(!updater.canCheckForUpdates)
            Picker("Update Channel", selection: Binding(get: { updater.selectedChannel }, set: updater.setUpdateChannel)) {
                ForEach(AppUpdater.UpdateChannel.allCases) { channel in
                    Text(channel.label).tag(channel)
                }
            }
        }
        CommandMenu("Product") {
            productCommand(.run)
                .keyboardShortcut("r", modifiers: .command)
            productCommand(.preview)
            productCommand(.test)
                .keyboardShortcut("b", modifiers: [.command, .shift])
            productCommand(.check)
            Divider()
            productCommand(.beta)
            productCommand(.stable)
            Divider()
            productCommand(.refresh)
        }
    }

    private func productCommand(_ action: DeveloperProductAction) -> some View {
        Button(action.rawValue) { actions?[action]?() }
            .disabled(actions?[action] == nil)
    }
}

private struct DeveloperMenu: View {
    @Environment(\.openWindow) private var openWindow
    let activity: String?

    var body: some View {
        if let activity {
            Text(activity)
            Divider()
        }
        Button("Open ShipHook Developer") {
            openWindow(id: "developer")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit ShipHook Developer") { NSApp.terminate(nil) }
    }
}

@MainActor
final class DeveloperSession: ObservableObject {
    let menuBarStatus = MenuBarStatus(style: .developer)

    private(set) var api: DeveloperAPI?
    @Published private(set) var project: DeveloperProject?
    @Published private(set) var jobs: [DeveloperJob] = [] {
        didSet { updateMenuBarActivity() }
    }
    @Published private(set) var projectRefreshError: String?
    @Published private(set) var serverStatus: DeveloperProjectServerStatus? {
        didSet { updateMenuBarActivity() }
    }
    @Published private(set) var serverStatusError: String?
    @Published private(set) var releaseRequests: [DeveloperReleaseRequest] = []
    @Published var showConnections = false
    @Published var showGitHubAccounts = false
    private var notifiedReleaseRequests: Set<UUID> = []
    private var lastProjectRefresh = Date.distantPast
    @Published private(set) var refreshError: String? {
        didSet { updateMenuBarActivity() }
    }
    @Published var connectionBusy = false {
        didSet { updateMenuBarActivity() }
    }
    @Published var gitBusy = false {
        didSet { updateMenuBarActivity() }
    }
    @Published var gitActivity: String? {
        didSet { updateMenuBarActivity() }
    }
    @Published var jobActivity: String? {
        didSet { updateMenuBarActivity() }
    }

    enum RunPhase { case preparing, uploading, building, stopping, downloading, launching }

    @Published private(set) var runPhase: RunPhase?
    @Published private(set) var runStatus = "Ready"
    @Published private(set) var runJobID: UUID?
    @Published private(set) var runStage: DeveloperBuildStage?
    @Published var runError: String?
    @Published private var runApp: NSRunningApplication?
    private var runTask: Task<Void, Never>?
    private var runExitObservation: NSKeyValueObservation?
    private var wantsRunStop = false

    var hasLaunchedApp: Bool { runApp?.isTerminated == false }
    var canStopRun: Bool { hasLaunchedApp || runPhase == .preparing || runPhase == .building || runPhase == .downloading }

    var runProgress: (completed: Int, total: Int)? {
        let step: Int
        switch runPhase {
        case .preparing: step = 0
        case .uploading: step = 1
        case .building:
            switch runStage {
            case .applying: step = 3
            case .archiving: step = 4
            case .signing: step = 5
            case .notarizing: step = 6
            case .packaging: step = 7
            default: step = 2
            }
        case .downloading: step = 8
        case .launching: step = 9
        case .stopping: return nil
        case nil:
            guard hasLaunchedApp else { return nil }
            step = 10
        }
        return (step, 10)
    }

    private var pollingTask: Task<Void, Never>?
    private var latestRefresh: UUID?
    private var latestServerStatusRefresh: UUID?
    private var backgroundTasks: [String: Task<Void, Never>] = [:]
    private var backgroundJobs: [String: [DeveloperJob]] = [:]

    var pollingInterval: Duration {
        .seconds(jobs.contains { !$0.state.isFinished } ? 2 : 8)
    }

    deinit {
        pollingTask?.cancel()
        for task in backgroundTasks.values { task.cancel() }
    }

    #if DEBUG && SHIPHOOK_MEDIA
    func loadMediaFixture(project: DeveloperProject, jobs: [DeveloperJob], runningJob: DeveloperJob? = nil) {
        self.project = project
        serverStatus = project.serverStatus
        self.jobs = jobs
        runJobID = runningJob?.id
        runStage = runningJob?.stage
        runPhase = runningJob.map { _ in .building }
        runStatus = runningJob?.stage?.title ?? "Ready"
    }
    #endif

    func connect(api: DeveloperAPI, project: DeveloperProject, jobs: [DeveloperJob], savedProjectID: UUID) {
        if let current = self.api, current.server != api.server || self.project?.id != project.id {
            trackInBackground(current)
        }
        backgroundTasks.removeValue(forKey: api.token)?.cancel()
        backgroundJobs.removeValue(forKey: api.token)
        disconnect()
        self.api = api
        self.project = project
        serverStatus = project.serverStatus
        self.jobs = jobs
        lastProjectRefresh = Date()
        projectRefreshError = nil
        refreshReleaseRequests(for: savedProjectID)
        if runPhase == nil && !hasLaunchedApp {
            runStatus = "Ready"
            runJobID = nil
        }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                self?.refreshReleaseRequests(for: savedProjectID)
                await self?.refreshLiveActivity()
                await self?.refreshProjectIfDue()
            }
        }
    }

    func disconnect() {
        pollingTask?.cancel()
        pollingTask = nil
        latestRefresh = nil
        latestServerStatusRefresh = nil
        api = nil
        project = nil
        releaseRequests = []
        serverStatus = nil
        serverStatusError = nil
        jobs = []
        refreshError = nil
        projectRefreshError = nil
    }

    func refreshReleaseRequests(for id: UUID) {
        let defaults = UserDefaults.standard.data(forKey: SavedDeveloperProject.defaultsKey) ?? Data("[]".utf8)
        let saved = (try? JSONDecoder().decode([SavedDeveloperProject].self, from: defaults)) ?? []
        let allowed = saved.filter { $0.agentAccess == true && $0.agentPermissions?.publishing == true }
        let pending = allowed.isEmpty ? [] : DeveloperReleaseRequest.pending()
        let current = allowed.contains { $0.id == id } ? pending.filter { $0.projectID == id } : []
        if current != releaseRequests { releaseRequests = current }
        for release in pending {
            guard let connection = allowed.first(where: { $0.id == release.projectID }),
                  notifiedReleaseRequests.insert(release.id).inserted else { continue }
            let content = UNMutableNotificationContent()
            content.title = "ShipHook release ready for review"
            content.body = "\(connection.name) · \(release.request.action.rawValue) · \(release.request.commit.prefix(7))"
            let notification = UNNotificationRequest(identifier: release.id.uuidString, content: content, trigger: nil)
            Task { try? await UNUserNotificationCenter.current().add(notification) }
        }
    }

    func isCurrent(_ api: DeveloperAPI) -> Bool {
        self.api?.server == api.server && self.api?.token == api.token
    }

    func record(_ job: DeveloperJob) {
        latestRefresh = nil
        jobs = [job] + jobs.filter { $0.id != job.id }
    }

    func refreshProject() async throws {
        guard let api else { return }
        lastProjectRefresh = Date()
        do {
            let latest = try await api.project()
            if isCurrent(api) {
                if project != latest { project = latest }
                if latest.supportsServerCheck != true { serverStatus = latest.serverStatus }
                projectRefreshError = nil
            }
        } catch {
            if isCurrent(api), !Task.isCancelled { projectRefreshError = error.localizedDescription }
            throw error
        }
    }

    private func refreshProjectIfDue() async {
        let interval: TimeInterval = project?.supportsServerCheck == true ? 15 : 4
        guard !Task.isCancelled, Date().timeIntervalSince(lastProjectRefresh) >= interval else { return }
        try? await refreshProject()
    }

    private func refreshLiveActivity() async {
        async let jobs: Void = refreshJobs()
        async let status: Void = refreshServerStatus()
        _ = await (jobs, status)
    }

    func refreshServerStatus() async {
        guard let api, project?.supportsServerCheck == true, !Task.isCancelled else { return }
        let refresh = UUID()
        latestServerStatusRefresh = refresh
        do {
            let latest = try await api.serverStatus()
            guard !Task.isCancelled, latestServerStatusRefresh == refresh else { return }
            if serverStatus != latest { serverStatus = latest }
            if serverStatusError != nil { serverStatusError = nil }
        } catch {
            if !Task.isCancelled, latestServerStatusRefresh == refresh, serverStatusError != error.localizedDescription {
                serverStatusError = error.localizedDescription
            }
        }
    }

    func refreshJobs() async {
        guard let api, !Task.isCancelled else { return }
        let refresh = UUID()
        latestRefresh = refresh
        do {
            let latest = try await api.jobs()
            guard !Task.isCancelled, latestRefresh == refresh else { return }
            notifyFinishedReleases(previous: jobs, latest: latest, projectName: project?.name)
            if jobs != latest { jobs = latest }
            if refreshError != nil { refreshError = nil }
        } catch {
            if !Task.isCancelled, latestRefresh == refresh, refreshError != error.localizedDescription {
                refreshError = error.localizedDescription
            }
        }
    }

    func runWorkingCopy(_ checkout: DeveloperCheckout) {
        guard runTask == nil, !hasLaunchedApp, let api, let project, project.canRunWorkingCopy == true else { return }
        wantsRunStop = false
        runJobID = nil
        runStage = nil
        setRunPhase(.preparing, message: "Preparing Working Copy")
        runTask = Task { [self] in
            defer {
                runTask = nil
                runPhase = nil
                jobActivity = nil
            }
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try DeveloperGit.workingCopySnapshot(checkout, enabledBranches: project.testBranches, releaseBranch: project.releaseBranch)
                }.value
                try Task.checkCancellation()
                setRunPhase(.uploading, message: "Sending Working Copy")
                var job: DeveloperJob
                do {
                    job = try await api.runWorkingCopy(snapshot)
                } catch {
                    guard let queued = try? await api.jobs().first(where: { $0.id == snapshot.id }) else { throw error }
                    job = queued
                }
                runJobID = job.id
                runStage = job.stage
                record(job)
                setRunPhase(.building, message: job.detail)
                while !job.state.isFinished {
                    try await Task.sleep(for: .seconds(1))
                    if let latest = try await api.jobs().first(where: { $0.id == job.id }) {
                        job = latest
                        runStage = latest.stage
                        if isCurrent(api) { record(latest) }
                        if !wantsRunStop { setRunPhase(.building, message: latest.detail) }
                    } else {
                        throw DeveloperJobError("The build Mac could no longer find this run.")
                    }
                }
                if wantsRunStop || job.state == .cancelled { throw CancellationError() }
                guard job.state == .completed, job.hasDownload else {
                    throw DeveloperJobError(job.detail)
                }
                try Task.checkCancellation()
                setRunPhase(.downloading, message: "Downloading Signed App")
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShipHook-Run-\(job.id.uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                var keepApplication = false
                defer {
                    if !keepApplication { try? FileManager.default.removeItem(at: folder) }
                }
                let zip = folder.appendingPathComponent("app.zip")
                try await api.download(job, to: zip)
                try Task.checkCancellation()
                let app = try await Task.detached(priority: .userInitiated) {
                    try Self.extractRunApplication(zip, to: folder)
                }.value
                try Task.checkCancellation()
                setRunPhase(.launching, message: "Launching \(project.name)")
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.activates = true
                let launched = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
                updateProjectIcon(from: app)
                if launched.isTerminated {
                    runStatus = "Run Finished"
                    return
                }
                keepApplication = true
                runApp = launched
                runStatus = "\(project.name) Running"
                runExitObservation = launched.observe(\.isTerminated, options: [.new]) { [weak self] app, _ in
                    guard app.isTerminated else { return }
                    Task { @MainActor [weak self] in
                        guard self?.runApp === app else { return }
                        self?.runApp = nil
                        self?.runExitObservation = nil
                        self?.runStatus = "Run Finished"
                        try? FileManager.default.removeItem(at: folder)
                    }
                }
            } catch is CancellationError {
                runStatus = "Run Stopped"
            } catch {
                if Task.isCancelled {
                    runStatus = "Run Stopped"
                } else {
                    runStatus = "Run Failed"
                    runError = error.localizedDescription
                }
            }
        }
    }

    private func updateProjectIcon(from app: URL) {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        let size = NSSize(width: 48, height: 48)
        let resized = NSImage(size: size)
        resized.lockFocus()
        icon.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        resized.unlockFocus()
        guard let tiff = resized.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        project?.iconDataURL = "data:image/png;base64," + png.base64EncodedString()
    }

    func stopRun() {
        if let runApp, !runApp.isTerminated {
            if !runApp.terminate() { runError = "The app did not respond to Stop." }
            return
        }
        switch runPhase {
        case .preparing, .downloading:
            runTask?.cancel()
        case .building:
            guard let id = runJobID, let api else { return }
            wantsRunStop = true
            setRunPhase(.stopping, message: "Stopping Run")
            Task {
                do {
                    let job = try await api.stopWorkingCopy(id)
                    if isCurrent(api) { record(job) }
                } catch {
                    if runTask != nil {
                        setRunPhase(.building, message: "Waiting for the Build Mac")
                    }
                    runError = error.localizedDescription
                }
            }
        default:
            break
        }
    }

    private func setRunPhase(_ phase: RunPhase, message: String) {
        runPhase = phase
        runStatus = message
        jobActivity = message
    }

    nonisolated private static func extractRunApplication(_ zip: URL, to folder: URL) throws -> URL {
        let products = folder.appendingPathComponent("Products", isDirectory: true)
        try FileManager.default.createDirectory(at: products, withIntermediateDirectories: false)
        let runner = ProcessCommandRunner()
        _ = try runner.run("/usr/bin/ditto", arguments: ["-x", "-k", zip.path, products.path], currentDirectory: folder.path)
        let apps = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first,
              app.resolvingSymlinksInPath().deletingLastPathComponent() == products.resolvingSymlinksInPath(),
              Bundle(url: app)?.executableURL != nil else {
            throw DeveloperJobError("The server did not return a single launchable Mac app.")
        }
        _ = try runner.run("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", app.path], currentDirectory: folder.path)
        try? FileManager.default.removeItem(at: zip)
        return app
    }

    private func trackInBackground(_ api: DeveloperAPI) {
        guard jobs.contains(where: { !$0.state.isFinished }), backgroundTasks[api.token] == nil else { return }
        let projectName = project?.name
        backgroundJobs[api.token] = jobs.filter { !$0.state.isFinished }
        backgroundTasks[api.token] = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do {
                    try await Task.sleep(for: .seconds(3))
                    let latest = try await api.jobs()
                    try Task.checkCancellation()
                    let unfinished = latest.filter { !$0.state.isFinished }
                    self?.notifyFinishedReleases(previous: self?.backgroundJobs[api.token] ?? [],
                                                  latest: latest, projectName: projectName)
                    if unfinished.isEmpty {
                        self?.backgroundTasks.removeValue(forKey: api.token)
                        self?.backgroundJobs.removeValue(forKey: api.token)
                        self?.updateMenuBarActivity()
                        return
                    }
                    self?.backgroundJobs[api.token] = unfinished
                    self?.updateMenuBarActivity()
                } catch is CancellationError {
                    return
                } catch {
                    // Keep watching jobs when the build Mac reconnects.
                }
            }
        }
    }

    private func notifyFinishedReleases(previous: [DeveloperJob], latest: [DeveloperJob], projectName: String?) {
        let active = Set(previous.filter { !$0.state.isFinished && !$0.request.action.isPrivateBuild }.map(\.id))
        for job in latest where active.contains(job.id) && job.state.isFinished {
            let content = UNMutableNotificationContent()
            content.title = "\(job.request.action.title) · \(job.state.rawValue.capitalized)"
            let summary = job.detail.split(whereSeparator: \.isNewline).first ?? ""
            content.body = [projectName, String(summary.prefix(180))].compactMap { $0 }.joined(separator: " · ")
            let notification = UNNotificationRequest(identifier: "release-result-\(job.id)", content: content, trigger: nil)
            Task { try? await UNUserNotificationCenter.current().add(notification) }
        }
    }

    private func updateMenuBarActivity() {
        let allJobs = jobs + backgroundJobs.values.flatMap { $0 }
        let activity: String?
        if let jobActivity {
            activity = jobActivity
        } else if refreshError != nil && jobs.contains(where: { !$0.state.isFinished }) {
            activity = "Waiting for build status"
        } else if let running = allJobs.first(where: { $0.state == .running }) {
            activity = running.stage?.title ?? running.detail
        } else if allJobs.contains(where: { $0.state == .queued }) {
            activity = "Build queued"
        } else if serverStatus?.isBusy == true {
            activity = serverStatus?.activityTitle
        } else if connectionBusy {
            activity = "Connecting"
        } else if gitBusy {
            activity = gitActivity ?? "Inspecting checkout"
        } else {
            activity = nil
        }
        menuBarStatus.setActivity(activity)
    }
}

struct ArchiveHandoff: Decodable {
    let checkout: String
    let archive: String
    let commit: String
}

@MainActor
final class ArchiveHandoffDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var handoff: ArchiveHandoff?
    @Published var error: String?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL && url.pathExtension == "shiphookarchive" {
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                guard size < 16_384 else { throw DeveloperJobError("The Xcode handoff file is too large.") }
                handoff = try PropertyListDecoder().decode(ArchiveHandoff.self, from: Data(contentsOf: url))
                application.activate(ignoringOtherApps: true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

}

struct SavedDeveloperProject: Codable, Identifiable, Equatable {
    static let defaultsKey = "DeveloperSavedProjects"

    var id: UUID
    var server: String
    var projectID: String
    var name: String
    var checkoutPath: String? = nil
    var slug: String? = nil
    var iconDataURL: String? = nil
    var dismissedXcodeSetup: Bool? = nil
    var agentAccess: Bool? = nil
    var agentPermissions: DeveloperAgentPermissions? = nil
    var xcodeProject: ShipHookXcodeProject? = nil
    var xcodeScheme: String? = nil
    var branch: String? = nil

    var credentialAccount: String { "project:" + id.uuidString }
}

@MainActor
struct DeveloperView: View {
    private struct ProjectGroup: Hashable {
        let server: String
        let project: ShipHookXcodeProject
    }

    private struct ProjectChoice: Identifiable {
        let server: String
        let projectID: String
        let name: String
        let slug: String?
        let scheme: String?
        let branch: String?
        let saved: SavedDeveloperProject?
        let group: ProjectGroup?

        var id: [String] { [server, projectID] }
    }

    private struct ArchiveTarget: Equatable {
        let server: String
        let projectID: String
    }

    private enum WorkspacePane: Equatable {
        case changes
        case history(DeveloperHistoryRef)
        case github
        case build
        case xcode
        case activity
        case serverStatus
    }

    private struct IconRequest: Hashable, Sendable {
        let checkout: URL
        let revision: String
        let projectID: String
        let name: String
        let scheme: String?
        let product: String?
    }

    private struct XcodeHandoffRequest: Hashable, Sendable {
        let checkout: URL
        let revision: UUID
        let scheme: String?
        let product: String?
    }

    private struct OriginCheckRequest: Hashable {
        let checkout: URL
        let branch: String
        let head: String
        let trackingHead: String?
        let feedUpdate: DeveloperFeedUpdate?
        let hasTrackedEdits: Bool
        let credentialRevision: String
    }

    private struct SetupDraft: Sendable {
        let folder: URL
        let owner: String
        let repository: String
        let branch: String
        let schemes: [String]
        let suggestedScheme: String?
    }

    private struct ReleaseDraft: Identifiable {
        let id = UUID()
        let request: DeveloperJobRequest
        let projectSlug: String
        let publishesSparkleFeed: Bool
        let agentRequest: DeveloperReleaseRequest?
        let sourceSubject: String?
    }

    private struct PushReview {
        let plan: DeveloperPushPlan
        let checkout: URL
        let message: String
    }

    private enum GitForm: Identifiable {
        case branch(String?), rename(String), tag(String), stash

        var title: String {
            switch self {
            case .branch: "New Branch"
            case .rename: "Rename Branch"
            case .tag: "Create Tag"
            case .stash: "Stash Working Changes"
            }
        }

        var id: String { title }
    }

    private struct GitConfirmation {
        let title: String
        let message: String
        let button: String
        let action: GitAction
        let expectedHead: String
        let expectedPath: URL
        let destructive: Bool
    }

    private struct OutgoingCommitEdit: Identifiable {
        let id: String
        let path: URL
        var message: String
        var error: String? = nil
    }

    @ObservedObject var handoff: ArchiveHandoffDelegate
    @ObservedObject var session: DeveloperSession
    @ObservedObject var githubAccounts: DeveloperGitHubAccounts
    @AppStorage("DeveloperServerURL") private var legacyAddress = ""
    @AppStorage(SavedDeveloperProject.defaultsKey) private var projectsData = Data()
    @AppStorage("DeveloperSavedServers") private var serversData = Data()
    @AppStorage("DeveloperActiveProject") private var activeProjectID = ""
    @AppStorage("DeveloperCheckoutPath") private var savedCheckout = ""
    @AppStorage(DeveloperPushOptions.versionKey) private var checkPushVersions = true
    @AppStorage(DeveloperPushOptions.monitoringKey) private var warnAboutMonitoredPushes = true
    @AppStorage(DeveloperPushOptions.integrateKey) private var integrateFeedCommits = true
    @AppStorage(DeveloperPushOptions.syncFeedKey) private var syncAppcastUpdates = true
    @AppStorage(DeveloperGitHubCredentials.revisionKey) private var githubCredentialRevision = ""
    @State private var pane: WorkspacePane = .changes
    @State private var showProjectSwitcher = false
    @State private var lastTargetByWorkspace: [ProjectGroup: String] = [:]
    @State private var showToolbarBranches = false
    @State private var compactToolbar = false
    @State private var showForgetProject = false
    @State private var projectSearch = ""
    @FocusState private var projectSearchFocused: Bool
    @State private var showRemoteBranches = false
    @State private var showOtherRemotes = false
    @State private var showTags = false
    @State private var showStashes = false
    @State private var showSubmodules = false
    @State private var commitMessage = ""
    @State private var gitForm: GitForm?
    @State private var gitFormName = ""
    @State private var gitFormMessage = ""
    @State private var gitConfirmation: GitConfirmation?
    @State private var showGuidedSetup = false
    @State private var setupServer: String?
    @State private var setupDraft: SetupDraft?
    @State private var setupScheme = ""
    @State private var setupProgress: String?
    @State private var address = ""
    @State private var token = ""
    @State private var useDeveloperToken = false
    @State private var browserSignIn: DeveloperAPI.BrowserSignIn?
    @State private var browserSignInTask: Task<Void, Never>?
    @State private var checkout: DeveloperCheckout?
    @State private var checkoutRevision = UUID()
    @State private var originCheck: (request: OriginCheckRequest, status: DeveloperBranchSync)?
    @State private var originFailure: (request: OriginCheckRequest, message: String)?
    @State private var originProbe: CommandCancellation?
    @State private var fetchCancellation: CommandCancellation?
    @State private var sourceIcon: (request: IconRequest, dataURL: String)?
    @State private var xcodeHandoffResult: (request: XcodeHandoffRequest, schemes: [DeveloperXcodeHandoff.Scheme])?
    @State private var enablingXcodeHandoff = false
    @State private var githubDetails: DeveloperGitHubDetails?
    @State private var pullRequestRefresh = UUID()
    @State private var archive: URL?
    @State private var archiveTarget: ArchiveTarget?
    @State private var archiveCommit: String?
    @State private var archiveCheckout: URL?
    @State private var uploadProgress: Double?
    @State private var selectedCommit = ""
    @State private var selectedJob: UUID?
    @State private var log = ""
    @State private var editConnection = false
    @State private var enablingRun = false
    @State private var accessProjectID: String?
    @State private var pendingPush: PushReview?
    @State private var outgoingCommitEdit: OutgoingCommitEdit?
    @State private var gitResult: (text: String, failed: Bool)?
    @State private var showBuildChoices = false
    @State private var pendingRelease: ReleaseDraft?
    @State private var releasePreview: DeveloperReleasePreview?
    @State private var resolvingReleaseSource = false
    @State private var releaseSourceError: String?
    @State private var recentReleases: [DeveloperReleaseBuild]?
    @State private var approvingRelease = false
    @State private var releaseApprovalError: String?
    @State private var archiveToConfirm: URL?
    @State private var alert: String?

    private var api: DeveloperAPI? { session.api }
    private var project: DeveloperProject? { session.project }
    private var jobs: [DeveloperJob] { session.jobs }
    private var connectionBusy: Bool { session.connectionBusy }
    private var gitBusy: Bool { session.gitBusy }
    private var jobBusy: Bool { session.jobActivity != nil }
    private var activeJob: DeveloperJob? { jobs.first(where: { $0.id == selectedJob }) }
    private var projectArchive: URL? {
        guard archiveTarget == nil || archiveTarget == activeArchiveTarget else { return nil }
        return archive
    }
    private var activeArchiveTarget: ArchiveTarget? {
        guard let project, let server = api?.server.absoluteString else { return nil }
        return ArchiveTarget(server: server, projectID: project.id)
    }
    private var archiveIsOutOfDate: Bool {
        guard let archiveCommit, let archiveCheckout, let checkout,
              archiveCheckout.standardizedFileURL == checkout.path.standardizedFileURL else { return false }
        return archiveCommit != checkout.head
    }
    private var savedProjects: [SavedDeveloperProject] {
        (try? JSONDecoder().decode([SavedDeveloperProject].self, from: projectsData)) ?? []
    }

    private var savedProject: SavedDeveloperProject? {
        savedProjects.first { $0.id.uuidString == activeProjectID }
    }

    private var knownServers: [String] {
        let saved = (try? JSONDecoder().decode([String].self, from: serversData)) ?? []
        return Array(Set(saved + savedProjects.map(\.server))).sorted()
    }

    private var matchesProject: Bool {
        guard let checkout, let project else { return false }
        return checkout.slug.caseInsensitiveCompare(project.slug) == .orderedSame
    }

    private var originCheckRequest: OriginCheckRequest? {
        guard let checkout, !checkout.branch.isEmpty, matchesProject, !editConnection, !showGuidedSetup else { return nil }
        let update = syncAppcastUpdates ? session.serverStatus?.feedUpdates?.first { $0.branch == checkout.branch && $0.commit != checkout.head } : nil
        return .init(checkout: checkout.path, branch: checkout.branch, head: checkout.head, trackingHead: checkout.trackingHead,
                     feedUpdate: update, hasTrackedEdits: update != nil && checkout.changes.contains { !$0.isUntracked },
                     credentialRevision: githubCredentialRevision)
    }

    private var checkedBranchSync: DeveloperBranchSync? {
        originCheck?.request == originCheckRequest ? originCheck?.status : nil
    }

    private var originError: String? {
        originFailure?.request == originCheckRequest ? originFailure?.message : nil
    }

    private func monitorOrigin() async {
        guard let request = originCheckRequest, let checkout else { return }
        while !Task.isCancelled {
            if gitBusy {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                continue
            }
            if let update = request.feedUpdate {
                if session.runPhase != nil {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    continue
                }
                if await syncAppcastUpdate(update, request: request, checkout: checkout) {
                    if request != originCheckRequest { return }
                    do { try await Task.sleep(for: .seconds(120)) } catch { return }
                    continue
                }
            }

            let cancellation = CommandCancellation()
            originProbe = cancellation
            let result = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) {
                    Result { try DeveloperGit.checkOrigin(checkout, cancellation: cancellation) }
                }.value
            } onCancel: {
                cancellation.cancel()
            }
            if originProbe === cancellation { originProbe = nil }
            guard !Task.isCancelled, request == originCheckRequest else { return }
            switch result {
            case let .success(status):
                originCheck = (request, status)
                originFailure = nil
            case .failure(is CancellationError):
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                continue
            case let .failure(error):
                originCheck = nil
                originFailure = (request, error.localizedDescription)
            }
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
        }
    }

    private func syncAppcastUpdate(_ update: DeveloperFeedUpdate, request: OriginCheckRequest, checkout: DeveloperCheckout) async -> Bool {
        session.gitBusy = true
        session.gitActivity = "Checking appcast updates…"
        defer { session.gitActivity = nil; session.gitBusy = false }
        let result = await Task.detached(priority: .utility) {
            try? DeveloperGit.syncAnnouncedFeedUpdate(update, checkout: checkout)
        }.value
        guard let result, self.checkout?.path == checkout.path, self.checkout?.head == checkout.head,
              self.checkout?.branch == checkout.branch else { return false }
        if result.checkout.head != checkout.head || result.checkout.trackingHead != checkout.trackingHead {
            self.checkout = result.checkout
            checkoutRevision = UUID()
        }
        if result.checkout.head != checkout.head {
            gitResult = ("ShipHook appcast updates synced", false)
        }
        if let status = result.status, let current = originCheckRequest,
           current.feedUpdate == request.feedUpdate {
            originCheck = (current, status)
        }
        return true
    }

    private var xcodeHandoffRequest: XcodeHandoffRequest? {
        guard let checkout, matchesProject else { return nil }
        return .init(checkout: checkout.path, revision: checkoutRevision, scheme: project?.xcodeScheme,
                     product: project?.xcodeProductName ?? project?.name)
    }

    private var xcodeHandoffSchemes: [DeveloperXcodeHandoff.Scheme]? {
        guard xcodeHandoffResult?.request == xcodeHandoffRequest else { return nil }
        return xcodeHandoffResult?.schemes
    }

    private var showXcodeSetupBadge: Bool {
        savedProject?.dismissedXcodeSetup != true &&
            (xcodeHandoffRequest == nil || xcodeHandoffSchemes?.contains(where: \.isConfigured) == false)
    }

    private func dismissXcodeSetupBadge() {
        var projects = savedProjects
        guard let index = projects.firstIndex(where: { $0.id.uuidString == activeProjectID }) else { return }
        projects[index].dismissedXcodeSetup = true
        if let encoded = try? JSONEncoder().encode(projects) { projectsData = encoded }
    }

    private func checkXcodeHandoff() async {
        guard let request = xcodeHandoffRequest else { return }
        let schemes = await Task.detached(priority: .utility) {
            DeveloperXcodeHandoff.schemes(in: request.checkout, preferred: request.scheme, product: request.product)
        }.value
        if !Task.isCancelled, request == xcodeHandoffRequest { xcodeHandoffResult = (request, schemes) }
    }

    private func enableXcodeHandoff(_ scheme: DeveloperXcodeHandoff.Scheme) {
        guard let request = xcodeHandoffRequest, !enablingXcodeHandoff, !gitBusy else { return }
        enablingXcodeHandoff = true
        Task {
            defer { enablingXcodeHandoff = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DeveloperXcodeHandoff.enable(scheme, in: request.checkout)
                }.value
                guard request.checkout == xcodeHandoffRequest?.checkout else { return }
                await checkXcodeHandoff()
                if scheme.isShared { runGit(.refresh) }
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private var iconRequest: IconRequest? {
        guard let checkout, let project, matchesProject else { return nil }
        return IconRequest(checkout: checkout.path, revision: checkout.head, projectID: project.id,
                           name: project.name, scheme: project.xcodeScheme, product: project.xcodeProductName)
    }

    private var currentSourceIcon: String? {
        guard sourceIcon?.request == iconRequest else { return nil }
        return sourceIcon?.dataURL
    }

    private func resolveProjectIcon() async {
        guard let request = iconRequest else { return }
        let resolved = await Task.detached(priority: .utility) {
            DeveloperProjectIcon.dataURL(in: request.checkout, scheme: request.scheme,
                                         product: request.product, projectName: request.name)
        }.value
        guard !Task.isCancelled, let resolved, request == iconRequest else { return }
        sourceIcon = (request, resolved)
        rememberIcon(resolved)
    }

    private func rememberIcon(_ icon: String) {
        guard let index = savedProjects.firstIndex(where: { $0.id.uuidString == activeProjectID }) else { return }
        var projects = savedProjects
        guard projects[index].iconDataURL != icon else { return }
        projects[index].iconDataURL = icon
        if let encoded = try? JSONEncoder().encode(projects) { projectsData = encoded }
    }

    private var workspaceContent: some View {
        Group {
            if editConnection {
                connectionView
            } else if let project, !showGuidedSetup {
                workspace(project)
            } else {
                guidedSetupView
            }
        }
        .toolbar {
            if let project, !showGuidedSetup, !editConnection {
                ToolbarItem(placement: .navigation) {
                    buildToolbar(project)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .primaryAction) {
                    repositoryControls(project).buttonStyle(DeveloperToolbarButtonStyle())
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .background {
            DeveloperTitlebarAccessory(content: DeveloperGitHubAccountButton(accounts: githubAccounts, session: session)
                .padding(.horizontal, 8))
                .frame(width: 0, height: 0)
        }
        .focusedSceneValue(\.developerProduct, productCommands)
        .task(id: iconRequest) { await resolveProjectIcon() }
        .task(id: xcodeHandoffRequest) { await checkXcodeHandoff() }
        #if !(DEBUG && SHIPHOOK_MEDIA)
        .task(id: originCheckRequest) { await monitorOrigin() }
        .task(id: checkout?.path) { await observeCheckoutHead() }
        .task {
            async let system: Void = githubAccounts.refreshSystemProfile()
            await githubAccounts.migrateLegacyToken()
            await system
        }
        #endif
        .onChange(of: project?.iconDataURL) { _, icon in
            if let icon, currentSourceIcon == nil { rememberIcon(icon) }
        }
        .onChange(of: project?.id, initial: true) { _, _ in
            releaseSourceError = nil
            rememberActiveTarget()
        }
        .onChange(of: project?.xcodeProject) { _, _ in
            rememberProjectGroups()
            rememberActiveTarget()
        }
        .onChange(of: project?.xcodeSiblings) { _, _ in rememberProjectGroups() }
        .onChange(of: project?.releaseBranch) { _, _ in rememberProjectGroups() }
        .onChange(of: githubCredentialRevision) { _, _ in checkoutRevision = UUID(); gitResult = nil }
        .onChange(of: session.runError) { _, error in
            if let error {
                alert = error
                session.runError = nil
            }
        }
        .onChange(of: checkout?.path) { _, _ in gitResult = nil }
        .onChange(of: session.showConnections, initial: true) { _, show in
            if show {
                session.showConnections = false
                if project != nil { pane = .serverStatus }
                else { editConnection = true }
            }
        }
    }

    private var workspaceWithProjectDialogs: some View {
        workspaceContent
        .confirmationDialog("Forget this project?", isPresented: $showForgetProject, titleVisibility: .visible) {
            Button("Forget Project", role: .destructive, action: disconnect)
        } message: {
            Text("Removes the saved connection from this Mac.")
        }
        .alert("ShipHook Developer", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") { alert = nil }
        } message: {
            Text(alert ?? "")
        }
        .sheet(item: $pendingRelease) { draft in
            DeveloperReleaseReviewView(title: draft.request.action.title, repository: draft.projectSlug, request: draft.request,
                                       publishesSparkle: draft.publishesSparkleFeed, fromAgent: draft.agentRequest != nil,
                                       sourceSubject: draft.sourceSubject, preview: releasePreview, approving: approvingRelease, error: releaseApprovalError,
                                       close: { pendingRelease = nil }, decline: { declineRelease(draft) }, approve: { approveRelease(draft) })
                .task(id: draft.id) {
                    let preview = await inspectRelease(draft.request)
                    if !Task.isCancelled, pendingRelease?.id == draft.id { releasePreview = preview }
                }
        }
        .confirmationDialog("Send an older archive?", isPresented: Binding(get: { archiveToConfirm != nil }, set: { if !$0 { archiveToConfirm = nil } }),
                            titleVisibility: .visible, presenting: archiveToConfirm) { url in
            Button("Send Older Archive for Testing") { if projectArchive == url { importArchive(url) } }
        } message: { _ in
            Text("The archive’s source commit differs from the current checkout. ShipHook will sign and notarize the app from the archive.")
        }
    }

    private var workspaceWithDialogs: some View {
        workspaceWithProjectDialogs
        .confirmationDialog("Push to GitHub?", isPresented: Binding(get: { pendingPush != nil }, set: { if !$0 { pendingPush = nil } }),
                            titleVisibility: .visible, presenting: pendingPush) { review in
            Button("Push to GitHub") {
                guard checkout?.path == review.checkout, checkout?.head == review.plan.head else {
                    alert = "The checkout changed. Review the push again."
                    return
                }
                runGit(.push(review.plan))
            }
            Button("Inspect Waiting Commits") { pane = .history(.outgoing) }
        } message: { review in
            Text(review.message)
        }
        .sheet(item: $gitForm) { form in gitFormSheet(form) }
        .sheet(isPresented: Binding(get: { outgoingCommitEdit != nil }, set: { if !$0 { outgoingCommitEdit = nil } })) {
            if let edit = outgoingCommitEdit { editOutgoingCommitSheet(edit) }
        }
        .confirmationDialog(gitConfirmation?.title ?? "Confirm Git Action",
                            isPresented: Binding(get: { gitConfirmation != nil }, set: { if !$0 { gitConfirmation = nil } }),
                            titleVisibility: .visible, presenting: gitConfirmation) { confirmation in
            Button(confirmation.button, role: confirmation.destructive ? .destructive : nil) {
                guard checkout?.head == confirmation.expectedHead, checkout?.path == confirmation.expectedPath else {
                    alert = "The checkout changed. Review the action again."
                    return
                }
                runGit(confirmation.action)
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }

    var body: some View {
        workspaceWithDialogs
        #if DEBUG && SHIPHOOK_MEDIA
        .task { await captureWebsiteMedia() }
        #else
        .task {
            address = savedProject?.server ?? (legacyAddress.isEmpty ? "http://localhost:8787" : legacyAddress)
            if api == nil {
                if let savedProject {
                    await openSavedProject(savedProject)
                } else if !legacyAddress.isEmpty, let stored = DeveloperCredentials.load(server: legacyAddress) {
                    await connect(using: stored)
                }
            }
            if selectedJob == nil { selectedJob = jobs.first?.id }
            if project != nil, checkout == nil, savedProject?.checkoutPath == nil, !savedCheckout.isEmpty {
                await loadCheckout(URL(fileURLWithPath: savedCheckout, isDirectory: true), reportMismatch: false)
            }
        }
        .task(id: project?.id) {
            while !Task.isCancelled && project != nil {
                try? await Task.sleep(for: session.pollingInterval)
                guard !Task.isCancelled else { return }
                await refreshLog()
            }
        }
        .task(id: selectedJob) { await refreshLog() }
        .onReceive(handoff.$handoff.compactMap { $0 }) { value in
            let file = URL(fileURLWithPath: value.archive)
            guard file.pathExtension == "xcarchive" else { alert = "The handoff does not point to an Xcode archive."; return }
            archive = file
            archiveCommit = value.commit
            let source = URL(fileURLWithPath: value.checkout, isDirectory: true).standardizedFileURL
            archiveCheckout = source
            let target = targetForArchive(file, from: source)
            archiveTarget = target.map { ArchiveTarget(server: $0.server, projectID: $0.projectID) } ?? activeArchiveTarget
            if let target, archiveTarget != activeArchiveTarget {
                alert = "The archive is ready for \(target.name). Switch to that target to send it."
            } else {
                pane = .xcode
                if checkout?.path.standardizedFileURL == source {
                    Task { await loadCheckout(source, preferredCommit: value.commit) }
                }
            }
        }
        .onReceive(handoff.$error.compactMap { $0 }) { alert = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if project != nil, !showGuidedSetup, !editConnection { runGit(.refresh) }
        }
        .onDisappear(perform: cancelBrowserSignIn)
        #endif
    }

    #if DEBUG && SHIPHOOK_MEDIA
    private func captureWebsiteMedia() async {
        await MediaCapture.finish {
            let folder = MediaCapture.output.appendingPathComponent("tidal-notes", isDirectory: true)
            let fixture = try await Task.detached { try DeveloperGit.inspect(folder) }.value
            guard let previous = fixture.commits.dropFirst().first?.id else {
                throw DeveloperJobError("The demo checkout is missing its release history.")
            }
            let base = fixture.head
            setupServer = "https://shiphook.example.com"
            setupScheme = "Tidal Notes"
            setupDraft = SetupDraft(folder: folder, owner: "northstar-labs", repository: "tidal-notes",
                                    branch: "main", schemes: [setupScheme], suggestedScheme: setupScheme)
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-setup")

            let project = DeveloperProject(id: "tidal-notes", name: "Tidal Notes", owner: "northstar-labs",
                repository: "tidal-notes", releaseBranch: "main", testBranches: ["main", "develop"],
                canPublish: true, canImportArchive: true, releaseTagPrefix: "v", publishesSparkleFeed: true,
                supportsPreviewBuilds: true, canRunWorkingCopy: true, xcodeScheme: "Tidal Notes",
                xcodeProductName: "Tidal Notes", supportsServerCheck: true)
            checkout = fixture
            let release = DeveloperJob(id: UUID(), request: .init(repositoryID: project.id, branch: "main", commit: previous, action: .stable),
                createdAt: Date().addingTimeInterval(-86_400), state: .completed, detail: "Published to Stable", version: "2.4.0")
            session.loadMediaFixture(project: project, jobs: [release])
            pane = .changes
            commitMessage = "Add keyboard shortcuts to Quick Capture"
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer")

            pane = .history(.head)
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-history")

            if MediaCapture.recordsFilm {
                pane = .changes
                try await MediaCapture.settle()
                try await MediaCapture.record("developer-edit") {
                    try await Task.sleep(for: .seconds(1.9))
                    pane = .history(.head)
                    try await Task.sleep(for: .seconds(2))
                    pane = .changes
                    try await Task.sleep(for: .seconds(2))
                }
            }

            pane = .xcode
            await checkXcodeHandoff()
            guard xcodeHandoffSchemes?.contains(where: { !$0.isConfigured }) == true else {
                throw DeveloperJobError("The demo checkout is missing its Xcode Archive scheme.")
            }
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-xcode")
            if MediaCapture.recordsFilm {
                pane = .changes
                try await MediaCapture.settle()
                try await MediaCapture.record("developer-archive") {
                    try await Task.sleep(for: .seconds(1.15))
                    pane = .xcode
                    try await Task.sleep(for: .seconds(4.4))
                }
            }

            var run = DeveloperJob(id: UUID(), request: .init(repositoryID: project.id, branch: "main", commit: base, action: .workingCopy),
                createdAt: Date(), state: .running, detail: "Archiving Tidal Notes with Xcode", version: nil, stage: .archiving)
            @MainActor func beginDemoRun() {
                selectedJob = run.id
                pane = .activity
                log = "[git] Checked out main at \(base.prefix(7))\n[git] Applied the current working copy in an isolated checkout\n[archive] Archiving Tidal Notes with Xcode"
                session.loadMediaFixture(project: project, jobs: [run, release], runningJob: run)
            }
            @MainActor func finishDemoRun() {
                run.state = .completed
                run.detail = "Signed and notarized ZIP ready"
                run.version = "2.4.1"
                run.hasDownload = true
                run.stage = nil
                log = """
                [git] Checked out main at \(base.prefix(7))
                [git] Applied the current working copy in an isolated checkout
                [archive] Archived Tidal Notes with Xcode
                [sign] Signed with Developer ID
                [notary] Accepted · stapled ticket
                [export] Private ZIP ready to download and launch
                """
                session.loadMediaFixture(project: project, jobs: [run, release])
            }
            if MediaCapture.recordsFilm {
                pane = .changes
                try await MediaCapture.settle()
                try await MediaCapture.record("developer-run") {
                    try await Task.sleep(for: .seconds(1.4))
                    beginDemoRun()
                    try await Task.sleep(for: .seconds(2.1))
                    run.stage = .notarizing
                    run.detail = "Waiting for Apple notarization"
                    log += "\n[sign] Signed with Developer ID\n[notary] Submitted to Apple"
                    session.loadMediaFixture(project: project, jobs: [run, release], runningJob: run)
                    try await Task.sleep(for: .seconds(2.1))
                    finishDemoRun()
                    try await Task.sleep(for: .seconds(4.7))
                }
            } else {
                beginDemoRun()
                finishDemoRun()
            }
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-result")

            var failed = DeveloperJob(id: UUID(), request: .init(repositoryID: project.id, branch: "main", commit: base, action: .test),
                createdAt: Date(), state: .failed, detail: "Xcode archive failed", version: nil)
            failed.stage = .archiving
            selectedJob = failed.id
            log = "[git] Checked out main at \(base.prefix(7))\n[archive] Archiving Tidal Notes with Xcode\n[xcodebuild] error: Could not resolve package dependencies\n[archive] xcodebuild exited with status 65"
            session.loadMediaFixture(project: project, jobs: [failed, run, release])
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-failed")

            checkout = try await Task.detached {
                try DeveloperGit.switchBranch("main", trackingRemote: false, at: fixture)
                return try DeveloperGit.inspect(folder)
            }.value
            selectedCommit = base
            pane = .build
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-build")
            prepareRelease(.beta)
            try await MediaCapture.settle()
            for _ in 0..<120 where releasePreview == nil {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard releasePreview != nil else { throw DeveloperJobError("The demo release preview did not finish loading.") }
            try MediaCapture.screenshot("developer-release")
        }
    }
    #endif

    private var guidedSetupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label("Set Up a Project", systemImage: "shippingbox")
                    .font(.largeTitle.bold())
                if let setupServer {
                    HStack {
                        Label(setupServer, systemImage: "server.rack")
                            .lineLimit(1)
                            .help(setupServer)
                        Spacer()
                        Button("Change Server") { self.setupServer = nil }
                            .disabled(connectionBusy)
                    }
                    .glassSection()

                    VStack(alignment: .leading, spacing: 12) {
                        Label("GitHub Checkout", systemImage: "folder").font(.headline)
                        if let draft = setupDraft {
                            LabeledContent("Repository", value: "\(draft.owner)/\(draft.repository)")
                            LabeledContent("Release branch", value: draft.branch)
                            Picker("Xcode scheme", selection: $setupScheme) {
                                ForEach(draft.schemes, id: \.self) { scheme in
                                    Text(scheme).tag(scheme)
                                }
                            }
                            Button("Choose Another Folder…", action: chooseSetupCheckout)
                                .disabled(connectionBusy || gitBusy)
                            Text("ShipHook clones the pushed branch on the build Mac and uses the selected scheme for private tests and manual releases.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Choose the GitHub checkout you use in Xcode.")
                                .foregroundStyle(.secondary)
                            Button("Choose Checkout…", systemImage: "folder", action: chooseSetupCheckout)
                                .buttonStyle(GlassActionButtonStyle())
                                .disabled(gitBusy || connectionBusy)
                        }
                        if gitBusy { ProgressView("Inspecting checkout…").controlSize(.small) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSection()

                    if let signIn = browserSignIn {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(setupProgress ?? "Approve this project in your browser and match this code.")
                                .foregroundStyle(.secondary)
                            Text(signIn.challenge.verificationCode).font(.title.monospaced().bold())
                                .textSelection(.enabled)
                            Button("Open Approval Page") { NSWorkspace.shared.open(signIn.url) }
                                .buttonStyle(.link)
                        }
                        .glassSection()
                    }
                    HStack {
                        Button("Add Project", systemImage: "plus") {
                            guard let draft = setupDraft else { return }
                            beginBrowserSignIn(
                                setup: DeveloperProjectSetup(owner: draft.owner, repository: draft.repository, branch: draft.branch, scheme: setupScheme),
                                checkoutURL: draft.folder
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(setupDraft == nil || setupScheme.isEmpty || connectionBusy || gitBusy)
                        if connectionBusy { ProgressView().controlSize(.small) }
                        Spacer()
                        if browserSignInTask != nil {
                            Button("Cancel", action: cancelBrowserSignIn)
                                .disabled(setupProgress != nil)
                        } else if project != nil {
                            Button("Back to Project") { showGuidedSetup = false }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Build Server", systemImage: "server.rack").font(.headline)
                        if !knownServers.isEmpty {
                            Menu("Saved Servers") {
                                ForEach(knownServers, id: \.self) { server in
                                    Button(server) {
                                        address = server
                                        verifySetupServer()
                                    }
                                }
                            }
                            .disabled(connectionBusy)
                        }
                        TextField("Server URL", text: $address, prompt: Text("http://localhost:8787"))
                            .disabled(connectionBusy)
                        Text("Use the Web Dashboard address from the Mac that will build your app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Add Server", systemImage: "plus", action: verifySetupServer)
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                                .disabled(connectionBusy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if connectionBusy { ProgressView().controlSize(.small) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSection()
                }

                if !connectionBusy {
                    HStack {
                        Button("Connect an Existing Project…") { editConnection = true }
                            .buttonStyle(.link)
                        Spacer()
                        if project == nil && !savedProjects.isEmpty {
                            Menu("Saved Projects") { savedProjectButtons }
                        } else if setupServer == nil && project != nil {
                            Button("Back to Project") { showGuidedSetup = false }
                        }
                    }
                }
            }
            .frame(maxWidth: 600)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
    }

    private func verifySetupServer() {
        guard !connectionBusy else { return }
        session.connectionBusy = true
        let candidate = address
        Task {
            defer { session.connectionBusy = false }
            do {
                let server = try await DeveloperAPI.verifyServer(address: candidate).absoluteString
                let remembered = Array(Set(knownServers + [server])).sorted()
                serversData = try JSONEncoder().encode(remembered)
                address = server
                setupServer = server
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func chooseSetupCheckout() {
        let panel = NSOpenPanel()
        panel.title = "Choose Your GitHub Checkout"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if let checkout { panel.directoryURL = checkout.path }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        session.gitBusy = true
        Task {
            defer { session.gitBusy = false }
            do {
                let draft = try await Task.detached(priority: .userInitiated) {
                    let root = try DeveloperGit.checkoutRoot(folder)
                    let inspection = try ProjectInspector().inspect(localCheckoutPath: root.path)
                    guard let owner = inspection.owner, let repository = inspection.repo,
                          let branch = inspection.branch, branch != "HEAD", !branch.isEmpty else {
                        throw DeveloperJobError("Open a checkout with a GitHub origin and switch to the branch ShipHook should build.")
                    }
                    guard !inspection.schemes.isEmpty else {
                        throw DeveloperJobError("Share an application scheme in Xcode and choose the checkout again.")
                    }
                    return SetupDraft(folder: root, owner: owner, repository: repository, branch: branch,
                                      schemes: inspection.schemes, suggestedScheme: inspection.suggestedScheme)
                }.value
                setupDraft = draft
                setupScheme = draft.suggestedScheme ?? draft.schemes.first ?? ""
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private var connectionView: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image("DeveloperMenuBarLight")
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 38, height: 38)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(enablingRun ? "Enable Run" : accessProjectID != nil ? "Request Project Access" : "Connect to ShipHook")
                .font(.largeTitle.bold())
            Text(enablingRun
                 ? "Choose this project in your browser and enable “Allow running uncommitted source on the build Mac.”"
                 : accessProjectID != nil
                   ? "Sign in and select the permissions you need for this project."
                 : useDeveloperToken
                   ? "Enter a developer token from Account & Security in the ShipHook dashboard."
                   : "Enter your ShipHook server URL and sign in with your web dashboard account.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                TextField("Server URL", text: $address, prompt: Text("http://localhost:8787"))
                Text("Use localhost for this Mac, or enter the address shown in ShipHook’s Web Dashboard settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if useDeveloperToken {
                    SecureField("Developer token", text: $token)
                }
            }
            .disabled(connectionBusy)
            if let browserSignIn {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Continue in your browser and match this code.")
                        .foregroundStyle(.secondary)
                    Text(browserSignIn.challenge.verificationCode)
                        .font(.title2.monospaced().bold())
                        .textSelection(.enabled)
                    Button("Open Browser Again") { NSWorkspace.shared.open(browserSignIn.url) }
                        .buttonStyle(.link)
                }
            }
            HStack {
                Button(useDeveloperToken ? "Connect" : "Sign In with Browser") {
                    if useDeveloperToken {
                        Task { await connect(using: token) }
                    } else {
                        beginBrowserSignIn(preferredProjectID: accessProjectID)
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(connectionBusy || address.isEmpty || (useDeveloperToken && token.isEmpty))
                if connectionBusy { ProgressView().controlSize(.small) }
                Spacer()
                if browserSignInTask != nil {
                    Button("Cancel", role: .cancel, action: cancelBrowserSignIn)
                } else {
                    Button("Back", role: .cancel) { editConnection = false; enablingRun = false; accessProjectID = nil }
                        .disabled(connectionBusy)
                }
            }
            if !connectionBusy {
                if project == nil && !savedProjects.isEmpty {
                    Menu("Saved Projects") { savedProjectButtons }
                }
                Button(useDeveloperToken ? "Use browser sign-in" : "Use a developer token") {
                    useDeveloperToken.toggle()
                }
                .buttonStyle(.link)
            }
        }
        .frame(width: 430)
        .glassSection()
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func buildToolbar(_ project: DeveloperProject) -> some View {
        HStack(spacing: 2) {
            runControls(project)
            runStatusView(project).padding(.leading, 6)
        }
        .frame(height: DeveloperToolbarButtonStyle.height)
        .buttonStyle(DeveloperToolbarButtonStyle())
    }

    @ViewBuilder
    private func runControls(_ project: DeveloperProject) -> some View {
        Button {
            showBuildChoices.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "play.fill").font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .frame(width: DeveloperToolbarButtonStyle.width + 8, height: DeveloperToolbarButtonStyle.height)
        }
        .help("Choose a build or check the server. Run Working Copy sends uncommitted changes to the build Mac.")
        .accessibilityLabel("Build Actions")
        .popover(isPresented: $showBuildChoices, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Build Actions").font(.headline).padding(.bottom, 3)
                buildChoice("Check Server", icon: "magnifyingglass", explanation: serverCheckExplanation,
                            enabled: canCheckServer(project)) { checkServer() }
                buildChoice(project.canRunWorkingCopy == false ? "Enable Run Working Copy…" : DeveloperJobAction.workingCopy.title,
                            icon: "play.fill", explanation: DeveloperJobAction.workingCopy.explanation,
                            enabled: canRunWorkingCopy(project)) { runWorkingCopy(project) }
                if project.supportsPreviewBuilds == true { privateBuildChoice(.preview, icon: "hammer") }
                privateBuildChoice(.test, icon: "checkmark.seal")
                if matchesProject, !selectedCommit.isEmpty {
                    Button {
                        showBuildChoices = false
                        pane = .build
                    } label: {
                        Label("Preview and test source: \(selectedCommit.prefix(7))", systemImage: "arrow.triangle.branch")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .help("Choose a different commit in Build & Release")
                }
                if project.canPublish {
                    Divider()
                    Button("Publish a Release…", systemImage: "shippingbox") {
                        showBuildChoices = false
                        pane = .build
                    }
                }
                if project.supportsServerCheck != true {
                    Text("Update ShipHook on the build Mac to enable Check Server.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .padding(12)
            .frame(width: 335, alignment: .leading)
        }

        toolbarButton("Stop Run", icon: "stop.fill") { session.stopRun() }
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop Run (⌘.)")
            .disabled(!session.canStopRun)
    }

    private var serverCheckExplanation: String { "Ask the build Mac to check the configured branch on GitHub." }

    private func canCheckServer(_ project: DeveloperProject) -> Bool {
        project.supportsServerCheck == true && !connectionBusy && !jobBusy && session.serverStatus?.isBusy != true
            && !jobs.contains { !$0.state.isFinished }
    }

    private func canRunWorkingCopy(_ project: DeveloperProject) -> Bool {
        guard project.canRunWorkingCopy != nil, !gitBusy, !jobBusy, !connectionBusy,
              session.runPhase == nil, !session.hasLaunchedApp else { return false }
        return project.canRunWorkingCopy == false || (matchesProject && project.setupNotice == nil
            && checkout?.changes.contains(where: \.isConflicted) == false && checkout?.operation == nil)
    }

    private var productCommands: DeveloperProductCommands.Value? {
        guard let project, !editConnection, !showGuidedSetup else { return nil }
        var actions: DeveloperProductCommands.Value = [:]
        if canRunWorkingCopy(project) { actions[.run] = { runWorkingCopy(project) } }
        if canCheckServer(project) { actions[.check] = checkServer }
        if let request = makeRequest(.preview) { actions[.preview] = { enqueue(request) } }
        if let request = makeRequest(.test) { actions[.test] = { enqueue(request) } }
        if releaseBlocker(project) == nil { actions[.beta] = { prepareRelease(.beta) } }
        if releaseBlocker(project) == nil { actions[.stable] = { prepareRelease(.stable) } }
        actions[.refresh] = { Task { await session.refreshServerStatus(); try? await session.refreshProject() } }
        return actions
    }

    private func runWorkingCopy(_ project: DeveloperProject) {
        guard canRunWorkingCopy(project) else { return }
        if project.canRunWorkingCopy == false {
            address = api?.server.absoluteString ?? address
            useDeveloperToken = false
            enablingRun = true
            editConnection = true
            beginBrowserSignIn()
        } else if let checkout {
            session.runWorkingCopy(checkout)
        }
    }

    private func checkServer() {
        guard let project, let api, canCheckServer(project) else { return }
        session.jobActivity = "Requesting server check"
        Task {
            defer { session.jobActivity = nil }
            do {
                try await api.checkServer()
                await session.refreshServerStatus()
            } catch {
                if session.isCurrent(api) { alert = error.localizedDescription }
            }
        }
    }

    private func privateBuildChoice(_ action: DeveloperJobAction, icon: String) -> some View {
        buildChoice(action.title, icon: icon, explanation: action.explanation, enabled: canSubmit(action)) {
            if let request = makeRequest(action) { enqueue(request) }
        }
    }

    private func buildChoice(_ title: String, icon: String, explanation: String, enabled: Bool,
                             perform: @escaping () -> Void) -> some View {
        Button {
            showBuildChoices = false
            perform()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(explanation).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(6).contentShape(Rectangle())
        }
        .disabled(!enabled)
    }

    private func toolbarButton(_ title: String, icon: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolbarIcon(icon)
                .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
                .accessibilityLabel(title)
        }
        .help(title)
    }

    private func toolbarIcon(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 13, weight: .medium))
            .frame(width: DeveloperToolbarButtonStyle.width, height: DeveloperToolbarButtonStyle.height)
    }

    @ViewBuilder
    private func runStatusView(_ project: DeveloperProject) -> some View {
        let subtitle = runSubtitle(project)
        Button {
            if let id = toolbarStatusJobID {
                selectedJob = id
                log = ""
                pane = .activity
            } else {
                pane = .serverStatus
            }
        } label: {
            runStatusLabel(project: project, subtitle: subtitle)
        }
        .help(session.serverStatus?.summary.map { "\(subtitle) · \($0)" } ?? subtitle)
        .accessibilityHint("Open build activity or server status")
    }

    private var toolbarJob: DeveloperJob? {
        jobs.first { $0.state == .running } ?? jobs.first { $0.state == .queued }
    }

    private var toolbarStatusJobID: UUID? {
        if session.runPhase != nil || session.hasLaunchedApp { return session.runJobID }
        if let job = toolbarJob { return job.id }
        if toolbarServerActivity != nil || session.serverStatusError != nil { return nil }
        return jobs.first?.id
    }

    private var toolbarServerActivity: String? {
        guard let status = session.serverStatus else { return nil }
        let lastUpdate = max(status.lastCheck ?? .distantPast, status.lastBuild ?? .distantPast)
        return status.isBusy || lastUpdate >= (jobs.first?.createdAt ?? .distantPast) ? status.activityTitle : nil
    }

    private func runStatusLabel(project: DeveloperProject, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(project.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            HStack(spacing: 4) {
                if session.runPhase == .stopping || session.jobActivity != nil || toolbarJob != nil
                    || (session.serverStatus?.isBusy == true && session.serverStatusError == nil) {
                    ProgressView().controlSize(.mini).scaleEffect(0.65).frame(width: 10, height: 10)
                }
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let progress = session.runProgress {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    .progressViewStyle(DeveloperToolbarProgressStyle())
                    .accessibilityLabel("Run progress")
                    .accessibilityValue("\(progress.completed) of \(progress.total) steps complete")
            } else {
                Color.clear.frame(height: 2).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 5)
        .frame(width: compactToolbar ? 119 : 144, height: DeveloperToolbarButtonStyle.height, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func runSubtitle(_ project: DeveloperProject) -> String {
        if session.runPhase != nil || session.hasLaunchedApp { return session.runStatus }
        if let activity = session.jobActivity { return activity }
        if let job = toolbarJob { return job.stage?.title ?? (job.state == .queued ? "Build Queued" : "Building on Server") }
        if session.serverStatusError != nil { return "Server Status Unavailable" }
        if let activity = toolbarServerActivity { return activity }
        if let job = jobs.first { return "\(job.request.action.title) · \(job.state.rawValue.capitalized)" }
        if let status = session.serverStatus { return status.mode.title }
        if project.canRunWorkingCopy == nil { return "Update the build Mac" }
        return "Ready"
    }

    private func workspace(_ project: DeveloperProject) -> some View {
        NavigationSplitView {
            workspaceSidebar(project)
                .navigationSplitViewColumnWidth(min: 210, ideal: 248, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if gitBusy || gitResult != nil || originError != nil || (checkout.map(pendingPushCount) ?? 0) > 0 {
                    gitActivityBar
                    Divider()
                }
                if let operation = checkout?.operation {
                    gitOperationBar(operation)
                    Divider()
                } else if let checkout, checkout.changes.contains(where: \.isConflicted) {
                    conflictBar(checkout)
                    Divider()
                }
                workspaceDetail(project)
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(DeveloperToolbarClearance())
                .background(Color(nsColor: .windowBackgroundColor))
                .onGeometryChange(for: Bool.self) { $0.size.width < 550 } action: { compactToolbar = $0 }
        }
    }

    private func workspaceSidebar(_ project: DeveloperProject) -> some View {
        let targets = currentWorkspaceTargets
        return VStack(alignment: .leading, spacing: 0) {
            projectSwitcher(project, workspaceName: targets.count > 1 ? project.xcodeProject?.name : nil)
                .padding(.horizontal, 12)
                .padding(.bottom, targets.count > 1 ? 5 : 10)
            if targets.count > 1 {
                workspaceTargetPicker(project, targets: targets)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            serverBadge
                .padding(.horizontal, 17)
                .padding(.bottom, 10)
            Divider().padding(.horizontal, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    sidebarHeading("Repository")
                    sidebarRow("Working Copy", icon: "tray", target: .changes, count: checkout?.changes.count)
                    sidebarRow("History", icon: "clock.arrow.circlepath", target: .history(.head))
                    sidebarRow("Pull Requests", icon: "arrow.triangle.pull", target: .github)

                    if let checkout, !checkout.localBranches.isEmpty || !checkout.remoteBranches.isEmpty {
                        HStack {
                            sidebarHeading("Branches")
                            Spacer()
                            Button {
                                showGitForm(.branch(nil))
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .help("New Branch")
                            .accessibilityLabel("New Branch")
                            .disabled(gitBusy)
                            .padding(.trailing, 10)
                        }
                        ForEach(checkout.localBranches, id: \.self) { name in
                            branchRow(name, remote: false, checkout: checkout)
                        }
                        if !checkout.remoteBranches.isEmpty {
                            DisclosureGroup("origin", isExpanded: $showRemoteBranches) {
                                ForEach(checkout.remoteBranches, id: \.self) { name in
                                    branchRow(name, remote: true, checkout: checkout)
                                }
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        }
                    }
                    if let checkout { gitReferenceGroups(checkout) }

                    sidebarHeading("ShipHook")
                    sidebarRow("Server Status", icon: "server.rack", target: .serverStatus)
                    sidebarRow("Build & Release", icon: "shippingbox", target: .build, count: session.releaseRequests.count)
                    sidebarRow("Build Activity", icon: "list.bullet.rectangle", target: .activity,
                               count: jobs.filter { !$0.state.isFinished }.count)
                    sidebarRow("Xcode Archives", icon: "archivebox", target: .xcode,
                               count: projectArchive == nil ? nil : 1, setupBadge: showXcodeSetupBadge)
                        .contextMenu {
                            if showXcodeSetupBadge { Button("Dismiss Setup Badge", action: dismissXcodeSetupBadge) }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            Divider().padding(.horizontal, 12)
            Button("Open Checkout…", systemImage: "folder", action: chooseCheckout)
                .buttonStyle(.borderless)
                .disabled(gitBusy || connectionBusy)
                .padding(14)
        }
        .padding(.top, 4)
        .modifier(DeveloperToolbarClearance())
        .background(.thinMaterial)
    }

    private var serverBadge: some View {
        let status = session.serverStatus
        let mode = status?.mode
        let offline = session.serverStatusError != nil || session.projectRefreshError != nil
        let busy = status?.isBusy == true
        return Button {
            pane = .serverStatus
        } label: {
            HStack(spacing: 5) {
                if busy && !offline {
                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 9, height: 9)
                } else {
                    Circle()
                        .fill(offline || status?.activity == "failed" ? Color.orange : mode == .monitoring ? .green : mode == .paused ? .orange : .secondary)
                        .frame(width: 7, height: 7)
                }
                Text(offline ? "Server Status Unavailable" : (busy ? status?.activityTitle : nil) ?? "Managed · " + (mode?.title ?? "Connected"))
                    .lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Open the project’s status on the build Mac")
    }

    @ViewBuilder
    private func serverStatusView(_ project: DeveloperProject) -> some View {
        workspaceSection("Server Activity", icon: "waveform.path") {
            if let error = session.serverStatusError ?? session.projectRefreshError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange).textSelection(.enabled)
            }
            if let status = session.serverStatus {
                HStack(spacing: 7) {
                    Label(status.mode.title, systemImage: "dot.radiowaves.left.and.right")
                    if let activity = status.activityTitle {
                        Text("·").foregroundStyle(.secondary)
                        Text(activity).fontWeight(.medium)
                    }
                }
                if let summary = status.summary { Text(summary).foregroundStyle(.secondary).textSelection(.enabled) }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    if let lastCheck = status.lastCheck {
                        serverStatusRow("Last check") { Text(lastCheck, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let lastBuild = status.lastBuild {
                        serverStatusRow("Last release") { Text(lastBuild, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let sha = status.lastBuiltCommit {
                        serverStatusRow("Built commit") { Text(String(sha.prefix(7))).monospaced() }
                    }
                }
            } else {
                Text("Update ShipHook on the build Mac to see monitoring and build status.").foregroundStyle(.secondary)
            }
        }

        workspaceSection("Connection", icon: "server.rack") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                if let url = api?.server {
                    serverStatusRow("Server") { Link(url.absoluteString, destination: url).lineLimit(1) }
                }
                if let account = project.signedInAs {
                    serverStatusRow("Signed in as") { Text(account) }
                }
                serverStatusRow("Release branch") { Text("origin/" + project.releaseBranch).monospaced() }
                if let scheme = project.xcodeScheme, !scheme.isEmpty {
                    serverStatusRow("Xcode scheme") { Text(scheme) }
                }
                serverStatusRow("Local checkout") {
                    if let checkout, matchesProject {
                        Text(checkout.path.lastPathComponent).lineLimit(1).help(checkout.path.path)
                    } else {
                        Button("Link Checkout…", action: chooseCheckout).disabled(gitBusy || connectionBusy)
                    }
                }
            }
            connectionPermissions(project)
        }

        if let savedProject {
            workspaceSection("Agent Access", icon: "terminal") { agentAccessControls(savedProject) }
        }
    }

    private func connectionPermissions(_ project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(project.canPublish ? "Can publish releases" : "Private builds only") · \(project.canImportArchive ? "Archive uploads allowed" : "Archive uploads unavailable")")
            Text(project.canRunWorkingCopy == true ? "Working-copy builds allowed" : "Working-copy builds unavailable")
            Button("Request Access…") { requestAccess(for: project) }
                .disabled(connectionBusy || gitBusy || jobBusy)
        }
    }

    private func requestAccess(for project: DeveloperProject) {
        address = api?.server.absoluteString ?? address
        useDeveloperToken = false
        enablingRun = false
        accessProjectID = project.id
        editConnection = true
    }

    private func agentAccessControls(_ saved: SavedDeveloperProject) -> some View {
        let enabled = saved.agentAccess == true
        return VStack(alignment: .leading, spacing: 10) {
            Toggle("Allow local agent access", isOn: Binding(
                get: { savedProject?.id == saved.id && savedProject?.agentAccess == true },
                set: { enabled in
                    updateAgentSettings(saved.id) { project in
                        project.agentAccess = enabled
                        if !enabled { project.agentPermissions = nil }
                    }
                }
            ))
            Text("Allows tools running as you to read project and build status, request checks and private builds, and download build ZIPs.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("Optional Permissions").font(.subheadline.weight(.semibold))
                Toggle("Git changes, pulls, and pushes", isOn: agentPermission(\.gitWrites, for: saved))
                Toggle("Working-copy builds and archive uploads", isOn: agentPermission(\.localBuilds, for: saved))
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Prepare release requests", isOn: agentPermission(\.publishing, for: saved))
                    Text("Review and approve each release in ShipHook Developer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!enabled)
            if !enabled {
                Text("Enable local agent access to grant any of these three permissions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Agent Commands") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Use status and check for the server, release-source and publish for releases, and jobs, watch, and log for build progress.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let command = agentCommand("--cli --help") {
                        Text(command).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    Button("Copy CLI Help Command", systemImage: "doc.on.doc") { copyAgentCommand("--cli --help") }
                    Button("Copy Agent Status Command", systemImage: "doc.on.doc") {
                        copyAgentCommand("--cli status \(saved.id.uuidString)")
                    }
                    .disabled(!enabled)
                    Button("Copy MCP Launch Command", systemImage: "doc.on.doc") { copyAgentCommand("--mcp") }
                }
                .padding(.top, 6)
            }
        }
    }

    private func copyAgentCommand(_ arguments: String) {
        if let command = agentCommand(arguments) { copyText(command) }
    }

    private func agentCommand(_ arguments: String) -> String? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let path = "'" + executable.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        return "\(path) \(arguments)"
    }

    private func updateAgentSettings(_ id: UUID, update: (inout SavedDeveloperProject) -> Void) {
        guard savedProject?.id == id, let index = savedProjects.firstIndex(where: { $0.id == id }) else { return }
        var projects = savedProjects
        update(&projects[index])
        if let data = try? JSONEncoder().encode(projects) { projectsData = data }
    }

    private func agentPermission(_ permission: WritableKeyPath<DeveloperAgentPermissions, Bool>, for saved: SavedDeveloperProject) -> Binding<Bool> {
        Binding(get: { (savedProject?.agentPermissions ?? .init())[keyPath: permission] }, set: { enabled in
            updateAgentSettings(saved.id) { project in
                var permissions = project.agentPermissions ?? .init()
                permissions[keyPath: permission] = enabled
                project.agentPermissions = permissions
            }
            if enabled, permission == \.publishing {
                Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
            }
        })
    }

    private func serverStatusRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value()
        }
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 8)
            .padding(.top, 10)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func sidebarRow(_ title: String, icon: String, target: WorkspacePane, count: Int? = nil,
                            current: Bool = false, setupBadge: Bool = false) -> some View {
        Button {
            pane = target
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .frame(width: 18)
                    .foregroundStyle(pane == target ? Color.accentColor : Color.secondary)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if current {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Checked out")
                }
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if setupBadge { xcodeSetupBadge }
            }
            .font(.subheadline)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(pane == target ? Color.accentColor.opacity(0.15) : Color.clear, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(pane == target ? .isSelected : [])
        .help(title)
    }

    private var xcodeSetupBadge: some View {
        Text("Setup")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(.primary)
            .background(Color.orange.opacity(0.23), in: .capsule)
            .accessibilityLabel("Xcode handoff setup available")
    }

    private func branchRow(_ name: String, remote: Bool, checkout: DeveloperCheckout) -> some View {
        let current = !remote && name == checkout.branch
        let tracksRemote = remote && !checkout.localBranches.contains(name)
        return sidebarRow(name, icon: remote ? "point.topleft.down.to.point.bottomright.curvepath" : "arrow.triangle.branch",
                          target: .history(remote ? .remote(name) : .local(name)), current: current)
            .contextMenu {
                Button(tracksRemote ? "Check Out and Track" : "Check Out") {
                    runGit(.switchBranch(name, trackingRemote: tracksRemote))
                }
                .disabled(gitBusy || (!tracksRemote && name == checkout.branch))
                Button("Copy Branch Name") { copyText(remote ? "origin/" + name : name) }
                if !current, !checkout.branch.isEmpty {
                    let reference = remote ? "refs/remotes/origin/\(name)" : "refs/heads/\(name)"
                    Divider()
                    Button("Merge into \(checkout.branch)…") { confirmIntegration(.merge, reference: reference, label: name) }
                        .disabled(gitBusy || checkout.operation != nil)
                    Button("Rebase \(checkout.branch) onto This…") { confirmIntegration(.rebase, reference: reference, label: name) }
                        .disabled(gitBusy || checkout.operation != nil)
                }
                if !remote {
                    Divider()
                    Button("Rename Branch…") { showGitForm(.rename(name)) }.disabled(gitBusy || checkout.operation != nil)
                    Button("Delete Local Branch…", role: .destructive) {
                        confirmGit(.deleteBranch(name), title: "Delete local branch?", message: "Delete the local branch \(name). Git checks that it has been merged.",
                                   button: "Delete Branch", destructive: true)
                    }.disabled(gitBusy || current || checkout.operation != nil)
                }
            }
    }

    private func projectSwitcher(_ project: DeveloperProject, workspaceName: String?) -> some View {
        Button {
            projectSearch = ""
            showProjectSwitcher.toggle()
        } label: {
            HStack(spacing: 10) {
                projectGlyph(name: project.name, iconDataURL: currentSourceIcon ?? savedProject?.iconDataURL ?? project.iconDataURL, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspaceName ?? project.name).font(.headline).lineLimit(1)
                    Text(project.slug).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(7)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Switch Projects (⇧⌘O)")
        .accessibilityLabel("Switch Projects")
        .accessibilityValue(workspaceName ?? project.name)
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .popover(isPresented: $showProjectSwitcher, arrowEdge: .bottom) {
            projectPicker
        }
    }

    private var currentWorkspaceGroup: ProjectGroup? {
        guard let server = api?.server.absoluteString, let group = project?.xcodeProject else { return nil }
        return ProjectGroup(server: server, project: group)
    }

    private var currentWorkspaceTargets: [ProjectChoice] {
        guard let group = currentWorkspaceGroup else { return [] }
        return projectChoices.filter { $0.group == group }
    }

    private func targetForArchive(_ archive: URL, from source: URL) -> ProjectChoice? {
        let isCurrentCheckout = checkout?.path.resolvingSymlinksInPath() == source.resolvingSymlinksInPath()
        let group = currentWorkspaceGroup
        let candidates = projectChoices.filter { choice in
            if isCurrentCheckout, let group, choice.group == group { return true }
            guard let path = choice.saved?.checkoutPath else { return false }
            return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath() == source.resolvingSymlinksInPath()
        }
        if let scheme = DeveloperXcodeHandoff.archiveScheme(in: archive) {
            let matches = candidates.filter { choice in
                guard let configured = choice.scheme else { return false }
                return DeveloperXcodeHandoff.archiveMatchesScheme(scheme, configured: configured)
            }
            let currentServerMatches = matches.filter { $0.server == api?.server.absoluteString }
            if currentServerMatches.count == 1 { return currentServerMatches.first }
            if matches.count == 1 { return matches.first }
        }
        return candidates.first { $0.saved?.id == savedProject?.id && $0.saved != nil }
            ?? (candidates.count == 1 ? candidates.first : nil)
    }

    private func rememberActiveTarget() {
        if let group = currentWorkspaceGroup, let project {
            lastTargetByWorkspace[group] = project.id
        }
    }

    private func workspaceTargetPicker(_ project: DeveloperProject, targets: [ProjectChoice]) -> some View {
        let current = ShipHookTargetPicker.Target(id: project.id, name: project.name, scheme: project.xcodeScheme,
                                               branch: project.releaseBranch)
        let options = targets.map {
            ShipHookTargetPicker.Target(id: $0.projectID, name: $0.name, scheme: $0.scheme,
                                      branch: $0.branch, needsConnection: $0.saved == nil)
        }
        return ShipHookTargetPicker(current: current, targets: options, fillsWidth: true,
                                  isBusy: connectionBusy || gitBusy || jobBusy) { id in
            if let target = targets.first(where: { $0.projectID == id }) { openProjectChoice(target) }
        }
    }

    private func projectGlyph(name: String, iconDataURL: String?, size: CGFloat) -> some View {
        let palette: [Color] = [.blue, .indigo, .teal, .purple, .orange, .pink]
        let tint = palette[Int(name.utf8.reduce(UInt64(0)) { $0 &* 31 &+ UInt64($1) } % UInt64(palette.count))]
        let initials = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        return Group {
            if let iconDataURL, iconDataURL.count < 100_000,
               iconDataURL.hasPrefix("data:image/png;base64,"),
               let data = Data(base64Encoded: String(iconDataURL.dropFirst("data:image/png;base64,".count))),
               let icon = NSImage(data: data) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Text(initials.isEmpty ? "?" : initials)
                    .font(.system(size: size * 0.37, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tint.opacity(0.14), in: .rect(cornerRadius: size * 0.25))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var projectChoices: [ProjectChoice] {
        let saved = savedProjects
        var choices = saved.map { item in
            ProjectChoice(server: item.server, projectID: item.projectID, name: item.name, slug: item.slug,
                          scheme: item.xcodeScheme, branch: item.branch, saved: item,
                          group: item.xcodeProject.map { ProjectGroup(server: item.server, project: $0) })
        }
        if let project, let xcodeProject = project.xcodeProject, let server = api?.server.absoluteString {
            let group = ProjectGroup(server: server, project: xcodeProject)
            for sibling in project.xcodeSiblings ?? [] where !saved.contains(where: {
                $0.server == server && $0.projectID == sibling.id
            }) {
                choices.append(ProjectChoice(server: server, projectID: sibling.id, name: sibling.name, slug: project.slug,
                                             scheme: sibling.scheme, branch: sibling.branch, saved: nil, group: group))
            }
        }
        return choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func openProjectChoice(_ choice: ProjectChoice) {
        guard !connectionBusy, !gitBusy, !jobBusy else { return }
        showProjectSwitcher = false
        if let saved = choice.saved {
            Task { await openSavedProject(saved) }
        } else {
            address = choice.server
            beginBrowserSignIn(preferredProjectID: choice.projectID)
        }
    }

    private func workspaceChoice(from matches: [ProjectChoice], in group: ProjectGroup) -> ProjectChoice? {
        matches.first { $0.projectID == lastTargetByWorkspace[group] }
            ?? matches.first { $0.saved != nil && $0.name == group.project.name }
            ?? matches.first { $0.saved != nil }
            ?? matches.first
    }

    private func projectChoiceRow(_ choice: ProjectChoice, targetCount: Int = 1) -> some View {
        let active = choice.saved?.id == savedProject?.id && choice.saved != nil
        let isWorkspace = targetCount > 1
        let title = isWorkspace ? choice.group?.project.name ?? choice.name : choice.name
        let context = isWorkspace ? [choice.slug, "\(targetCount) targets"] : [choice.slug, choice.server]
        return Button {
            openProjectChoice(choice)
        } label: {
            HStack(spacing: 9) {
                projectGlyph(name: choice.name, iconDataURL: choice.saved?.iconDataURL, size: 29)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(active ? .semibold : .regular).lineLimit(1)
                    Text(context.compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                } else if choice.saved == nil {
                    Label("Connect", systemImage: "link").font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                }
            }
            .padding(7)
            .background(active ? Color.accentColor.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(active || connectionBusy || gitBusy || jobBusy)
    }

    private var projectPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Projects").font(.headline)
            let query = projectSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let choices = projectChoices
            let groups = Dictionary(grouping: choices, by: \.group)
            let projects = choices.filter { choice in
                let fields = [choice.name, choice.slug, choice.server, choice.scheme, choice.branch, choice.group?.project.path]
                return query.isEmpty || fields.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
            }
            let visibleGroups = Dictionary(grouping: projects, by: \.group)
            TextField("Find a project, target, or server", text: $projectSearch)
                .textFieldStyle(.roundedBorder)
                .focused($projectSearchFocused)
                .onSubmit {
                    guard !query.isEmpty, let first = projects.first else { return }
                    let target = first.group.flatMap { group in
                        workspaceChoice(from: visibleGroups[group, default: []], in: group)
                    } ?? first
                    if target.saved?.id != savedProject?.id || target.saved == nil { openProjectChoice(target) }
                }
            if projects.isEmpty {
                Text(query.isEmpty ? "No saved projects" : "No matching projects")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(projects) { choice in
                            if let group = choice.group, let matches = visibleGroups[group],
                               let all = groups[group], all.count > 1 {
                                if matches.first?.id == choice.id, let selected = workspaceChoice(from: matches, in: group) {
                                    projectChoiceRow(selected, targetCount: all.count)
                                        .help("\(group.project.path) · \(group.server)")
                                }
                            } else {
                                projectChoiceRow(choice)
                            }
                        }
                    }
                }
                .frame(maxHeight: 230)
            }
            Divider()
            Button("Add Project…", systemImage: "plus") {
                showProjectSwitcher = false
                address = api?.server.absoluteString ?? address
                setupServer = api?.server.absoluteString
                setupDraft = nil
                showGuidedSetup = true
            }
            .disabled(connectionBusy || gitBusy || jobBusy)
            Button("Connect Existing Project…", systemImage: "link") {
                showProjectSwitcher = false
                address = api?.server.absoluteString ?? address
                useDeveloperToken = false
                editConnection = true
            }
            .disabled(connectionBusy || gitBusy || jobBusy)
            if savedProject != nil {
                Button("Forget Current Project…", systemImage: "minus.circle") {
                    showProjectSwitcher = false
                    showForgetProject = true
                }
                .disabled(connectionBusy || gitBusy || jobBusy)
            }
        }
        .padding(14)
        .frame(width: 350)
        .onAppear { projectSearchFocused = true }
    }

    private func repositoryControls(_ project: DeveloperProject) -> some View {
        HStack(spacing: 3) {
            Divider().frame(height: 16).padding(.trailing, 4)
            if let checkout {
                let sync = checkedBranchSync ?? checkout.branchSync
                toolbarBranchMenu(checkout, sync: sync).padding(.trailing, 4)

                toolbarButton("Fetch from Origin", icon: "arrow.down") { runGit(.fetch) }
                    .disabled(gitBusy)
                pullControl(checkout, sync: sync)
                toolbarButton("Push to Origin", icon: "arrow.up.to.line", action: preparePush)
                    .disabled(gitBusy || checkout.operation != nil || checkout.branch.isEmpty
                              || (checkout.trackingHead != nil && !checkout.unpushed.contains(checkout.head)))
            } else {
                Button(action: chooseCheckout) {
                    Label("Open Checkout…", systemImage: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: DeveloperToolbarButtonStyle.height)
                }
                .disabled(connectionBusy || gitBusy)
            }
            toolbarRepositoryMenu(project).padding(.leading, 3)
        }
    }

    @ViewBuilder
    private func pullControl(_ checkout: DeveloperCheckout, sync: DeveloperBranchSync?) -> some View {
        if isDiverged(sync) {
            Menu {
                Button("Pull and Merge…") { confirmPull(.merge, checkout: checkout) }
                Button("Pull and Rebase…") { confirmPull(.rebase, checkout: checkout) }
            } label: {
                toolbarIcon("arrow.triangle.merge").foregroundStyle(.orange)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Integrate Incoming Commits")
            .disabled(gitBusy || checkout.operation != nil)
            .help("Branch has diverged. Pull with merge or rebase.")
        } else {
            toolbarButton("Pull from Origin", icon: sync?.hasIncoming == true ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line",
                          highlighted: sync?.hasIncoming == true) { runGit(.pull(nil)) }
                .disabled(gitBusy || checkout.operation != nil || checkout.branch.isEmpty || !canPull(from: sync, checkout: checkout))
                .help(sync?.hasIncoming == true ? "Updates available. Pull from origin." : "Pull from origin using fast-forward only")
        }
    }

    private func isDiverged(_ sync: DeveloperBranchSync?) -> Bool {
        switch sync {
        case let .counts(ahead, behind): ahead > 0 && behind > 0
        case let .appcastUpdates(ahead): ahead > 0
        default: false
        }
    }

    private func confirmPull(_ operation: DeveloperGitOperation, checkout: DeveloperCheckout) {
        let rebase = operation == .rebase
        confirmGit(.pull(operation), title: "Pull and \(operation.title.lowercased())?",
                   message: rebase ? "Replay your local commits on origin/\(checkout.branch). Their commit IDs will change."
                                   : "Merge origin/\(checkout.branch) into \(checkout.branch).",
                   button: rebase ? "Pull and Rebase" : "Pull and Merge")
    }

    private func toolbarBranchMenu(_ checkout: DeveloperCheckout, sync: DeveloperBranchSync?) -> some View {
        let description = branchSyncDescription(sync, branch: checkout.branch, live: checkedBranchSync != nil)
        return Button {
            showToolbarBranches.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(checkout.branch.isEmpty ? "Detached HEAD" : checkout.branch)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 2) { branchSyncIndicator(sync) }.fixedSize()
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 5)
            .frame(width: compactToolbar ? 94 : 110, height: DeveloperToolbarButtonStyle.height, alignment: .leading)
        }
        .accessibilityLabel(checkout.branch.isEmpty ? "Detached HEAD" : "Branch: \(checkout.branch)")
        .accessibilityValue(checkout.branch.isEmpty ? "" : description)
        .accessibilityHint("Show branches and branch actions")
        .disabled(gitBusy)
        .help(checkout.branch.isEmpty ? "Check out a branch" : description)
        .popover(isPresented: $showToolbarBranches, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(checkout.branch.isEmpty ? "Detached HEAD" : description)
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(checkout.localBranches, id: \.self) { branch in
                            Button {
                                showToolbarBranches = false
                                runGit(.switchBranch(branch, trackingRemote: false))
                            } label: {
                                HStack {
                                    Text(branch).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if branch == checkout.branch { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                                .padding(.horizontal, 5)
                                .frame(height: DeveloperToolbarButtonStyle.height)
                            }
                            .disabled(branch == checkout.branch)
                        }
                    }
                }
                .frame(height: min(225, CGFloat(checkout.localBranches.count) * 30))
                Divider()
                HStack {
                    Button("New Branch…") {
                        showToolbarBranches = false
                        showGitForm(.branch(nil))
                    }.disabled(checkout.operation != nil)
                    Button("Tag HEAD…") {
                        showToolbarBranches = false
                        showGitForm(.tag(checkout.head))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .frame(width: 250)
        }
    }

    private func toolbarRepositoryMenu(_ project: DeveloperProject) -> some View {
        Menu {
            if let checkout {
                Button("Refresh Local Checkout", systemImage: "arrow.clockwise") { runGit(.refresh) }
                    .disabled(gitBusy)
                Button("Fetch All Remotes", systemImage: "arrow.down") { runGit(.fetchAll) }
                    .disabled(gitBusy)
                Button("Stash Working Changes…", systemImage: "tray.and.arrow.down") { showGitForm(.stash) }
                    .disabled(gitBusy || checkout.changes.isEmpty || checkout.operation != nil || checkout.changes.contains(where: \.isConflicted))
                Divider()
            }
            if let url = URL(string: "https://github.com/\(project.slug)") {
                Link(destination: url) { Label("Open GitHub Repository", systemImage: "arrow.up.right.square") }
            }
        } label: {
            toolbarIcon("ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(gitBusy ? "Repository actions, Git operation in progress" : "Repository Actions")
        .help("Repository Actions")
    }

    @ViewBuilder
    private func branchSyncIndicator(_ sync: DeveloperBranchSync?) -> some View {
        switch sync {
        case let .counts(ahead, behind):
            if behind > 0 { branchCount(behind, incoming: true) }
            if ahead > 0, behind == 0 || !compactToolbar { branchCount(ahead, incoming: false) }
        case .remoteUpdated:
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                .accessibilityLabel("Origin has updates")
        case let .appcastUpdates(ahead):
            if ahead > 0 { branchCount(ahead, incoming: false) }
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
                .accessibilityLabel("ShipHook appcast updates")
        default:
            EmptyView()
        }
    }

    private func branchCount(_ count: Int, incoming: Bool) -> some View {
        Text((incoming ? "↓" : "↑") + count.formatted(.number.notation(.compactName)))
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(incoming ? Color.orange : Color.secondary)
            .accessibilityLabel(incoming ? "\(count) behind" : "\(count) ahead")
    }

    private func branchSyncDescription(_ sync: DeveloperBranchSync?, branch: String, live: Bool) -> String {
        let comparison = live ? "origin" : "the last fetch"
        switch sync {
        case .counts(0, 0): return "\(branch) is up to date with \(comparison)"
        case let .counts(0, behind): return "\(branch) is \(behind) behind \(comparison) · Pull to update"
        case let .counts(ahead, 0): return "\(branch) is \(ahead) ahead of \(comparison)"
        case let .counts(ahead, behind): return "\(branch) has diverged · \(ahead) ahead, \(behind) behind \(comparison)"
        case .remoteUpdated: return "Origin has updated · Fetch to see commit counts"
        case let .appcastUpdates(ahead):
            if ahead == 0 { return "ShipHook appcast updates waiting for a clean checkout" }
            return integrateFeedCommits ? "ShipHook appcast updates sync on push" : "ShipHook appcast updates can be pulled"
        case .localOnly: return "\(branch) has no branch on origin"
        case nil: return "Fetch to check \(branch) against origin"
        }
    }

    private func canPull(from sync: DeveloperBranchSync?, checkout: DeveloperCheckout) -> Bool {
        switch sync {
        case let .counts(ahead, behind) where ahead > 0 && behind > 0: false
        case .localOnly: false
        case .counts, .remoteUpdated: true
        case let .appcastUpdates(ahead): ahead == 0
        case nil: checkout.remoteHead != nil
        }
    }

    @ViewBuilder
    private func workspaceDetail(_ project: DeveloperProject) -> some View {
        switch pane {
        case .changes:
            if let checkout {
                DeveloperWorkingCopyView(
                    checkout: checkout, revision: checkoutRevision, busy: gitBusy, commitMessage: $commitMessage,
                    perform: handleWorkingCopy, openHistory: { pane = .history(.head) }
                )
                .id(checkout.path)
            }
            else { workspaceScroll { openCheckoutCard } }
        case let .history(ref):
            if let checkout {
                DeveloperHistoryView(
                    ref: ref, checkout: checkout, revision: checkoutRevision, busy: gitBusy,
                    matchesProject: matchesProject,
                    checkOut: { runGit(.switchBranch($0, trackingRemote: $1)) },
                    build: { selectedCommit = $0.id; pane = .build }, perform: handleCommit,
                    showFileHistory: { path, commit in pane = .history(.file(path, start: commit)) }
                )
                .id(ref)
            }
            else { workspaceScroll { openCheckoutCard } }
        case .github:
            pullRequestWorkspace(project)
        case .build:
            workspacePage("Build & Release") {
                EmptyView()
            } content: {
                buildPane(project)
            }
            .task(id: savedProject?.id) { await loadRecentReleases() }
        case .xcode:
            workspacePage("Xcode Archives") {
                Button("Choose Archive…", systemImage: "archivebox", action: chooseArchive)
                    .disabled(!project.canImportArchive || jobBusy)
            } content: {
                archivePane(project)
            }
        case .activity:
            activityWorkspace
        case .serverStatus:
            workspacePage("Server Status") {
                Button("Check Server", systemImage: "magnifyingglass", action: checkServer)
                    .disabled(!canCheckServer(project))
                    .help(serverCheckExplanation)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await session.refreshServerStatus(); try? await session.refreshProject() }
                }
            } content: {
                serverStatusView(project)
            }
        }
    }

    private func workspaceScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
        }
    }

    private func workspacePage<Actions: View, Content: View>(
        _ title: String, @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            workspaceHeader(title, actions: actions)
            workspaceContentScroll(content: content)
        }
    }

    private func workspaceHeader<Actions: View>(_ title: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                actions()
            }
            .controlSize(.small)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            Divider()
        }
    }

    private func workspaceContentScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .controlSize(.small)
    }

    private func workspaceSection<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var activityWorkspace: some View {
        VStack(alignment: .leading, spacing: 0) {
            workspaceHeader("Build Activity") {
                Text("\(jobs.count) jobs").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await session.refreshJobs(); await refreshLog() }
                }
                .disabled(api == nil)
            }
            if let refreshError = session.refreshError {
                Label(refreshError, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .padding(12)
            }
            if jobs.isEmpty {
                ContentUnavailableView("No Developer Build Jobs", systemImage: "clock.arrow.circlepath",
                                       description: Text("Jobs submitted through Developer appear here. See Build & Release for releases published on the build Mac."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(jobs) { job in
                                Button {
                                    if selectedJob != job.id { log = "" }
                                    selectedJob = job.id
                                } label: { activityRow(job) }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selectedJob == job.id ? .isSelected : [])
                                Divider()
                            }
                        }
                    }
                    .frame(minWidth: 165, idealWidth: 200, maxWidth: 275)
                    workspaceContentScroll {
                        if let job = activeJob { jobView(job) }
                        else { ContentUnavailableView("Select a Build", systemImage: "terminal") }
                    }
                    .frame(minWidth: 230)
                }
            }
        }
    }

    private func activityRow(_ job: DeveloperJob) -> some View {
        let selected = selectedJob == job.id
        return HStack(spacing: 8) {
            Image(systemName: job.state.symbol)
                .foregroundStyle(job.state.tint)
                .frame(width: 15)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.request.action.title).font(.callout.weight(selected ? .semibold : .medium))
                Text(job.request.archiveName ?? "\(job.request.branch) · \(job.request.commit.prefix(7))")
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 2)
            Text(job.state.rawValue.capitalized)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear)
        .contentShape(Rectangle())
    }

    private var openCheckoutCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Local Checkout", systemImage: "folder").font(.headline)
            Text("Open the Git checkout on this Mac to review changes and build a commit.")
                .foregroundStyle(.secondary)
            Button("Open Checkout…", systemImage: "folder", action: chooseCheckout)
                .buttonStyle(GlassActionButtonStyle())
                .disabled(gitBusy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()
    }

    @ViewBuilder
    private func buildPane(_ project: DeveloperProject) -> some View {
        if !session.releaseRequests.isEmpty { releaseRequestsSection(project) }
        if let notice = project.setupNotice {
            workspaceSection("Build Configuration", icon: "exclamationmark.circle") {
                HStack {
                    Text(notice).foregroundStyle(.orange).textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button("Refresh Build Settings") {
                        Task {
                            do { try await session.refreshProject() }
                            catch { alert = error.localizedDescription }
                        }
                    }
                }
            }
        }
        releaseActions(project)
        workspaceSection("Check and Run", icon: "play.circle") {
            buildOption("Check Server", icon: "magnifyingglass", explanation: serverCheckExplanation,
                        enabled: canCheckServer(project), perform: checkServer)
            buildOption(project.canRunWorkingCopy == false ? "Enable Run Working Copy…" : DeveloperJobAction.workingCopy.title,
                        icon: "play.fill", explanation: DeveloperJobAction.workingCopy.explanation,
                        enabled: canRunWorkingCopy(project)) { runWorkingCopy(project) }
            if project.supportsServerCheck != true || project.canRunWorkingCopy == nil {
                Text("Update ShipHook on the build Mac to enable all build actions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let checkout, matchesProject {
            buildActions(checkout, project: project)
        } else {
            workspaceSection("Preview and Test Builds", icon: "hammer") {
                Text(checkout.map { "The open checkout is \($0.slug). Choose a checkout of \(project.slug)." }
                    ?? "Link a local checkout to select a commit for testing.").foregroundStyle(.secondary)
                Button("Open Checkout…", systemImage: "folder", action: chooseCheckout).disabled(gitBusy)
            }
        }
        if let recentReleases, !recentReleases.isEmpty { serverReleasesSection(recentReleases) }
        if let recent = jobs.first {
            workspaceSection("Latest Build", icon: recent.state.symbol) {
                HStack {
                    Text(recent.detail).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 6)
                    Button("View Build") {
                        if selectedJob != recent.id { log = "" }
                        selectedJob = recent.id
                        pane = .activity
                    }
                }
            }
        }
    }

    private func releaseRequestsSection(_ project: DeveloperProject) -> some View {
        workspaceSection("Release Requests", icon: "person.badge.clock") {
            ForEach(session.releaseRequests) { release in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(release.request.action.title).font(.subheadline.weight(.medium))
                        Text("\(release.request.branch) · \(release.request.commit.prefix(7))")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Review…") { reviewRelease(release.request, project: project, agentRequest: release) }
                        .disabled(jobBusy)
                }
            }
        }
    }

    private func serverReleasesSection(_ releases: [DeveloperReleaseBuild]) -> some View {
        workspaceSection("Recent Releases", icon: "shippingbox") {
            ForEach(releases.prefix(5)) { release in
                LabeledContent("\(release.version) · \((release.channel ?? "stable").capitalized)") {
                    Text(release.builtAt, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func buildActions(_ checkout: DeveloperCheckout, project: DeveloperProject) -> some View {
        workspaceSection("Preview and Test Builds", icon: "hammer") {
            LabeledContent("Branch", value: checkout.branch.isEmpty ? "Detached HEAD" : checkout.branch)
            Picker("Commit", selection: $selectedCommit) {
                if selectedCommit.isEmpty { Text("Choose a commit").tag("") }
                ForEach(checkout.commits) { commit in
                    Text("\(commit.id.prefix(7))  \(commit.title)").tag(commit.id)
                }
            }
            if checkout.branch.isEmpty {
                Text("Switch to a branch in Git to build from source.").foregroundStyle(.secondary)
            } else if checkout.trackingHead == nil || checkout.unpushed.contains(selectedCommit) {
                HStack {
                    Text("Push this commit to origin/\(checkout.branch) before building.").foregroundStyle(.secondary)
                    if checkout.unpushed.contains(selectedCommit) {
                        Button("Inspect Waiting Commits") { pane = .history(.outgoing) }
                    }
                }
            } else if !project.testBranches.contains(checkout.branch) {
                Text("Test branches: \(project.testBranches.joined(separator: ", ")).").foregroundStyle(.secondary)
            }
            if project.supportsPreviewBuilds == true {
                buildOption(DeveloperJobAction.preview.title, icon: "hammer", explanation: DeveloperJobAction.preview.explanation,
                            enabled: canSubmit(.preview)) {
                    if let request = makeRequest(.preview) { enqueue(request) }
                }
            }
            buildOption(DeveloperJobAction.test.title, icon: "checkmark.seal", explanation: DeveloperJobAction.test.explanation,
                        enabled: canSubmit(.test)) {
                if let request = makeRequest(.test) { enqueue(request) }
            }
        }

    }

    private func releaseActions(_ project: DeveloperProject) -> some View {
        let blocker = releaseBlocker(project)
        return workspaceSection("Publish", icon: "shippingbox") {
            LabeledContent("Destination", value: project.publishesSparkleFeed == false ? "GitHub" : "GitHub and Sparkle")
            if project.supportsReleaseSource == true {
                LabeledContent("Release Branch", value: "origin/" + project.releaseBranch)
                Text("ShipHook reads the release commit from GitHub. You can stay on your current local branch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let blocker, blocker != project.setupNotice {
                Text(blocker).foregroundStyle(.secondary)
            }
            if let releaseSourceError {
                Label(releaseSourceError, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            HStack {
                Button("Publish Beta…") { prepareRelease(.beta) }
                Button("Publish Stable…") { prepareRelease(.stable) }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(blocker != nil || resolvingReleaseSource)
            if resolvingReleaseSource {
                ProgressView("Looking up the release commit…").controlSize(.small)
            }
        }
    }

    private func buildOption(_ title: String, icon: String, explanation: String, enabled: Bool,
                             perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 17).accessibilityHidden(true)
            Text(explanation).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(title, action: perform).disabled(!enabled)
        }
    }

    @ViewBuilder
    private func archivePane(_ project: DeveloperProject) -> some View {
        workspaceSection("Archive for Testing", icon: "archivebox") {
            if let archive = projectArchive {
                Text(archive.lastPathComponent).font(.subheadline.bold()).textSelection(.enabled)
                if let archiveCommit { Text("Source commit \(archiveCommit.prefix(7))").font(.caption).monospaced() }
                if archiveIsOutOfDate {
                    Label("This archive is from a different commit than the current checkout.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    if project.canImportArchive {
                        Button("Send Archive for Testing") {
                            if archiveIsOutOfDate { archiveToConfirm = archive }
                            else { importArchive(archive) }
                        }
                            .buttonStyle(.borderedProminent)
                            .disabled(jobBusy)
                    }
                    if let archiveCheckout {
                        Button("Use Source Checkout") {
                            let commit = archiveCommit
                            pane = .build
                            Task { await loadCheckout(archiveCheckout, preferredCommit: commit) }
                        }
                        .disabled(gitBusy)
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([archive]) }
                    Button("Clear") { self.archive = nil; archiveCommit = nil; archiveCheckout = nil; archiveTarget = nil }
                        .disabled(jobBusy)
                }
                if let uploadProgress { ProgressView("Uploading archive", value: uploadProgress) }
            } else {
                Text("Import an existing .xcarchive for a private signed and notarized test build.")
                    .foregroundStyle(.secondary)
            }
            if !project.canImportArchive {
                Button("Request Archive Upload Access…") { requestAccess(for: project) }
                    .disabled(connectionBusy || gitBusy || jobBusy)
            }
        }

        workspaceSection("Xcode Handoff", icon: "hammer") {
            xcodeHandoffControls
            if showXcodeSetupBadge {
                Button("Dismiss Setup Badge", systemImage: "xmark.circle", action: dismissXcodeSetupBadge)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var xcodeHandoffControls: some View {
        if xcodeHandoffRequest == nil {
            Text("Link the local checkout to enable Archive handoff.").foregroundStyle(.secondary)
            Button("Link Checkout…", systemImage: "folder", action: chooseCheckout)
                .buttonStyle(.borderedProminent)
                .disabled(gitBusy || connectionBusy)
        } else if let schemes = xcodeHandoffSchemes, let enabled = schemes.first(where: \.isConfigured) {
            Label("Handoff enabled for \(enabled.name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Text("In Xcode, choose \(enabled.name) and use Product → Archive to open the archive in ShipHook Developer.")
                .foregroundStyle(.secondary)
        } else if enablingXcodeHandoff || xcodeHandoffSchemes == nil {
            ProgressView(enablingXcodeHandoff ? "Enabling handoff…" : "Checking Xcode schemes…").controlSize(.small)
        } else if let schemes = xcodeHandoffSchemes, !schemes.isEmpty {
            Text("Open ShipHook Developer automatically when Xcode finishes archiving this app.").foregroundStyle(.secondary)
            if let scheme = schemes.first, schemes.count == 1 {
                Button("Enable Xcode Handoff", systemImage: "hammer") { enableXcodeHandoff(scheme) }
                    .buttonStyle(.borderedProminent)
                    .disabled(gitBusy)
                if scheme.isShared {
                    Text("Updates the shared \(scheme.name) scheme in this checkout.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Menu("Enable for Scheme…", systemImage: "hammer") {
                    ForEach(schemes) { scheme in
                        Button("\(scheme.name) · \(scheme.container.lastPathComponent)") { enableXcodeHandoff(scheme) }
                    }
                }
                .disabled(gitBusy)
            }
        } else {
            Text("No Xcode scheme with an app target enabled for Archive was found in this checkout.")
                .foregroundStyle(.secondary)
        }
    }

    private func pullRequestWorkspace(_ project: DeveloperProject) -> some View {
        let pr = githubDetails?.pullRequest
        return workspacePage("Pull Requests") {
            if let checkout {
                if let pr {
                    Link("Open on GitHub", destination: pr.url)
                } else if matchesProject, let url = compareURL(checkout, base: project.releaseBranch) {
                    Link("Create on GitHub…", destination: url)
                }
                Button("Refresh", systemImage: "arrow.clockwise") { pullRequestRefresh = UUID() }
                    .disabled(githubDetails == nil)
            }
        } content: {
            if let checkout {
                pullRequestDetails(checkout)
                    .task(id: [checkoutRevision, pullRequestRefresh]) { await loadGitHubDetails(checkout) }
            } else {
                workspaceSection("Current Branch", icon: "arrow.triangle.branch") {
                    Text("Open a local checkout to find the pull request for its current branch.").foregroundStyle(.secondary)
                    Button("Open Checkout…", systemImage: "folder", action: chooseCheckout).disabled(gitBusy)
                }
            }
        }
    }

    @ViewBuilder
    private func pullRequestDetails(_ checkout: DeveloperCheckout) -> some View {
        workspaceSection(checkout.branch.isEmpty ? "Detached HEAD" : checkout.branch, icon: "arrow.triangle.branch") {
            if let error = githubDetails?.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary).textSelection(.enabled)
            } else if let pr = githubDetails?.pullRequest {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("#\(pr.number)").monospacedDigit().foregroundStyle(.secondary)
                    Text(pr.title).fontWeight(.medium).textSelection(.enabled)
                    Spacer(minLength: 6)
                    if let review = pr.reviewDecision, !review.isEmpty {
                        Text(githubLabel(review)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if githubDetails == nil {
                ProgressView("Checking GitHub…")
            } else {
                Text("No open pull request for this branch.").foregroundStyle(.secondary)
            }
        }
        if let checks = githubDetails?.pullRequest?.statusCheckRollup, !checks.isEmpty {
            workspaceSection("Checks", icon: "checkmark.circle") {
                ForEach(Array(checks.enumerated()), id: \.offset) { index, check in
                    if index > 0 { Divider() }
                    HStack {
                        Text(check.id)
                        Spacer(minLength: 8)
                        Text(githubLabel(check.result)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func githubLabel(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func loadGitHubDetails(_ checkout: DeveloperCheckout) async {
        githubDetails = nil
        let details = await Task.detached(priority: .userInitiated) {
            DeveloperGit.githubDetails(for: checkout)
        }.value
        if !Task.isCancelled { githubDetails = details }
    }

    private func compareURL(_ checkout: DeveloperCheckout, base: String) -> URL? {
        guard !checkout.branch.isEmpty, checkout.branch != base, checkout.remoteHead != nil else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/\(checkout.slug)/compare/\(base)...\(checkout.branch)"
        components.queryItems = [URLQueryItem(name: "expand", value: "1")]
        return components.url
    }

    @ViewBuilder
    private func jobView(_ job: DeveloperJob) -> some View {
        workspaceSection(job.request.action.title, icon: "hammer") {
            HStack {
                Label(job.state.rawValue.capitalized, systemImage: job.state.symbol)
                    .foregroundStyle(job.state.tint)
                Spacer(minLength: 4)
                if !job.state.isFinished { ProgressView().controlSize(.small) }
                if job.hasDownload {
                    Button("Download App…", systemImage: "arrow.down.circle") { download(job) }
                        .buttonStyle(.borderedProminent)
                        .disabled(jobBusy)
                }
            }
            Text(job.detail).textSelection(.enabled)
            if let version = job.version { LabeledContent("Version", value: version) }
            if let archiveName = job.request.archiveName {
                LabeledContent("Archive", value: archiveName)
            } else {
                LabeledContent("Source", value: "\(job.request.branch) · \(job.request.commit.prefix(7))")
            }
            LabeledContent("Submitted") { Text(job.createdAt, format: .dateTime.month().day().hour().minute()) }
            if let saved = savedProject, saved.agentAccess == true {
                Button("Copy Terminal Watch Command", systemImage: "terminal") {
                    copyAgentCommand("--cli watch \(saved.id.uuidString) \(job.id.uuidString)")
                }
            }
        }
        if !log.isEmpty {
            workspaceSection("Build Log", icon: "terminal") {
                console(log)
            }
        }
    }

    private func console(_ content: String) -> some View {
        let visibleLines = content.split(separator: "\n", maxSplits: 17, omittingEmptySubsequences: false).count
        return ScrollView([.vertical, .horizontal]) {
            Text(content)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .fixedSize(horizontal: true, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CGFloat(max(2, visibleLines)) * 14 + 16)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder
    private var savedProjectButtons: some View {
        let choices = projectChoices.filter { $0.saved != nil }
        let groups = Dictionary(grouping: choices, by: \.group)
        ForEach(choices) { choice in
            if let group = choice.group, let members = groups[group], members.count > 1 {
                if members.first?.id == choice.id {
                    Menu(group.project.name) {
                        ForEach(members) { savedProjectButton($0) }
                    }
                    .help("\(group.project.repository) · \(group.project.path) · \(group.server)")
                }
            } else {
                savedProjectButton(choice)
            }
        }
    }

    private func savedProjectButton(_ choice: ProjectChoice) -> some View {
        let active = choice.saved?.id == savedProject?.id && project != nil
        return Button {
            openProjectChoice(choice)
        } label: {
            if active {
                Label(choice.name, systemImage: "checkmark")
            } else {
                Text(choice.name)
            }
        }
        .help(choice.server)
        .disabled(active)
    }

    private func openSavedProject(_ saved: SavedDeveloperProject) async {
        guard !connectionBusy, !gitBusy, !jobBusy else { return }
        guard let stored = DeveloperCredentials.load(server: saved.credentialAccount) else {
            address = saved.server
            editConnection = true
            alert = "Sign in again to connect to \(saved.name)."
            return
        }
        if !(await connect(using: stored, at: saved.server)) {
            address = saved.server
            editConnection = true
        }
    }

    private func beginBrowserSignIn(setup: DeveloperProjectSetup? = nil, checkoutURL: URL? = nil, preferredProjectID: String? = nil) {
        guard !connectionBusy else { return }
        session.connectionBusy = true
        let serverAddress = setup == nil ? address : (setupServer ?? address)
        setupProgress = nil
        browserSignInTask = Task {
            defer {
                browserSignIn = nil
                browserSignInTask = nil
                setupProgress = nil
                session.connectionBusy = false
            }
            do {
                let signIn = try await DeveloperAPI.beginBrowserSignIn(address: serverAddress, setup: setup, preferredProjectID: preferredProjectID)
                browserSignIn = signIn
                try Task.checkCancellation()
                guard NSWorkspace.shared.open(signIn.url) else {
                    throw DeveloperJobError("Could not open the browser to sign in.")
                }
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    let result = try await signIn.status()
                    setupProgress = result.message
                    if let credential = result.token {
                        let api = try DeveloperAPI(address: signIn.server.absoluteString, token: credential)
                        try await finishConnection(api, checkoutURL: checkoutURL, expectedProjectID: preferredProjectID)
                        return
                    }
                }
            } catch {
                if !Task.isCancelled { alert = error.localizedDescription }
            }
            if let signIn = browserSignIn {
                Task.detached { await signIn.cancel() }
            }
        }
    }

    private func cancelBrowserSignIn() {
        browserSignInTask?.cancel()
    }

    @discardableResult
    private func connect(using credential: String, at server: String? = nil) async -> Bool {
        guard !connectionBusy else { return false }
        session.connectionBusy = true
        defer { session.connectionBusy = false }
        do {
            let api = try DeveloperAPI(address: server ?? address, token: credential)
            try await finishConnection(api)
            return true
        } catch {
            if !Task.isCancelled { alert = error.localizedDescription }
            return false
        }
    }

    private func finishConnection(_ api: DeveloperAPI, checkoutURL: URL? = nil, expectedProjectID: String? = nil) async throws {
        async let projectResponse = api.project()
        async let jobsResponse = api.jobs()
        let (project, jobs) = try await (projectResponse, jobsResponse)
        try Task.checkCancellation()
        guard expectedProjectID == nil || project.id == expectedProjectID else {
            throw DeveloperJobError("Choose the requested project in the browser and try again.")
        }
        let normalizedAddress = api.server.absoluteString
        let switchingTarget = currentWorkspaceGroup.map {
            $0.server == normalizedAddress && $0.project == project.xcodeProject && self.project?.id != project.id
        } ?? false
        var projects = savedProjects
        let existing = projects.firstIndex { $0.server == normalizedAddress && $0.projectID == project.id }
        let previousPath = existing.flatMap { projects[$0].checkoutPath }
        let reusablePath = checkout?.slug.caseInsensitiveCompare(project.slug) == .orderedSame ? checkout?.path.path : nil
        let siblingPath = project.xcodeProject.flatMap { group in
            projects.first { $0.server == normalizedAddress && $0.xcodeProject == group && $0.checkoutPath != nil }?.checkoutPath
        }
        let localPath = checkoutURL?.path ?? previousPath ?? reusablePath ?? siblingPath
        let saved = SavedDeveloperProject(id: existing.map { projects[$0].id } ?? UUID(), server: normalizedAddress,
                                          projectID: project.id, name: project.name, checkoutPath: localPath, slug: project.slug,
                                          iconDataURL: existing.flatMap { projects[$0].iconDataURL } ?? project.iconDataURL,
                                          dismissedXcodeSetup: existing.flatMap { projects[$0].dismissedXcodeSetup },
                                          agentAccess: existing.flatMap { projects[$0].agentAccess },
                                          agentPermissions: existing.flatMap { projects[$0].agentPermissions },
                                          xcodeProject: project.xcodeProject, xcodeScheme: project.xcodeScheme, branch: project.releaseBranch)
        if let existing { projects[existing] = saved }
        else { projects.append(saved) }
        let encoded = try JSONEncoder().encode(projects)
        try DeveloperCredentials.save(api.token, server: saved.credentialAccount)
        projectsData = encoded
        activeProjectID = saved.id.uuidString
        if !legacyAddress.isEmpty {
            DeveloperCredentials.forget(server: legacyAddress)
            legacyAddress = ""
        }
        address = normalizedAddress
        session.connect(api: api, project: project, jobs: jobs, savedProjectID: saved.id)
        rememberProjectGroups()
        rememberActiveTarget()
        selectedJob = jobs.first?.id
        log = ""
        token = ""
        editConnection = false
        enablingRun = false
        accessProjectID = nil
        showGuidedSetup = false
        if !switchingTarget || checkoutURL != nil { pane = checkoutURL == nil ? .changes : .build }

        if let localPath {
            let url = URL(fileURLWithPath: localPath, isDirectory: true)
            if !switchingTarget || checkout?.path.standardizedFileURL != url.standardizedFileURL {
                checkout = nil
                await loadCheckout(url)
            }
        } else if checkout?.slug.caseInsensitiveCompare(project.slug) != .orderedSame {
            checkout = nil
        }
    }

    private func rememberProjectGroups() {
        guard let project, let server = api?.server.absoluteString, let group = project.xcodeProject else { return }
        let previous = savedProjects
        var projects = previous
        let siblings = project.xcodeSiblings ?? []
        for index in projects.indices where projects[index].server == server {
            if projects[index].projectID == project.id {
                projects[index].xcodeProject = group
                projects[index].xcodeScheme = project.xcodeScheme
                projects[index].branch = project.releaseBranch
            } else if let sibling = siblings.first(where: { $0.id == projects[index].projectID }) {
                projects[index].xcodeProject = group
                projects[index].xcodeScheme = sibling.scheme
                projects[index].branch = sibling.branch
            } else if projects[index].xcodeProject == group, project.xcodeSiblings != nil {
                projects[index].xcodeProject = nil
            }
        }
        if projects != previous, let encoded = try? JSONEncoder().encode(projects) { projectsData = encoded }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func disconnect() {
        if let saved = savedProject {
            guard let encoded = try? JSONEncoder().encode(savedProjects.filter { $0.id != saved.id }) else { return }
            projectsData = encoded
            DeveloperCredentials.forget(server: saved.credentialAccount)
        }
        activeProjectID = ""
        token = ""
        session.disconnect()
        selectedJob = nil
        log = ""
    }

    private func chooseCheckout() {
        let panel = NSOpenPanel()
        panel.title = "Open a Git Checkout"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            pane = .changes
            Task { await loadCheckout(url) }
        }
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = "Import an Xcode Archive"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Developer/Xcode/Archives", directoryHint: .isDirectory)
        if let type = UTType(filenameExtension: "xcarchive") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url, url.pathExtension == "xcarchive" else { return }
        archive = url
        archiveTarget = activeArchiveTarget
        pane = .xcode
        pane = .xcode
        archiveCommit = nil
        archiveCheckout = nil
    }

    private func importArchive(_ url: URL) {
        guard let api, project?.canImportArchive == true, !jobBusy else { return }
        session.jobActivity = "Uploading archive"
        Task {
            uploadProgress = 0
            defer { session.jobActivity = nil; uploadProgress = nil }
            do {
                let job = try await api.importArchive(url) { progress in uploadProgress = progress }
                guard session.isCurrent(api) else { return }
                session.record(job)
                selectedJob = job.id
                log = ""
                pane = .activity
                await session.refreshJobs()
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func loadCheckout(_ url: URL, preferredCommit: String? = nil, reportMismatch: Bool = true) async {
        guard !gitBusy else { return }
        session.gitBusy = true
        defer { session.gitBusy = false }
        do {
            let info = try await Task.detached(priority: .userInitiated) {
                try DeveloperGit.inspect(url)
            }.value
            if let project, info.slug.caseInsensitiveCompare(project.slug) != .orderedSame {
                if reportMismatch {
                    alert = "This folder belongs to \(info.slug). Choose a checkout of \(project.slug), or add it as a separate project."
                }
                return
            }
            if checkout?.path != info.path { commitMessage = "" }
            checkout = info
            checkoutRevision = UUID()
            savedCheckout = info.path.path
            if matchesProject, let index = savedProjects.firstIndex(where: { $0.id.uuidString == activeProjectID }) {
                var projects = savedProjects
                projects[index].checkoutPath = info.path.path
                if let encoded = try? JSONEncoder().encode(projects) { projectsData = encoded }
            }
            if let preferredCommit {
                if info.commits.contains(where: { $0.id == preferredCommit }) {
                    selectedCommit = preferredCommit
                } else {
                    selectedCommit = ""
                    alert = "The archive commit is outside the current branch’s recent history. Check out the archived branch and open the checkout again."
                }
            } else if !info.commits.contains(where: { $0.id == selectedCommit }) {
                selectedCommit = info.commits.first?.id ?? ""
            }
        } catch {
            alert = error.localizedDescription
        }
    }

    private func pendingPushCount(_ checkout: DeveloperCheckout) -> Int {
        guard !checkout.branch.isEmpty else { return 0 }
        if case let .counts(ahead, _) = checkout.branchSync { return ahead }
        return checkout.unpushed.count
    }

    private var gitActivityBar: some View {
        HStack(spacing: 8) {
            if gitBusy {
                ProgressView().controlSize(.small)
                Text(session.gitActivity ?? "Inspecting checkout…").fontWeight(.medium)
                if let fetchCancellation {
                    Button("Cancel Fetch") {
                        fetchCancellation.cancel()
                        self.fetchCancellation = nil
                        session.gitActivity = "Cancelling fetch…"
                    }
                }
            } else if let gitResult {
                Label(gitResult.text, systemImage: gitResult.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(gitResult.failed ? Color.orange : Color.secondary)
                    .lineLimit(2).help(gitResult.text)
                Button { self.gitResult = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Dismiss Git status").accessibilityLabel("Dismiss Git status")
            } else if let originError {
                Label("Origin check failed · \(originError)", systemImage: "exclamationmark.circle")
                    .lineLimit(2).foregroundStyle(.orange).help(originError)
            }
            Spacer(minLength: 0)
            if let checkout, pendingPushCount(checkout) > 0 {
                let count = pendingPushCount(checkout)
                Button { pane = .history(.outgoing) } label: {
                    Label(count == 1 ? "1 Commit Waiting to Push" : "\(count) Commits Waiting to Push", systemImage: "arrow.up.circle.fill")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.bordered)
                .tint(.accentColor)
                .help("Inspect commits and edit the latest commit message")
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func conflictBar(_ checkout: DeveloperCheckout) -> some View {
        HStack {
            Label("Resolve Conflicts", systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold)
            Text("\(checkout.changes.filter(\.isConflicted).count) unresolved").foregroundStyle(.secondary)
            Spacer()
            Button("Show Working Copy") { pane = .changes }
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    private func gitOperationBar(_ operation: DeveloperGitOperation) -> some View {
        HStack(spacing: 8) {
            Label("\(operation.title) in progress", systemImage: "arrow.triangle.branch")
                .font(.subheadline.weight(.semibold))
            if checkout?.changes.contains(where: \.isConflicted) == true {
                Text("Resolve and stage conflicts to continue.").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Button("Show Conflicts") { pane = .changes }
            }
            Spacer(minLength: 4)
            Button("Abort…") {
                confirmGit(.finish(operation, abort: true), title: "Abort \(operation.title.lowercased())?",
                           message: "Git will restore the state from before this operation and remove its conflict edits.",
                           button: "Abort \(operation.title)", destructive: true)
            }.disabled(gitBusy)
            Button("Continue") { runGit(.finish(operation, abort: false)) }
                .buttonStyle(.borderedProminent)
                .disabled(gitBusy || checkout?.changes.contains(where: \.isConflicted) == true)
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    @ViewBuilder
    private func gitReferenceGroups(_ checkout: DeveloperCheckout) -> some View {
        if !checkout.additionalRemotes.isEmpty {
            DisclosureGroup("Other Remotes", isExpanded: $showOtherRemotes) {
                ForEach(checkout.additionalRemotes) { remote in
                    DisclosureGroup(remote.id) {
                        if remote.branches.isEmpty { Text("Fetch to see branches").font(.caption).foregroundStyle(.secondary) }
                        ForEach(remote.branches, id: \.self) { branch in
                            let name = "\(remote.id)/\(branch)"
                            let reference = "refs/remotes/\(name)"
                            sidebarRow(branch, icon: "arrow.triangle.branch", target: .history(.remoteReference(name)))
                                .contextMenu {
                                    Button("New Local Branch Here…") { showGitForm(.branch(reference)) }
                                        .disabled(gitBusy || checkout.operation != nil)
                                    Button("Merge into \(checkout.branch)…") { confirmIntegration(.merge, reference: reference, label: name) }
                                        .disabled(gitBusy || checkout.operation != nil || checkout.branch.isEmpty)
                                    Button("Rebase onto This…") { confirmIntegration(.rebase, reference: reference, label: name) }
                                        .disabled(gitBusy || checkout.operation != nil || checkout.branch.isEmpty)
                                    Button("Copy Branch Name") { copyText(name) }
                                }
                        }
                    }.padding(.leading, 8)
                }
            }.font(.subheadline).padding(.horizontal, 8).padding(.vertical, 4)
        }
        if !checkout.tags.isEmpty {
            DisclosureGroup("Tags", isExpanded: $showTags) {
                ForEach(checkout.tags, id: \.self) { name in
                    sidebarRow(name, icon: "tag", target: .history(.tag(name)))
                        .contextMenu {
                            Button("Copy Tag Name") { copyText(name) }
                            Button("Push Tag to Origin…") {
                                confirmGit(.pushTag(name), title: "Push tag to origin?", message: "Publish \(name) on \(checkout.slug).", button: "Push Tag")
                            }.disabled(gitBusy)
                            Button("Delete Local Tag…", role: .destructive) {
                                confirmGit(.deleteTag(name), title: "Delete local tag?", message: "Remove \(name) from this checkout.",
                                           button: "Delete Tag", destructive: true)
                            }.disabled(gitBusy)
                        }
                }
            }.font(.subheadline).padding(.horizontal, 8).padding(.vertical, 4)
        }
        if !checkout.stashes.isEmpty {
            DisclosureGroup("Stashes", isExpanded: $showStashes) {
                ForEach(checkout.stashes, id: \.ref) { stash in
                    sidebarRow(stash.title, icon: "tray.full", target: .history(.stash(stash)))
                        .contextMenu {
                            Button("Apply Stash") { runGit(.useStash(stash, .apply)) }
                                .disabled(gitBusy || checkout.operation != nil)
                            Button("Pop Stash") { runGit(.useStash(stash, .pop)) }
                                .disabled(gitBusy || checkout.operation != nil)
                            Button("Drop Stash…", role: .destructive) {
                                confirmGit(.useStash(stash, .drop), title: "Drop stash?", message: stash.title,
                                           button: "Drop Stash", destructive: true)
                            }.disabled(gitBusy)
                        }
                }
            }.font(.subheadline).padding(.horizontal, 8).padding(.vertical, 4)
        }
        if !checkout.submodules.isEmpty {
            DisclosureGroup("Submodules", isExpanded: $showSubmodules) {
                ForEach(checkout.submodules) { module in
                    Menu {
                        Button(module.status == "-" ? "Initialize Submodule" : "Update to Recorded Commit") { runGit(.updateSubmodule(module)) }
                            .disabled(gitBusy || checkout.operation != nil)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([checkout.path.appendingPathComponent(module.id)])
                        }.disabled(module.status == "-")
                    } label: {
                        Label(module.id, systemImage: "shippingbox").lineLimit(1).truncationMode(.middle)
                    }.menuStyle(.borderlessButton).help(module.id)
                }
            }.font(.subheadline).padding(.horizontal, 8).padding(.vertical, 4)
        }
    }

    private func showGitForm(_ form: GitForm) {
        gitFormName = ""
        if case let .rename(name) = form { gitFormName = name }
        gitFormMessage = ""
        gitForm = form
    }

    private func gitFormSheet(_ form: GitForm) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(form.title).font(.title3.bold())
            switch form {
            case .branch, .rename, .tag:
                TextField(form.title == "Create Tag" ? "Tag name" : "Branch name", text: $gitFormName).textFieldStyle(.roundedBorder)
            case .stash:
                Text("Save staged, unstaged, and untracked files to a local stash.").foregroundStyle(.secondary)
            }
            if case .tag = form {
                TextField("Annotation (optional)", text: $gitFormMessage).textFieldStyle(.roundedBorder)
            }
            if case .stash = form {
                TextField("Stash message (optional)", text: $gitFormMessage).textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { gitForm = nil }.keyboardShortcut(.cancelAction)
                Button(form.title) {
                    let name = gitFormName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let message = gitFormMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                    gitForm = nil
                    switch form {
                    case let .branch(start): runGit(.createBranch(name, start))
                    case let .rename(old): runGit(.renameBranch(old, name))
                    case let .tag(commit): runGit(.createTag(name, message, commit))
                    case .stash: runGit(.saveStash(message))
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(gitBusy || (form.title != "Stash Working Changes" && gitFormName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(20).frame(width: 390)
    }

    private func confirmGit(_ action: GitAction, title: String, message: String, button: String, destructive: Bool = false) {
        guard let checkout else { return }
        gitConfirmation = .init(title: title, message: message, button: button, action: action,
                                expectedHead: checkout.head, expectedPath: checkout.path, destructive: destructive)
    }

    private func confirmIntegration(_ operation: DeveloperGitOperation, reference: String, label: String) {
        guard let checkout else { return }
        let message: String
        if operation == .rebase {
            message = "Rebase \(checkout.branch) onto \(label). This can rewrite the commit IDs on \(checkout.branch)."
        } else {
            message = "\(operation.title) \(label) on \(checkout.branch)."
        }
        confirmGit(.integrate(operation, reference), title: "\(operation.title)?", message: message, button: operation.title)
    }

    private func handleCommit(_ action: DeveloperCommitAction, _ commit: DeveloperHistoryCommit) {
        let label = String(commit.id.prefix(8))
        switch action {
        case .branch: showGitForm(.branch(commit.id))
        case .tag: showGitForm(.tag(commit.id))
        case .checkout:
            confirmGit(.checkoutCommit(commit.id), title: "Check out commit?", message: "Check out \(label) with a detached HEAD.", button: "Check Out")
        case .cherryPick: confirmIntegration(.cherryPick, reference: commit.id, label: label)
        case .revert: confirmIntegration(.revert, reference: commit.id, label: label)
        case .editMessage: loadOutgoingCommitMessage(commit.id)
        }
    }

    private func loadOutgoingCommitMessage(_ id: String) {
        guard let checkout, checkout.head == id, checkout.unpushed.contains(id), !gitBusy else { return }
        Task {
            do {
                let details = try await Task.detached { try DeveloperGit.commitDetails(id, at: checkout.path) }.value
                guard self.checkout?.path == checkout.path, self.checkout?.head == id else { return }
                outgoingCommitEdit = .init(id: id, path: checkout.path, message: details.message)
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func editOutgoingCommitSheet(_ edit: OutgoingCommitEdit) -> some View {
        let message = Binding(get: { outgoingCommitEdit?.message ?? "" }, set: { outgoingCommitEdit?.message = $0 })
        let trimmed = edit.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Edit Commit Message").font(.title3.bold())
            Text("This updates commit \(edit.id.prefix(7)) and gives it a new commit ID.")
                .foregroundStyle(.secondary)
            TextEditor(text: message)
                .font(.body.monospaced()).padding(4).frame(minHeight: 145)
                .border(.quaternary)
                .accessibilityLabel("Commit message")
                .disabled(gitBusy)
            if let error = edit.error {
                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                if gitBusy {
                    ProgressView("Updating commit…").controlSize(.small)
                }
                Spacer()
                Button("Cancel") { outgoingCommitEdit = nil }.keyboardShortcut(.cancelAction).disabled(gitBusy)
                Button("Save Message") {
                    guard checkout?.path == edit.path, checkout?.head == edit.id else {
                        outgoingCommitEdit = nil
                        alert = "The checkout changed. Open the commit again."
                        return
                    }
                    outgoingCommitEdit?.error = nil
                    runGit(.editMessage(trimmed))
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || gitBusy)
            }
        }
        .padding(18).frame(width: 450)
    }

    private func handleWorkingCopy(_ action: DeveloperWorkingCopyAction) {
        switch action {
        case let .stage(changes, staged): runGit(.setStaged(staged, changes))
        case let .hunk(change, staged, index, patch): runGit(.hunk(index, patch, change, staged))
        case let .fileHistory(path):
            if let head = checkout?.head { pane = .history(.file(path, start: head)) }
        case let .discard(change):
            confirmGit(.discard(change), title: "Discard unstaged changes?", message: "Restore \(change.path) from the Git index.",
                       button: "Discard Changes", destructive: true)
        case let .conflict(change, ours):
            let rebase = checkout?.operation == .rebase
            let side = rebase ? (ours ? "Upstream" : "Replayed") : (ours ? "Current" : "Incoming")
            confirmGit(.chooseConflictSide(change, ours), title: "Use the \(side.lowercased()) version?",
                       message: "Replace the unresolved version of \(change.path) and stage the resolution.",
                       button: "Use \(side) Version", destructive: true)
        case let .commit(message, amend):
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if amend {
                confirmGit(.commit(text, true), title: "Amend the current commit?",
                           message: "This replaces HEAD with a new commit ID using the current message and staged files.", button: "Amend Commit")
            } else { runGit(.commit(text, false)) }
        }
    }

    private enum GitAction: Sendable {
        case refresh, fetch, fetchAll, pull(DeveloperGitOperation?), push(DeveloperPushPlan)
        case setStaged(Bool, [DeveloperChange]), discard(DeveloperChange), hunk(Int, String, DeveloperChange, Bool)
        case chooseConflictSide(DeveloperChange, Bool)
        case commit(String, Bool)
        case editMessage(String)
        case switchBranch(String, trackingRemote: Bool), createBranch(String, String?), renameBranch(String, String), deleteBranch(String)
        case checkoutCommit(String), createTag(String, String, String), deleteTag(String), pushTag(String)
        case saveStash(String), useStash(DeveloperStash, DeveloperGit.StashAction), updateSubmodule(DeveloperSubmodule)
        case integrate(DeveloperGitOperation, String), finish(DeveloperGitOperation, abort: Bool)

        var isFetch: Bool {
            switch self {
            case .fetch, .fetchAll: true
            default: false
            }
        }

        var progressTitle: String {
            switch self {
            case .refresh: "Refreshing checkout…"
            case .fetch, .fetchAll: "Fetching from GitHub…"
            case .pull(.merge): "Pulling and merging…"
            case .pull(.rebase): "Pulling and rebasing…"
            case .pull: "Pulling from GitHub…"
            case .push, .pushTag: "Pushing to GitHub…"
            case .commit: "Saving commit…"
            case .editMessage: "Updating commit message…"
            case .chooseConflictSide: "Resolving conflict…"
            case let .integrate(operation, _): "Starting \(operation.title.lowercased())…"
            case let .finish(operation, abort): "\(abort ? "Aborting" : "Continuing") \(operation.title.lowercased())…"
            default: "Updating checkout…"
            }
        }

        var resultTitle: String? {
            switch self {
            case .fetch, .fetchAll: "Fetch"
            case .pull: "Pull"
            case .push: "Push"
            case .editMessage: "Commit message update"
            case .finish, .integrate: "Git operation"
            default: nil
            }
        }

        func execute(at checkout: DeveloperCheckout, cancellation: CommandCancellation? = nil,
                     onProgress: ((String) -> Void)? = nil) throws {
            switch self {
            case .refresh: break
            case .fetch: try DeveloperGit.fetch(checkout, cancellation: cancellation, onProgress: onProgress)
            case .fetchAll: try DeveloperGit.fetch(checkout, all: true, cancellation: cancellation, onProgress: onProgress)
            case let .pull(operation): try DeveloperGit.pull(checkout, integrating: operation)
            case let .push(plan): try DeveloperGit.push(checkout, plan: plan)
            case let .setStaged(staged, changes): try DeveloperGit.setStaged(staged, changes: changes, at: checkout)
            case let .discard(change): try DeveloperGit.discard(change, at: checkout)
            case let .chooseConflictSide(change, ours): try DeveloperGit.chooseConflictSide(change, ours: ours, at: checkout)
            case let .hunk(index, patch, change, staged): try DeveloperGit.applyHunk(index, from: patch, to: change, staged: staged, at: checkout)
            case let .commit(message, amend): try DeveloperGit.commit(message, amend: amend, at: checkout)
            case let .editMessage(message): try DeveloperGit.editOutgoingMessage(message, at: checkout)
            case let .switchBranch(name, track): try DeveloperGit.switchBranch(name, trackingRemote: track, at: checkout)
            case let .createBranch(name, start): try DeveloperGit.createBranch(name, at: checkout, start: start)
            case let .renameBranch(name, replacement): try DeveloperGit.renameBranch(name, to: replacement, at: checkout)
            case let .deleteBranch(name): try DeveloperGit.deleteBranch(name, at: checkout)
            case let .checkoutCommit(id): try DeveloperGit.checkoutCommit(id, at: checkout)
            case let .createTag(name, message, commit): try DeveloperGit.createTag(name, message: message, at: commit, in: checkout)
            case let .deleteTag(name): try DeveloperGit.deleteTag(name, at: checkout)
            case let .pushTag(name): try DeveloperGit.pushTag(name, at: checkout)
            case let .saveStash(message): try DeveloperGit.saveStash(message, at: checkout)
            case let .useStash(stash, action): try DeveloperGit.useStash(stash, action: action, at: checkout)
            case let .updateSubmodule(module): try DeveloperGit.updateSubmodule(module, at: checkout)
            case let .integrate(operation, revision): try DeveloperGit.integrate(operation, revision: revision, at: checkout)
            case let .finish(operation, abort): try DeveloperGit.finish(operation, abort: abort, at: checkout)
            }
        }
    }

    private func preparePush() {
        guard let checkout, !gitBusy else { return }
        let savedProject = matchesProject ? project : nil
        let connectedAPI = matchesProject ? api : nil
        let options = DeveloperPushOptions(checkVersions: checkPushVersions, warnAboutMonitoring: warnAboutMonitoredPushes,
                                           integrateFeedCommits: integrateFeedCommits)
        gitResult = nil
        session.gitActivity = "Checking push…"
        session.gitBusy = true

        Task {
            defer { session.gitActivity = nil; session.gitBusy = false }
            do {
                var freshProject: DeveloperProject?
                if let connectedAPI, options.checkVersions || options.warnAboutMonitoring {
                    freshProject = try? await connectedAPI.project()
                }
                let currentProject = freshProject ?? savedProject
                let serverSettingsCurrent = connectedAPI == nil || freshProject != nil
                let review = try await Task.detached(priority: .userInitiated) {
                    try DeveloperPushReview.prepare(checkout: checkout, project: currentProject, options: options,
                                                    serverSettingsCurrent: serverSettingsCurrent)
                }.value
                let plan = review.plan
                await refreshAfterPushReview(checkout)
                guard self.checkout?.path == checkout.path, self.checkout?.head == plan.head,
                      self.checkout?.branch == plan.branch, connectedAPI.map(session.isCurrent) != false else { return }
                pendingPush = PushReview(plan: plan, checkout: checkout.path, message: review.message)
            } catch {
                await refreshAfterPushReview(checkout)
                if self.checkout?.path == checkout.path { alert = error.localizedDescription }
            }
        }
    }

    private func refreshAfterPushReview(_ reviewed: DeveloperCheckout) async {
        let updated = await Task.detached { try? DeveloperGit.inspect(reviewed.path) }.value
        guard let updated, checkout?.path == reviewed.path else { return }
        checkout = updated
        checkoutRevision = UUID()
    }

    private func observeCheckoutHead() async {
        guard let path = checkout?.path else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard !gitBusy, let before = checkout, before.path == path else { continue }
            let head = await Task.detached(priority: .utility) { try? DeveloperGit.checkoutHead(at: path) }.value
            guard !Task.isCancelled, !gitBusy, checkout?.path == path,
                  checkout?.branch == before.branch, checkout?.head == before.head, let head else { continue }
            if head.branch != before.branch || head.commit != before.head { runGit(.refresh) }
        }
    }

    private func runGit(_ action: GitAction) {
        guard let checkout, !gitBusy else { return }
        originProbe?.cancel()
        let cancellation = action.isFetch ? CommandCancellation() : nil
        fetchCancellation = cancellation
        gitResult = nil
        session.gitActivity = action.progressTitle
        session.gitBusy = true
        Task {
            defer { session.gitActivity = nil; session.gitBusy = false; fetchCancellation = nil }
            do {
                let result = await Task.detached(priority: .userInitiated) {
                    Result {
                        try action.execute(at: checkout, cancellation: cancellation) { detail in
                            Task { @MainActor in
                                guard let cancellation, fetchCancellation === cancellation else { return }
                                session.gitActivity = detail
                            }
                        }
                    }
                }.value
                if cancellation != nil {
                    fetchCancellation = nil
                    session.gitActivity = "Refreshing branch status…"
                }
                let info = try await Task.detached(priority: .userInitiated) { try DeveloperGit.inspect(checkout.path) }.value
                let actionError: String?
                let cancelled: Bool
                switch result {
                case .success: actionError = nil; cancelled = false
                case .failure(is CancellationError): actionError = nil; cancelled = true
                case let .failure(error): actionError = error.localizedDescription; cancelled = false
                }
                guard self.checkout?.path == checkout.path else { return }
                self.checkout = info
                checkoutRevision = UUID()
                if cancelled {
                    gitResult = ("Fetch cancelled", false)
                } else if action.isFetch, let actionError {
                    gitResult = ("Fetch failed · \(actionError)", true)
                } else if let title = action.resultTitle {
                    let failed = actionError != nil
                    let outcome = info.changes.contains(where: \.isConflicted) ? "needs conflict resolution"
                        : failed ? "failed" : "complete"
                    if case let .push(plan) = action, plan.replayFrom != nil, !failed {
                        gitResult = ("Pushed after integrating ShipHook appcast updates", false)
                    } else {
                        gitResult = ("\(title) \(outcome)", failed)
                    }
                }
                if let actionError {
                    if case .editMessage = action {
                        outgoingCommitEdit?.error = actionError
                    } else if !action.isFetch && info.changes.contains(where: \.isConflicted) {
                        pane = .changes
                    } else if !action.isFetch {
                        alert = actionError
                    }
                } else {
                    if action.isFetch && !cancelled { originFailure = nil }
                    if case .commit = action { commitMessage = "" }
                    if case .editMessage = action { outgoingCommitEdit = nil }
                }
                if actionError == nil {
                    if case .saveStash = action { showStashes = true }
                    if case .createTag = action { showTags = true }
                }
                if case let .history(.stash(stash)) = pane, !info.stashes.contains(where: { $0.id == stash.id }) {
                    pane = .history(.head)
                }
                if case let .history(.tag(tag)) = pane, !info.tags.contains(tag) { pane = .history(.head) }
                if case let .history(.local(branch)) = pane, !info.localBranches.contains(branch) { pane = .history(.head) }
                if info.branch != checkout.branch {
                    commitMessage = ""
                    if case .history = pane { pane = .history(.head) }
                }
                if info.branch != checkout.branch || !info.commits.contains(where: { $0.id == selectedCommit })
                    || (info.head != checkout.head && selectedCommit == checkout.commits.first?.id) {
                    selectedCommit = info.commits.first?.id ?? ""
                }
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func canSubmit(_ action: DeveloperJobAction) -> Bool {
        guard !jobBusy, !gitBusy, matchesProject, let project, let checkout,
              checkout.trackingHead != nil, !selectedCommit.isEmpty, !checkout.unpushed.contains(selectedCommit) else { return false }
        if action == .preview {
            return project.supportsPreviewBuilds == true && project.testBranches.contains(checkout.branch)
        }
        guard project.setupNotice == nil else { return false }
        return action.isPrivateBuild && project.testBranches.contains(checkout.branch)
    }

    private func makeRequest(_ action: DeveloperJobAction) -> DeveloperJobRequest? {
        guard canSubmit(action), let project, let checkout else { return nil }
        return DeveloperJobRequest(repositoryID: project.id, branch: checkout.branch, commit: selectedCommit, action: action)
    }

    private func releaseBlocker(_ project: DeveloperProject) -> String? {
        guard project.canPublish else { return "This connection needs publish access. Request it in Server Status." }
        if let notice = project.setupNotice { return notice }
        if connectionBusy || jobBusy { return "Wait for the current ShipHook request to finish." }
        if project.supportsReleaseSource != true, legacyReleaseCommit(project) == nil {
            return "Update ShipHook Server to publish directly from GitHub. With this server, open the linked checkout on \(project.releaseBranch) and select its current remote commit."
        }
        return nil
    }

    private func legacyReleaseCommit(_ project: DeveloperProject) -> String? {
        guard matchesProject, let checkout, checkout.branch == project.releaseBranch,
              !selectedCommit.isEmpty, checkout.remoteHead == selectedCommit else { return nil }
        return selectedCommit
    }

    private func prepareRelease(_ action: DeveloperJobAction) {
        guard let project, releaseBlocker(project) == nil, !resolvingReleaseSource else { return }
        releaseSourceError = nil
        if project.supportsReleaseSource != true {
            guard let commit = legacyReleaseCommit(project) else { return }
            reviewRelease(.init(repositoryID: project.id, branch: project.releaseBranch, commit: commit, action: action), project: project)
            return
        }
        guard let api else { return }
        resolvingReleaseSource = true
        Task {
            defer { resolvingReleaseSource = false }
            do {
                let source = try await api.releaseSource()
                guard session.isCurrent(api), self.project?.id == project.id else { return }
                let request = DeveloperJobRequest(repositoryID: project.id, branch: source.branch, commit: source.commit, action: action)
                reviewRelease(request, project: project, sourceSubject: source.subject)
            } catch {
                if session.isCurrent(api) { releaseSourceError = error.localizedDescription; pane = .build }
            }
        }
    }

    private func reviewRelease(_ request: DeveloperJobRequest, project: DeveloperProject,
                               agentRequest: DeveloperReleaseRequest? = nil, sourceSubject: String? = nil) {
        releasePreview = nil
        releaseApprovalError = nil
        pendingRelease = ReleaseDraft(request: request, projectSlug: project.slug,
                                      publishesSparkleFeed: project.publishesSparkleFeed != false,
                                      agentRequest: agentRequest, sourceSubject: sourceSubject)
    }

    private func inspectRelease(_ request: DeveloperJobRequest) async -> DeveloperReleasePreview {
        guard let project, project.id == request.repositoryID, let checkout, matchesProject else {
            return DeveloperReleasePreview(notesSource: "The build Mac determines the version and release notes from the approved GitHub commit.")
        }
        return await Task.detached(priority: .userInitiated) {
            DeveloperGit.releasePreview(for: request, project: project, checkout: checkout)
        }.value
    }

    private func loadRecentReleases() async {
        recentReleases = nil
        guard let api, project?.supportsReleaseQueries == true else { return }
        let releases = try? await api.releases()
        if !Task.isCancelled, session.isCurrent(api) { recentReleases = releases }
    }

    private func declineRelease(_ draft: ReleaseDraft) {
        guard let request = draft.agentRequest else { return }
        do {
            try request.remove()
            session.refreshReleaseRequests(for: request.projectID)
            pendingRelease = nil
        } catch {
            releaseApprovalError = error.localizedDescription
        }
    }

    private func approveRelease(_ draft: ReleaseDraft) {
        guard let api, let project, project.id == draft.request.repositoryID, !jobBusy, !approvingRelease else { return }
        approvingRelease = true
        releaseApprovalError = nil
        session.jobActivity = "Approving release"
        Task {
            defer { approvingRelease = false; session.jobActivity = nil }
            do {
                if project.supportsReleaseSource == true {
                    let source = try await api.releaseSource()
                    guard source.branch == draft.request.branch, source.commit == draft.request.commit else {
                        throw DeveloperJobError("The release branch moved on GitHub. Close this review and open a new one.")
                    }
                }
                if let request = draft.agentRequest {
                    let current = try await api.project()
                    guard current.canPublish, current.id == draft.request.repositoryID, current.releaseBranch == draft.request.branch else {
                        throw DeveloperJobError("The connection no longer has permission to publish this release.")
                    }
                    try await request.authenticate()
                    guard let saved = savedProject, saved.id == request.projectID,
                          saved.agentAccess == true, saved.agentPermissions?.publishing == true, request.isPending() else {
                        throw DeveloperJobError("The release request or project access changed. Open a new review.")
                    }
                }
                guard session.isCurrent(api) else { throw DeveloperJobError("The active connection changed. Open a new release review.") }
                try await submitAndShow(draft.request, api: api)
                if let request = draft.agentRequest {
                    try? request.remove()
                    session.refreshReleaseRequests(for: request.projectID)
                }
                pendingRelease = nil
            } catch {
                releaseApprovalError = error.localizedDescription
            }
        }
    }

    private func enqueue(_ input: DeveloperJobRequest) {
        guard let api, !jobBusy, project?.id == input.repositoryID else { return }
        session.jobActivity = "Submitting build"
        Task {
            defer { session.jobActivity = nil }
            do {
                try await submitAndShow(input, api: api)
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func submitAndShow(_ input: DeveloperJobRequest, api: DeveloperAPI) async throws {
        let job = try await api.submit(input)
        guard session.isCurrent(api) else { return }
        session.record(job)
        selectedJob = job.id
        log = ""
        pane = .activity
        await session.refreshJobs()
    }

    private func refreshLog() async {
        guard let job = activeJob, let api else { log = ""; return }
        let tail = (try? await api.log(for: job)) ?? ""
        if !Task.isCancelled, selectedJob == job.id, session.isCurrent(api) { log = tail }
    }

    private func download(_ job: DeveloperJob) {
        guard let api, !jobBusy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        let name = project?.name.replacingOccurrences(of: "/", with: "-") ?? "ShipHook"
        let suffix = job.request.commit.isEmpty ? String(job.id.uuidString.prefix(8)) : String(job.request.commit.prefix(7))
        panel.nameFieldStringValue = "\(name)-\(suffix).zip"
        guard panel.runModal() == .OK, let destination = panel.url, !jobBusy, session.isCurrent(api) else { return }
        session.jobActivity = "Downloading app"
        Task {
            defer { session.jobActivity = nil }
            do {
                try await api.download(job, to: destination)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                alert = error.localizedDescription
            }
        }
    }
}

private extension DeveloperJob.State {
    var symbol: String {
        switch self {
        case .queued: "clock"
        case .running: "arrow.trianglehead.clockwise"
        case .completed: "checkmark.circle.fill"
        case .skipped: "minus.circle"
        case .cancelled: "stop.circle"
        case .failed: "xmark.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .queued, .skipped, .cancelled: .secondary
        case .running: .accentColor
        case .completed: .green
        case .failed: .red
        }
    }
}

private struct DeveloperTitlebarAccessory<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> Anchor { Anchor(content) }
    func updateNSView(_ anchor: Anchor, context: Context) { anchor.host.rootView = content }
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.attach(to: nil) }

    final class Anchor: NSView {
        let host: NSHostingView<Content>
        private let accessory = NSTitlebarAccessoryViewController()
        private weak var attachedWindow: NSWindow?

        init(_ content: Content) {
            host = TitlebarHostingView(rootView: content)
            super.init(frame: .zero)
            host.frame.size = NSSize(width: 48, height: DeveloperToolbarButtonStyle.height)
            accessory.view = host
            accessory.layoutAttribute = .right
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach(to: window)
        }

        func attach(to window: NSWindow?) {
            guard attachedWindow !== window else { return }
            if let previous = attachedWindow,
               let index = previous.titlebarAccessoryViewControllers.firstIndex(where: { $0 === accessory }) {
                previous.removeTitlebarAccessoryViewController(at: index)
            }
            attachedWindow = window
            window?.addTitlebarAccessoryViewController(accessory)
        }
    }
}

private final class TitlebarHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

private struct DeveloperToolbarClearance: ViewModifier {
    @State private var inset: CGFloat = 0

    func body(content: Content) -> some View {
        content.padding(.top, inset)
            .background(alignment: .topLeading) {
                DeveloperTitlebarMeasurement(inset: $inset).frame(width: 0, height: 0)
            }
    }
}

private struct DeveloperTitlebarMeasurement: NSViewRepresentable {
    @Binding var inset: CGFloat

    func makeNSView(context: Context) -> MeasurementView { MeasurementView() }

    func updateNSView(_ view: MeasurementView, context: Context) {
        view.update = { height in
            if inset != height { inset = height }
        }
        view.measure()
    }

    final class MeasurementView: NSView {
        var update: ((CGFloat) -> Void)?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.contentLayoutRect, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.measure() }
            }
            measure()
        }

        override func layout() {
            super.layout()
            measure()
        }

        func measure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                // A split pane can already start below the toolbar. Reserve only its actual overlap.
                let top = convert(bounds, to: nil).maxY
                update?(max(0, top - window.contentLayoutRect.maxY))
            }
        }
    }
}

private struct DeveloperToolbarButtonStyle: ButtonStyle {
    static let width: CGFloat = 28
    static let height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Interaction(configuration: configuration)
    }

    private struct Interaction: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background(
                    Color.primary.opacity(isEnabled ? (configuration.isPressed ? 0.12 : hovered ? 0.07 : 0) : 0),
                    in: .rect(cornerRadius: 5)
                )
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.38)
                .onHover { hovered = $0 }
        }
    }
}

private struct DeveloperToolbarProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            Capsule().fill(Color.secondary.opacity(0.18))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor)
                        .frame(width: geometry.size.width * (configuration.fractionCompleted ?? 0))
                }
        }
        .frame(height: 2)
    }
}
