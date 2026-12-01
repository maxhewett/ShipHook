import Foundation

struct DeveloperCommit: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
}

enum DeveloperHistoryRef: Hashable, Sendable {
    case head
    case local(String)
    case remote(String)
    case remoteReference(String)
    case tag(String)
    case stash(DeveloperStash)
    case file(String, start: String)

    var revision: String {
        switch self {
        case .head: "HEAD"
        case let .local(name): "refs/heads/\(name)"
        case let .remote(name): "refs/remotes/origin/\(name)"
        case let .remoteReference(name): "refs/remotes/\(name)"
        case let .tag(name): "refs/tags/\(name)"
        case let .stash(entry): entry.id
        case let .file(_, start): start
        }
    }

    var title: String {
        switch self {
        case .head: "History"
        case let .local(name): name
        case let .remote(name): "origin/\(name)"
        case let .remoteReference(name): name
        case let .tag(name): name
        case let .stash(entry): entry.title
        case let .file(path, _): "History · \((path as NSString).lastPathComponent)"
        }
    }
}

struct DeveloperStash: Identifiable, Hashable, Sendable {
    let id: String
    let ref: String
    let title: String
}

struct DeveloperSubmodule: Identifiable, Sendable {
    let id: String
    let status: Character
}

struct DeveloperGitRemote: Identifiable, Sendable {
    let id: String
    let branches: [String]
}

enum DeveloperGitOperation: String, Sendable {
    case merge, rebase, cherryPick = "cherry-pick", revert

    var title: String {
        switch self {
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .cherryPick: "Cherry-pick"
        case .revert: "Revert"
        }
    }
}

struct DeveloperCommitDetails: Sendable {
    let message: String
    let authorEmail: String
    let committer: String
    let committedAt: Date?
}

struct DeveloperCommittedChange: Identifiable, Hashable, Sendable {
    let code: Character
    let path: String
    let previousPath: String?
    var snapshot: String? = nil
    var id: String { path }
    var paths: [String] { [previousPath, path].compactMap { $0 } }
}

struct DeveloperTreeEntry: Identifiable, Hashable, Sendable {
    let name: String
    let object: String
    let kind: String
    var id: String { name }
    var isDirectory: Bool { kind == "tree" }
}

struct DeveloperHistoryCommit: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let author: String
    let date: Date?
    let parents: [String]
    let references: String
}

struct DeveloperCommitGraph {
    struct Edge {
        let from: Int
        let to: Int
        let start: Double
        let end: Double
        let color: Int
    }

    struct Row {
        let lane: Int
        let color: Int
        let edges: [Edge]
    }

    var rows: [String: Row] = [:]
    var width = 1

    init(commits: [DeveloperHistoryCommit]) {
        var lanes: [(id: String, color: Int)] = []
        var nextColor = 0
        for commit in commits {
            let topLanes = lanes
            let existing = lanes.firstIndex { $0.id == commit.id }
            let node = existing ?? lanes.count
            let color: Int
            if let existing {
                color = lanes.remove(at: existing).color
            } else {
                color = nextColor
                nextColor += 1
            }
            var insertAt = node
            for (index, parent) in commit.parents.enumerated() where !lanes.contains(where: { $0.id == parent }) {
                let parentColor = index == 0 ? color : nextColor
                if index > 0 { nextColor += 1 }
                lanes.insert((parent, parentColor), at: insertAt)
                insertAt += 1
            }
            var edges: [Edge] = []
            if let existing {
                edges.append(Edge(from: existing, to: node, start: 0, end: 0.5, color: color))
            }
            for (index, lane) in topLanes.enumerated() where lane.id != commit.id {
                if let target = lanes.firstIndex(where: { $0.id == lane.id }) {
                    edges.append(Edge(from: index, to: target, start: 0, end: 1, color: lane.color))
                }
            }
            for parent in commit.parents {
                if let target = lanes.firstIndex(where: { $0.id == parent }) {
                    edges.append(Edge(from: node, to: target, start: 0.5, end: 1, color: lanes[target].color))
                }
            }
            rows[commit.id] = Row(lane: node, color: color, edges: edges)
            width = max(width, topLanes.count, lanes.count, node + 1)
        }
    }
}

struct DeveloperPullRequest: Decodable, Sendable {
    var title: String
    var url: URL
    var number: Int
    var reviewDecision: String?

    struct Check: Decodable, Identifiable, Sendable {
        var name: String?
        var context: String?
        var status: String?
        var state: String?
        var conclusion: String?

        var id: String { name ?? context ?? "Check" }
        var result: String { [conclusion, state, status].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "Unknown" }
    }

    var statusCheckRollup: [Check]?
}

struct DeveloperChange: Identifiable, Equatable, Sendable {
    let path: String
    let previousPath: String?
    let index: Character
    let worktree: Character

    var id: String { path }
    var isUntracked: Bool { index == "?" }
    var isStaged: Bool { index != " " && !isUntracked }
    var isUnstaged: Bool { worktree != " " }
    var isConflicted: Bool { ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(String([index, worktree])) }
    var canStageHunks: Bool { previousPath == nil && [" ", "M"].contains(index) && [" ", "M"].contains(worktree) }

    var paths: [String] { [previousPath, path].compactMap { $0 } }
}

struct DeveloperCheckout: Sendable {
    var path: URL
    var slug: String
    var branch: String
    var head: String
    var changes: [DeveloperChange]
    var indexChanges = ""
    var localBranches: [String]
    var remoteBranches: [String]
    var commits: [DeveloperCommit]
    var unpushed: Set<String>
    var remoteHead: String?
    var trackingHead: String? = nil
    var branchSync: DeveloperBranchSync? = nil
    var tags: [String] = []
    var stashes: [DeveloperStash] = []
    var submodules: [DeveloperSubmodule] = []
    var operation: DeveloperGitOperation? = nil
    var additionalRemotes: [DeveloperGitRemote] = []
}

enum DeveloperBranchSync: Sendable {
    case counts(ahead: Int, behind: Int)
    case remoteUpdated
    case localOnly

    var hasIncoming: Bool {
        switch self {
        case let .counts(ahead, behind): ahead == 0 && behind > 0
        case .remoteUpdated: true
        case .localOnly: false
        }
    }
}

struct DeveloperGitHubDetails: Sendable {
    let pullRequest: DeveloperPullRequest?
    let lastRelease: String?
    let releaseChanges: String?
}

enum DeveloperGit {
    private static let runner = ProcessCommandRunner()

    static func checkoutRoot(_ location: URL) throws -> URL {
        let root = try git(["rev-parse", "--show-toplevel"], at: location)
        return URL(fileURLWithPath: root, isDirectory: true)
    }

    static func inspect(_ location: URL) throws -> DeveloperCheckout {
        let path = try checkoutRoot(location)
        let remote = try git(["remote", "get-url", "origin"], at: path)
        guard let slug = githubSlug(remote) else {
            throw DeveloperJobError("This checkout needs a GitHub origin remote.")
        }
        let branch = (try? git(["symbolic-ref", "--quiet", "--short", "HEAD"], at: path)) ?? ""
        let head = try git(["rev-parse", "HEAD"], at: path)
        let log = try git(["log", "-n", "50", "--format=%H%x09%s"], at: path)
        let commits = sourceCommits(from: log)
        let remoteRef = "refs/remotes/origin/\(branch)"
        let trackingHead = branch.isEmpty ? nil : try? git(["rev-parse", "--verify", remoteRef], at: path)
        let remoteHead = branch.isEmpty ? nil : releaseHead(of: remoteRef, at: path)
        let unpushed: Set<String>
        if remoteHead != nil, let ahead = try? git(["rev-list", "--max-count=50", "\(remoteRef)..HEAD"], at: path) {
            unpushed = Set(ahead.split(separator: "\n").map(String.init))
        } else {
            unpushed = Set(commits.map(\.id))
        }
        let changes = try status(at: path)
        let indexChanges = try stagedDiffSignature(at: path)
        let localBranches = try git(["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads/"], at: path)
            .split(separator: "\n").map(String.init)
        let remoteRefs = try git(["for-each-ref", "--format=%(refname:lstrip=2)%09%(symref)", "refs/remotes/"], at: path)
            .split(separator: "\n").compactMap { line -> String? in
                guard line.hasSuffix("\t") else { return nil }
                return String(line.dropLast())
            }
        let remoteNames = try git(["remote"], at: path).split(separator: "\n").map(String.init)
        let orderedNames = remoteNames.sorted { $0.count > $1.count }
        let byRemote = Dictionary(grouping: remoteRefs) { reference in
            orderedNames.first { reference.hasPrefix($0 + "/") } ?? ""
        }
        let remotes = remoteNames.map { name in
            DeveloperGitRemote(id: name, branches: (byRemote[name] ?? []).map { String($0.dropFirst(name.count + 1)) })
        }
        let remoteBranches = remotes.first { $0.id == "origin" }?.branches ?? []
        return DeveloperCheckout(
            path: path, slug: slug, branch: branch, head: head, changes: changes, indexChanges: indexChanges,
            localBranches: localBranches, remoteBranches: remoteBranches, commits: commits, unpushed: unpushed, remoteHead: remoteHead,
            trackingHead: trackingHead, branchSync: trackingHead.flatMap { compare(head, with: $0, at: path) },
            tags: try git(["tag", "--list", "--sort=-version:refname"], at: path).split(separator: "\n").map(String.init),
            stashes: try listStashes(at: path), submodules: listSubmodules(at: path), operation: inProgress(at: path),
            additionalRemotes: remotes.filter { $0.id != "origin" }
        )
    }

    static func checkOrigin(_ checkout: DeveloperCheckout, cancellation: CommandCancellation) throws -> DeveloperBranchSync {
        let ref = "refs/heads/\(checkout.branch)"
        let output = try git(["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=8", "ls-remote", "--refs", "origin", ref],
                             at: checkout.path, environment: ["GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS_REQUIRE": "never"],
                             cancellation: cancellation)
        guard let revision = output.split(separator: "\t").first, !revision.isEmpty else { return .localOnly }
        let sha = String(revision)
        guard [40, 64].contains(sha.utf8.count), sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DeveloperJobError("Couldn’t read the branch revision from origin.")
        }
        if sha == checkout.trackingHead, let status = checkout.branchSync { return status }
        return compare(checkout.head, with: sha, at: checkout.path) ?? .remoteUpdated
    }

    private static func compare(_ head: String, with remote: String, at path: URL) -> DeveloperBranchSync? {
        let counts = (try? git(["rev-list", "--left-right", "--count", "\(head)...\(remote)"], at: path))?
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard let counts, counts.count == 2 else { return nil }
        return .counts(ahead: counts[0], behind: counts[1])
    }

    static func githubDetails(for checkout: DeveloperCheckout, releaseTagPrefix: String?) -> DeveloperGitHubDetails {
        let path = checkout.path
        let tag = latestReleaseTag(slug: checkout.slug, prefix: releaseTagPrefix, at: path)
        let comparison: String?
        if let tag, !tag.isEmpty,
           let releasedCommit = try? git(["rev-parse", "--verify", "refs/tags/\(tag)^{commit}"], at: path) {
            let summary = try? git(["--no-pager", "log", "--oneline", "-n", "30", "\(releasedCommit)..\(checkout.head)", "--"], at: path)
            let changes = try? git(["--no-pager", "diff", "--stat", "\(releasedCommit)...\(checkout.head)", "--"], at: path)
            comparison = [summary, changes].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        } else {
            comparison = nil
        }
        let prJSON = checkout.branch.isEmpty ? nil : try? gh([
            "pr", "view", checkout.branch, "--repo", checkout.slug, "--json", "number,title,url,reviewDecision,statusCheckRollup"
        ], at: path)
        let pullRequest = prJSON.flatMap { try? JSONDecoder().decode(DeveloperPullRequest.self, from: Data($0.utf8)) }
        return DeveloperGitHubDetails(pullRequest: pullRequest, lastRelease: tag, releaseChanges: comparison)
    }

    static func workingCopySnapshot(_ checkout: DeveloperCheckout, enabledBranches: [String], releaseBranch: String) throws -> DeveloperWorkingCopyBuild {
        let root = checkout.path
        let head = try git(["rev-parse", "HEAD"], at: root)
        let branch = (try? git(["symbolic-ref", "--quiet", "--short", "HEAD"], at: root)) ?? ""
        let candidates = Array(Set(enabledBranches)).sorted()
        let preferred = [branch, releaseBranch].filter { candidates.contains($0) }
        let base = (preferred + candidates).lazy.compactMap { name -> (String, String)? in
            let remote = "refs/remotes/origin/\(name)"
            return (try? git(["merge-base", head, remote], at: root)).map { (name, $0) }
        }.first
        guard let (sourceBranch, baseCommit) = base else {
            throw DeveloperJobError("Fetch from origin first. Run needs a common Git commit on a branch enabled on the build Mac.")
        }
        if (try? git(["config", "--bool", "core.sparseCheckout"], at: root)) == "true" {
            throw DeveloperJobError("Run needs a full checkout. Open a checkout without sparse checkout.")
        }
        let status = try git(["diff", "--raw", "HEAD", "--ignore-submodules=none", "--"], at: root)
        guard !status.split(separator: "\n").contains(where: { $0.hasPrefix(":160000 ") }) else {
            throw DeveloperJobError("Push submodule changes and update the parent repository before running.")
        }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ShipHook-snapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let objects = scratch.appendingPathComponent("objects")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: false)
        let localObjects = try git(["rev-parse", "--path-format=absolute", "--git-path", "objects"], at: root)
        let environment = [
            "GIT_INDEX_FILE": scratch.appendingPathComponent("index").path,
            "GIT_OBJECT_DIRECTORY": objects.path,
            "GIT_ALTERNATE_OBJECT_DIRECTORIES": localObjects
        ]
        _ = try git(["read-tree", head], at: root, environment: environment)
        _ = try git(["add", "--all", "--", "."], at: root, environment: environment)
        let raw = try git(["diff", "--cached", "--raw", baseCommit, "--"], at: root, environment: environment)
        guard !raw.split(separator: "\n").contains(where: { $0.hasPrefix(":160000 ") || $0.hasPrefix(":000000 160000 ") }) else {
            throw DeveloperJobError("Push submodule changes and update the parent repository before running.")
        }
        let patchURL = scratch.appendingPathComponent("working.patch")
        _ = try git(["diff", "--cached", "--binary", "--full-index", "--no-ext-diff", "--no-textconv",
                     "--output=\(patchURL.path)", baseCommit, "--"], at: root, environment: environment)
        let size = try patchURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= DeveloperWorkingCopyBuild.maximumPatchBytes else {
            throw DeveloperJobError("These changes exceed the 12 MiB Run limit. Push part of the work, fetch, and try again.")
        }
        return DeveloperWorkingCopyBuild(id: UUID(), branch: sourceBranch, baseCommit: baseCommit, patch: try Data(contentsOf: patchURL))
    }

    static func history(_ ref: DeveloperHistoryRef, limit: Int = 100, at path: URL) throws -> [DeveloperHistoryCommit] {
        let revisions = ref == .head ? ["HEAD", "--branches", "--remotes", "--tags"] : [ref.revision]
        let count = if case .stash = ref { 1 } else { limit }
        let paths: [String]
        let options: [String]
        if case let .file(file, _) = ref { paths = [file]; options = ["--follow"] }
        else { paths = []; options = [] }
        let output = try git(
            ["log", "-n", String(count), "--topo-order", "--decorate=short", "-z", "--format=%H%x00%s%x00%an%x00%aI%x00%P%x00%D"]
                + options + revisions + ["--"] + paths, at: path
        )
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
        let formatter = ISO8601DateFormatter()
        return stride(from: 0, to: fields.count - 5, by: 6).map { index in
            DeveloperHistoryCommit(
                id: String(fields[index]), title: String(fields[index + 1]), author: String(fields[index + 2]),
                date: formatter.date(from: String(fields[index + 3])),
                parents: fields[index + 4].split(separator: " ").map(String.init),
                references: String(fields[index + 5])
            )
        }
    }

    static func commitDetails(_ id: String, at path: URL) throws -> DeveloperCommitDetails {
        let fields = try git(["show", "-s", "--format=%ae%x00%cn%x00%cI%x00%B", id, "--"], at: path)
            .split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4 else { throw DeveloperJobError("Couldn’t read commit metadata.") }
        return .init(message: String(fields[3]), authorEmail: String(fields[0]), committer: String(fields[1]),
                     committedAt: ISO8601DateFormatter().date(from: String(fields[2])))
    }

    static func commitChanges(_ commit: DeveloperHistoryCommit, includeUntrackedStash: Bool = false, at path: URL) throws -> [DeveloperCommittedChange] {
        let fields = try git(commitDiffArguments(commit, options: ["--name-status", "-z", "-M"]), at: path).split(separator: "\0")
        var changes: [DeveloperCommittedChange] = []
        var cursor = 0
        while cursor + 1 < fields.count, let code = fields[cursor].first {
            let moved = code == "R" || code == "C"
            let destination = cursor + (moved ? 2 : 1)
            guard destination < fields.count else { break }
            changes.append(.init(code: code, path: String(fields[destination]),
                                 previousPath: moved ? String(fields[cursor + 1]) : nil))
            cursor = destination + 1
        }
        if includeUntrackedStash, commit.parents.count == 3 {
            let snapshot = commit.parents[2]
            let paths = try git(["ls-tree", "-r", "-z", "--name-only", snapshot], at: path).split(separator: "\0")
            changes += paths.map { .init(code: "A", path: String($0), previousPath: nil, snapshot: snapshot) }
        }
        return changes
    }

    static func commitPatch(_ commit: DeveloperHistoryCommit, change: DeveloperCommittedChange, at path: URL) throws -> String {
        let options = ["-p", "-M", "--no-color", "--no-ext-diff", "--no-textconv"]
        if let snapshot = change.snapshot {
            return try git(["diff-tree", "--root", "--no-commit-id", "-r"] + options + [snapshot, "--", change.path], at: path)
        }
        return try git(commitDiffArguments(commit, options: options)
            + change.paths, at: path)
    }

    private static func commitDiffArguments(_ commit: DeveloperHistoryCommit, options: [String]) -> [String] {
        if let parent = commit.parents.first { return ["diff"] + options + [parent, commit.id, "--"] }
        return ["diff-tree", "--root", "--no-commit-id", "-r"] + options + [commit.id, "--"]
    }

    static func tree(_ object: String, at path: URL) throws -> [DeveloperTreeEntry] {
        let entries = try git(["ls-tree", "-z", object], at: path)
        return entries.split(separator: "\0").compactMap { row in
            guard let tab = row.firstIndex(of: "\t") else { return nil }
            let metadata = row[..<tab].split(separator: " ")
            guard metadata.count == 3 else { return nil }
            return DeveloperTreeEntry(name: String(row[row.index(after: tab)...]),
                                      object: String(metadata[2]), kind: String(metadata[1]))
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func sourceCommits(from log: String) -> [DeveloperCommit] {
        log.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard let sha = parts.first else { return nil }
            let title = parts.count > 1 ? String(parts[1]) : ""
            guard !ShipHookFeedCommit.isManaged(title) else { return nil }
            return DeveloperCommit(id: String(sha), title: title)
        }
    }

    private static func latestReleaseTag(slug: String, prefix: String?, at path: URL) -> String? {
        guard let prefix else {
            return (try? gh(["release", "view", "--repo", slug, "--json", "tagName", "--jq", ".tagName"], at: path))
                ?? (try? git(["describe", "--tags", "--abbrev=0"], at: path))
        }

        func matches(_ tag: String) -> Bool {
            ShipHookReleaseTag.matches(tag, prefix: prefix) && !tag.hasSuffix("-beta")
        }

        if let releases = try? gh(["release", "list", "--repo", slug, "--limit", "100", "--exclude-drafts", "--exclude-pre-releases", "--json", "tagName", "--jq", ".[].tagName"], at: path),
           let tag = releases.split(separator: "\n").map(String.init).first(where: matches) {
            return tag
        }
        return (try? git(["tag", "--merged", "HEAD", "--list", "\(prefix)*", "--sort=-version:refname"], at: path))?
            .split(separator: "\n").map(String.init).first(where: matches)
    }

    private static func releaseHead(of ref: String, at path: URL) -> String? {
        var offset = 0
        while let log = try? git(["log", "--first-parent", "--format=%H%x09%s", "-n", "50", "--skip=\(offset)", ref], at: path),
              !log.isEmpty {
            if let commit = sourceCommits(from: log).first { return commit.id }
            offset += 50
        }
        return nil
    }

    private static func status(at path: URL) throws -> [DeveloperChange] {
        let records = try git(["status", "--porcelain=v1", "-z", "--untracked-files=all"], at: path)
            .split(separator: "\0")
        var changes: [DeveloperChange] = []
        var cursor = records.startIndex
        while cursor < records.endIndex {
            let record = records[cursor]
            cursor += 1
            let prefix = Array(record.utf8.prefix(3))
            guard prefix.count == 3, prefix[2] == 32 else { continue }
            let index = Character(UnicodeScalar(prefix[0]))
            let worktree = Character(UnicodeScalar(prefix[1]))
            var previousPath: String?
            if [index, worktree].contains(where: { $0 == "R" || $0 == "C" }), cursor < records.endIndex {
                previousPath = String(records[cursor])
                cursor += 1
            }
            let path = String(decoding: record.utf8.dropFirst(3), as: UTF8.self)
            changes.append(.init(path: path, previousPath: previousPath, index: index, worktree: worktree))
        }
        return changes
    }

    static func diff(_ change: DeveloperChange, staged: Bool, at checkout: DeveloperCheckout) throws -> String {
        let options = ["--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "--unified=3"]
        if change.isUntracked {
            do {
                return try git(["diff", "--no-index"] + options + ["--", "/dev/null", change.path], at: checkout.path)
            } catch CommandError.nonZeroExit(let result) where result.exitCode == 1 {
                return result.output
            }
        }
        return try git(["diff"] + options + (staged ? ["--cached"] : []) + ["--"] + change.paths, at: checkout.path)
    }

    static func previewBlob(_ revision: String, at checkout: URL, maximumSize: Int) throws -> Data? {
        guard let size = (try? git(["cat-file", "-s", revision], at: checkout)).flatMap(Int.init) else { return nil }
        guard size <= maximumSize else { throw CocoaError(.fileReadTooLarge) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = checkout
        process.arguments = ["cat-file", "blob", revision]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        var data = Data()
        while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= maximumSize - data.count else {
                process.terminate()
                process.waitUntilExit()
                throw CocoaError(.fileReadTooLarge)
            }
            data.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return data
    }

    static func setStaged(_ staged: Bool, changes: [DeveloperChange], at checkout: DeveloperCheckout) throws {
        guard !changes.isEmpty else { return }
        try checkHead(checkout)
        let paths = Set(changes.flatMap { change in
            staged && (change.index == "R" || change.index == "C") ? [change.path] : change.paths
        }).sorted()
        _ = try git((staged ? ["add", "--all", "--"] : ["restore", "--staged", "--"]) + paths, at: checkout.path)
    }

    static func discard(_ change: DeveloperChange, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        guard change.isUnstaged, !change.isUntracked, !change.isConflicted,
              try status(at: checkout.path).contains(change) else {
            throw DeveloperJobError("Refresh the checkout before discarding these changes.")
        }
        _ = try git(["restore", "--worktree", "--", change.path], at: checkout.path)
    }

    static func chooseConflictSide(_ change: DeveloperChange, ours: Bool, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        guard change.isConflicted, try status(at: checkout.path).contains(change) else {
            throw DeveloperJobError("This file is no longer in conflict.")
        }
        let stages = try git(["ls-files", "-u", "-z", "--", change.path], at: checkout.path)
        let exists = stages.split(separator: "\0").contains { record in
            record.split(separator: "\t", maxSplits: 1).first?.hasSuffix(ours ? " 2" : " 3") == true
        }
        if exists {
            _ = try git(["checkout", ours ? "--ours" : "--theirs", "--", change.path], at: checkout.path)
        } else {
            _ = try git(["rm", "--", change.path], at: checkout.path)
        }
    }

    static func applyHunk(_ index: Int, from patch: String, to change: DeveloperChange, staged: Bool, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        guard change.canStageHunks, try diff(change, staged: staged, at: checkout) == patch,
              let hunk = isolatedHunk(index, in: patch) else {
            throw DeveloperJobError("The diff changed. Refresh the checkout and select the hunk again.")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ShipHook-hunk-\(UUID().uuidString).patch")
        try Data(hunk.utf8).write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try git(["apply", "--cached"] + (staged ? ["--reverse"] : []) + ["--", file.path], at: checkout.path)
    }

    private static func isolatedHunk(_ index: Int, in patch: String) -> String? {
        guard !patch.contains("\u{fffd}") else { return nil }
        let lines = patch.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        let starts = lines.indices.filter { lines[$0].hasPrefix("@@ ") }
        guard let first = starts.first, starts.indices.contains(index),
              lines.filter({ $0.hasPrefix("diff --git ") }).count == 1,
              !lines[..<first].contains(where: { $0.hasPrefix("old mode ") || $0.hasPrefix("new mode ") }) else { return nil }
        let end = index + 1 < starts.count ? starts[index + 1] : lines.count
        return (Array(lines[..<first]) + lines[starts[index]..<end]).joined(separator: "\n") + "\n"
    }

    private static func stagedDiffSignature(at path: URL) throws -> String {
        try git(["diff", "--cached", "--raw", "--no-abbrev", "--no-renames", "-z"], at: path)
    }

    static func commit(_ message: String, amend: Bool = false, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        let current = try status(at: checkout.path)
        guard amend || current.contains(where: \.isStaged) else { throw DeveloperJobError("Stage files before committing.") }
        guard (!amend || inProgress(at: checkout.path) == nil), !current.contains(where: \.isConflicted),
              try stagedDiffSignature(at: checkout.path) == checkout.indexChanges else {
            throw DeveloperJobError("The staged files changed. Refresh the checkout before committing.")
        }
        _ = try git(["commit"] + (amend ? ["--amend"] : []) + ["-m", message], at: checkout.path)
    }

    static func switchBranch(_ name: String, trackingRemote: Bool, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        let arguments = trackingRemote ? ["switch", "--track", "--", "origin/\(name)"] : ["switch", "--", name]
        _ = try git(arguments, at: checkout.path)
    }

    static func createBranch(_ name: String, at checkout: DeveloperCheckout, start: String? = nil) throws {
        try checkHead(checkout)
        _ = try git(["switch", "-c", name] + (start.map { ["--no-track", "--", $0] } ?? []), at: checkout.path)
    }

    static func renameBranch(_ name: String, to newName: String, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["branch", "-m", "--", name, newName], at: checkout.path)
    }

    static func deleteBranch(_ name: String, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["branch", "-d", "--", name], at: checkout.path)
    }

    static func checkoutCommit(_ id: String, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["switch", "--detach", "--", id], at: checkout.path)
    }

    static func createTag(_ name: String, message: String, at commit: String, in checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["tag"] + (message.isEmpty ? [] : ["-a", "-m", message]) + ["--", name, commit], at: checkout.path)
    }

    static func deleteTag(_ name: String, at checkout: DeveloperCheckout) throws {
        _ = try git(["tag", "-d", "--", name], at: checkout.path)
    }

    static func pushTag(_ name: String, at checkout: DeveloperCheckout) throws {
        try verifyPushDestination(checkout)
        let ref = "refs/tags/\(name)"
        _ = try git(["push", "origin", "\(ref):\(ref)"], at: checkout.path)
    }

    private static func listStashes(at path: URL) throws -> [DeveloperStash] {
        let fields = try git(["stash", "list", "-z", "--format=%H%x00%gd%x00%gs"], at: path)
            .split(separator: "\0", omittingEmptySubsequences: false)
        return stride(from: 0, to: max(0, fields.count - 2), by: 3).map { index in
            DeveloperStash(id: String(fields[index]), ref: String(fields[index + 1]), title: String(fields[index + 2]))
        }
    }

    static func saveStash(_ message: String, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["--message", message]),
                    at: checkout.path, environment: ["GIT_LITERAL_PATHSPECS": "0"])
    }

    enum StashAction: String, Sendable { case apply, pop, drop }

    static func useStash(_ stash: DeveloperStash, action: StashAction, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        let matches = try listStashes(at: checkout.path).filter { $0.id == stash.id }
        guard let current = matches.first(where: { $0.ref == stash.ref }) ?? (matches.count == 1 ? matches.first : nil) else {
            throw DeveloperJobError("This stash is no longer in the checkout.")
        }
        let options = action == .drop ? [] : ["--index"]
        _ = try git(["stash", action.rawValue] + options + [action == .apply ? current.id : current.ref],
                    at: checkout.path, environment: ["GIT_LITERAL_PATHSPECS": "0"])
    }

    private static func listSubmodules(at path: URL) -> [DeveloperSubmodule] {
        guard FileManager.default.fileExists(atPath: path.appendingPathComponent(".gitmodules").path),
              let output = try? git(["config", "--null", "--file", ".gitmodules", "--get-regexp", #"^submodule\..*\.path$"#], at: path) else { return [] }
        return output.split(separator: "\0").compactMap { entry in
            guard let separator = entry.firstIndex(of: "\n") else { return nil }
            let module = String(entry[entry.index(after: separator)...])
            guard let line = try? git(["submodule", "status", "--", module], at: path), let status = line.first else { return nil }
            return DeveloperSubmodule(id: module, status: status)
        }
    }

    static func updateSubmodule(_ module: DeveloperSubmodule, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        _ = try git(["submodule", "update", "--init", "--recursive", "--checkout", "--", module.id], at: checkout.path)
    }

    static func integrate(_ operation: DeveloperGitOperation, revision: String, at checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        guard inProgress(at: checkout.path) == nil, try status(at: checkout.path).isEmpty else {
            throw DeveloperJobError("Commit or stash your working changes before starting \(operation.title.lowercased()).")
        }
        let options: [String] = switch operation {
        case .merge: ["--no-edit", "--no-autostash"]
        case .rebase: ["--no-autostash"]
        case .cherryPick, .revert: ["--no-edit"]
        }
        _ = try git([operation.rawValue] + options + ["--", revision], at: checkout.path)
    }

    static func finish(_ operation: DeveloperGitOperation, abort: Bool, at checkout: DeveloperCheckout) throws {
        guard inProgress(at: checkout.path) == operation else {
            throw DeveloperJobError("This Git operation has already ended.")
        }
        _ = try git([operation.rawValue, abort ? "--abort" : "--continue"], at: checkout.path,
                    environment: ["GIT_EDITOR": "/usr/bin/true"])
    }

    private static func inProgress(at path: URL) -> DeveloperGitOperation? {
        guard let directory = try? git(["rev-parse", "--absolute-git-dir"], at: path) else { return nil }
        let markers: [(String, DeveloperGitOperation)] = [("rebase-merge", .rebase), ("rebase-apply", .rebase),
            ("MERGE_HEAD", .merge), ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert)]
        return markers.first { FileManager.default.fileExists(atPath: directory + "/" + $0.0) }?.1
    }

    static func pull(_ checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        let remote = try git(["remote", "get-url", "origin"], at: checkout.path)
        guard githubSlug(remote)?.caseInsensitiveCompare(checkout.slug) == .orderedSame else {
            throw DeveloperJobError("The GitHub origin changed. Refresh the checkout before pulling.")
        }
        _ = try git(["pull", "--ff-only", "origin", "refs/heads/\(checkout.branch)"], at: checkout.path)
    }

    private static func checkHead(_ checkout: DeveloperCheckout) throws {
        let branch = (try? git(["symbolic-ref", "--quiet", "--short", "HEAD"], at: checkout.path)) ?? ""
        let sha = try git(["rev-parse", "HEAD"], at: checkout.path)
        guard branch == checkout.branch, sha == checkout.head else {
            throw DeveloperJobError("The branch or commit changed. Refresh the checkout and try again.")
        }
    }

    static func fetch(_ checkout: DeveloperCheckout, all: Bool = false) throws {
        _ = try git(["fetch", "--tags"] + (all ? ["--all"] : ["origin"]), at: checkout.path)
    }

    static func push(_ checkout: DeveloperCheckout) throws {
        try checkHead(checkout)
        try verifyPushDestination(checkout)
        _ = try git(["push", "origin", "\(checkout.head):refs/heads/\(checkout.branch)"], at: checkout.path)
    }

    private static func verifyPushDestination(_ checkout: DeveloperCheckout) throws {
        let remote = try git(["remote", "get-url", "--push", "origin"], at: checkout.path)
        guard githubSlug(remote)?.caseInsensitiveCompare(checkout.slug) == .orderedSame else {
            throw DeveloperJobError("The push destination changed. Refresh the checkout before pushing.")
        }
    }

    static func githubSlug(_ remote: String) -> String? {
        let path: String
        if remote.hasPrefix("git@github.com:") {
            path = String(remote.dropFirst("git@github.com:".count))
        } else if let url = URL(string: remote), url.host?.lowercased() == "github.com", ["https", "ssh", "git"].contains(url.scheme ?? "") {
            path = url.path
        } else {
            return nil
        }
        let slug = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let clean = slug.hasSuffix(".git") ? String(slug.dropLast(4)) : slug
        return clean.split(separator: "/").count == 2 ? clean : nil
    }

    private static func git(_ arguments: [String], at path: URL, environment: [String: String] = [:],
                            cancellation: CommandCancellation? = nil) throws -> String {
        let gitEnvironment = environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_LITERAL_PATHSPECS": "1"]) { value, _ in value }
        return try (cancellation.map { ProcessCommandRunner(cancellation: $0) } ?? runner)
            .run("/usr/bin/git", arguments: arguments, currentDirectory: path.path,
                              environment: gitEnvironment).output.trimmingCharacters(in: .newlines)
    }

    private static func gh(_ arguments: [String], at path: URL) throws -> String {
        let executable = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"].first(where: FileManager.default.isExecutableFile(atPath:)) ?? "gh"
        return try runner.run(executable, arguments: arguments, currentDirectory: path.path, environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
