import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum RepositoryPage: String, CaseIterable, Identifiable {
    case status = "Status"
    case builds = "Builds & Releases"
    case configuration = "Settings"

    var id: Self { self }
    var icon: String {
        switch self {
        case .status: "waveform.path"
        case .builds: "shippingbox"
        case .configuration: "gearshape"
        }
    }
}

private enum RepositorySettingsPage: String, CaseIterable, Identifiable {
    case source = "Source"
    case build = "Build"
    case signing = "Signing"
    case publishing = "Publishing"
    case developer = "Developer Access"
    case advanced = "Advanced"

    var id: Self { self }
}

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var repositoryIconCache = RepositoryIconCache()
    @State private var selectedRepositoryID: String?
    @State private var lastTargetByProject: [ShipHookXcodeProject: String] = [:]
    @State private var page: RepositoryPage = .status
    @State private var settingsPage: RepositorySettingsPage = .source
    @State private var search = ""
    @State private var showingAddRepositoryWizard = false
    @State private var siblingAppSource: RepositoryConfiguration?
    @State private var repositoryPendingDeletion: RepositoryConfiguration?
    @State private var publishCandidate: RepositoryConfiguration?
    @State private var confirmingPublishAll = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 205, ideal: 235, max: 300)
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $showingAddRepositoryWizard) {
            AddRepositoryWizard(siblingSource: siblingAppSource) { repositories in
                for repository in repositories {
                    selectedRepositoryID = appState.addRepository(repository)
                }
                search = ""
                page = .status
                appState.saveConfiguration()
            }
            .environmentObject(appState)
        }
        .alert("Remove App from ShipHook?", isPresented: deleteAlertBinding, presenting: repositoryPendingDeletion) { repository in
            Button("Remove App", role: .destructive) { delete(repository: repository) }
            Button("Cancel", role: .cancel) { repositoryPendingDeletion = nil }
        } message: { repository in
            Text("Remove \(repositoryName(repository)) from the build Mac’s configuration?")
        }
        .confirmationDialog("Build and Publish?", isPresented: publishDialogBinding, titleVisibility: .visible,
                            presenting: publishCandidate) { repository in
            Button("Build & Publish") {
                page = .status
                appState.triggerManualPoll(for: repository.id)
            }
        } message: { repository in
            Text("\(repositoryName(repository)) will check \(repository.branch) and publish an eligible build to \(repository.githubOnlyReleases == true ? "GitHub" : "GitHub and Sparkle").")
        }
        .confirmationDialog("Build and Publish All?", isPresented: $confirmingPublishAll, titleVisibility: .visible) {
            Button("Build & Publish All") { appState.triggerManualPollAll() }
        } message: {
            Text("ShipHook will check the configured branches and can publish eligible builds.")
        }
        .onAppear { selectAvailableRepository(appState.configuration.repositories) }
        .onChange(of: appState.configuration.repositories) { _, repositories in selectAvailableRepository(repositories) }
        .onChange(of: selectedRepositoryID, initial: true) { _, id in
            if let repository = appState.configuration.repositories.first(where: { $0.id == id }),
               let project = repository.xcodeProjectGroup {
                lastTargetByProject[project] = repository.id
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeader
            Divider()
            ScrollView {
                if appState.configuration.repositories.isEmpty {
                    Text("No apps configured")
                        .font(.callout).foregroundStyle(.secondary).padding(12)
                } else if sidebarRepositories.isEmpty {
                    Text("No matching apps")
                        .font(.callout).foregroundStyle(.secondary).padding(12)
                } else {
                    sidebarList
                }
            }
            Divider()
            sidebarActions
        }
    }

    private var sidebarHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Apps").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if AppBuildChannel.current == .beta {
                    Label("Beta", systemImage: "flask.fill")
                        .font(.caption.weight(.medium)).foregroundStyle(.orange)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Filter apps", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear Filter")
                }
            }
            .font(.callout)
            .padding(7)
            .background(.primary.opacity(0.055), in: .rect(cornerRadius: 6))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var sidebarRepositories: [RepositoryConfiguration] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return appState.configuration.repositories.filter { repository in
            term.isEmpty || [repositoryName(repository), "\(repository.owner)/\(repository.repo)", repository.branch,
                             repository.xcode?.scheme ?? "", repository.xcodeProjectGroup?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    private var sidebarList: some View {
        let matching = sidebarRepositories
        let visibleGroups = Dictionary(grouping: matching, by: \.xcodeProjectGroup)
        let allGroups = Dictionary(grouping: appState.configuration.repositories, by: \.xcodeProjectGroup)
        return LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(matching) { repository in
                if let project = repository.xcodeProjectGroup, let matches = visibleGroups[project],
                   let targets = allGroups[project], targets.count > 1 {
                    if matches.first?.id == repository.id {
                        let preferred = matches.first { $0.id == lastTargetByProject[project] }
                            ?? matches.first { repositoryName($0) == project.name }
                            ?? repository
                        repositoryRow(preferred, project: project, targets: targets)
                    }
                } else {
                    repositoryRow(repository)
                }
            }
        }
        .padding(7)
    }

    private var sidebarActions: some View {
        HStack {
            Button { showAddApp() } label: { Label("Add App", systemImage: "plus") }
            Spacer()
            Menu {
                Button("Check All on GitHub", systemImage: "arrow.clockwise") { appState.triggerRepositoryInspection() }
                Button("Build & Publish All…", systemImage: "shippingbox") { confirmingPublishAll = true }
                if let url = dashboardURL {
                    Divider()
                    Link(destination: url) { Label("Open Web Dashboard", systemImage: "globe") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Server Actions")
            .help("Server Actions")
            .disabled(appState.configuration.repositories.isEmpty && dashboardURL == nil)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func repositoryRow(
        _ repository: RepositoryConfiguration, project: ShipHookXcodeProject? = nil, targets: [RepositoryConfiguration] = []
    ) -> some View {
        let selected = selectedRepositoryID == repository.id || targets.contains { $0.id == selectedRepositoryID }
        let activeTarget = targets.first { appState.isRepositoryBusy($0.id) }
            ?? targets.first { appState.repoStates[$0.id]?.activity == .failed }
            ?? repository
        let state = appState.repoStates[activeTarget.id] ?? .initial(id: activeTarget.id)
        let status = RepositoryDisplayStatus(activeTarget, state: state)
        let iconTarget = targets.first { repositoryName($0) == project?.name } ?? repository
        return Button {
            selectedRepositoryID = repository.id
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: repositoryIconCache.icon(for: iconTarget))
                    .resizable().frame(width: 26, height: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project?.name ?? repositoryName(repository)).font(.subheadline.weight(selected ? .semibold : .medium))
                        .foregroundStyle(.primary).lineLimit(1)
                    Text(project == nil ? repository.branch : "\(targets.count) targets")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: status.icon)
                    .font(.caption.weight(.medium)).foregroundStyle(status.tint)
                    .help(status.label)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(status.label)
        .help("\(repositoryName(activeTarget)) · \(activeTarget.branch)\n\(state.summary)")
        .contextMenu {
            Button("Add App from This Checkout…", systemImage: "plus.app") { showAddApp(from: repository) }
                .disabled(repository.localCheckoutPath.isEmpty)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if let id = selectedRepositoryID,
           let repository = appState.configuration.repositories.first(where: { $0.id == id }) {
            let binding = repositoryBinding(for: repository)
            let state = appState.repoStates[id] ?? .initial(id: id)
            VStack(spacing: 0) {
                repositoryHeader(binding, state: state)
                Divider()
                pageNavigation
                Divider()
                if page == .configuration {
                    settingsNavigation
                    Divider()
                }
                RepositoryEditor(repository: binding, runtimeState: state, page: page, settingsPage: settingsPage,
                                 onOpenSettings: { destination in
                                     settingsPage = destination
                                     page = .configuration
                                 },
                                 onResetBuildState: { appState.resetBuildState(for: id) },
                                 onDeleteRequested: { repositoryPendingDeletion = repository })
                    .id(id)
                ServerConfigurationFooter()
            }
            .background(Color(nsColor: .windowBackgroundColor))
        } else {
            VStack(spacing: 0) {
                ContentUnavailableView {
                    Label("No Apps Configured", systemImage: "shippingbox")
                } description: {
                    Text("Choose a local checkout to add an app to this build Mac.")
                } actions: {
                    Button("Add App…") { showAddApp() }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                ServerConfigurationFooter()
            }
        }
    }

    private func repositoryBinding(for repository: RepositoryConfiguration) -> Binding<RepositoryConfiguration> {
        Binding(
            get: { appState.configuration.repositories.first { $0.id == repository.id } ?? repository },
            set: { value in
                guard let index = appState.configuration.repositories.firstIndex(where: { $0.id == repository.id }) else { return }
                appState.configuration.repositories[index] = value
            }
        )
    }

    private func repositoryHeader(_ binding: Binding<RepositoryConfiguration>, state: RepositoryRuntimeState) -> some View {
        let repository = binding.wrappedValue
        let status = RepositoryDisplayStatus(repository, state: state)
        let project = repository.xcodeProjectGroup
        let targets = project.map { group in
            appState.configuration.repositories.filter { $0.xcodeProjectGroup == group }
        } ?? []
        return HStack(spacing: 11) {
            Image(nsImage: repositoryIconCache.icon(for: repository))
                .resizable().frame(width: 38, height: 38).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(targets.count > 1 ? project?.name ?? repositoryName(repository) : repositoryName(repository))
                    .font(.title2.weight(.semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    if targets.count > 1 {
                        ShipHookTargetPicker(current: targetOption(repository), targets: targets.map(targetOption)) {
                            selectedRepositoryID = $0
                        }
                    } else {
                        Text("\(repository.owner)/\(repository.repo)")
                    }
                    Image(systemName: "arrow.triangle.branch").accessibilityHidden(true)
                    Text(repository.branch)
                    Text("· \(status.mode)")
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            repositoryActions(binding, status: status)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func targetOption(_ repository: RepositoryConfiguration) -> ShipHookTargetPicker.Target {
        .init(id: repository.id, name: repositoryName(repository), scheme: repository.xcode?.scheme, branch: repository.branch)
    }

    private func repositoryActions(_ binding: Binding<RepositoryConfiguration>, status: RepositoryDisplayStatus) -> some View {
        let repository = binding.wrappedValue
        let busy = appState.isRepositoryBusy(repository.id)
        return HStack(spacing: 7) {
            Button {
                page = .status
                appState.triggerRepositoryInspection(for: repository.id)
            } label: {
                Label("Check GitHub", systemImage: "arrow.clockwise")
            }
            .disabled(busy)
            .help("Check the source branch without starting a build")
            Button {
                publishCandidate = repository
            } label: {
                Label("Build & Publish…", systemImage: "shippingbox")
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || status.isPaused)
            .help(status.isPaused ? "Resume monitoring before publishing" : "Check for an eligible build and publish a release")
            repositoryActionsMenu(binding, status: status)
        }
        .controlSize(.small)
    }

    private func repositoryActionsMenu(_ binding: Binding<RepositoryConfiguration>, status: RepositoryDisplayStatus) -> some View {
        let repository = binding.wrappedValue
        return Menu {
            if let project = repository.xcodeProjectGroup,
               appState.configuration.repositories.filter({ $0.xcodeProjectGroup == project }).count > 1 {
                Button("Check All Targets on GitHub", systemImage: "arrow.clockwise") {
                    page = .status
                    appState.triggerRepositoryInspection(in: project)
                }
            }
            if repository.releaseMode == .automated {
                Button(status.isPaused ? "Resume Monitoring" : "Pause Monitoring", systemImage: status.isPaused ? "play" : "pause") {
                    binding.wrappedValue.isEnabled.toggle()
                    appState.saveConfiguration()
                }
            }
            Button("Add App from This Checkout…", systemImage: "plus.app") { showAddApp(from: repository) }
                .disabled(repository.localCheckoutPath.isEmpty)
            Button("Open Checkout in Finder", systemImage: "folder") {
                let path = (repository.localCheckoutPath as NSString).expandingTildeInPath
                NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
            }
            .disabled(repository.localCheckoutPath.isEmpty)
            if let url = githubURL(for: repository) {
                Link(destination: url) { Label("Open on GitHub", systemImage: "arrow.up.right.square") }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("App Actions").help("App Actions")
    }

    private var pageNavigation: some View {
        HStack(spacing: 4) {
            ForEach(RepositoryPage.allCases) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.subheadline.weight(page == item ? .semibold : .regular))
                        .foregroundStyle(page == item ? Color.primary : Color.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(page == item ? Color.accentColor.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
    }

    private var settingsNavigation: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(RepositorySettingsPage.allCases) { item in
                    Button { settingsPage = item } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(settingsPage == item ? .semibold : .regular))
                            .foregroundStyle(settingsPage == item ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(settingsPage == item ? Color.accentColor.opacity(0.10) : Color.clear, in: .rect(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settingsPage == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    private var dashboardURL: URL? { appState.webDashboardURLString.flatMap(URL.init(string:)) }

    private func githubURL(for repository: RepositoryConfiguration) -> URL? {
        guard !repository.owner.isEmpty, !repository.repo.isEmpty else { return nil }
        return URL(string: "https://github.com")?.appendingPathComponent(repository.owner).appendingPathComponent(repository.repo)
    }

    private func showAddApp(from repository: RepositoryConfiguration? = nil) {
        siblingAppSource = repository
        showingAddRepositoryWizard = true
    }

    private func selectAvailableRepository(_ repositories: [RepositoryConfiguration]) {
        if !repositories.contains(where: { $0.id == selectedRepositoryID }) {
            selectedRepositoryID = repositories.first?.id
        }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(get: { repositoryPendingDeletion != nil }, set: { if !$0 { repositoryPendingDeletion = nil } })
    }

    private var publishDialogBinding: Binding<Bool> {
        Binding(get: { publishCandidate != nil }, set: { if !$0 { publishCandidate = nil } })
    }

    private func delete(repository: RepositoryConfiguration) {
        guard let index = appState.configuration.repositories.firstIndex(where: { $0.id == repository.id }) else { return }
        appState.removeRepositories(atOffsets: IndexSet(integer: index))
        appState.saveConfiguration()
        repositoryPendingDeletion = nil
    }
}

struct ServerConfigurationFooter: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if appState.hasUnsavedChanges || appState.lastGlobalError != nil {
            Divider()
            HStack(spacing: 10) {
                if let error = appState.lastGlobalError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).textSelection(.enabled).lineLimit(2).help(error)
                } else {
                    Label("Unsaved configuration changes", systemImage: "circle.dotted").foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if appState.hasUnsavedChanges {
                    Button("Save Changes") { appState.saveConfiguration() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
            .font(.callout).controlSize(.small)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}

private func repositoryName(_ repository: RepositoryConfiguration) -> String {
    repository.name.isEmpty ? repository.id : repository.name
}

private struct RepositoryDisplayStatus {
    let mode: String
    let isPaused: Bool
    let label: String
    let icon: String
    let tint: Color

    init(_ repository: RepositoryConfiguration, state: RepositoryRuntimeState) {
        isPaused = repository.releaseMode == .automated && !repository.isEnabled
        mode = repository.releaseMode == .manual ? "Manual releases" : (isPaused ? "Paused" : "Monitoring")
        if isPaused && state.activity != .polling && state.activity != .building {
            (label, icon, tint) = ("Paused", "pause.circle.fill", .orange)
            return
        }
        switch state.activity {
        case .polling:
            (label, icon, tint) = ("Checking GitHub", "arrow.clockwise.circle", .blue)
        case .building:
            (label, icon, tint) = state.buildPhase == .queued
                ? ("Queued", "clock", .blue) : ("Building", "gearshape.2.fill", .blue)
        case .succeeded:
            (label, icon, tint) = ("Published", "checkmark.circle.fill", .green)
        case .failed:
            (label, icon, tint) = ("Failed", "exclamationmark.circle.fill", .red)
        case .idle:
            (label, icon, tint) = (mode, repository.releaseMode == .manual ? "hand.raised" : "circle.fill", .secondary)
        }
    }
}

extension View {
    func serverSection() -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(.primary.opacity(0.032), in: .rect(cornerRadius: 7))
    }
}

private final class RepositoryIconCache: ObservableObject {
    private let cache = NSCache<NSString, NSImage>()
    private let resolver = RepositoryIconResolver()

    func icon(for repository: RepositoryConfiguration) -> NSImage {
        let key = cacheKey(for: repository)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }

        let icon = resolver.resolveIcon(for: repository)
        cache.setObject(icon, forKey: key as NSString)
        return icon
    }

    private func cacheKey(for repository: RepositoryConfiguration) -> String {
        [
            repository.id,
            repository.localCheckoutPath,
            repository.xcode?.artifactPath ?? "",
            repository.xcode?.projectPath ?? "",
            repository.xcode?.workspacePath ?? "",
        ].joined(separator: "|")
    }
}

private struct AddRepositoryWizard: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let siblingSource: RepositoryConfiguration?
    let onCreate: ([RepositoryConfiguration]) -> Void

    @State private var localCheckoutPath = ""
    @State private var inspectedCheckoutPath = ""
    @State private var fallbackOwner = ""
    @State private var fallbackRepo = ""
    @State private var fallbackBranch = "main"
    @State private var inspection: ProjectInspectionResult?
    @State private var releaseInspection: ReleaseInspection?
    @State private var selectedSchemes: Set<String> = []
    @State private var sourceBranches: [String: String] = [:]
    @State private var bundleIDs: [String: String] = [:]
    @State private var feedBranch = ""
    @State private var appcastURL = ""
    @State private var autoIncrementBuild = false
    @State private var selectedSigningIdentity = ""
    @State private var selectedDevelopmentTeam = ""
    @State private var codeSignStyle: SigningConfiguration.CodeSignStyle = .automatic
    @State private var notarizationProfile = ""
    @State private var statusMessage = ""
    @State private var showPublishingOptions = false
    @State private var previewTask: Task<Void, Never>?
    @State private var previewMessage: String?
    @State private var errorMessage: String?
    @State private var xcodeSetupError: XcodeTools.SetupError?
    @State private var isInspecting = false

    var body: some View {
        VStack(spacing: 0) {
            Text(siblingSource == nil ? "Add App" : "Add App from This Checkout")
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    sourcePanel
                    if let inspection {
                        reviewPanel(inspection: inspection)
                        releasePanel
                        signingPanel
                    }
                }
                .padding(14)
            }
            Divider()
            HStack {
                if !selectedSchemes.isEmpty {
                    Text("\(selectedSchemes.count) selected")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(selectedSchemes.count > 1 ? "Add \(selectedSchemes.count) Apps" : "Add App") {
                    addRepository()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isInspecting || inspection == nil || selectedSchemes.isEmpty)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 685, height: 540)
        .onDisappear { previewTask?.cancel() }
        .onChange(of: appcastURL) { clearVersionCheck() }
        .onChange(of: feedBranch) { clearVersionCheck() }
        .onChange(of: sourceBranches) { clearVersionCheck() }
        .task {
            guard let siblingSource, localCheckoutPath.isEmpty else { return }
            localCheckoutPath = siblingSource.localCheckoutPath
            fallbackOwner = siblingSource.owner
            fallbackRepo = siblingSource.repo
            fallbackBranch = siblingSource.branch
            if siblingSource.githubOnlyReleases != true { feedBranch = siblingSource.publishingBranch }
            if let signing = siblingSource.signing { signingConfigurationBinding.wrappedValue = signing }
            inspectCheckout()
        }
    }

    private var sourcePanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Choose a Local Checkout", systemImage: "folder").font(.headline)
            HStack(alignment: .bottom) {
                labeledField("Checkout Folder", text: $localCheckoutPath)
                    .onSubmit { if !localCheckoutPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { inspectCheckout() } }
                Button("Browse…") {
                    if let chosen = chooseCheckoutFolder(startingAt: localCheckoutPath) {
                        localCheckoutPath = chosen
                        inspectCheckout()
                    }
                }
                Button(inspection == nil ? "Inspect" : "Inspect Again", action: inspectCheckout)
                    .disabled(localCheckoutPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(isInspecting)
            .onChange(of: localCheckoutPath) { _, path in
                if inspectedCheckoutPath != path {
                    inspection = nil
                    selectedSchemes = []
                    clearVersionCheck()
                    errorMessage = nil
                    xcodeSetupError = nil
                    statusMessage = ""
                }
            }
            if isInspecting {
                ProgressView(statusMessage).controlSize(.small)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            } else if !statusMessage.isEmpty {
                Text(statusMessage).font(.caption).foregroundStyle(.secondary)
            }
            if let xcodeSetupError { xcodeRecoveryActions(xcodeSetupError) }
            if inspection?.owner == nil || inspection?.repo == nil || inspection?.branch == nil || inspection?.branch == "HEAD" {
                DisclosureGroup("GitHub Details and Fallback Branch") {
                    HStack(alignment: .top, spacing: 10) {
                        labeledField("Owner", text: $fallbackOwner)
                        labeledField("Repository", text: $fallbackRepo)
                        labeledField("Branch", text: $fallbackBranch)
                    }
                    .padding(.top, 7)
                }
            }
        }
        .serverSection()
    }

    private func xcodeRecoveryActions(_ error: XcodeTools.SetupError) -> some View {
        HStack {
            switch error {
            case .missingXcode:
                Button("Install Xcode…", action: openXcodeInstaller).buttonStyle(.borderedProminent)
            case let .firstLaunchRequired(installation):
                Button("Open Xcode…") {
                    if !NSWorkspace.shared.open(installation.applicationURL) {
                        errorMessage = "Could not open this Xcode installation."
                    }
                }
                .buttonStyle(.borderedProminent)
            case .invalidInstallation, .invalidOverride:
                EmptyView()
            }
            Button("Choose Xcode…", action: chooseXcode)
        }
    }

    private func reviewPanel(inspection: ProjectInspectionResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Apps to Add", systemImage: "app.badge").font(.headline)
            Text("Select a shared Xcode scheme for each app you want to release.")
                .foregroundStyle(.secondary)
            ForEach(inspection.schemes, id: \.self) { scheme in
                Toggle(isOn: Binding(
                    get: { selectedSchemes.contains(scheme) },
                    set: { selected in
                        if selected { selectedSchemes.insert(scheme) }
                        else { selectedSchemes.remove(scheme) }
                        refreshReleasePreview()
                    }
                )) {
                    Text(scheme)
                    if let product = inspection.appProductsByScheme?[scheme], product != scheme {
                        Text("\(product).app").foregroundStyle(.secondary)
                    }
                    if configuredApp(for: scheme, inspection: inspection) != nil {
                        Text("Already configured on this branch").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if selectedSchemes.contains(scheme) {
                    HStack(alignment: .top) {
                        labeledField("Source Branch for \(scheme)", text: Binding(
                            get: { sourceBranch(for: scheme, inspection: inspection) },
                            set: { sourceBranches[scheme] = $0 }
                        ))
                        labeledField("Bundle ID Override (optional)", text: Binding(
                            get: { bundleIDs[scheme] ?? "" },
                            set: { bundleIDs[scheme] = $0 }
                        ))
                    }
                }
            }
            if !selectedSchemes.isEmpty {
                Text("Leave the bundle ID blank to use the target’s Xcode setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if inspection.schemes.isEmpty {
                Text("Create a shared Archive scheme in Xcode, then inspect this checkout again.")
                    .foregroundStyle(.secondary)
            }
        }
        .serverSection()
    }

    private var releasePanel: some View {
        DisclosureGroup(isExpanded: $showPublishingOptions) {
            VStack(alignment: .leading, spacing: 9) {
                labeledField("Appcast Publishing Branch (optional)", text: $feedBranch)
                Text("Leave blank to use the source branch or an existing app’s publishing branch.")
                    .font(.caption).foregroundStyle(.secondary)
                if let configurations = try? proposedRepositories() {
                    ForEach(configurations, id: \.releaseTagPrefix) { app in
                        summaryRow(app.name, value: "\(app.releaseTagPrefix)<version> · \(app.publishingBranch)")
                    }
                }
                if selectedSchemes.count == 1 {
                    labeledField("Appcast URL", text: $appcastURL)
                    Button("Check Current Versions", action: checkCurrentVersions)
                        .disabled(previewTask != nil)
                }
                Toggle("Auto-increment build number when needed", isOn: $autoIncrementBuild)
                if let previewMessage {
                    Text(previewMessage).font(.caption).foregroundStyle(.secondary)
                }
                if let releaseInspection {
                    summaryRow("Project", value: "\(releaseInspection.projectVersion.marketingVersion) (\(releaseInspection.projectVersion.buildVersion))")
                    summaryRow("Xcode Bundle ID", value: releaseInspection.projectBundleIdentifier ?? "Not set")
                    summaryRow("Latest Appcast Item", value: releaseInspection.latestAppcastItem.map {
                        "\($0.marketingVersion ?? "Unknown") (\($0.buildVersion))"
                    } ?? "No appcast item found")
                }
            }
            .padding(.top, 8)
        } label: {
            Label("Publishing Options", systemImage: "shippingbox").font(.headline)
        }
        .serverSection()
    }

    private var signingPanel: some View {
        SigningOverridesEditor(
            title: "Signing & Notarization",
            signing: signingConfigurationBinding,
            identities: appState.availableSigningIdentities,
            notarizationProfiles: appState.availableNotarizationProfiles,
            onRefreshIdentities: appState.refreshSigningIdentities
        )
    }

    private func inspectCheckout() {
        guard !isInspecting else { return }
        let checkout = localCheckoutPath
        inspectedCheckoutPath = checkout
        isInspecting = true
        errorMessage = nil
        xcodeSetupError = nil
        statusMessage = "Looking for Xcode schemes in this checkout."

        Task {
            defer { isInspecting = false }
            do {
                let result = try await appState.inspectCheckoutInBackground(localCheckoutPath: checkout)
                inspection = result
                sourceBranches = [:]
                bundleIDs = [:]
                if fallbackOwner.isEmpty { fallbackOwner = result.owner ?? "" }
                if fallbackRepo.isEmpty { fallbackRepo = result.repo ?? "" }
                let available = result.schemes.filter { configuredApp(for: $0, inspection: result) == nil }
                let defaultScheme = result.suggestedScheme.flatMap { available.contains($0) ? $0 : nil } ?? available.first
                selectedSchemes = Set(defaultScheme.map { [$0] } ?? [])
                refreshReleasePreview()
                if siblingSource?.signing == nil { applyRecommendedSigningIdentityIfNeeded() }
                if result.schemes.isEmpty {
                    statusMessage = "No shared macOS app schemes found."
                } else if available.isEmpty {
                    statusMessage = "All detected app schemes are already configured on this branch."
                } else {
                    statusMessage = "Select the app schemes to build from this checkout."
                }
            } catch {
                inspection = nil
                selectedSchemes = []
                clearVersionCheck()
                xcodeSetupError = error as? XcodeTools.SetupError
                errorMessage = error.localizedDescription
                statusMessage = xcodeSetupError == nil
                    ? "Inspection failed. Check the folder and Xcode project settings."
                    : "Xcode setup is required."
            }
        }
    }

    private func openXcodeInstaller() {
        let store = URL(string: "macappstore://itunes.apple.com/app/id497799835")!
        let page = URL(string: "https://apps.apple.com/app/xcode/id497799835")!
        if NSWorkspace.shared.open(store) || NSWorkspace.shared.open(page) {
            statusMessage = "After installing Xcode, open it to finish setup, then retry inspection."
        } else {
            errorMessage = "Could not open the Xcode page in the Mac App Store."
        }
    }

    private func chooseXcode() {
        let panel = NSOpenPanel()
        panel.title = "Choose an Xcode Installation"
        panel.prompt = "Use Xcode"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try XcodeTools.setPreferredApplication(url)
            inspectCheckout()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshReleasePreview() {
        clearVersionCheck()
        appcastURL = ""
        guard selectedSchemes.count == 1, let repository = (try? proposedRepositories())?.first else { return }
        appcastURL = repository.sparkle?.appcastURL ?? ""
    }

    private func clearVersionCheck() {
        previewTask?.cancel()
        previewTask = nil
        previewMessage = nil
        releaseInspection = nil
    }

    private func checkCurrentVersions() {
        guard selectedSchemes.count == 1, var repository = (try? proposedRepositories())?.first else { return }
        let url = appcastURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.isEmpty { repository.sparkle?.appcastURL = url }
        releaseInspection = nil
        previewMessage = "Checking Xcode and the appcast…"
        previewTask = Task {
            do {
                let preview = try await appState.inspectReleaseStateInBackground(for: repository)
                guard !Task.isCancelled else { return }
                releaseInspection = preview
                previewMessage = preview == nil ? "Version information is unavailable." : nil
            } catch {
                guard !Task.isCancelled else { return }
                previewMessage = error.localizedDescription
            }
            previewTask = nil
        }
    }

    private func proposedRepositories() throws -> [RepositoryConfiguration] {
        guard let inspection else { return [] }
        var repositories: [RepositoryConfiguration] = []
        for scheme in inspection.schemes where selectedSchemes.contains(scheme) {
            let repository = try appState.makeRepositoryFromInspection(
                localCheckoutPath: localCheckoutPath,
                fallbackOwner: fallbackOwner,
                fallbackRepo: fallbackRepo,
                fallbackBranch: fallbackBranch,
                selectedScheme: scheme,
                inspection: inspection,
                sourceBranch: sourceBranch(for: scheme, inspection: inspection),
                feedBranch: feedBranch,
                useReleaseNamespace: selectedSchemes.count > 1,
                alsoAdding: repositories
            )
            repositories.append(repository)
        }
        return repositories
    }

    private func configuredApp(for scheme: String, inspection: ProjectInspectionResult) -> RepositoryConfiguration? {
        appState.configuredApp(scheme: scheme, owner: inspection.owner ?? fallbackOwner, repo: inspection.repo ?? fallbackRepo,
                               branch: sourceBranch(for: scheme, inspection: inspection))
    }

    private func sourceBranch(for scheme: String, inspection: ProjectInspectionResult) -> String {
        sourceBranches[scheme] ?? siblingSource?.branch
            ?? inspection.branch.flatMap { $0 == "HEAD" || $0.isEmpty ? nil : $0 } ?? fallbackBranch
    }

    private func addRepository() {
        do {
            var repositories = try proposedRepositories()
            let signing = SigningConfiguration(
                developmentTeam: selectedDevelopmentTeam.isEmpty ? nil : selectedDevelopmentTeam,
                codeSignIdentity: selectedSigningIdentity.isEmpty ? nil : selectedSigningIdentity,
                codeSignStyle: codeSignStyle,
                notarizationProfile: notarizationProfile.isEmpty ? nil : notarizationProfile
            )
            for index in repositories.indices {
                if let scheme = repositories[index].xcode?.scheme {
                    let bundleID = try BundleIdentifierOverride.validated(bundleIDs[scheme])
                    repositories[index].xcode?.bundleIdentifierOverride = bundleID
                }
                if repositories.count == 1, !appcastURL.isEmpty {
                    repositories[index].sparkle?.appcastURL = appcastURL
                }
                repositories[index].sparkle?.autoIncrementBuild = autoIncrementBuild
                repositories[index].signing = signing
                if let siblingSource {
                    let sparkleKeys = ["SPARKLE_GENERATE_APPCAST", "SPARKLE_PRIVATE_KEY_PATH", "SPARKLE_KEYCHAIN_ACCOUNT"]
                    repositories[index].environment = siblingSource.environment.filter { sparkleKeys.contains($0.key) }
                    repositories[index].githubTokenEnvVar = siblingSource.githubTokenEnvVar
                }
            }
            for repository in repositories {
                if appState.configuredApp(scheme: repository.xcode?.scheme ?? "", owner: repository.owner,
                                          repo: repository.repo, branch: repository.branch) != nil {
                    throw DeveloperJobError("“\(repository.name)” is already configured on \(repository.branch).")
                }
                try appState.validateReleaseDestination(repository, alsoAdding: repositories)
            }
            onCreate(repositories)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func labeledField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func summaryRow(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }

    private var signingConfigurationBinding: Binding<SigningConfiguration> {
        Binding(
            get: {
                SigningConfiguration(
                    developmentTeam: selectedDevelopmentTeam.isEmpty ? nil : selectedDevelopmentTeam,
                    codeSignIdentity: selectedSigningIdentity.isEmpty ? nil : selectedSigningIdentity,
                    codeSignStyle: codeSignStyle,
                    notarizationProfile: notarizationProfile.isEmpty ? nil : notarizationProfile
                )
            },
            set: { newValue in
                selectedDevelopmentTeam = newValue.developmentTeam ?? ""
                selectedSigningIdentity = newValue.codeSignIdentity ?? ""
                codeSignStyle = newValue.codeSignStyle
                notarizationProfile = newValue.notarizationProfile ?? ""
            }
        )
    }

    private func applyRecommendedSigningIdentityIfNeeded() {
        guard let identity = appState.availableSigningIdentities.first(where: \.isRecommendedForSparkle) ?? appState.availableSigningIdentities.first else {
            return
        }
        // Preload wizard signing config so manual mode has sensible defaults.
        var config = signingConfigurationBinding.wrappedValue
        config.codeSignIdentity = identity.commonName
        config.developmentTeam = identity.teamID
        signingConfigurationBinding.wrappedValue = config
        selectedSigningIdentity = identity.commonName
        selectedDevelopmentTeam = identity.teamID ?? ""
    }
}

private struct SigningOverridesEditor: View {
    @EnvironmentObject private var appState: AppState
    let title: String
    @Binding var signing: SigningConfiguration
    let identities: [SigningIdentity]
    let notarizationProfiles: [String]
    let onRefreshIdentities: () -> Void
    var alwaysExpanded = false
    @State private var showingNotaryProfileSheet = false
    @State private var notaryStatusMessage: String?
    @State private var notaryStatusIsError = false
    @State private var showSigningConfiguration = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if alwaysExpanded {
                Label(title, systemImage: "checkmark.shield").font(.headline)
                signingOptions
            } else {
                DisclosureGroup(isExpanded: $showSigningConfiguration) {
                    signingOptions.padding(.top, 8)
                } label: {
                    Label(title, systemImage: "checkmark.shield").font(.headline)
                }
                if !showSigningConfiguration {
                    Text([signing.codeSignStyle == .automatic ? "Use Xcode signing" : "Manual signing",
                          signing.notarizationProfile].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .serverSection()
        .sheet(isPresented: $showingNotaryProfileSheet) {
            NotaryProfileSheet(
                initialProfileName: signing.notarizationProfile ?? "",
                initialTeamID: signing.developmentTeam ?? "",
                onSave: { profileName, appleID, teamID, appSpecificPassword in
                    do {
                        try appState.storeNotarizationProfile(
                            profileName: profileName,
                            appleID: appleID,
                            teamID: teamID,
                            appSpecificPassword: appSpecificPassword
                        )
                        signing.notarizationProfile = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if signing.developmentTeam?.isEmpty != false {
                            signing.developmentTeam = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        notaryStatusIsError = false
                        notaryStatusMessage = "Stored notary profile `\(profileName)` in the keychain."
                    } catch {
                        notaryStatusIsError = true
                        notaryStatusMessage = error.localizedDescription
                    }
                }
            )
        }
    }

    private var signingOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Signing Method", selection: $signing.codeSignStyle) {
                Text("Use Xcode Settings").tag(SigningConfiguration.CodeSignStyle.automatic)
                Text("Manual Override").tag(SigningConfiguration.CodeSignStyle.manual)
            }
            .pickerStyle(.segmented)

            if signing.codeSignStyle == .manual {
                HStack {
                    Picker("Developer ID Identity", selection: selectedIdentityNameBinding) {
                        Text("Choose an identity").tag("")
                        if let configured = signing.codeSignIdentity, !configured.isEmpty,
                           !identities.contains(where: { $0.commonName == configured }) {
                            Text("\(configured) (unavailable)").tag(configured)
                        }
                        ForEach(identities) { identity in
                            Text(identity.displayName).tag(identity.commonName)
                        }
                    }
                    Button("Refresh", action: onRefreshIdentities)
                }
                if identities.isEmpty {
                    Label("Install a Developer ID Application certificate and private key in this Mac’s Keychain.",
                          systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else if let name = signing.codeSignIdentity,
                          let identity = identities.first(where: { $0.commonName == name }),
                          !identity.isRecommendedForSparkle {
                    Label("Choose a Developer ID Application identity for distribution.",
                          systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                }
            }
            HStack {
                Picker("Notarization Profile", selection: selectedNotaryProfileBinding) {
                    Text("Choose a profile").tag("")
                    if let configured = signing.notarizationProfile, !configured.isEmpty,
                       !notarizationProfiles.contains(configured) {
                        Text("\(configured) (configured)").tag(configured)
                    }
                    ForEach(notarizationProfiles, id: \.self) { profile in
                        Text(profile).tag(profile)
                    }
                }
                Button("Set Up Profile…") { showingNotaryProfileSheet = true }
            }
            if signing.notarizationProfile?.isEmpty != false {
                Text("Choose a Keychain profile for notarizing distribution builds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notaryStatusMessage {
                Text(notaryStatusMessage).font(.caption).foregroundStyle(notaryStatusIsError ? .red : .green)
            }
        }
    }

    private var selectedIdentityNameBinding: Binding<String> {
        Binding(
            get: { signing.codeSignIdentity ?? "" },
            set: { newValue in
                if newValue.isEmpty {
                    signing.codeSignIdentity = nil
                    signing.developmentTeam = nil
                    return
                }

                signing.codeSignIdentity = newValue
                if let identity = identities.first(where: { $0.commonName == newValue }),
                   let teamID = identity.teamID {
                    signing.developmentTeam = teamID
                }
            }
        )
    }

    private var selectedNotaryProfileBinding: Binding<String> {
        Binding(
            get: { signing.notarizationProfile ?? "" },
            set: { newValue in
                signing.notarizationProfile = newValue.isEmpty ? nil : newValue
            }
        )
    }
}

private struct NotaryProfileSheet: View {
    @Environment(\.dismiss) private var dismiss

    let initialProfileName: String
    let initialTeamID: String
    let onSave: (String, String, String, String) -> Void

    @State private var profileName = ""
    @State private var appleID = ""
    @State private var teamID = ""
    @State private var appSpecificPassword = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Set Up Notary Profile")
                    .font(.largeTitle.bold())

                Text("ShipHook will store a `notarytool` keychain profile on this Mac so release builds can be notarized and stapled automatically.")
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 12) {
                    TextField("Local Profile Name", text: $profileName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Apple ID", text: $appleID)
                        .textFieldStyle(.roundedBorder)
                    TextField("Team ID", text: $teamID)
                        .textFieldStyle(.roundedBorder)
                    SecureField("App-Specific Password", text: $appSpecificPassword)
                        .textFieldStyle(.roundedBorder)
                }

                Text("`Local Profile Name` is only the label saved in this Mac's keychain for `notarytool`. Use an Apple app-specific password here, not your Apple ID account password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Spacer()
            }
            .padding(24)
            .frame(minWidth: 460, minHeight: 320)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Profile") {
                        let trimmedProfileName = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedAppleID = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedTeamID = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedPassword = appSpecificPassword.trimmingCharacters(in: .whitespacesAndNewlines)

                        guard !trimmedProfileName.isEmpty,
                              !trimmedAppleID.isEmpty,
                              !trimmedTeamID.isEmpty,
                              !trimmedPassword.isEmpty else {
                            errorMessage = "All fields are required."
                            return
                        }

                        onSave(trimmedProfileName, trimmedAppleID, trimmedTeamID, trimmedPassword)
                        dismiss()
                    }
                }
            }
            .onAppear {
                profileName = initialProfileName
                teamID = initialTeamID
            }
        }
    }
}

private struct RepositoryEditor: View {
    @Environment(\.openSettings) private var openApplicationSettings
    @EnvironmentObject private var appState: AppState
    @Binding var repository: RepositoryConfiguration
    let runtimeState: RepositoryRuntimeState
    let page: RepositoryPage
    let settingsPage: RepositorySettingsPage
    let onOpenSettings: (RepositorySettingsPage) -> Void
    let onResetBuildState: () -> Void
    let onDeleteRequested: () -> Void
    @State private var showBuildPaths = false
    @State private var showUpdateOptions = false
    @State private var showLogTail = false
    @State private var confirmResetBuild = false
    @State private var betaIconSelectionError: String?
    @State private var rollbackCandidate: GitHubReleaseSummary?
    @State private var showReleaseExplorerManager = false
    @State private var releaseExplorerPage = 0
    @State private var releaseDetailsCandidate: GitHubReleaseSummary?
    @State private var managerReleaseDetailsCandidate: GitHubReleaseSummary?
    @State private var showBuildExplorer = false
    @State private var buildExplorerPage = 0
    @State private var buildDetailsCandidate: BuildRecord?
    @State private var managerBuildDetailsCandidate: BuildRecord?
    @State private var copiedLogToastVisible = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                pageContent
            }
            .frame(maxWidth: 960)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(page == .configuration ? settingsPage.rawValue : page.rawValue)
        .task(id: page) {
            if page == .builds {
                appState.refreshReleaseExplorer(for: repository.id, force: false)
                appState.preloadBuildCommitAuthors(for: repository.id)
            }
        }
        .alert("Rollback Release", isPresented: Binding(
            get: { rollbackCandidate != nil },
            set: { isPresented in
                if !isPresented {
                    rollbackCandidate = nil
                }
            }
        )) {
            Button("Cancel", role: .cancel) {
                rollbackCandidate = nil
            }
            Button("Rollback", role: .destructive) {
                guard let rollbackCandidate else { return }
                appState.rollbackRelease(repositoryID: repository.id, release: rollbackCandidate)
                self.rollbackCandidate = nil
            }
        } message: {
            if let rollbackCandidate {
                Text("This will remove \(rollbackCandidate.tagName) from the \(rollbackCandidate.isBeta ? "beta" : "stable") appcast, push the appcast change, and delete the GitHub release/tag.")
            } else {
                Text("This action cannot be undone.")
            }
        }
        .sheet(isPresented: $showReleaseExplorerManager) {
            releaseExplorerManagerSheet
        }
        .sheet(item: $releaseDetailsCandidate) { release in
            releaseDetailsSheet(for: release)
        }
        .sheet(isPresented: $showBuildExplorer) {
            buildExplorerSheet
        }
        .sheet(item: $buildDetailsCandidate) { record in
            buildDetailsSheet(for: record)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .status:
            statusPanel
            stageOutputPanel
        case .builds:
            buildHistoryPanel
            releaseExplorerPanel
        case .configuration:
            switch settingsPage {
            case .source: repositoryPanel
            case .build: buildPanel
            case .signing: signingPanel
            case .publishing: publishingPanel
            case .developer: developerAccessPanel
            case .advanced: advancedPanel
            }
        }
    }

    private var statusPanel: some View {
        let status = RepositoryDisplayStatus(repository, state: runtimeState)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(status.label, systemImage: status.icon)
                    .font(.headline).foregroundStyle(status.tint)
                Spacer()
                if let start = runtimeState.buildStartedAt, runtimeState.activity == .building {
                    Text("Started \(start.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Text(runtimeState.summary)
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)

            if runtimeState.activity == .building, runtimeState.buildPhase != .queued {
                let progress = phaseProgress(for: runtimeState.buildPhase, detail: runtimeState.buildDetail)
                ProgressView(value: progress.current, total: progress.total) {
                    Text(progress.label).font(.caption.weight(.medium))
                }
                .tint(status.tint)
            }

            Divider()
            statusMetrics
            if let login = runtimeState.lastCommitAuthorLogin, !login.isEmpty {
                HStack(spacing: 5) {
                    Text("Commit author").foregroundStyle(.secondary)
                    if let url = runtimeState.lastCommitAuthorProfileURL {
                        Link("@\(login)", destination: url)
                    } else {
                        Text("@\(login)")
                    }
                }
                .font(.caption)
            }
            if let error = runtimeState.lastError {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                ForEach(runtimeState.lastErrorSuggestions) { suggestion in
                    errorSuggestionRow(suggestion)
                }
            }
        }
        .serverSection()
    }

    private var statusMetrics: some View {
        let latest = appState.latestBuildRecord(for: repository.id)
        let version = latest?.version ?? appState.displayedVersion(for: repository)
        return HStack(alignment: .top, spacing: 14) {
            statusMetric("Published version", version.map { "v\($0)" } ?? "None yet")
            statusMetric("Last check", runtimeState.lastCheckDate?.formatted(date: .abbreviated, time: .shortened) ?? "Not checked")
            statusMetric("Last successful release", (runtimeState.lastSuccessDate ?? latest?.builtAt)?
                .formatted(date: .abbreviated, time: .shortened) ?? "None yet")
        }
    }

    private func statusMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stageOutputPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Build Progress", systemImage: "list.bullet.rectangle").font(.headline)
                Spacer()
                if let path = runtimeState.lastLogPath, !path.isEmpty {
                    Button("Reveal Log", systemImage: "folder", action: revealLatestLog)
                }
                Button(copiedLogToastVisible ? "Copied" : "Copy Log Tail", systemImage: "doc.on.doc", action: copyLatestLogToPasteboard)
                    .disabled(runtimeState.lastLog.isEmpty)
                if runtimeState.activity == .building {
                    Menu {
                        Button("Reset Build State…") { confirmResetBuild = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Build Actions")
                }
            }
            .controlSize(.small)

            if runtimeState.stageMessages.isEmpty {
                Text("No build activity yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(runtimeState.stageMessages.suffix(8).enumerated()), id: \.offset) { index, message in
                    let latest = index == min(8, runtimeState.stageMessages.count) - 1
                    Label(message, systemImage: latest ? "smallcircle.filled.circle" : "checkmark")
                        .font(.callout).foregroundStyle(latest ? Color.primary : Color.secondary)
                        .textSelection(.enabled)
                }
            }
            if !runtimeState.lastLog.isEmpty {
                DisclosureGroup("Live Log Tail", isExpanded: $showLogTail) {
                    ScrollView([.horizontal, .vertical]) {
                        Text(runtimeState.lastLog.split(separator: "\n", omittingEmptySubsequences: false).suffix(60).joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: true, vertical: true).padding(8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 180, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 5))
                    .padding(.top, 5)
                }
                .font(.callout)
            }
        }
        .serverSection()
        .confirmationDialog("Reset Build State?", isPresented: $confirmResetBuild, titleVisibility: .visible) {
            Button("Reset Build State", role: .destructive, action: onResetBuildState)
        } message: {
            Text("Use this to clear a stale build status. Check that the build has finished before resetting.")
        }
    }

    private var buildHistoryPanel: some View {
        let history = appState.history(for: repository.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Build History", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                if !history.isEmpty {
                    Button("Explore Builds", systemImage: "rectangle.stack") {
                        buildExplorerPage = 0
                        managerBuildDetailsCandidate = nil
                        showBuildExplorer = true
                    }
                }
            }
            .controlSize(.small)
            if history.isEmpty {
                Text("No completed builds yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(history.prefix(5)) { record in
                    Divider()
                    buildHistoryRow(record)
                }
            }
        }
        .serverSection()
    }

    private func buildHistoryRow(_ record: BuildRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("v\(record.version)").font(.callout.weight(.semibold))
                    if record.releaseChannel == .beta {
                        Text("Beta").font(.caption).foregroundStyle(.orange)
                    }
                    Text(record.sha.prefix(7)).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                buildAuthorLine(for: record)
            }
            Spacer(minLength: 4)
            Text(record.builtAt, format: .dateTime.month().day().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            Button("Details") { buildDetailsCandidate = record }.controlSize(.small)
        }
    }

    private var releaseExplorerPanel: some View {
        let releases = appState.releasesByRepository[repository.id] ?? []
        let loading = appState.releaseExplorerLoadingRepositoryIDs.contains(repository.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("GitHub Releases", systemImage: "shippingbox").font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { appState.refreshReleaseExplorer(for: repository.id) }
                    .disabled(loading)
                if !releases.isEmpty {
                    Button("Explore Releases", systemImage: "rectangle.stack") {
                        releaseExplorerPage = 0
                        managerReleaseDetailsCandidate = nil
                        showReleaseExplorerManager = true
                    }
                }
            }
            .controlSize(.small)
            if let error = appState.releaseExplorerErrors[repository.id], !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            if loading && releases.isEmpty {
                ProgressView("Loading releases…").controlSize(.small)
            } else if releases.isEmpty {
                Text("No releases found yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(releases.prefix(5)) { release in
                    Divider()
                    releaseRow(release)
                }
            }
        }
        .serverSection()
    }

    private func releaseRow(_ release: GitHubReleaseSummary) -> some View {
        HStack(spacing: 10) {
            Image(systemName: release.isBeta ? "flask" : "tag")
                .foregroundStyle(release.isBeta ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(release.tagName).font(.callout.weight(.semibold))
                    if release.isBeta { Text("Beta").font(.caption).foregroundStyle(.orange) }
                    if release.name != release.tagName {
                        Text(release.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                releaseAuthorLine(for: release)
            }
            Spacer(minLength: 4)
            if let date = release.publishedAt {
                Text(date, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Details") { releaseDetailsCandidate = release }.controlSize(.small)
        }
    }

    private var repositoryPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsHeading("Source Repository", icon: "folder")
            labeledField("App Display Name", symbol: "character.textbox", text: $repository.name)
            HStack(alignment: .top, spacing: 12) {
                labeledField("GitHub Owner", symbol: "person.crop.circle", text: $repository.owner)
                labeledField("Repository", symbol: "shippingbox", text: $repository.repo)
                labeledField("Source Branch", symbol: "arrow.triangle.branch", text: $repository.branch)
            }
            HStack(alignment: .bottom, spacing: 8) {
                labeledField("Local Checkout", symbol: "folder", text: $repository.localCheckoutPath)
                Button("Browse…") {
                    if let chosen = chooseCheckoutFolder(startingAt: repository.localCheckoutPath) {
                        repository.moveCheckout(to: chosen)
                    }
                }
            }
            Divider()
            settingsHeading("Release Trigger", icon: "playpause")
            Picker("Release Mode", selection: $repository.releaseMode) {
                Text("Monitor GitHub").tag(RepositoryConfiguration.ReleaseMode.automated)
                Text("Manual Releases").tag(RepositoryConfiguration.ReleaseMode.manual)
            }
            .pickerStyle(.segmented)
            if repository.releaseMode == .automated {
                Text("ShipHook checks the source branch and publishes eligible builds.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Build on the first detected commit", isOn: $repository.buildOnFirstSeen)
            } else {
                Text("Choose Build & Publish when you want to release.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .serverSection()
    }

    private var buildPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsHeading("Build", icon: "hammer")
            Picker("Build Method", selection: buildModeBinding) {
                Text("Xcode Archive").tag(RepositoryConfiguration.BuildMode.xcodeArchive)
                Text("Shell Command").tag(RepositoryConfiguration.BuildMode.shell)
            }
            .pickerStyle(.menu)
            if repository.buildMode == .xcodeArchive {
                xcodeBuildFields
            } else {
                let shell = shellBinding
                labeledField("Build Command", symbol: "terminal", text: shell.command, axis: .vertical)
                labeledField("Artifact Path", symbol: "app.badge", text: shell.artifactPath)
            }
        }
        .serverSection()
    }

    private var xcodeBuildFields: some View {
        let xcode = xcodeBinding
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                labeledField("Scheme", symbol: "shippingbox.circle", text: xcode.scheme)
                labeledField("App Product Name", symbol: "app", text: xcode.appName)
                labeledField("Configuration", symbol: "slider.horizontal.3", text: xcode.configuration)
            }
            labeledField("Bundle ID Override (optional)", symbol: "app.badge", text: optionalStringBinding(xcode.bundleIdentifierOverride))
            DisclosureGroup("Xcode Project and Output Paths", isExpanded: $showBuildPaths) {
                VStack(alignment: .leading, spacing: 10) {
                    labeledField("Project Path", symbol: "doc.text", text: optionalStringBinding(xcode.projectPath))
                    labeledField("Workspace Path", symbol: "square.grid.2x2", text: optionalStringBinding(xcode.workspacePath))
                    labeledField("Archive Path", symbol: "archivebox", text: xcode.archivePath)
                    labeledField("Artifact Path", symbol: "app.badge", text: xcode.artifactPath)
                }
                .padding(.top, 8)
            }
        }
    }

    private var publishingPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsHeading("Publish Releases", icon: "shippingbox")
            Picker("Destination", selection: Binding(
                get: { repository.githubOnlyReleases == true },
                set: { repository.githubOnlyReleases = $0 }
            )) {
                Text("GitHub and Sparkle").tag(false)
                Text("GitHub Only").tag(true)
            }
            .pickerStyle(.segmented)
            releaseNamespaceField

            if repository.githubOnlyReleases != true {
                sparkleFields
            }

            Divider()
            settingsHeading("Release Notes", icon: "note.text")
            Toggle("Prefer an existing versioned release notes file", isOn: $repository.preferExistingReleaseNotesFile)
            labeledField("Release Notes File Override (optional)", symbol: "doc.text", text: optionalStringBinding($repository.releaseNotesPath))
            Text("ShipHook generates notes from the release commit when a notes file isn’t used.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .serverSection()
    }

    private var releaseNamespaceField: some View {
        VStack(alignment: .leading, spacing: 4) {
            labeledField("Release Namespace (optional)", symbol: "tag", text: Binding(
                get: { repository.releaseNamespace ?? "" },
                set: { newValue in
                    let oldDefault = repository.defaultFeedURL()
                    let rewriteDefault = repository.sparkle?.appcastURL == oldDefault || repository.sparkle?.appcastURL == nil
                    repository.releaseNamespace = newValue.isEmpty ? nil : newValue
                    if rewriteDefault { repository.sparkle?.appcastURL = repository.defaultFeedURL() }
                }
            ))
            Text("Release tags use \(repository.releaseTagPrefix)<version>. Changing the namespace also changes the default Sparkle feed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var sparkleFields: some View {
        let sparkle = sparkleBinding
        return VStack(alignment: .leading, spacing: 10) {
            labeledField(
                "Appcast URL", symbol: "link",
                text: optionalStringBinding(sparkle.appcastURL), prompt: repository.defaultFeedURL()
            )
            labeledField("Appcast Publishing Branch (optional)", symbol: "arrow.up.right", text: optionalStringBinding($repository.feedBranch))
            Text("Uses \(repository.publishingBranch) to publish the feed served by GitHub Pages.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Sparkle Versioning and Beta Options", isExpanded: $showUpdateOptions) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Skip when the version is already published", isOn: sparkle.skipIfVersionIsNotNewer)
                    Toggle("Auto-increment the build number when needed", isOn: sparkle.autoIncrementBuild)
                    Toggle("Generate delta updates when supported", isOn: sparkle.deltaUpdatesEnabled)
                    HStack(alignment: .bottom, spacing: 8) {
                        labeledField("Beta Icon (.icon or .icns)", symbol: "photo.badge.plus", text: optionalStringBinding(sparkle.betaIconPath))
                        Button("Browse…", action: chooseBetaIcon)
                    }
                    if let betaIconSelectionError {
                        Label(betaIconSelectionError, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private var signingPanel: some View {
        SigningOverridesEditor(
            title: "Signing & Notarization",
            signing: signingBinding,
            identities: appState.availableSigningIdentities,
            notarizationProfiles: appState.availableNotarizationProfiles,
            onRefreshIdentities: appState.refreshSigningIdentities,
            alwaysExpanded: true
        )
    }

    private var developerAccessPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            settingsHeading("Developer Builds", icon: "person.badge.key")
            labeledField("Additional Trusted Test Branches", symbol: "checkmark.shield", text: Binding(
                get: { repository.developerTestBranches.joined(separator: ", ") },
                set: { repository.developerTestBranches = $0.components(separatedBy: ",") }
            ))
            Text("Separate branch names with commas. These branches can run project build scripts on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            labeledField("Bundle Identifier for Archive Imports", symbol: "archivebox", text: optionalStringBinding($repository.developerArchiveBundleID))
            Text("Required for connections allowed to upload Xcode archives for private signing and notarization.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            if let dashboard = appState.webDashboardURLString.flatMap(URL.init(string:)) {
                Link(destination: dashboard) { Label("Manage Connections in Web Dashboard", systemImage: "globe") }
            } else {
                LabeledContent("Web Dashboard", value: "Enable in ShipHook Settings → Automation")
                    .font(.callout)
            }
        }
        .serverSection()
    }

    private var advancedPanel: some View {
        let notifications = notificationBinding
        return VStack(alignment: .leading, spacing: 12) {
            settingsHeading("Overrides", icon: "slider.horizontal.3")
            labeledField("Working Directory", symbol: "terminal", text: optionalStringBinding($repository.workingDirectory))
            labeledField("GitHub Token Environment Variable", symbol: "key.horizontal", text: optionalStringBinding($repository.githubTokenEnvVar))
            Picker("Fallback Version Format", selection: $repository.versionStrategy) {
                Text("Short SHA").tag(RepositoryConfiguration.VersionStrategy.shortSHA)
                Text("SHA + Timestamp").tag(RepositoryConfiguration.VersionStrategy.shortSHATimestamp)
                Text("Date + SHA").tag(RepositoryConfiguration.VersionStrategy.dateAndShortSHA)
            }
            Divider()
            settingsHeading("Discord Notifications", icon: "message.badge")
            labeledField("Webhook URL", symbol: "link", text: optionalStringBinding(notifications.discordWebhookURL))
            Toggle("Notify after publishing", isOn: notifications.postOnSuccess)
            Toggle("Notify when a build fails", isOn: notifications.postOnFailure)
            Divider()
            Button("Remove App from ShipHook…", systemImage: "trash", role: .destructive, action: onDeleteRequested)
                .foregroundStyle(.red)
        }
        .serverSection()
    }

    private func settingsHeading(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var buildModeBinding: Binding<RepositoryConfiguration.BuildMode> {
        Binding(
            get: { repository.buildMode },
            set: { newValue in
                repository.buildMode = newValue
                if newValue == .xcodeArchive && repository.xcode == nil {
                    repository.xcode = .default
                }
                if newValue == .shell && repository.shell == nil {
                    repository.shell = .default
                }
            }
        )
    }

    private var xcodeBinding: Binding<XcodeBuildConfiguration> {
        Binding(
            get: { repository.xcode ?? .default },
            set: { repository.xcode = $0 }
        )
    }

    private var shellBinding: Binding<ShellBuildConfiguration> {
        Binding(
            get: { repository.shell ?? .default },
            set: { repository.shell = $0 }
        )
    }

    private var sparkleBinding: Binding<SparkleConfiguration> {
        Binding(
            get: { repository.sparkle ?? .default },
            set: { repository.sparkle = $0 }
        )
    }

    private var signingBinding: Binding<SigningConfiguration> {
        Binding(
            get: { repository.signing ?? .default },
            set: { repository.signing = $0 }
        )
    }

    private var notificationBinding: Binding<NotificationConfiguration> {
        Binding(
            get: { repository.notifications ?? .default },
            set: { repository.notifications = $0 }
        )
    }

    private func phaseProgress(for phase: RepositoryBuildPhase, detail: String?) -> (current: Double, total: Double, label: String) {
        switch phase {
        case .idle:
            return (0, 5, "Idle")
        case .queued:
            return (0, 5, "Queued")
        case .syncing:
            return (1, 5, "Syncing")
        case .planningRelease:
            return (2, 7, "Planning")
        case .building:
            return (3, 7, detail ?? "Building")
        case .archiving:
            return (4, 7, detail ?? "Archiving")
        case .signing:
            return (5, 7, detail ?? "Signing")
        case .notarizing:
            return (6, 7, detail ?? ShipHookLocale.notarising)
        case .publishing:
            return (7, 7, detail ?? "Publishing")
        }
    }

    private func optionalStringBinding(_ binding: Binding<String?>) -> Binding<String> {
        Binding(
            get: { binding.wrappedValue ?? "" },
            set: { binding.wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }

    private func labeledField(
        _ title: String, symbol: String, text: Binding<String>, axis: Axis = .horizontal, prompt: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if axis == .vertical {
                TextField(title, text: text, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3...8)
            } else {
                TextField(title, text: text, prompt: prompt.map { Text($0) })
                    .textFieldStyle(.roundedBorder)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooseBetaIcon() {
        let requiresIconComposer = usesIconComposerProject
        let allowedExtensions = requiresIconComposer ? ["icon"] : ["icon", "icns"]

        let panel = NSOpenPanel()
        panel.title = "Choose Beta Icon"
        panel.message = requiresIconComposer
            ? "This project uses Icon Composer. Select a .icon file for beta builds."
            : "Select a .icon or .icns file to use for beta builds."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = allowedExtensions
        panel.allowsOtherFileTypes = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        let ext = url.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            betaIconSelectionError = requiresIconComposer
                ? "This repository requires a .icon file."
                : "Please choose a .icon or .icns file."
            return
        }

        var sparkleConfiguration = repository.sparkle ?? .default
        sparkleConfiguration.betaIconPath = url.path
        repository.sparkle = sparkleConfiguration
        betaIconSelectionError = nil
    }

    private func copyLatestLogToPasteboard() {
        guard !runtimeState.lastLog.isEmpty else {
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(runtimeState.lastLog, forType: .string)
        withAnimation(.snappy(duration: 0.16)) {
            copiedLogToastVisible = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.3))
            withAnimation(.snappy(duration: 0.2)) {
                copiedLogToastVisible = false
            }
        }
    }

    private func revealLatestLog() {
        guard let logPath = runtimeState.lastLogPath, !logPath.isEmpty else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (logPath as NSString).expandingTildeInPath)])
    }

    @ViewBuilder
    private func errorSuggestionRow(_ suggestion: BuildErrorSuggestion) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(.orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(suggestion.title)
                    .font(.caption.weight(.semibold))
                Text(suggestion.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(suggestion.buttonLabel) {
                performErrorSuggestion(suggestion)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func performErrorSuggestion(_ suggestion: BuildErrorSuggestion) {
        switch suggestion.action {
        case .recloneRepository:
            try? appState.recloneRepository(repository.id)
        case .openSigningSettings:
            onOpenSettings(.signing)
        case .openRepositoryConfiguration:
            showBuildPaths = true
            onOpenSettings(.build)
        case .openGeneralSettings:
            openApplicationSettings()
        }
    }

    private var usesIconComposerProject: Bool {
        guard repository.buildMode == .xcodeArchive else {
            return false
        }

        if let projectPath = repository.xcode?.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !projectPath.isEmpty {
            let pbxprojPath = (projectPath as NSString).expandingTildeInPath + "/project.pbxproj"
            if let text = try? String(contentsOfFile: pbxprojPath, encoding: .utf8),
               text.contains("folder.iconcomposer.icon") {
                return true
            }
        }

        let checkoutPath = (repository.localCheckoutPath as NSString).expandingTildeInPath
        guard !checkoutPath.isEmpty,
              let enumerator = FileManager.default.enumerator(atPath: checkoutPath) else {
            return false
        }

        for case let relativePath as String in enumerator {
            guard relativePath.hasSuffix(".xcodeproj/project.pbxproj") else {
                continue
            }
            let fullPath = "\(checkoutPath)/\(relativePath)"
            if let text = try? String(contentsOfFile: fullPath, encoding: .utf8),
               text.contains("folder.iconcomposer.icon") {
                return true
            }
        }

        if containsIconComposerAsset(under: checkoutPath) {
            return true
        }

        return false
    }

    private func containsIconComposerAsset(under rootPath: String) -> Bool {
        guard !rootPath.isEmpty,
              let enumerator = FileManager.default.enumerator(atPath: rootPath) else {
            return false
        }

        for case let relativePath as String in enumerator {
            if relativePath.lowercased().hasSuffix(".icon") {
                return true
            }
        }

        return false
    }

    private var buildExplorerSheet: some View {
        let history = appState.history(for: repository.id)
        let pageSize = 10
        let totalPages = max(1, Int(ceil(Double(max(history.count, 1)) / Double(pageSize))))
        let currentPage = min(max(0, buildExplorerPage), totalPages - 1)
        let start = currentPage * pageSize
        let end = min(start + pageSize, history.count)
        let pageBuilds = start < end ? Array(history[start..<end]) : []

        return NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Build History Explorer", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                        .font(.title2.bold())
                    Spacer()
                    Button("Done") {
                        showBuildExplorer = false
                    }
                    .keyboardShortcut(.cancelAction)
                }

                if pageBuilds.isEmpty {
                    Text("No completed builds yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(pageBuilds) { record in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: record.id == history.first?.id ? "checkmark.circle.fill" : "clock.fill")
                                        .foregroundStyle(record.id == history.first?.id ? .green : .secondary)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text("v\(record.version)")
                                                .font(.subheadline.weight(.semibold))
                                            if record.releaseChannel == .beta {
                                                Text("Beta")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .foregroundStyle(.orange)
                                                    .background(.orange.opacity(0.15), in: Capsule())
                                            }
                                            if record.id == history.first?.id {
                                                Text("Current")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(.thinMaterial, in: Capsule())
                                            }
                                        }

                                        Text("Commit \(record.sha.prefix(7))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)

                                        Text(record.builtAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)

                                        buildAuthorLine(for: record)
                                    }

                                    Spacer()

                                    HStack(spacing: 8) {
                                        Button {
                                            managerBuildDetailsCandidate = record
                                        } label: {
                                            Image(systemName: "info.circle")
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)

                                        if let logPath = record.logPath, !logPath.isEmpty {
                                            Button {
                                                revealLog(at: logPath)
                                            } label: {
                                                Label("Log", systemImage: "doc.text.magnifyingglass")
                                            }
                                            .buttonStyle(.bordered)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }
                }

                HStack {
                    Text("Page \(currentPage + 1) of \(totalPages)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Previous") {
                        buildExplorerPage = max(0, currentPage - 1)
                    }
                    .disabled(currentPage == 0)
                    Button("Next") {
                        buildExplorerPage = min(totalPages - 1, currentPage + 1)
                    }
                    .disabled(currentPage >= totalPages - 1)
                }
            }
            .padding(18)
            .frame(minWidth: 760, minHeight: 520)
            .sheet(item: $managerBuildDetailsCandidate) { record in
                buildDetailsSheet(for: record)
            }
        }
    }

    private var releaseExplorerManagerSheet: some View {
        let releases = appState.releasesByRepository[repository.id] ?? []
        let pageSize = 10
        let totalPages = max(1, Int(ceil(Double(max(releases.count, 1)) / Double(pageSize))))
        let currentPage = min(max(0, releaseExplorerPage), totalPages - 1)
        let start = currentPage * pageSize
        let end = min(start + pageSize, releases.count)
        let pageReleases = start < end ? Array(releases[start..<end]) : []
        let isLoading = appState.releaseExplorerLoadingRepositoryIDs.contains(repository.id)
        let error = appState.releaseExplorerErrors[repository.id]
        let lastRefreshed = appState.releaseExplorerLastRefreshedAt[repository.id]

        return NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Release Explorer", systemImage: "shippingbox.and.arrow.backward")
                        .font(.title2.bold())
                    Spacer()
                    Text(releaseExplorerRefreshLabel(from: lastRefreshed))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        appState.refreshReleaseExplorer(for: repository.id)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                        .font(.headline)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)
                    Button("Done") {
                        showReleaseExplorerManager = false
                    }
                    .keyboardShortcut(.cancelAction)
                }

                if let error, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if pageReleases.isEmpty {
                    VStack(spacing: 8) {
                        if isLoading {
                            ProgressView()
                        }
                        Text(isLoading ? "Loading releases..." : "No releases found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.regularMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(pageReleases) { release in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: release.isBeta ? "flask.fill" : "checkmark.seal.fill")
                                        .foregroundStyle(release.isBeta ? .orange : .green)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(release.tagName)
                                                .font(.subheadline.weight(.semibold))
                                            Text(release.isBeta ? "Beta" : "Stable")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background((release.isBeta ? Color.orange : Color.green).opacity(0.15), in: Capsule())
                                                .foregroundStyle(release.isBeta ? .orange : .green)
                                        }

                                        Text(release.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)

                                        if let publishedAt = release.publishedAt {
                                            Text(publishedAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }

                                        releaseAuthorLine(for: release)
                                    }

                                    Spacer()

                                    HStack(spacing: 8) {
                                        Button {
                                            managerReleaseDetailsCandidate = release
                                        } label: {
                                            Image(systemName: "info.circle")
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)

                                        Button(role: .destructive) {
                                            rollbackCandidate = release
                                        } label: {
                                            Label("Rollback", systemImage: "arrow.uturn.backward.circle")
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isLoading)
                                    }
                                }
                                .padding(10)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }
                }

                HStack {
                    Text("Page \(currentPage + 1) of \(totalPages)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Previous") {
                        releaseExplorerPage = max(0, currentPage - 1)
                    }
                    .disabled(currentPage == 0 || isLoading)
                    Button("Next") {
                        releaseExplorerPage = min(totalPages - 1, currentPage + 1)
                    }
                    .disabled(currentPage >= totalPages - 1 || isLoading)
                }
            }
            .padding(18)
            .frame(minWidth: 760, minHeight: 520)
            .sheet(item: $managerReleaseDetailsCandidate) { release in
                releaseDetailsSheet(for: release)
            }
        }
    }

    private func releaseDetailsSheet(for release: GitHubReleaseSummary) -> some View {
        let releases = appState.releasesByRepository[repository.id] ?? []
        let compareURL = compareURL(for: release, in: releases)
        let notes = release.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let closeDetails: () -> Void = {
            releaseDetailsCandidate = nil
            managerReleaseDetailsCandidate = nil
        }

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let publishedAt = release.publishedAt {
                        Text("Published \(publishedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Release Notes")
                            .font(.headline)
                        renderedReleaseNotesView(for: notes)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSection()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Diff Report")
                            .font(.headline)
                        if let compareURL {
                            Link(destination: compareURL) {
                                Label("Open GitHub Compare", systemImage: "arrow.triangle.branch")
                            }
                            .font(.subheadline.weight(.semibold))
                        } else {
                            Text("No previous release to compare against.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let htmlURL = release.htmlURL {
                            Link(destination: htmlURL) {
                                Label("Open GitHub Release", systemImage: "link")
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSection()
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 620, minHeight: 460)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    Label(release.tagName, systemImage: release.isBeta ? "flask.fill" : "checkmark.seal.fill")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(release.isBeta ? .orange : .green)
                    Text(release.isBeta ? "Beta" : "Stable")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((release.isBeta ? Color.orange : Color.green).opacity(0.15), in: Capsule())
                        .foregroundStyle(release.isBeta ? .orange : .green)
                    Spacer()
                    Button("Done") {
                        closeDetails()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
        }
    }

    private func buildDetailsSheet(for record: BuildRecord) -> some View {
        let closeDetails: () -> Void = {
            buildDetailsCandidate = nil
            managerBuildDetailsCandidate = nil
        }
        let commitURL = URL(string: "https://github.com/\(repository.owner)/\(repository.repo)/commit/\(record.sha)")

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Built \(record.builtAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Build Metadata")
                            .font(.headline)

                        metadataRow(title: "Version", value: record.version)
                        metadataRow(title: "Commit", value: String(record.sha.prefix(7)))
                        metadataRow(title: "Channel", value: record.releaseChannel == .beta ? "Beta" : "Stable")
                        if let committer = buildCommitterDisplay(for: record) {
                            metadataRow(title: "Committed By", value: committer)
                        } else {
                            metadataRow(title: "Committed By", value: "Resolving…")
                        }
                        if let summary = record.summary, !summary.isEmpty {
                            metadataRow(title: "Summary", value: summary)
                        }
                        if let logPath = record.logPath, !logPath.isEmpty {
                            metadataRow(title: "Log Path", value: logPath)
                        }
                    }
                    .glassSection()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Actions")
                            .font(.headline)
                        if let commitURL {
                            Link(destination: commitURL) {
                                Label("Open Commit on GitHub", systemImage: "link")
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        if let logPath = record.logPath, !logPath.isEmpty {
                            Button {
                                revealLog(at: logPath)
                            } label: {
                                Label("Reveal Build Log in Finder", systemImage: "folder")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .glassSection()
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 620, minHeight: 420)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    Label("v\(record.version)", systemImage: record.releaseChannel == .beta ? "flask.fill" : "checkmark.seal.fill")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(record.releaseChannel == .beta ? .orange : .green)
                    if record.releaseChannel == .beta {
                        Text("Beta")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Done") {
                        closeDetails()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
        }
        .onAppear {
            appState.ensureBuildCommitAuthor(for: repository.id, sha: record.sha)
        }
    }

    private func compareURL(for release: GitHubReleaseSummary, in releases: [GitHubReleaseSummary]) -> URL? {
        guard let index = releases.firstIndex(where: { $0.id == release.id }),
              index + 1 < releases.count else {
            return nil
        }
        let older = releases[index + 1]
        return URL(string: "https://github.com/\(repository.owner)/\(repository.repo)/compare/\(older.tagName)...\(release.tagName)")
    }

    private func renderedReleaseNotesView(for rawNotes: String) -> some View {
        let notes = rawNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        return Group {
            if notes.isEmpty {
                Text("No release notes available.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if looksLikeHTML(notes),
                      let attributed = htmlAttributedString(from: notes) {
                Text(attributed)
                    .font(.callout)
                    .textSelection(.enabled)
            } else if looksLikeMarkdown(notes),
                      let attributed = try? AttributedString(markdown: notes) {
                Text(attributed)
                    .font(.callout)
                    .textSelection(.enabled)
            } else {
                Text(notes)
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private func looksLikeHTML(_ text: String) -> Bool {
        guard text.contains("<"), text.contains(">") else {
            return false
        }
        return text.range(of: "<[^>]+>", options: .regularExpression) != nil
    }

    private func looksLikeMarkdown(_ text: String) -> Bool {
        let markdownHints = [
            "# ",
            "## ",
            "### ",
            "- ",
            "* ",
            "1. ",
            "```",
            "[",
            "](",
            "**",
            "_"
        ]
        return markdownHints.contains(where: { text.contains($0) })
    }

    private func htmlAttributedString(from html: String) -> AttributedString? {
        guard let data = html.data(using: .utf8) else {
            return nil
        }
        guard let parsed = try? NSAttributedString(
            data: data,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue
            ],
            documentAttributes: nil
        ) else {
            return nil
        }
        return try? AttributedString(parsed, including: AttributeScopes.FoundationAttributes.self)
    }

    private func metadataRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func revealLog(at path: String) {
        let expandedPath = (path as NSString).expandingTildeInPath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expandedPath)])
    }

    @ViewBuilder
    private func buildAuthorLine(for record: BuildRecord) -> some View {
        if let authorLogin = record.authorLogin, !authorLogin.isEmpty {
            HStack(spacing: 6) {
                if let avatarURL = record.authorAvatarURL {
                    AsyncImage(url: avatarURL) { phase in
                        switch phase {
                        case let .success(image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            Circle()
                                .fill(.thinMaterial)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .clipShape(Circle())
                }

                if let profileURL = record.authorProfileURL {
                    Link("@\(authorLogin)", destination: profileURL)
                        .font(.caption2.weight(.semibold))
                } else {
                    Text("@\(authorLogin)")
                        .font(.caption2.weight(.semibold))
                }
                Text("committed this build")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else if let fallbackAuthor = appState.buildCommitAuthor(for: repository.id, sha: record.sha) {
            HStack(spacing: 6) {
                if let avatarURL = appState.buildCommitAuthorAvatarURL(for: repository.id, sha: record.sha) {
                    AsyncImage(url: avatarURL) { phase in
                        switch phase {
                        case let .success(image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            Circle()
                                .fill(.thinMaterial)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let profileURL = appState.buildCommitAuthorProfileURL(for: repository.id, sha: record.sha) {
                    Link(fallbackAuthor, destination: profileURL)
                        .font(.caption2.weight(.semibold))
                } else {
                    Text(fallbackAuthor)
                        .font(.caption2.weight(.semibold))
                }
                Text("committed this build")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Resolving committer…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .onAppear {
                appState.ensureBuildCommitAuthor(for: repository.id, sha: record.sha)
            }
        }
    }

    private func buildCommitterDisplay(for record: BuildRecord) -> String? {
        if let authorLogin = record.authorLogin, !authorLogin.isEmpty {
            return "@\(authorLogin)"
        }
        return appState.buildCommitAuthor(for: repository.id, sha: record.sha)
    }

    @ViewBuilder
    private func releaseAuthorLine(for release: GitHubReleaseSummary) -> some View {
        if let author = release.author {
            HStack(spacing: 6) {
                if let avatarURL = author.avatarURL {
                    AsyncImage(url: avatarURL) { phase in
                        switch phase {
                        case let .success(image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            Circle()
                                .fill(.thinMaterial)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .clipShape(Circle())
                }

                if let profileURL = author.profileURL {
                    Link("@\(author.login)", destination: profileURL)
                        .font(.caption2.weight(.semibold))
                } else {
                    Text("@\(author.login)")
                        .font(.caption2.weight(.semibold))
                }
                Text("published this release")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func releaseExplorerRefreshLabel(from date: Date?) -> String {
        guard let date else {
            return "Not refreshed yet"
        }
        return "Updated \(date.formatted(date: .omitted, time: .shortened))"
    }
}

@MainActor
private func chooseCheckoutFolder(startingAt path: String) -> String? {
    let panel = NSOpenPanel()
    panel.title = "Choose a Local Git Checkout"
    panel.prompt = "Choose"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if !path.isEmpty {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue {
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
}
