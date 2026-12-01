import SwiftUI

enum DeveloperWorkingCopyAction {
    case stage([DeveloperChange], staged: Bool)
    case hunk(DeveloperChange, staged: Bool, index: Int, patch: String)
    case discard(DeveloperChange)
    case conflict(DeveloperChange, ours: Bool)
    case commit(String, amend: Bool)
    case fileHistory(String)
}

struct DeveloperWorkingCopyView: View {
    let checkout: DeveloperCheckout
    let revision: UUID
    let busy: Bool
    @Binding var commitMessage: String
    var perform: (DeveloperWorkingCopyAction) -> Void
    var openHistory: () -> Void

    private struct Selection: Hashable {
        let path: String
        let staged: Bool
    }

    private struct PreviewRequest: Hashable {
        let revision: UUID
        let selection: Selection?
    }

    @State private var selection: Selection?
    @State private var preview: DeveloperFilePreview?
    @State private var previewError: String?
    @State private var filter = ""
    @State private var amend = false

    private var staged: [DeveloperChange] { checkout.changes.filter(\.isStaged) }
    private var unstaged: [DeveloperChange] { checkout.changes.filter(\.isUnstaged) }
    private var selected: Selection? {
        if let selection {
            let preferred = selection.staged ? staged : unstaged
            if preferred.contains(where: { $0.path == selection.path && matchesFilter($0) }) { return selection }
            let other = selection.staged ? unstaged : staged
            if other.contains(where: { $0.path == selection.path && matchesFilter($0) }) {
                return Selection(path: selection.path, staged: !selection.staged)
            }
        }
        return unstaged.first(where: matchesFilter).map { Selection(path: $0.path, staged: false) }
            ?? staged.first(where: matchesFilter).map { Selection(path: $0.path, staged: true) }
    }

    private var subject: Binding<String> {
        Binding(get: { commitMessage.components(separatedBy: "\n").first ?? "" },
                set: { commitMessage = combine($0, body: messageBody.wrappedValue) })
    }

    private var messageBody: Binding<String> {
        Binding(get: {
            let lines = commitMessage.components(separatedBy: "\n").dropFirst()
            return lines.drop(while: \.isEmpty).joined(separator: "\n")
        }, set: { commitMessage = combine(subject.wrappedValue, body: $0) })
    }

    private func combine(_ subject: String, body: String) -> String {
        body.isEmpty ? subject : "\(subject)\n\n\(body)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Working Copy").font(.title3.bold())
                Spacer()
                Text("\(checkout.changes.count) changed")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            Divider()
            GeometryReader { geometry in
                let fileListWidth = min(310, max(195, geometry.size.width * 0.36))
                HSplitView {
                    VStack(spacing: 0) {
                        TextField("Filter changed files", text: $filter, prompt: Text("Filter changed files"))
                            .textFieldStyle(.roundedBorder)
                            .padding(9)
                        Divider()
                        VSplitView {
                            fileGroup("Unstaged", files: unstaged, inIndex: false)
                            fileGroup("Staged", files: staged, inIndex: true)
                        }
                    }
                    .frame(minWidth: 180, idealWidth: min(242, fileListWidth), maxWidth: fileListWidth)
                    .background(Color(nsColor: .controlBackgroundColor))
                    VStack(spacing: 0) {
                        diffPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                        commitComposer
                    }
                    .frame(minWidth: 250, maxWidth: .infinity)
                }
            }
        }
        .task(id: PreviewRequest(revision: revision, selection: selected)) { await loadPreview() }
        .onChange(of: checkout.head) { _, _ in amend = false }
        .onChange(of: amend) { _, enabled in
            if enabled, commitMessage.isEmpty { Task { await loadAmendMessage() } }
        }
    }

    private func matchesFilter(_ file: DeveloperChange) -> Bool {
        filter.isEmpty || file.path.localizedCaseInsensitiveContains(filter)
            || file.previousPath?.localizedCaseInsensitiveContains(filter) == true
    }

    private func fileGroup(_ title: String, files: [DeveloperChange], inIndex: Bool) -> some View {
        let visible = files.filter(matchesFilter)
        let eligible = visible.filter { !$0.isConflicted }
        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(files.count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(inIndex ? (filter.isEmpty ? "Unstage All" : "Unstage Shown") : (filter.isEmpty ? "Stage All" : "Stage Shown")) {
                    perform(.stage(eligible, staged: !inIndex))
                }
                .controlSize(.small)
                .help(filter.isEmpty ? "Apply to all eligible files in this group" : "Apply to files matching the filter")
                .disabled(busy || eligible.isEmpty)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            Divider()
            if visible.isEmpty {
                Text(filter.isEmpty ? (inIndex ? "No staged files" : "No unstaged files") : "No matching files")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)
            } else {
                DeveloperPathList(items: visible, path: \.path) { file, name in
                    let target = Selection(path: file.path, staged: inIndex)
                    DeveloperFileRow(name: name, path: file.path, code: file.isConflicted ? "U" : inIndex ? file.index : file.worktree,
                                     selected: target == selected) { selection = target }
                        .contextMenu {
                            Button(inIndex ? "Unstage File" : file.isConflicted ? "Stage Resolution" : "Stage File") {
                                perform(.stage([file], staged: !inIndex))
                            }
                            .disabled(busy || (inIndex && file.isConflicted))
                            if file.isConflicted { conflictActions(file) }
                            if !file.isUntracked && file.index != "A" {
                                Button("Show File History") { perform(.fileHistory(file.previousPath ?? file.path)) }
                            }
                            if !inIndex && !file.isUntracked && !file.isConflicted {
                                Button("Discard Unstaged Changes…", role: .destructive) { perform(.discard(file)) }.disabled(busy)
                            }
                        }
                }
            }
        }
        .frame(minHeight: 90, maxHeight: .infinity)
    }

    @ViewBuilder
    private func conflictActions(_ change: DeveloperChange) -> some View {
        let rebase = checkout.operation == .rebase
        Button(rebase ? "Use Upstream Version…" : "Use Current Version…") { perform(.conflict(change, ours: true)) }.disabled(busy)
        Button(rebase ? "Use Replayed Version…" : "Use Incoming Version…") { perform(.conflict(change, ours: false)) }.disabled(busy)
        if FileManager.default.fileExists(atPath: checkout.path.appendingPathComponent(change.path).path) {
            Button("Open in TextEdit") {
                guard let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
                NSWorkspace.shared.open([checkout.path.appendingPathComponent(change.path)], withApplicationAt: editor,
                                        configuration: .init(), completionHandler: nil)
            }
            .disabled(busy)
        }
    }

    private var commitComposer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Commit subject", text: subject)
                .textFieldStyle(.roundedBorder)
            TextField("Description (optional)", text: messageBody, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            HStack {
                Toggle("Amend HEAD", isOn: $amend)
                    .toggleStyle(.checkbox)
                    .disabled(busy || checkout.operation != nil)
                Spacer()
                Button(amend ? "Amend Commit…" : "Commit \(staged.count) \(staged.count == 1 ? "File" : "Files")") {
                    perform(.commit(commitMessage, amend: amend))
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || checkout.operation != nil || (!amend && staged.isEmpty)
                          || checkout.changes.contains(where: \.isConflicted)
                          || subject.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
    }

    @ViewBuilder
    private var diffPanel: some View {
        if let selected, let change = checkout.changes.first(where: { $0.path == selected.path }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.path).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        Text(change.previousPath.map { "Renamed from \($0)" } ?? (selected.staged ? "Staged" : "Unstaged"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help(change.path)
                    Spacer(minLength: 4)
                    if change.isConflicted { Menu("Resolve") { conflictActions(change) }.fixedSize() }
                    Button(selected.staged ? "Unstage File" : change.isConflicted ? "Stage Resolution" : "Stage File") {
                        perform(.stage([change], staged: !selected.staged))
                    }
                    .disabled(busy || (selected.staged && change.isConflicted))
                }
                .padding(10)
                Divider()
                if case let .patch(patch) = preview, let raw = patch.rawPatch, change.canStageHunks,
                   patch.canStageHunks, !patch.rows.isEmpty {
                    DeveloperPatchView(document: patch, hunkAction: { index in
                        perform(.hunk(change, staged: selected.staged, index: index, patch: raw))
                    }, hunkTitle: selected.staged ? "Unstage Hunk" : "Stage Hunk", busy: busy)
                    .id(selected)
                } else {
                    DeveloperPreviewContent(preview: preview, error: previewError).id(selected)
                }
            }
        } else if checkout.changes.isEmpty {
            ContentUnavailableView {
                Label("Working Tree Is Clean", systemImage: "checkmark.circle")
            } actions: {
                Button("View History", action: openHistory)
            }
        } else {
            ContentUnavailableView("No Matching Files", systemImage: "magnifyingglass")
        }
    }

    private func loadAmendMessage() async {
        let head = checkout.head
        let path = checkout.path
        let details = await Task.detached { try? DeveloperGit.commitDetails(head, at: path) }.value
        if checkout.head == head, amend, commitMessage.isEmpty, let details {
            commitMessage = details.message
        }
    }

    private func loadPreview() async {
        preview = nil
        previewError = nil
        guard let selected, let change = checkout.changes.first(where: { $0.path == selected.path }) else { return }
        let checkout = checkout
        do {
            let value = try await Task.detached(priority: .userInitiated) {
                try DeveloperFilePreview.load(change, staged: selected.staged, at: checkout)
            }.value
            if !Task.isCancelled { preview = value }
        } catch {
            if !Task.isCancelled { previewError = error.localizedDescription }
        }
    }
}

private struct DeveloperPreviewContent: View {
    let preview: DeveloperFilePreview?
    let error: String?
    var snapshot = false

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Couldn’t Load Preview", systemImage: "exclamationmark.circle", description: Text(error))
            } else {
                switch preview {
                case let .patch(patch) where !patch.rows.isEmpty: DeveloperPatchView(document: patch)
                case .patch: ContentUnavailableView(snapshot ? "Empty File" : "No Text Changes", systemImage: "doc.text")
                case let .versions(versions): DeveloperFileVersionsView(versions: versions, isSnapshot: snapshot)
                case let .unavailable(reason): ContentUnavailableView("Preview Unavailable", systemImage: "doc", description: Text(reason))
                case nil: ProgressView().controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DeveloperFileRow: View {
    let name: String
    let path: String
    var code: Character? = nil
    let selected: Bool
    var icon = "doc"
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 14)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let code {
                    Text(code == "?" ? "A" : String(code))
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(code == "D" ? Color.red : code == "U" ? .orange : code == "A" || code == "?" ? .green : .accentColor)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.09), in: .rect(cornerRadius: 3))
                        .accessibilityLabel(code == "D" ? "Deleted" : code == "U" ? "Conflict" : code == "A" || code == "?" ? "Added" : code == "R" ? "Renamed" : "Modified")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(path)
    }
}

private struct DeveloperPathList<Item, Row: View>: View {
    struct Node: Identifiable {
        let id: String
        let name: String
        let item: Item?
        let children: [Node]
    }

    let items: [Item]
    let path: KeyPath<Item, String>
    @ViewBuilder var row: (Item, String) -> Row
    @State private var collapsed: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(nodes(items, directory: "")) { item in
                    node(item)
                }
            }
            .padding(6)
        }
    }

    private func nodes(_ items: [Item], directory: String) -> [Node] {
        let grouped = Dictionary(grouping: items) { item in
            item[keyPath: path].dropFirst(directory.count).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        }
        return grouped.flatMap { name, contents -> [Node] in
            let fullPath = directory + name
            var entries: [Node] = []
            if let file = contents.first(where: { $0[keyPath: path] == fullPath }) {
                entries.append(Node(id: fullPath, name: name, item: file, children: []))
            }
            let nested = contents.filter { $0[keyPath: path] != fullPath }
            if !nested.isEmpty {
                entries.append(Node(id: fullPath + "/", name: name, item: nil,
                                    children: nodes(nested, directory: fullPath + "/")))
            }
            return entries
        }.sorted {
            if ($0.item == nil) != ($1.item == nil) { return $0.item == nil }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func node(_ item: Node) -> AnyView {
        if let file = item.item { return AnyView(row(file, item.name)) }
        return AnyView(DisclosureGroup(isExpanded: Binding(get: { !collapsed.contains(item.id) }, set: { expanded in
            if expanded { collapsed.remove(item.id) } else { collapsed.insert(item.id) }
        })) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(item.children) { child in node(child) }
            }.padding(.leading, 13)
        } label: {
            Label(item.name, systemImage: "folder")
                .font(.subheadline).lineLimit(1).help(item.id)
        })
    }
}

enum DeveloperCommitAction {
    case branch, tag, checkout, cherryPick, revert, editMessage
}

struct DeveloperHistoryView: View {
    let ref: DeveloperHistoryRef
    let checkout: DeveloperCheckout
    let revision: UUID
    let busy: Bool
    let matchesProject: Bool
    var checkOut: (String, Bool) -> Void
    var build: (DeveloperHistoryCommit) -> Void
    var perform: (DeveloperCommitAction, DeveloperHistoryCommit) -> Void
    var showFileHistory: (String, String) -> Void

    private enum InspectorTab: String, CaseIterable {
        case overview = "Overview", changes = "Changes", files = "Files"
    }

    private struct HistoryRequest: Hashable {
        let revision: UUID
        let ref: DeveloperHistoryRef
        let limit: Int
    }

    @State private var commits: [DeveloperHistoryCommit] = []
    @State private var graph = DeveloperCommitGraph(commits: [])
    @State private var selectedID: String?
    @State private var loading = true
    @State private var historyError: String?
    @State private var limit = 100
    @State private var hasOlder = false
    @State private var filter = ""
    @State private var tab: InspectorTab = .overview
    @State private var avatars: [String: URL] = [:]

    private var avatarRevision: String? {
        switch ref {
        case .outgoing, .stash: nil
        case .head, .file: checkout.trackingHead
        case let .local(branch): checkout.remoteBranches.contains(branch) ? "refs/heads/\(branch)" : nil
        case let .remote(branch): "refs/heads/\(branch)"
        case let .tag(tag): "refs/tags/\(tag)"
        case .remoteReference: nil
        }
    }

    private var avatarLookup: String? {
        guard !loading, !isStash, ref != .outgoing, let selected,
              selected.noReplyAvatar == nil, avatars[selected.id] == nil,
              !checkout.unpushed.contains(selected.id) else { return nil }
        return selected.id
    }

    private var visible: [DeveloperHistoryCommit] {
        guard !filter.isEmpty else { return commits }
        return commits.filter { commit in
            [commit.title, commit.author, commit.id, commit.references].contains { $0.localizedCaseInsensitiveContains(filter) }
        }
    }

    private var selected: DeveloperHistoryCommit? { visible.first { $0.id == selectedID } }
    private var historyHeight: CGFloat { min(252, max(104, CGFloat(visible.count) * 28 + 37)) }
    private var isStash: Bool {
        if case .stash = ref { return true }
        return false
    }
    private var showsGraph: Bool {
        if case .file = ref { return false }
        return filter.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(ref.title).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let branch = branchToCheckOut {
                    Button(branch.track ? "Check Out and Track" : "Check Out", systemImage: "arrow.triangle.branch") {
                        checkOut(branch.name, branch.track)
                    }
                    .disabled(busy)
                }
                if hasOlder {
                    Button { limit += 100 } label: { Image(systemName: "arrow.down.to.line") }
                        .disabled(loading).help("Load Older Commits").accessibilityLabel("Load Older Commits")
                }
                TextField("Filter commits", text: $filter)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 180)
            }
            .padding(.horizontal, 13).padding(.vertical, 8)
            Divider()
            if let historyError {
                ContentUnavailableView("Couldn’t Load History", systemImage: "exclamationmark.circle", description: Text(historyError))
            } else if loading && commits.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                ContentUnavailableView(ref == .outgoing && filter.isEmpty ? "No Commits Waiting to Push" : "No Matching Commits",
                                       systemImage: ref == .outgoing ? "arrow.up.to.line" : "magnifyingglass")
            } else {
                VSplitView {
                    GeometryReader { geometry in
                        DeveloperHistoryTable(commits: visible, graph: showsGraph ? graph : DeveloperCommitGraph(commits: []),
                                              width: geometry.size.width, avatars: avatars, selection: $selectedID)
                    }
                    .frame(minHeight: min(137, historyHeight), idealHeight: historyHeight,
                           maxHeight: visible.count <= 7 ? historyHeight : .infinity)
                    commitPanel.frame(minHeight: 195, maxHeight: .infinity)
                }
            }
        }
        .task(id: HistoryRequest(revision: revision, ref: ref, limit: limit)) { await loadHistory() }
        .task(id: avatarRevision) {
            avatars = [:]
            guard let sha = avatarRevision else { return }
            let slug = checkout.slug
            let path = checkout.path
            let result = await Task.detached(priority: .utility) {
                DeveloperGit.authorAvatars(slug: slug, sha: sha, at: path)
            }.value
            if !Task.isCancelled { avatars.merge(result) { _, latest in latest } }
        }
        .task(id: avatarLookup) {
            guard let sha = avatarLookup else { return }
            let slug = checkout.slug
            let path = checkout.path
            let result = await Task.detached(priority: .utility) {
                DeveloperGit.authorAvatar(slug: slug, sha: sha, at: path)
            }.value
            if !Task.isCancelled, let result { avatars[sha] = result }
        }
        .onChange(of: filter) { _, _ in
            if selected == nil { selectedID = visible.first?.id }
        }
    }

    private var branchToCheckOut: (name: String, track: Bool)? {
        switch ref {
        case .head, .outgoing, .remoteReference, .tag, .stash, .file: nil
        case let .local(name): name == checkout.branch ? nil : (name, false)
        case let .remote(name): name == checkout.branch ? nil : (name, !checkout.localBranches.contains(name))
        }
    }

    @ViewBuilder
    private var commitPanel: some View {
        if let selected {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Picker("Commit inspector", selection: $tab) {
                        ForEach(InspectorTab.allCases, id: \.self) { section in Text(section.rawValue).tag(section) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 258)
                    Spacer(minLength: 4)
                    if selected.id == checkout.head, checkout.unpushed.contains(selected.id), !checkout.branch.isEmpty {
                        Button("Edit Message…", systemImage: "pencil") { perform(.editMessage, selected) }
                            .disabled(busy || checkout.operation != nil)
                    }
                    if matchesProject, checkout.commits.contains(where: { $0.id == selected.id }) {
                        Button("Build…", systemImage: "shippingbox") { build(selected) }
                            .help("Build This Commit").disabled(busy)
                    }
                    commitActions(selected)
                }
                .controlSize(.small).padding(9)
                Divider()
                HStack(spacing: 8) {
                    DeveloperCommitTitle(title: selected.title).font(.headline)
                    Spacer(minLength: 3)
                    Text(selected.id.prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                switch tab {
                case .overview:
                    DeveloperCommitOverview(commit: selected, checkout: checkout.path, avatar: avatars[selected.id]) { parent in
                        if visible.contains(where: { $0.id == parent }) { selectedID = parent }
                        else { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(parent, forType: .string) }
                    }.id(selected.id)
                case .changes:
                    DeveloperCommitChangesView(commit: selected, checkout: checkout.path, isStash: isStash) { path in
                        showFileHistory(path, selected.id)
                    }.id(selected.id)
                case .files:
                    DeveloperCommitFilesView(commit: selected, checkout: checkout.path) { path in
                        showFileHistory(path, selected.id)
                    }.id(selected.id)
                }
            }
        } else {
            ContentUnavailableView("Select a Commit", systemImage: "clock.arrow.circlepath")
        }
    }

    private func commitActions(_ commit: DeveloperHistoryCommit) -> some View {
        Menu {
            Button("Copy Commit SHA") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.id, forType: .string)
            }
            if let url = URL(string: "https://github.com/\(checkout.slug)/commit/\(commit.id)") {
                Link("Open Commit on GitHub", destination: url)
            }
            Divider()
            Button("New Branch Here…") { perform(.branch, commit) }.disabled(busy || checkout.operation != nil)
            Button("Tag Commit…") { perform(.tag, commit) }.disabled(busy)
            Button("Check Out Commit…") { perform(.checkout, commit) }.disabled(busy || checkout.operation != nil)
            Button("Cherry-pick…") { perform(.cherryPick, commit) }
                .disabled(busy || checkout.operation != nil || commit.parents.count > 1 || checkout.branch.isEmpty)
            Button("Revert Commit…") { perform(.revert, commit) }
                .disabled(busy || checkout.operation != nil || commit.parents.count > 1 || checkout.branch.isEmpty)
        } label: {
            Label("Commit Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .help("Commit Actions")
    }

    private func loadHistory() async {
        loading = true
        historyError = nil
        let ref = ref
        let path = checkout.path
        let limit = limit
        do {
            let entries = try await Task.detached(priority: .userInitiated) {
                try DeveloperGit.history(ref, limit: limit + 1, at: path)
            }.value
            guard !Task.isCancelled else { return }
            hasOlder = entries.count > limit
            commits = Array(entries.prefix(limit))
            graph = DeveloperCommitGraph(commits: commits)
            if selected == nil { selectedID = visible.first?.id }
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            historyError = error.localizedDescription
            loading = false
        }
    }
}

private struct DeveloperCommitOverview: View {
    let commit: DeveloperHistoryCommit
    let checkout: URL
    let avatar: URL?
    let parentAction: (String) -> Void
    @State private var details: DeveloperCommitDetails?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let details {
                    let body = details.message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                        .dropFirst().joined().trimmingCharacters(in: .newlines)
                    if !body.isEmpty { Text(body).textSelection(.enabled) }
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                        GridRow {
                            Text("Commit").foregroundStyle(.secondary)
                            Text(commit.id).monospaced().textSelection(.enabled)
                        }
                        GridRow {
                            Text("Author").foregroundStyle(.secondary)
                            HStack(spacing: 7) {
                                DeveloperAuthorAvatar(url: avatar ?? commit.noReplyAvatar, size: 22)
                                Text(details.authorEmail.isEmpty ? commit.author : "\(commit.author) <\(details.authorEmail)>").textSelection(.enabled)
                            }
                        }
                        if let date = commit.date {
                            GridRow {
                                Text("Authored").foregroundStyle(.secondary)
                                Text(date, format: .dateTime.year().month().day().hour().minute())
                            }
                        }
                        if let date = details.committedAt {
                            GridRow {
                                Text("Committed").foregroundStyle(.secondary)
                                Text("\(details.committer) · \(date.formatted(.dateTime.year().month().day().hour().minute()))")
                            }
                        }
                        if !commit.parents.isEmpty {
                            GridRow(alignment: .top) {
                                Text("Parents").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(commit.parents, id: \.self) { parent in
                                        Button(String(parent.prefix(8))) { parentAction(parent) }
                                            .buttonStyle(.link).monospaced()
                                            .help("Select parent in history or copy its SHA")
                                    }
                                }
                            }
                        }
                        if !commit.references.isEmpty {
                            GridRow {
                                Text("References").foregroundStyle(.secondary)
                                Text(commit.references).textSelection(.enabled)
                            }
                        }
                    }.font(.callout)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
        }
        .task(id: commit.id) {
            let id = commit.id
            let path = checkout
            do {
                details = try await Task.detached { try DeveloperGit.commitDetails(id, at: path) }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct DeveloperCommitChangesView: View {
    let commit: DeveloperHistoryCommit
    let checkout: URL
    let isStash: Bool
    let showHistory: (String) -> Void
    @State private var changes: [DeveloperCommittedChange]?
    @State private var loadError: String?
    @State private var selection: DeveloperCommittedChange?
    @State private var filter = ""
    @State private var preview: DeveloperFilePreview?
    @State private var previewError: String?

    private var visible: [DeveloperCommittedChange] {
        (changes ?? []).filter { filter.isEmpty || $0.paths.contains(where: { $0.localizedCaseInsensitiveContains(filter) }) }
    }

    private var selected: DeveloperCommittedChange? {
        selection.flatMap { visible.contains($0) ? $0 : nil } ?? visible.first
    }

    var body: some View {
        Group {
            if let loadError {
                ContentUnavailableView("Couldn’t Load Changes", systemImage: "exclamationmark.circle", description: Text(loadError))
            } else if let changes {
                if changes.isEmpty {
                    ContentUnavailableView("No File Changes", systemImage: "doc.on.doc")
                } else {
                    GeometryReader { geometry in
                        HSplitView {
                            VStack(spacing: 0) {
                                TextField("Filter files", text: $filter).textFieldStyle(.roundedBorder).padding(8)
                                if commit.parents.count > 1 {
                                    Text("Compared with first parent").font(.caption2).foregroundStyle(.secondary).padding(.bottom, 5)
                                }
                                Divider()
                                DeveloperPathList(items: visible, path: \.path) { change, name in
                                    DeveloperFileRow(name: name, path: change.path, code: change.code, selected: change == selected) {
                                        selection = change
                                    }
                                    .contextMenu {
                                        if change.snapshot == nil { Button("Show File History") { showHistory(change.path) } }
                                    }
                                }
                            }
                            .frame(minWidth: 148, idealWidth: 210, maxWidth: max(156, min(285, geometry.size.width * 0.35)))
                            VStack(spacing: 0) {
                                if let selected {
                                    DeveloperPreviewPath(path: selected.path, detail: selected.previousPath.map { "Previously \($0)" })
                                    DeveloperPreviewContent(preview: preview, error: previewError).id(selected.id)
                                } else {
                                    ContentUnavailableView("No Matching Files", systemImage: "magnifyingglass")
                                }
                            }.frame(minWidth: 195, maxWidth: .infinity)
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: commit.id) {
            do {
                let entries = try await Task.detached { [commit, checkout, isStash] in
                    try DeveloperGit.commitChanges(commit, includeUntrackedStash: isStash, at: checkout)
                }.value
                if !Task.isCancelled { changes = entries }
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
        .task(id: selected) {
            preview = nil
            previewError = nil
            guard let selected else { return }
            do {
                let value = try await Task.detached { [commit, checkout] in
                    try DeveloperFilePreview.load(selected, in: commit, at: checkout)
                }.value
                if !Task.isCancelled { preview = value }
            } catch {
                if !Task.isCancelled { previewError = error.localizedDescription }
            }
        }
    }
}

private struct DeveloperSnapshotSelection: Hashable {
    let entry: DeveloperTreeEntry
    let path: String
}

private struct DeveloperCommitFilesView: View {
    let commit: DeveloperHistoryCommit
    let checkout: URL
    let showHistory: (String) -> Void
    @State private var selected: DeveloperSnapshotSelection?
    @State private var filter = ""
    @State private var preview: DeveloperFilePreview?
    @State private var previewError: String?

    var body: some View {
        GeometryReader { geometry in
            HSplitView {
                VStack(spacing: 0) {
                    TextField("Filter file names", text: $filter).textFieldStyle(.roundedBorder).padding(8)
                    Divider()
                    ScrollView {
                        DeveloperSnapshotDirectory(object: commit.id, path: "", checkout: checkout,
                                                   filter: filter, selected: selected, select: { selected = $0 }, showHistory: showHistory)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(minWidth: 148, idealWidth: 210, maxWidth: max(156, min(285, geometry.size.width * 0.35)))
                VStack(spacing: 0) {
                    if let selected {
                        DeveloperPreviewPath(path: selected.path)
                        DeveloperPreviewContent(preview: preview, error: previewError, snapshot: true).id(selected)
                    } else {
                        ContentUnavailableView("Select a File", systemImage: "doc.text")
                    }
                }.frame(minWidth: 195, maxWidth: .infinity)
            }
        }
        .task(id: selected) {
            preview = nil
            previewError = nil
            guard let selected else { return }
            do {
                let value = try await Task.detached { [checkout] in try DeveloperFilePreview.load(selected.entry, at: checkout) }.value
                if !Task.isCancelled { preview = value }
            } catch {
                if !Task.isCancelled { previewError = error.localizedDescription }
            }
        }
    }
}

private struct DeveloperSnapshotDirectory: View {
    let object: String
    let path: String
    let checkout: URL
    let filter: String
    let selected: DeveloperSnapshotSelection?
    let select: (DeveloperSnapshotSelection) -> Void
    let showHistory: (String) -> Void
    @State private var entries: [DeveloperTreeEntry]?
    @State private var error: String?
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(7)
            } else if let entries {
                let visible = entries.filter {
                    $0.isDirectory || filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
                }
                if visible.isEmpty {
                    Text(filter.isEmpty ? "Empty folder" : "No matching files").font(.caption).foregroundStyle(.secondary).padding(7)
                }
                ForEach(visible) { entry in
                    let fullPath = path + entry.name
                    if entry.isDirectory {
                        folder(entry, fullPath: fullPath)
                    } else {
                        let target = DeveloperSnapshotSelection(entry: entry, path: fullPath)
                        DeveloperFileRow(name: entry.name, path: fullPath, selected: target == selected,
                                         icon: entry.kind == "commit" ? "shippingbox" : "doc") { select(target) }
                            .contextMenu { Button("Show File History") { showHistory(fullPath) } }
                    }
                }
            } else {
                ProgressView().controlSize(.small).padding(8)
            }
        }
        .task(id: object) {
            do {
                let result = try await Task.detached { [checkout, object] in try DeveloperGit.tree(object, at: checkout) }.value
                if !Task.isCancelled { entries = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func folder(_ entry: DeveloperTreeEntry, fullPath: String) -> some View {
        let expanded = Binding(get: { self.expanded.contains(entry.name) }, set: { open in
            if open { self.expanded.insert(entry.name) } else { self.expanded.remove(entry.name) }
        })
        return DisclosureGroup(isExpanded: expanded) {
            if expanded.wrappedValue {
                DeveloperSnapshotDirectory(object: entry.object, path: fullPath + "/", checkout: checkout,
                                           filter: filter, selected: selected, select: select, showHistory: showHistory)
                    .padding(.leading, 13)
            }
        } label: {
            Label(entry.name, systemImage: "folder").font(.subheadline).lineLimit(1).help(fullPath)
        }
    }
}

private struct DeveloperPreviewPath: View {
    let path: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(path).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
        .help(path)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 7)
        Divider()
    }
}

private struct DeveloperCommitTitle: View {
    let title: String

    private static let prefix = "chore(shiphook):"
    private var isShipHook: Bool { title.lowercased().hasPrefix(Self.prefix) }
    private var displayTitle: String {
        guard isShipHook else { return title }
        let subject = title.dropFirst(Self.prefix.count)
        let markers = [" [shiphook skip]", " [skip shiphook]"]
        let suffix = markers.first { subject.lowercased().hasSuffix($0) }
        return subject.dropLast(suffix?.count ?? 0).trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        HStack(spacing: 5) {
            if isShipHook {
                Image("ShipHookCommitMark")
                    .renderingMode(.template)
                    .resizable().scaledToFit().frame(width: 15, height: 15)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("ShipHook commit")
            }
            Text(displayTitle).lineLimit(1)
        }
        .help(title)
    }
}

private struct DeveloperHistoryTable: NSViewRepresentable {
    let commits: [DeveloperHistoryCommit]
    let graph: DeveloperCommitGraph
    let width: CGFloat
    let avatars: [String: URL]
    @Binding var selection: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

        let table = NSTableView()
        table.style = .fullWidth
        table.autoresizingMask = [.width]
        table.rowHeight = 28
        // Keep adjacent graph cells touching, including when a row is selected.
        table.intercellSpacing = .zero
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("Commit history")
        for (id, title, width, minimum) in [("graph", "", 38.0, 27.0), ("title", "Commit", 340, 160),
                                            ("author", "Author", 112, 75), ("date", "Date", 94, 75), ("sha", "SHA", 75, 60)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.minWidth = minimum
            column.width = id == "graph" ? CGFloat(graph.width * 11 + 17) : width
            column.resizingMask = id == "graph" ? [] : .userResizingMask
            table.addTableColumn(column)
        }
        fitTitleColumn(table)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let previous = coordinator.parent.commits
        let avatarsChanged = coordinator.parent.avatars != avatars
        let resized = coordinator.parent.width != width || coordinator.parent.graph.width != graph.width
        coordinator.parent = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        if previous != commits || avatarsChanged || table.numberOfRows != commits.count {
            table.tableColumns.first?.width = CGFloat(graph.width * 11 + 17)
            table.reloadData()
        }
        if resized { fitTitleColumn(table) }
        if let selection, let row = commits.firstIndex(where: { $0.id == selection }) {
            if row != table.selectedRow { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }
    }

    private func fitTitleColumn(_ table: NSTableView) {
        let columns = table.tableColumns
        let title = columns[1]
        let occupied = columns.reduce(0) { $0 + ($1 === title ? 0 : $1.width) }
        title.width = max(title.minWidth, width - occupied)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: DeveloperHistoryTable
        var updating = false

        init(_ parent: DeveloperHistoryTable) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.commits.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            SelectionRow()
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let index = table.selectedRow
            parent.selection = parent.commits.indices.contains(index) ? parent.commits[index].id : nil
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard let column else { return nil }
            let commit = parent.commits[index]
            let content = AnyView(cell(column.identifier.rawValue, commit: commit))
            if let existing = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSHostingView<AnyView> {
                existing.rootView = content
                return existing
            }
            let view = NSHostingView(rootView: content)
            view.identifier = column.identifier
            return view
        }

        @ViewBuilder
        private func cell(_ column: String, commit: DeveloperHistoryCommit) -> some View {
            if column == "graph" {
                if let row = parent.graph.rows[commit.id] { DeveloperGraphRow(row: row) }
            } else {
                HStack(spacing: 6) {
                    switch column {
                    case "title":
                        if let ref = commit.references.split(separator: ",").first {
                            let name = ref.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "HEAD -> ", with: "")
                            Text(name.count <= 20 ? name : String(name.prefix(19)) + "…")
                                .font(.caption.weight(.medium)).lineLimit(1)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .foregroundStyle(Color.accentColor)
                                .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 4))
                                .help(commit.references)
                        }
                        DeveloperCommitTitle(title: commit.title)
                    case "author":
                        DeveloperAuthorAvatar(url: parent.avatars[commit.id] ?? commit.noReplyAvatar, size: 17)
                        Text(commit.author)
                    case "date": if let date = commit.date { Text(date, format: .dateTime.year().month().day()) }
                    default: Text(commit.id.prefix(7)).monospaced()
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Divider().opacity(0.65) }
            }
        }
    }

    private final class SelectionRow: NSTableRowView {
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override func drawSelection(in dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.15 : 0.09).setFill()
            dirtyRect.fill()
        }
    }
}

private struct DeveloperAuthorAvatar: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

private struct DeveloperGraphRow: View {
    let row: DeveloperCommitGraph.Row
    private let colors: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo, .mint]

    var body: some View {
        Canvas { context, size in
            let height = size.height
            func x(_ lane: Int) -> CGFloat { 7 + CGFloat(lane) * 11 }
            for edge in row.edges {
                let y1 = height * CGFloat(edge.start)
                let y2 = height * CGFloat(edge.end)
                let x1 = x(edge.from)
                let x2 = x(edge.to)
                var path = Path()
                path.move(to: CGPoint(x: x1, y: y1))
                path.addCurve(to: CGPoint(x: x2, y: y2), control1: CGPoint(x: x1, y: (y1 + y2) / 2),
                              control2: CGPoint(x: x2, y: (y1 + y2) / 2))
                context.stroke(path, with: .color(colors[edge.color % colors.count]), lineWidth: 1.7)
            }
            let point = CGRect(x: x(row.lane) - 3, y: height / 2 - 3, width: 6, height: 6)
            context.fill(Path(ellipseIn: point), with: .color(colors[row.color % colors.count]))
        }
        .accessibilityHidden(true)
    }
}
