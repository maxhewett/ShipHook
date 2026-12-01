import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct ShipHookDeveloperApp: App {
    @NSApplicationDelegateAdaptor(ArchiveHandoffDelegate.self) private var handoff
    @StateObject private var session = DeveloperSession()

    #if DEBUG && SHIPHOOK_MEDIA
    init() { NSApplication.shared.appearance = NSAppearance(named: .aqua) }
    #endif

    var body: some Scene {
        Window("ShipHook Developer", id: "developer") {
            DeveloperView(handoff: handoff, session: session)
                .frame(minWidth: 830, minHeight: 570)
                #if DEBUG && SHIPHOOK_MEDIA
                .preferredColorScheme(.light)
                .allowsHitTesting(false)
                #endif
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        #if DEBUG && SHIPHOOK_MEDIA
        .defaultSize(width: 1050, height: 730)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        #else
        .defaultSize(width: 1050, height: 685)
        #endif

        #if !(DEBUG && SHIPHOOK_MEDIA)
        ShipHookMenuBar(status: session.menuBarStatus) { activity in
            DeveloperMenu(activity: activity)
        }
        #endif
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
        self.jobs = jobs
        runJobID = runningJob?.id
        runStage = runningJob?.stage
        runPhase = runningJob.map { _ in .building }
        runStatus = runningJob?.stage?.title ?? "Ready"
    }
    #endif

    func connect(api: DeveloperAPI, project: DeveloperProject, jobs: [DeveloperJob]) {
        if let current = self.api, current.server != api.server || self.project?.id != project.id {
            trackInBackground(current)
        }
        backgroundTasks.removeValue(forKey: api.token)?.cancel()
        backgroundJobs.removeValue(forKey: api.token)
        disconnect()
        self.api = api
        self.project = project
        self.jobs = jobs
        lastProjectRefresh = Date()
        projectRefreshError = nil
        if runPhase == nil && !hasLaunchedApp {
            runStatus = "Ready"
            runJobID = nil
        }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.pollingInterval {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                await self?.refreshJobs()
                await self?.refreshProjectIfDue()
            }
        }
    }

    func disconnect() {
        pollingTask?.cancel()
        pollingTask = nil
        latestRefresh = nil
        api = nil
        project = nil
        jobs = []
        refreshError = nil
        projectRefreshError = nil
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
                projectRefreshError = nil
            }
        } catch {
            if isCurrent(api), !Task.isCancelled { projectRefreshError = error.localizedDescription }
            throw error
        }
    }

    private func refreshProjectIfDue() async {
        guard !Task.isCancelled, Date().timeIntervalSince(lastProjectRefresh) >= 15 else { return }
        try? await refreshProject()
    }

    func refreshJobs() async {
        guard let api, !Task.isCancelled else { return }
        let refresh = UUID()
        latestRefresh = refresh
        do {
            let latest = try await api.jobs()
            guard !Task.isCancelled, latestRefresh == refresh else { return }
            jobs = latest
            refreshError = nil
        } catch {
            if !Task.isCancelled, latestRefresh == refresh { refreshError = error.localizedDescription }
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
        backgroundJobs[api.token] = jobs.filter { !$0.state.isFinished }
        backgroundTasks[api.token] = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do {
                    try await Task.sleep(for: .seconds(3))
                    let unfinished = try await api.jobs().filter { !$0.state.isFinished }
                    try Task.checkCancellation()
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

    private func updateMenuBarActivity() {
        let allJobs = jobs + backgroundJobs.values.flatMap { $0 }
        let activity: String?
        if let jobActivity {
            activity = jobActivity
        } else if refreshError != nil && jobs.contains(where: { !$0.state.isFinished }) {
            activity = "Waiting for build status"
        } else if allJobs.contains(where: { $0.state == .running }) {
            activity = "Build running"
        } else if allJobs.contains(where: { $0.state == .queued }) {
            activity = "Build queued"
        } else if connectionBusy {
            activity = "Connecting"
        } else if gitBusy {
            activity = "Working with Git"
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

private struct SavedDeveloperProject: Codable, Identifiable {
    var id: UUID
    var server: String
    var projectID: String
    var name: String
    var checkoutPath: String? = nil
    var slug: String? = nil
    var iconDataURL: String? = nil
    var dismissedXcodeSetup: Bool? = nil

    var credentialAccount: String { "project:" + id.uuidString }
}

@MainActor
struct DeveloperView: View {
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
    }

    private struct SetupDraft: Sendable {
        let folder: URL
        let owner: String
        let repository: String
        let branch: String
        let schemes: [String]
        let suggestedScheme: String?
    }

    private struct ReleaseDraft {
        let request: DeveloperJobRequest
        let commitTitle: String
        let projectSlug: String
        let publishesSparkleFeed: Bool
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

    @ObservedObject var handoff: ArchiveHandoffDelegate
    @ObservedObject var session: DeveloperSession
    @AppStorage("DeveloperServerURL") private var legacyAddress = ""
    @AppStorage("DeveloperSavedProjects") private var projectsData = Data()
    @AppStorage("DeveloperSavedServers") private var serversData = Data()
    @AppStorage("DeveloperActiveProject") private var activeProjectID = ""
    @AppStorage("DeveloperCheckoutPath") private var savedCheckout = ""
    @State private var pane: WorkspacePane = .changes
    @State private var showProjectSwitcher = false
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
    @State private var sourceIcon: (request: IconRequest, dataURL: String)?
    @State private var xcodeHandoffResult: (request: XcodeHandoffRequest, schemes: [DeveloperXcodeHandoff.Scheme])?
    @State private var enablingXcodeHandoff = false
    @State private var githubDetails: DeveloperGitHubDetails?
    @State private var archive: URL?
    @State private var archiveProjectID: UUID?
    @State private var archiveCommit: String?
    @State private var archiveCheckout: URL?
    @State private var uploadProgress: Double?
    @State private var selectedCommit = ""
    @State private var selectedJob: UUID?
    @State private var log = ""
    @State private var editConnection = false
    @State private var enablingRun = false
    @State private var showPush = false
    @State private var pendingRelease: ReleaseDraft?
    @State private var alert: String?

    private var api: DeveloperAPI? { session.api }
    private var project: DeveloperProject? { session.project }
    private var jobs: [DeveloperJob] { session.jobs }
    private var connectionBusy: Bool { session.connectionBusy }
    private var gitBusy: Bool { session.gitBusy }
    private var jobBusy: Bool { session.jobActivity != nil }
    private var activeJob: DeveloperJob? { jobs.first(where: { $0.id == selectedJob }) }
    private var projectArchive: URL? {
        guard archiveProjectID == nil || archiveProjectID == savedProject?.id else { return nil }
        return archive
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
        return .init(checkout: checkout.path, branch: checkout.branch, head: checkout.head, trackingHead: checkout.trackingHead)
    }

    private var checkedBranchSync: DeveloperBranchSync? {
        originCheck?.request == originCheckRequest ? originCheck?.status : nil
    }

    private func monitorOrigin() async {
        guard let request = originCheckRequest, let checkout else { return }
        while !Task.isCancelled {
            let cancellation = CommandCancellation()
            let result = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) {
                    try? DeveloperGit.checkOrigin(checkout, cancellation: cancellation)
                }.value
            } onCancel: {
                cancellation.cancel()
            }
            guard !Task.isCancelled, request == originCheckRequest else { return }
            originCheck = result.map { (request, $0) }
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
        }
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

    var body: some View {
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
                    repositoryControls(project)
                        .buttonStyle(DeveloperToolbarButtonStyle())
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .task(id: iconRequest) { await resolveProjectIcon() }
        .task(id: xcodeHandoffRequest) { await checkXcodeHandoff() }
        #if !(DEBUG && SHIPHOOK_MEDIA)
        .task(id: originCheckRequest) { await monitorOrigin() }
        #endif
        .onChange(of: project?.iconDataURL) { _, icon in
            if let icon, currentSourceIcon == nil { rememberIcon(icon) }
        }
        .onChange(of: session.runError) { _, error in
            if let error {
                alert = error
                session.runError = nil
            }
        }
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
        .confirmationDialog("Push the current commit?", isPresented: $showPush, titleVisibility: .visible) {
            Button("Push to GitHub") { runGit(.push) }
        } message: {
            Text("Push \(checkout?.head.prefix(7) ?? "") to origin/\(checkout?.branch ?? "").")
        }
        .confirmationDialog(pendingRelease?.request.action.title ?? "Publish release", isPresented: Binding(get: { pendingRelease != nil }, set: { if !$0 { pendingRelease = nil } }), titleVisibility: .visible, presenting: pendingRelease) { draft in
            Button(draft.request.action.title, role: .destructive) { enqueue(draft.request) }
        } message: { draft in
            Text("""
            \(draft.request.commit.prefix(7)) · \(draft.commitTitle)
            Build from \(draft.request.branch) and publish a \(draft.request.action.rawValue) release for \(draft.projectSlug) on GitHub\(draft.publishesSparkleFeed ? " and Sparkle" : "").
            """)
        }
        .sheet(item: $gitForm) { form in gitFormSheet(form) }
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
            let candidates = savedProjects.filter { $0.checkoutPath == source.path }
            let owner = candidates.first { $0.id == savedProject?.id } ?? (candidates.count == 1 ? candidates.first : savedProject)
            archiveProjectID = owner?.id
            if let owner, owner.id != savedProject?.id {
                alert = "The archive is ready in \(owner.name). Switch to that project to send it."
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
                xcodeProductName: "Tidal Notes")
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

            pane = .xcode
            await checkXcodeHandoff()
            guard xcodeHandoffSchemes?.contains(where: { !$0.isConfigured }) == true else {
                throw DeveloperJobError("The demo checkout is missing its Xcode Archive scheme.")
            }
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-xcode")

            var run = DeveloperJob(id: UUID(), request: .init(repositoryID: project.id, branch: "main", commit: base, action: .workingCopy),
                createdAt: Date(), state: .running, detail: "Archiving Tidal Notes with Xcode", version: nil, stage: .archiving)
            selectedJob = run.id
            pane = .activity
            log = "[git] Checked out main at \(base.prefix(7))\n[git] Applied the current working copy in an isolated checkout\n[archive] Archiving Tidal Notes with Xcode"
            session.loadMediaFixture(project: project, jobs: [run, release], runningJob: run)
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-running")

            run.state = .completed
            run.detail = "Signed and notarized ZIP ready"
            run.version = "2.4.1"
            run.hasDownload = true
            run.stage = nil
            log += "\n[sign] Signed with Developer ID\n[notary] Accepted · stapled ticket\n[export] Private ZIP ready to download and launch"
            session.loadMediaFixture(project: project, jobs: [run, release])
            try await MediaCapture.settle()
            try MediaCapture.screenshot("developer-result")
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
            Text(enablingRun ? "Enable Run" : "Connect to ShipHook")
                .font(.largeTitle.bold())
            Text(enablingRun
                 ? "Choose this project in your browser and enable “Allow running uncommitted source on the build Mac.”"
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
                        beginBrowserSignIn()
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
                    Button("Back", role: .cancel) { editConnection = false; enablingRun = false }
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
        toolbarButton("Run Working Copy", icon: "play.fill") {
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
        .keyboardShortcut("r", modifiers: .command)
        .help(project.canRunWorkingCopy == false ? "Enable Run with browser approval" :
                "Build, sign, notarize, and launch the current working copy (⌘R)")
        .accessibilityLabel(project.canRunWorkingCopy == false ? "Enable Run" : "Run Working Copy")
        .disabled(project.canRunWorkingCopy == nil || gitBusy || jobBusy || connectionBusy
                  || session.runPhase != nil || session.hasLaunchedApp
                  || (project.canRunWorkingCopy == true && (!matchesProject || project.setupNotice != nil)))

        toolbarButton("Stop Run", icon: "stop.fill") { session.stopRun() }
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop Run (⌘.)")
            .disabled(!session.canStopRun)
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
        if let id = session.runJobID {
            Button {
                selectedJob = id
                log = ""
                pane = .activity
            } label: {
                runStatusLabel(project: project, subtitle: subtitle)
            }
            .help(subtitle)
            .accessibilityHint("Open the run log")
        } else {
            runStatusLabel(project: project, subtitle: subtitle)
                .help(subtitle)
        }
    }

    private func runStatusLabel(project: DeveloperProject, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(project.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            HStack(spacing: 4) {
                if session.runPhase == .stopping {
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
        if session.runStatus != "Ready" { return session.runStatus }
        if project.canRunWorkingCopy == nil { return "Update the build Mac" }
        if project.canRunWorkingCopy == false { return "Approve Run in your browser" }
        if project.setupNotice != nil { return "Signing setup required" }
        return matchesProject ? "Ready to run" : "Open a checkout to run"
    }

    private func workspace(_ project: DeveloperProject) -> some View {
        NavigationSplitView {
            workspaceSidebar(project)
                .navigationSplitViewColumnWidth(min: 210, ideal: 248, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if let operation = checkout?.operation {
                    gitOperationBar(operation)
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
        VStack(alignment: .leading, spacing: 0) {
            projectSwitcher(project)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            serverBadge(project)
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
                    sidebarRow("Build & Release", icon: "shippingbox", target: .build)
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

    private func serverBadge(_ project: DeveloperProject) -> some View {
        let mode = project.serverStatus?.mode
        let offline = session.projectRefreshError != nil
        return Button {
            pane = .serverStatus
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(offline ? Color.orange : mode == .monitoring ? .green : mode == .paused ? .orange : .secondary)
                    .frame(width: 7, height: 7)
                Text(offline ? "Server Status Unavailable" : "Managed · " + (mode?.title ?? "Connected"))
                    .lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Open the project’s status on the build Mac")
    }

    private func serverStatusView(_ project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Build Server", systemImage: "server.rack").font(.title3.bold())
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { try? await session.refreshProject() }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                if let url = api?.server {
                    serverStatusRow("Server") { Link(url.absoluteString, destination: url).lineLimit(1) }
                }
                serverStatusRow("Integration") { Text("Managed by ShipHook") }
                serverStatusRow("Local checkout") {
                    if let checkout, matchesProject {
                        Text(checkout.path.lastPathComponent).lineLimit(1).help(checkout.path.path)
                    } else {
                        Button("Link Checkout…", action: chooseCheckout).disabled(gitBusy || connectionBusy)
                    }
                }
                serverStatusRow("Release branch") { Text(project.releaseBranch) }
                if let scheme = project.xcodeScheme, !scheme.isEmpty {
                    serverStatusRow("Xcode scheme") { Text(scheme) }
                }
                if let status = project.serverStatus {
                    serverStatusRow("Release mode") { Text(status.mode.title) }
                    if let activity = status.activity {
                        serverStatusRow("Server activity") { Text(activity.capitalized) }
                    }
                    if let lastCheck = status.lastCheck {
                        serverStatusRow("Last check") { Text(lastCheck, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let lastBuild = status.lastBuild {
                        serverStatusRow("Last successful build") { Text(lastBuild, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let sha = status.lastBuiltCommit {
                        serverStatusRow("Last built commit") { Text(String(sha.prefix(7))).monospaced() }
                    }
                }
            }
            if let summary = project.serverStatus?.summary {
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            } else if project.serverStatus == nil {
                Text("Update ShipHook on the build Mac to see monitoring and build status.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let error = session.projectRefreshError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()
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

    private func projectSwitcher(_ project: DeveloperProject) -> some View {
        Button {
            projectSearch = ""
            showProjectSwitcher.toggle()
        } label: {
            HStack(spacing: 10) {
                projectGlyph(name: project.name, iconDataURL: currentSourceIcon ?? savedProject?.iconDataURL ?? project.iconDataURL, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.headline).lineLimit(1)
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
        .accessibilityValue(project.name)
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .popover(isPresented: $showProjectSwitcher, arrowEdge: .bottom) {
            projectPicker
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

    private var projectPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Projects").font(.headline)
            let query = projectSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let projects = savedProjects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .filter { query.isEmpty || [$0.name, $0.slug ?? "", $0.server].contains { $0.localizedCaseInsensitiveContains(query) } }
            TextField("Find a project or server", text: $projectSearch)
                .textFieldStyle(.roundedBorder)
                .focused($projectSearchFocused)
                .onSubmit {
                    guard !query.isEmpty, let target = projects.first, target.id != savedProject?.id,
                          !connectionBusy, !gitBusy, !jobBusy else { return }
                    showProjectSwitcher = false
                    Task { await openSavedProject(target) }
                }
            if projects.isEmpty {
                Text(query.isEmpty ? "No saved projects" : "No matching projects")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(projects) { saved in
                            let active = saved.id == savedProject?.id
                            Button {
                                showProjectSwitcher = false
                                Task { await openSavedProject(saved) }
                            } label: {
                                HStack(spacing: 9) {
                                    projectGlyph(name: saved.name, iconDataURL: saved.iconDataURL, size: 29)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(saved.name).fontWeight(active ? .semibold : .regular).lineLimit(1)
                                        Text([saved.slug, saved.server].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    if active { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                }
                                .padding(7)
                                .background(active ? Color.accentColor.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .disabled(active || connectionBusy || gitBusy || jobBusy)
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
                toolbarButton("Pull from Origin", icon: sync?.hasIncoming == true ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line",
                              highlighted: sync?.hasIncoming == true) { runGit(.pull) }
                    .disabled(gitBusy || checkout.branch.isEmpty || !canPull(from: sync, checkout: checkout))
                    .help(sync?.hasIncoming == true ? "Updates available. Pull from origin." : "Pull from origin using fast-forward only")
                toolbarButton("Push to Origin", icon: "arrow.up.to.line") { showPush = true }
                    .disabled(gitBusy || checkout.branch.isEmpty || !checkout.unpushed.contains(checkout.head))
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
        .overlay(alignment: .bottom) {
            if gitBusy { Circle().fill(.tint).frame(width: 3, height: 3).padding(.bottom, 3).allowsHitTesting(false) }
        }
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
        case .localOnly: return "\(branch) has no branch on origin"
        case nil: return "Fetch to check \(branch) against origin"
        }
    }

    private func canPull(from sync: DeveloperBranchSync?, checkout: DeveloperCheckout) -> Bool {
        switch sync {
        case let .counts(ahead, behind) where ahead > 0 && behind > 0: false
        case .localOnly: false
        case .counts, .remoteUpdated: true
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
            if let checkout {
                workspaceScroll { githubView(checkout, project: project) }
                    .task(id: checkoutRevision) { await loadGitHubDetails(checkout, project: project) }
            }
            else { workspaceScroll { openCheckoutCard } }
        case .build:
            workspaceScroll { buildPane(project) }
        case .xcode:
            workspaceScroll { archivePane(project) }
        case .activity:
            activityWorkspace
        case .serverStatus:
            workspaceScroll { serverStatusView(project) }
        }
    }

    private func workspaceScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
        }
    }

    private var activityWorkspace: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Build Activity").font(.title3.bold())
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await session.refreshJobs(); await refreshLog() }
                }
                .disabled(api == nil)
            }
            .padding(14)
            Divider()
            if let refreshError = session.refreshError {
                Label(refreshError, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .padding(12)
            }
            if jobs.isEmpty {
                ContentUnavailableView("No Builds Yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Request a build in Build & Release."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(jobs) { job in
                                Button {
                                    if selectedJob != job.id { log = "" }
                                    selectedJob = job.id
                                } label: { activityRow(job) }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selectedJob == job.id ? .isSelected : [])
                            }
                        }
                        .padding(8)
                    }
                    .frame(minWidth: 165, idealWidth: 200, maxWidth: 275)
                    workspaceScroll {
                        if let job = activeJob { jobView(job) }
                        else { ContentUnavailableView("Select a Build", systemImage: "terminal") }
                    }
                    .frame(minWidth: 230)
                }
            }
        }
    }

    private func activityRow(_ job: DeveloperJob) -> some View {
        let selected = pane == .activity && selectedJob == job.id
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: job.state.symbol)
                .foregroundStyle(job.state.tint)
                .frame(width: 17)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.request.action.title).font(.subheadline.bold())
                Text(job.request.archiveName ?? "\(job.request.branch) · \(job.request.commit.prefix(7))")
                    .lineLimit(1)
                Text(job.state.rawValue.capitalized)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(11)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04),
                    in: .rect(cornerRadius: 12))
        .contentShape(.rect(cornerRadius: 12))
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
        if let notice = project.setupNotice {
            VStack(alignment: .leading, spacing: 10) {
                Label(notice, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                Button("Refresh Build Settings") {
                    Task {
                        do { try await session.refreshProject() }
                        catch { alert = error.localizedDescription }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSection()
        }
        if let checkout, matchesProject {
            buildActions(checkout, project: project)
        } else {
            if let checkout {
                Label("The open checkout is \(checkout.slug). This project builds from \(project.slug).",
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
            openCheckoutCard
        }
        if let recent = jobs.first {
            VStack(alignment: .leading, spacing: 8) {
                Label("Latest Build", systemImage: recent.state.symbol)
                    .font(.headline)
                Text(recent.detail).foregroundStyle(.secondary)
                Button("View Build") {
                    if selectedJob != recent.id { log = "" }
                    selectedJob = recent.id
                    pane = .activity
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSection()
        }
    }

    @ViewBuilder
    private func buildActions(_ checkout: DeveloperCheckout, project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Build from Source", systemImage: "hammer").font(.headline)
            LabeledContent("Branch", value: checkout.branch.isEmpty ? "Detached HEAD" : checkout.branch)
            Picker("Commit", selection: $selectedCommit) {
                if selectedCommit.isEmpty { Text("Choose a commit").tag("") }
                ForEach(checkout.commits) { commit in
                    Text("\(commit.id.prefix(7))  \(commit.title)").tag(commit.id)
                }
            }
            if checkout.branch.isEmpty {
                Text("Switch to a branch in Git to build from source.").foregroundStyle(.secondary)
            } else if checkout.unpushed.contains(selectedCommit) {
                HStack {
                    Text("Push this commit to origin/\(checkout.branch) before building.").foregroundStyle(.secondary)
                    Button("Open Working Copy") { pane = .changes }
                }
            } else if !project.testBranches.contains(checkout.branch) {
                Text("Test branches: \(project.testBranches.joined(separator: ", ")).").foregroundStyle(.secondary)
            }
            HStack {
                if project.setupNotice != nil && project.supportsPreviewBuilds == true {
                    previewButton.buttonStyle(.borderedProminent)
                } else {
                    Button("Build for Testing", systemImage: "hammer.fill") {
                        if let request = makeRequest(.test) { enqueue(request) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit(.test))
                    if project.supportsPreviewBuilds == true {
                        previewButton.buttonStyle(.bordered)
                    }
                }
                if jobBusy { ProgressView().controlSize(.small) }
            }
            Text(project.setupNotice != nil && project.supportsPreviewBuilds == true
                 ? "Preview builds use ad hoc signing and return a private ZIP for development."
                 : "Build for Testing returns a private, signed and notarized app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()

        if project.canPublish {
            VStack(alignment: .leading, spacing: 12) {
                Label(project.publishesSparkleFeed == false ? "Publish to GitHub" : "Publish to GitHub and Sparkle", systemImage: "shippingbox").font(.headline)
                if project.releaseBranch != checkout.branch || checkout.remoteHead != selectedCommit {
                    Text("Select the current remote commit on \(project.releaseBranch) to publish.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Publish Beta…") { prepareRelease(.beta) }.disabled(!canSubmit(.beta))
                    Button("Publish Stable…") { prepareRelease(.stable) }.disabled(!canSubmit(.stable))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSection()
        }
    }

    private var previewButton: some View {
        Button("Build Preview", systemImage: "hammer") {
            if let request = makeRequest(.preview) { enqueue(request) }
        }
        .disabled(!canSubmit(.preview))
        .help("Archive a pushed commit and download a private development build signed ad hoc")
    }

    @ViewBuilder
    private func archivePane(_ project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Xcode Archive", systemImage: "archivebox").font(.headline)
            if let archive = projectArchive {
                Text(archive.lastPathComponent).font(.subheadline.bold()).textSelection(.enabled)
                if let archiveCommit { Text("Source commit \(archiveCommit.prefix(7))").font(.caption).monospaced() }
                HStack {
                    if project.canImportArchive {
                        Button("Send Archive for Testing") { importArchive(archive) }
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
                    Button("Clear") { self.archive = nil; archiveCommit = nil; archiveCheckout = nil; archiveProjectID = nil }
                        .disabled(jobBusy)
                }
                if let uploadProgress { ProgressView("Uploading archive", value: uploadProgress) }
            } else {
                Text("Import an existing .xcarchive for a private signed and notarized test build.")
                    .foregroundStyle(.secondary)
                Button("Choose Archive…", systemImage: "archivebox", action: chooseArchive)
                    .buttonStyle(GlassActionButtonStyle())
                    .disabled(!project.canImportArchive || jobBusy)
            }
            if !project.canImportArchive {
                Text("Ask for archive upload access when connecting this project, or build from source.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Xcode Integration", systemImage: "hammer").font(.headline)
                Spacer()
                if showXcodeSetupBadge {
                    xcodeSetupBadge
                    Button(action: dismissXcodeSetupBadge) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Dismiss Setup Badge").accessibilityLabel("Dismiss Setup Badge")
                }
            }
            xcodeHandoffControls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()
    }

    @ViewBuilder
    private var xcodeHandoffControls: some View {
        if xcodeHandoffRequest == nil {
            Text("Link the local checkout to enable Archive handoff.").foregroundStyle(.secondary)
            Button("Link Checkout…", systemImage: "folder", action: chooseCheckout)
                .buttonStyle(GlassActionButtonStyle())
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
                    .buttonStyle(GlassActionButtonStyle())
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

    @ViewBuilder
    private func githubView(_ checkout: DeveloperCheckout, project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("GitHub", systemImage: "arrow.up.right.square").font(.headline)
            if githubDetails == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking GitHub…").foregroundStyle(.secondary)
                }
            } else if let pr = githubDetails?.pullRequest {
                Link("#\(pr.number) \(pr.title)", destination: pr.url)
                if let review = pr.reviewDecision, !review.isEmpty {
                    Text(review.replacingOccurrences(of: "_", with: " ").capitalized)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array((pr.statusCheckRollup ?? []).enumerated()), id: \.offset) { _, check in
                    LabeledContent(check.id, value: check.result.replacingOccurrences(of: "_", with: " ").capitalized)
                        .font(.caption)
                }
            } else if matchesProject, let url = compareURL(checkout, base: project.releaseBranch) {
                Link("Compare Branch and Open Pull Request…", destination: url)
            } else {
                Text("Pull request details come from your GitHub CLI session.").foregroundStyle(.secondary)
            }
            if let lastRelease = githubDetails?.lastRelease, let releaseChanges = githubDetails?.releaseChanges, !releaseChanges.isEmpty {
                DisclosureGroup("Changes since \(lastRelease)") { console(releaseChanges, height: 155) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()
    }

    private func loadGitHubDetails(_ checkout: DeveloperCheckout, project: DeveloperProject) async {
        githubDetails = nil
        let details = await Task.detached(priority: .userInitiated) {
            DeveloperGit.githubDetails(for: checkout, releaseTagPrefix: project.releaseTagPrefix)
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

    private func jobView(_ job: DeveloperJob) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(job.request.action.title).font(.title2.bold())
                    Label(job.state.rawValue.capitalized, systemImage: job.state.symbol)
                        .foregroundStyle(job.state.tint)
                    Text(job.detail).textSelection(.enabled)
                }
                Spacer()
                if job.hasDownload {
                    Button("Download App…", systemImage: "arrow.down.circle") { download(job) }
                        .buttonStyle(.borderedProminent)
                        .disabled(jobBusy)
                }
                if !job.state.isFinished { ProgressView().controlSize(.small) }
            }
            if let version = job.version {
                LabeledContent("Version", value: version)
            }
            if let archiveName = job.request.archiveName {
                LabeledContent("Archive", value: archiveName)
            } else {
                LabeledContent("Source", value: "\(job.request.branch) · \(job.request.commit.prefix(7))")
            }
            LabeledContent("Submitted") { Text(job.createdAt, format: .dateTime.month().day().hour().minute()) }
            if !log.isEmpty {
                Label("Build Log", systemImage: "terminal").font(.headline)
                console(log, height: 300)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSection()
    }

    private func console(_ content: String, height: CGFloat) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(content)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .fixedSize(horizontal: true, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 6))
    }

    @ViewBuilder
    private var savedProjectButtons: some View {
        ForEach(savedProjects) { saved in
            Button {
                Task { await openSavedProject(saved) }
            } label: {
                if saved.id == savedProject?.id, project != nil {
                    Label(saved.name, systemImage: "checkmark")
                } else {
                    Text(saved.name)
                }
            }
            .help(saved.server)
            .disabled(saved.id == savedProject?.id && project != nil)
        }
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

    private func beginBrowserSignIn(setup: DeveloperProjectSetup? = nil, checkoutURL: URL? = nil) {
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
                let signIn = try await DeveloperAPI.beginBrowserSignIn(address: serverAddress, setup: setup)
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
                        try await finishConnection(api, checkoutURL: checkoutURL)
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

    private func finishConnection(_ api: DeveloperAPI, checkoutURL: URL? = nil) async throws {
        async let projectResponse = api.project()
        async let jobsResponse = api.jobs()
        let (project, jobs) = try await (projectResponse, jobsResponse)
        try Task.checkCancellation()
        let normalizedAddress = api.server.absoluteString
        var projects = savedProjects
        let existing = projects.firstIndex { $0.server == normalizedAddress && $0.projectID == project.id }
        let previousPath = existing.flatMap { projects[$0].checkoutPath }
        let reusablePath = checkout?.slug.caseInsensitiveCompare(project.slug) == .orderedSame ? checkout?.path.path : nil
        let localPath = checkoutURL?.path ?? previousPath ?? reusablePath
        let saved = SavedDeveloperProject(id: existing.map { projects[$0].id } ?? UUID(), server: normalizedAddress,
                                          projectID: project.id, name: project.name, checkoutPath: localPath, slug: project.slug,
                                          iconDataURL: existing.flatMap { projects[$0].iconDataURL } ?? project.iconDataURL,
                                          dismissedXcodeSetup: existing.flatMap { projects[$0].dismissedXcodeSetup })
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
        session.connect(api: api, project: project, jobs: jobs)
        selectedJob = jobs.first?.id
        log = ""
        token = ""
        editConnection = false
        enablingRun = false
        showGuidedSetup = false
        pane = checkoutURL == nil ? .changes : .build

        if let localPath {
            checkout = nil
            await loadCheckout(URL(fileURLWithPath: localPath, isDirectory: true))
        } else if checkout?.slug.caseInsensitiveCompare(project.slug) != .orderedSame {
            checkout = nil
        }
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
        archiveProjectID = savedProject?.id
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

    private func gitOperationBar(_ operation: DeveloperGitOperation) -> some View {
        HStack(spacing: 8) {
            Label("\(operation.title) in progress", systemImage: "arrow.triangle.branch")
                .font(.subheadline.weight(.semibold))
            if checkout?.changes.contains(where: \.isConflicted) == true {
                Text("Resolve and stage conflicts to continue.").font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        }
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
            let side = ours ? "Ours" : "Theirs"
            confirmGit(.chooseConflictSide(change, ours), title: "Use \(side.lowercased())?",
                       message: "Replace the unresolved version of \(change.path) with Git’s \(side.lowercased()) side.",
                       button: "Use \(side)", destructive: true)
        case let .commit(message, amend):
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if amend {
                confirmGit(.commit(text, true), title: "Amend the current commit?",
                           message: "This replaces HEAD with a new commit ID using the current message and staged files.", button: "Amend Commit")
            } else { runGit(.commit(text, false)) }
        }
    }

    private enum GitAction: Sendable {
        case refresh, fetch, fetchAll, pull, push
        case setStaged(Bool, [DeveloperChange]), discard(DeveloperChange), hunk(Int, String, DeveloperChange, Bool)
        case chooseConflictSide(DeveloperChange, Bool)
        case commit(String, Bool)
        case switchBranch(String, trackingRemote: Bool), createBranch(String, String?), renameBranch(String, String), deleteBranch(String)
        case checkoutCommit(String), createTag(String, String, String), deleteTag(String), pushTag(String)
        case saveStash(String), useStash(DeveloperStash, DeveloperGit.StashAction), updateSubmodule(DeveloperSubmodule)
        case integrate(DeveloperGitOperation, String), finish(DeveloperGitOperation, abort: Bool)

        func execute(at checkout: DeveloperCheckout) throws {
            switch self {
            case .refresh: break
            case .fetch: try DeveloperGit.fetch(checkout)
            case .fetchAll: try DeveloperGit.fetch(checkout, all: true)
            case .pull: try DeveloperGit.pull(checkout)
            case .push: try DeveloperGit.push(checkout)
            case let .setStaged(staged, changes): try DeveloperGit.setStaged(staged, changes: changes, at: checkout)
            case let .discard(change): try DeveloperGit.discard(change, at: checkout)
            case let .chooseConflictSide(change, ours): try DeveloperGit.chooseConflictSide(change, ours: ours, at: checkout)
            case let .hunk(index, patch, change, staged): try DeveloperGit.applyHunk(index, from: patch, to: change, staged: staged, at: checkout)
            case let .commit(message, amend): try DeveloperGit.commit(message, amend: amend, at: checkout)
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

    private func runGit(_ action: GitAction) {
        guard let checkout, !gitBusy else { return }
        session.gitBusy = true
        Task {
            defer { session.gitBusy = false }
            do {
                let (info, actionError) = try await Task.detached(priority: .userInitiated) {
                    let failure: String?
                    do { try action.execute(at: checkout); failure = nil }
                    catch { failure = error.localizedDescription }
                    return (try DeveloperGit.inspect(checkout.path), failure)
                }.value
                guard self.checkout?.path == checkout.path else { return }
                self.checkout = info
                checkoutRevision = UUID()
                if let actionError {
                    if info.operation != nil { pane = .changes }
                    alert = actionError
                } else if case .commit = action { commitMessage = "" }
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
              !selectedCommit.isEmpty, !checkout.unpushed.contains(selectedCommit) else { return false }
        if action == .preview {
            return project.supportsPreviewBuilds == true && project.testBranches.contains(checkout.branch)
        }
        guard project.setupNotice == nil else { return false }
        if action.isPrivateBuild { return project.testBranches.contains(checkout.branch) }
        return project.canPublish && project.releaseBranch == checkout.branch && checkout.remoteHead == selectedCommit
    }

    private func makeRequest(_ action: DeveloperJobAction) -> DeveloperJobRequest? {
        guard canSubmit(action), let project, let checkout else { return nil }
        return DeveloperJobRequest(repositoryID: project.id, branch: checkout.branch, commit: selectedCommit, action: action)
    }

    private func prepareRelease(_ action: DeveloperJobAction) {
        guard let request = makeRequest(action), let project, let checkout,
              let commit = checkout.commits.first(where: { $0.id == request.commit }) else { return }
        pendingRelease = ReleaseDraft(request: request, commitTitle: commit.title, projectSlug: project.slug,
                                      publishesSparkleFeed: project.publishesSparkleFeed != false)
    }

    private func enqueue(_ input: DeveloperJobRequest) {
        guard let api, !jobBusy, project?.id == input.repositoryID else { return }
        session.jobActivity = "Submitting build"
        Task {
            defer { session.jobActivity = nil }
            do {
                let job = try await api.submit(input)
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
