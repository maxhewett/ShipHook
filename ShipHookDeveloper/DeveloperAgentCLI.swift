import CryptoKit
import Foundation
import SwiftUI

@main
enum ShipHookDeveloperEntry {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] {
            print(DeveloperAgentCLI.usage)
            return
        }
        guard let mode = arguments.first, mode == "--cli" || mode == "--mcp" else {
            ShipHookDeveloperApp.main()
            return
        }
        Task {
            if mode == "--mcp" {
                await DeveloperAgentMCP.run()
                exit(0)
            }
            exit(await DeveloperAgentCLI.run(Array(arguments.dropFirst())))
        }
        dispatchMain()
    }
}

struct DeveloperAgentPermissions: Codable, Equatable, Sendable {
    var gitWrites = false
    var localBuilds = false
    var publishing = false
}

enum DeveloperAgentCLI {
    private enum Command: String {
        case status, check, jobs, job, wait, watch, log, download, build, publish, run, stop, releases
        case releaseSource = "release-source"
        case buildLog = "build-log"
        case publishRequests = "publish-requests"
        case releaseChanges = "release-changes"
        case importArchive = "import-archive"
        case gitStatus = "git-status", gitLog = "git-log", gitDiff = "git-diff"
        case gitFetch = "git-fetch", gitPull = "git-pull", gitStage = "git-stage", gitUnstage = "git-unstage"
        case gitCommit = "git-commit", gitBranch = "git-branch", gitSwitch = "git-switch"
        case gitResolve = "git-resolve", gitFinish = "git-finish"
        case gitPushReview = "git-push-review", gitPush = "git-push"

        var needsGitWrite: Bool {
            switch self {
            case .gitFetch, .gitPull, .gitStage, .gitUnstage, .gitCommit, .gitBranch, .gitSwitch,
                 .gitResolve, .gitFinish, .gitPushReview, .gitPush: true
            default: false
            }
        }
    }

    static let usage = """
    ShipHook Developer --cli <command>

      projects
      status <project-id>
      check <project-id>
      release-source <project-id>
      releases <project-id>
      build-log <project-id>
      jobs <project-id>
      job <project-id> <job-id>
      wait <project-id> <job-id> [timeout-seconds]
      watch <project-id> <job-id> [timeout-seconds]
      log <project-id> <job-id>
      download <project-id> <job-id> <zip-path>
      build <project-id> <preview|test> <branch> <full-commit-sha>
      publish <project-id> <beta|stable> [<branch> <full-commit-sha>]
      publish-requests <project-id>
      release-changes <project-id>
      run <project-id> <branch> <expected-head>
      stop <project-id> <run-job-id>
      import-archive <project-id> <xcarchive-path>

      git-status <project-id>
      git-log <project-id> [history|outgoing] [limit]
      git-diff <project-id> <staged|unstaged> <file>
      git-fetch <project-id>
      git-pull <project-id> <branch> <expected-head> [ff-only|merge|rebase]
      git-stage <project-id> <branch> <expected-head> <file> [file ...]
      git-unstage <project-id> <branch> <expected-head> <file> [file ...]
      git-commit <project-id> <branch> <expected-head> <index-fingerprint> <message>
      git-branch <project-id> <branch> <expected-head> <new-branch>
      git-switch <project-id> <branch> <expected-head> <local-branch>
      git-resolve <project-id> <expected-head> <file> <ours|theirs>
      git-finish <project-id> <expected-head> <merge|rebase|cherry-pick|revert> <continue|abort>
      git-push-review <project-id>
      git-push <project-id> <confirmation-from-review>

    Enable local agent access and any additional permissions in Server Status.
    Run projects to find an enabled project ID. Commands return JSON on stdout.
    Watch streams one JSON line per change, including the terminal job state.
    Publish uses the configured GitHub release branch if the branch and SHA are omitted.
    Approve publish requests in the app, then find the job in jobs and watch it by job ID.
    Use --mcp for MCP over stdio.
    """

    private struct ProjectSummary: Encodable {
        let id: UUID
        let name: String
        let slug: String?
        let server: String
        let permissions: DeveloperAgentPermissions

        init(_ project: SavedDeveloperProject) {
            id = project.id
            name = project.name
            slug = project.slug
            server = project.server
            permissions = project.agentPermissions ?? .init()
        }
    }

    private struct ProjectStatus: Encodable {
        let project: ProjectSummary
        let repositoryID: String
        let releaseBranch: String
        let testBranches: [String]
        let releaseTagPrefix: String?
        let signedInAs: String?
        let signingNotice: String?
        let canPublish: Bool
        let canImportArchive: Bool
        let canRunWorkingCopy: Bool
        let supportsPreviewBuilds: Bool
        let supportsServerCheck: Bool
        let supportsReleaseQueries: Bool
        let pushTargets: [DeveloperPushTarget]?
        let serverStatus: DeveloperProjectServerStatus?
    }

    private struct GitStatus: Encodable {
        struct Change: Encodable {
            let path: String
            let previousPath: String?
            let index: String
            let worktree: String
            let conflicted: Bool

            init(_ change: DeveloperChange) {
                path = change.path
                previousPath = change.previousPath
                index = String(change.index)
                worktree = String(change.worktree)
                conflicted = change.isConflicted
            }
        }

        let branch: String
        let commit: String
        let stagedFiles: Int
        let unstagedFiles: Int
        let conflicts: Int
        let ahead: Int?
        let behind: Int?
        let originHead: String?
        let originSourceCommit: String?
        let operation: String?
        let indexFingerprint: String
        let localBranches: [String]
        let changes: [Change]

        init(_ checkout: DeveloperCheckout) {
            branch = checkout.branch
            commit = checkout.head
            stagedFiles = checkout.changes.filter(\.isStaged).count
            unstagedFiles = checkout.changes.filter(\.isUnstaged).count
            conflicts = checkout.changes.filter(\.isConflicted).count
            if case let .counts(ahead, behind) = checkout.branchSync { self.ahead = ahead; self.behind = behind }
            else { ahead = nil; behind = nil }
            originHead = checkout.trackingHead
            originSourceCommit = checkout.remoteHead
            operation = checkout.operation?.rawValue
            indexFingerprint = DeveloperAgentCLI.fingerprint(Data(checkout.indexChanges.utf8))
            localBranches = checkout.localBranches
            changes = checkout.changes.map(Change.init)
        }
    }

    private struct CommitSummary: Encodable {
        let commit: String
        let subject: String
        let author: String
        let date: Date?
        let parents: [String]

        init(_ value: DeveloperHistoryCommit) {
            commit = value.id
            subject = value.title
            author = value.author
            date = value.date
            parents = value.parents
        }
    }

    private struct PushReviewOutput: Encodable {
        let projectID: UUID
        let review: DeveloperPushReview
        let message: String
        let confirmation: String
    }

    static func run(_ rawArguments: [String]) async -> Int32 {
        var arguments = rawArguments
        if arguments.first == "--json" { arguments.removeFirst() }
        else if arguments.last == "--json" { arguments.removeLast() }
        if arguments.isEmpty || arguments == ["help"] || arguments == ["--help"] || arguments == ["-h"] {
            print(usage)
            return 0
        }
        do {
            let result = try await execute(arguments) { job in
                try writeLine(encode(job), to: .standardOutput)
            }
            try writeLine(result, to: .standardOutput)
            if arguments.first == Command.watch.rawValue {
                struct ResultState: Decodable { let state: DeveloperJob.State }
                let state = try JSONDecoder().decode(ResultState.self, from: result).state
                if state == .failed || state == .cancelled { return 1 }
            }
            return 0
        } catch {
            try? writeLine(encode(["error": error.localizedDescription]), to: .standardError)
            return 1
        }
    }

    static func execute(_ arguments: [String], onUpdate: ((DeveloperJob) throws -> Void)? = nil) async throws -> Data {
        let data = UserDefaults.standard.data(forKey: SavedDeveloperProject.defaultsKey) ?? Data("[]".utf8)
        let projects = try JSONDecoder().decode([SavedDeveloperProject].self, from: data).filter { $0.agentAccess == true }
        if arguments == ["projects"] { return try encode(projects.map(ProjectSummary.init)) }
        guard let name = arguments.first, let command = Command(rawValue: name) else {
            throw DeveloperJobError("Unknown command. Use --cli help.")
        }
        guard arguments.count >= 2, let id = UUID(uuidString: arguments[1]) else { throw invalidArguments() }
        guard let saved = projects.first(where: { $0.id == id }) else {
            throw DeveloperJobError("This project is unavailable to agents. Enable local agent access in Server Status.")
        }
        let input = Array(arguments.dropFirst(2))
        if command.rawValue.hasPrefix("git-") {
            return try await executeGit(command, input: input, saved: saved)
        }
        return try await executeServer(command, input: input, saved: saved, onUpdate: onUpdate)
    }

    private static func executeGit(_ command: Command, input: [String], saved: SavedDeveloperProject) async throws -> Data {
        if command.needsGitWrite && saved.agentPermissions?.gitWrites != true {
            throw DeveloperJobError("Enable agent Git changes, pulls and pushes in Server Status for this project.")
        }
        let checkout = try await linkedCheckout(saved)
        switch command {
        case .gitPushReview, .gitPush:
            return try await reviewPush(command, input: input, saved: saved, checkout: checkout)
        case .gitStatus:
            guard input.isEmpty else { throw invalidArguments() }
            return try encode(GitStatus(checkout))
        case .gitLog:
            let kind = input.first ?? "history"
            guard input.count <= 2, ["history", "outgoing"].contains(kind) else { throw invalidArguments() }
            let limit = input.count == 2 ? Int(input[1]) : 50
            guard let limit, (1...500).contains(limit) else { throw invalidArguments() }
            let history = try DeveloperGit.history(kind == "outgoing" ? .outgoing : .head, limit: limit, at: checkout.path)
            return try encode(history.map(CommitSummary.init))
        case .gitDiff:
            guard input.count == 2, ["staged", "unstaged"].contains(input[0]),
                  let change = checkout.changes.first(where: { $0.path == input[1] }) else { throw invalidArguments() }
            return try encode(["patch": DeveloperGit.diff(change, staged: input[0] == "staged", at: checkout)])
        default:
            try performGitWrite(command, input: input, checkout: checkout)
            return try encode(GitStatus(DeveloperGit.inspect(checkout.path)))
        }
    }

    private static func performGitWrite(_ command: Command, input: [String], checkout: DeveloperCheckout) throws {
        if command == .gitFetch {
            guard input.isEmpty else { throw invalidArguments() }
            try DeveloperGit.fetch(checkout)
            return
        }
        if command == .gitResolve || command == .gitFinish {
            guard input.count == 3 else { throw invalidArguments() }
            try requireHead(input[0], checkout: checkout)
            if command == .gitResolve {
                guard ["ours", "theirs"].contains(input[2]),
                      let change = checkout.changes.first(where: { $0.path == input[1] && $0.isConflicted }) else { throw invalidArguments() }
                try DeveloperGit.chooseConflictSide(change, ours: input[2] == "ours", at: checkout)
            } else {
                guard let operation = DeveloperGitOperation(rawValue: input[1]),
                      ["continue", "abort"].contains(input[2]) else { throw invalidArguments() }
                try DeveloperGit.finish(operation, abort: input[2] == "abort", at: checkout)
            }
            return
        }

        guard input.count >= 2 else { throw invalidArguments() }
        try requireHead(input[1], branch: input[0], checkout: checkout)
        switch command {
        case .gitPull:
            guard input.count <= 3, checkout.operation == nil, !checkout.branch.isEmpty else { throw invalidArguments() }
            let mode = input.count > 2 ? input[2] : "ff-only"
            guard ["ff-only", "merge", "rebase"].contains(mode) else { throw invalidArguments() }
            try DeveloperGit.pull(checkout, integrating: DeveloperGitOperation(rawValue: mode))
        case .gitStage, .gitUnstage:
            guard input.count > 2 else { throw invalidArguments() }
            let stage = command == .gitStage
            let paths = Set(input.dropFirst(2))
            let changes = checkout.changes.filter {
                paths.contains($0.path) && (stage ? $0.isUnstaged : $0.isStaged && !$0.isConflicted)
            }
            guard changes.count == paths.count else {
                throw DeveloperJobError("A requested file is unavailable for staging or unstaging. Inspect git-status again.")
            }
            try DeveloperGit.setStaged(stage, changes: changes, at: checkout)
        case .gitCommit:
            guard input.count == 4, checkout.operation == nil, !checkout.branch.isEmpty,
                  !input[3].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalidArguments() }
            guard input[2] == GitStatus(checkout).indexFingerprint else {
                throw DeveloperJobError("The staged contents changed. Review git-status and the staged diffs again.")
            }
            try DeveloperGit.commit(input[3], at: checkout)
        case .gitBranch, .gitSwitch:
            guard input.count == 3, checkout.operation == nil, !input[2].isEmpty,
                  !input[2].hasPrefix("-") else { throw invalidArguments() }
            if command == .gitBranch {
                try DeveloperGit.createBranch(input[2], at: checkout)
            } else {
                guard checkout.localBranches.contains(input[2]) else { throw DeveloperJobError("Choose an existing local branch.") }
                try DeveloperGit.switchBranch(input[2], trackingRemote: false, at: checkout)
            }
        default:
            throw invalidArguments()
        }
    }

    private static func reviewPush(_ command: Command, input: [String], saved: SavedDeveloperProject, checkout: DeveloperCheckout) async throws -> Data {
        guard input.count == (command == .gitPush ? 1 : 0) else { throw invalidArguments() }
        let defaults = UserDefaults.standard
        let options = DeveloperPushOptions(
            checkVersions: defaults.object(forKey: DeveloperPushOptions.versionKey) as? Bool ?? true,
            warnAboutMonitoring: defaults.object(forKey: DeveloperPushOptions.monitoringKey) as? Bool ?? true,
            integrateFeedCommits: defaults.object(forKey: DeveloperPushOptions.integrateKey) as? Bool ?? true
        )
        let project = try await loadProject(api(for: saved), saved: saved)
        let review = try await Task.detached {
            try DeveloperPushReview.prepare(checkout: checkout, project: project, options: options)
        }.value
        let confirmation = fingerprint(try jsonEncoder().encode(review) + Data(saved.id.uuidString.utf8) + Data(checkout.path.path.utf8))
        if command == .gitPushReview {
            return try encode(PushReviewOutput(projectID: saved.id, review: review, message: review.message, confirmation: confirmation))
        } else {
            guard input[0] == confirmation else {
                throw DeveloperJobError("The push review changed. Review it again before pushing.")
            }
            try DeveloperGit.push(checkout, plan: review.plan)
            return try encode(GitStatus(DeveloperGit.inspect(checkout.path)))
        }
    }

    private static func executeServer(_ command: Command, input: [String], saved: SavedDeveloperProject,
                                      onUpdate: ((DeveloperJob) throws -> Void)?) async throws -> Data {
        if [.run, .stop, .importArchive].contains(command), saved.agentPermissions?.localBuilds != true {
            throw DeveloperJobError("Enable agents to send working copies and Xcode archives in Server Status for this project.")
        }
        if command == .publish, saved.agentPermissions?.publishing != true {
            throw DeveloperJobError("Enable agent release publishing in Server Status for this project.")
        }
        let api = try api(for: saved)
        switch command {
        case .status:
            guard input.isEmpty else { throw invalidArguments() }
            let project = try await loadProject(api, saved: saved)
            let status = project.supportsServerCheck == true ? try await api.serverStatus() : project.serverStatus
            return try encode(ProjectStatus(project: ProjectSummary(saved), repositoryID: project.id, releaseBranch: project.releaseBranch,
                                    testBranches: project.testBranches, releaseTagPrefix: project.releaseTagPrefix, signedInAs: project.signedInAs,
                                    signingNotice: project.setupNotice, canPublish: project.canPublish, canImportArchive: project.canImportArchive,
                                    canRunWorkingCopy: project.canRunWorkingCopy == true, supportsPreviewBuilds: project.supportsPreviewBuilds == true,
                                    supportsServerCheck: project.supportsServerCheck == true, supportsReleaseQueries: project.supportsReleaseQueries == true,
                                    pushTargets: project.pushTargets, serverStatus: status))
        case .check:
            guard input.isEmpty else { throw invalidArguments() }
            try await api.checkServer()
            return try encode(["accepted": true])
        case .jobs:
            guard input.isEmpty else { throw invalidArguments() }
            return try await encode(api.jobs())
        case .releases:
            guard input.isEmpty else { throw invalidArguments() }
            return try await encode(api.releases())
        case .buildLog:
            guard input.isEmpty else { throw invalidArguments() }
            return try await encode(api.buildLog())
        case .releaseSource:
            guard input.isEmpty else { throw invalidArguments() }
            let project = try await loadProject(api, saved: saved)
            guard project.canPublish, project.supportsReleaseSource == true else {
                throw DeveloperJobError("Reading the release source requires publish access and an updated ShipHook Server.")
            }
            return try await encode(api.releaseSource())
        case .build:
            let request = try jobRequest(input, saved: saved, actions: [.preview, .test])
            return try await encode(api.submit(request))
        case .publish:
            if input.last == "--confirm" {
                throw DeveloperJobError("Publish approval has moved to the Mac app. Run publish without --confirm to create a request.")
            }
            let project = try await loadProject(api, saved: saved)
            let request: DeveloperJobRequest
            if input.count == 1, let action = DeveloperJobAction(rawValue: input[0]), action == .beta || action == .stable {
                guard project.canPublish, project.supportsReleaseSource == true else {
                    throw DeveloperJobError("Automatic release source selection requires publish access and an updated ShipHook Server. You can supply the branch and commit explicitly.")
                }
                let source = try await api.releaseSource()
                request = try jobRequest([action.rawValue, source.branch, source.commit], saved: saved, actions: [.beta, .stable])
            } else {
                request = try jobRequest(input, saved: saved, actions: [.beta, .stable])
            }
            guard project.canPublish, project.releaseBranch == request.branch else {
                throw DeveloperJobError("Use the configured release branch and a server connection with publish permission.")
            }
            let release = try DeveloperReleaseRequest.save(request, projectID: saved.id)
            return try encode(release)
        case .publishRequests:
            guard input.isEmpty else { throw invalidArguments() }
            return try encode(DeveloperReleaseRequest.pending(projectID: saved.id))
        case .releaseChanges:
            guard input.isEmpty else { throw invalidArguments() }
            let project = try await loadProject(api, saved: saved)
            let checkout = try await linkedCheckout(saved)
            let comparison = try await Task.detached {
                try DeveloperGit.releaseChanges(for: checkout, commit: checkout.head, prefix: project.releaseTagPrefix)
            }.value
            return try encode(comparison)
        case .run:
            guard input.count == 2 else { throw invalidArguments() }
            let checkout = try await linkedCheckout(saved)
            try requireHead(input[1], branch: input[0], checkout: checkout)
            guard checkout.operation == nil, !checkout.changes.contains(where: \.isConflicted) else {
                throw DeveloperJobError("Complete the Git operation before sending a working copy.")
            }
            let project = try await loadProject(api, saved: saved)
            guard project.canRunWorkingCopy == true else { throw DeveloperJobError("This server connection has no working-copy build permission.") }
            let snapshot = try await Task.detached {
                try DeveloperGit.workingCopySnapshot(checkout, enabledBranches: project.testBranches, releaseBranch: project.releaseBranch)
            }.value
            return try await encode(api.runWorkingCopy(snapshot))
        case .importArchive:
            guard input.count == 1 else { throw invalidArguments() }
            let project = try await loadProject(api, saved: saved)
            guard project.canImportArchive else { throw DeveloperJobError("This server connection has no Xcode archive import permission.") }
            return try await encode(api.importArchive(fileURL(input[0])) { _ in })
        case .job, .wait, .watch, .log, .download, .stop:
            return try await executeJobCommand(command, input: input, api: api, onUpdate: onUpdate)
        default:
            throw invalidArguments()
        }
    }

    private static func jobRequest(
        _ input: [String], saved: SavedDeveloperProject, actions: [DeveloperJobAction]
    ) throws -> DeveloperJobRequest {
        guard input.count == 3, let action = DeveloperJobAction(rawValue: input[0]), actions.contains(action) else {
            throw invalidArguments()
        }
        let branch = input[1]
        let commit = input[2].lowercased()
        guard !branch.isEmpty, commit.utf8.count == 40,
              commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DeveloperJobError("Supply the pushed branch and its full commit SHA.")
        }
        return DeveloperJobRequest(repositoryID: saved.projectID, branch: branch, commit: commit, action: action)
    }

    private static func executeJobCommand(_ command: Command, input: [String], api: DeveloperAPI,
                                          onUpdate: ((DeveloperJob) throws -> Void)?) async throws -> Data {
        guard let argument = input.first, let id = UUID(uuidString: argument) else { throw invalidArguments() }
        switch command {
        case .wait, .watch:
            let defaultTimeout = command == .watch ? 3600 : 120
            guard input.count <= 2, let timeout = input.count == 2 ? Int(input[1]) : defaultTimeout,
                  (1...3600).contains(timeout) else { throw invalidArguments() }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(timeout)
            var lastUpdate: DeveloperJob?
            while true {
                let job = try await lookupJob(id, api: api)
                if job.state.isFinished { return try encode(job) }
                if command == .watch, job != lastUpdate {
                    try onUpdate?(job)
                    lastUpdate = job
                }
                guard clock.now < deadline else { throw DeveloperJobError("The job is still active. Use job or wait to check again.") }
                try await clock.sleep(until: min(deadline, clock.now + .seconds(2)))
            }
        case .download:
            guard input.count == 2 else { throw invalidArguments() }
            let job = try await lookupJob(id, api: api)
            let output = fileURL(input[1])
            guard job.state == .completed, job.hasDownload, output.pathExtension.lowercased() == "zip" else {
                throw DeveloperJobError("Choose a completed downloadable job and a .zip output path.")
            }
            try await api.download(job, to: output, replaceExisting: false)
            return try encode(["path": output.path])
        default:
            guard input.count == 1 else { throw invalidArguments() }
            let job = try await lookupJob(id, api: api)
            switch command {
            case .job: return try encode(job)
            case .log: return try await encode(["jobID": id.uuidString, "log": api.log(for: job)])
            case .stop:
                guard job.request.action == .workingCopy, !job.state.isFinished else {
                    throw DeveloperJobError("Choose a queued or running working-copy build.")
                }
                return try await encode(api.stopWorkingCopy(id))
            default: throw invalidArguments()
            }
        }
    }

    private static func api(for saved: SavedDeveloperProject) throws -> DeveloperAPI {
        guard let token = DeveloperCredentials.load(server: saved.credentialAccount) else {
            throw DeveloperJobError("Reconnect this project in ShipHook Developer.")
        }
        return try DeveloperAPI(address: saved.server, token: token)
    }

    private static func loadProject(_ api: DeveloperAPI, saved: SavedDeveloperProject) async throws -> DeveloperProject {
        let project = try await api.project()
        guard project.id == saved.projectID,
              saved.slug.map({ $0.caseInsensitiveCompare(project.slug) == .orderedSame }) != false else {
            throw DeveloperJobError("The server returned a different project. Reconnect in ShipHook Developer.")
        }
        return project
    }

    private static func lookupJob(_ id: UUID, api: DeveloperAPI) async throws -> DeveloperJob {
        guard let job = try await api.jobs().first(where: { $0.id == id }) else {
            throw DeveloperJobError("No matching job in this project.")
        }
        return job
    }

    private static func linkedCheckout(_ project: SavedDeveloperProject) async throws -> DeveloperCheckout {
        guard let path = project.checkoutPath else { throw DeveloperJobError("Link a local checkout in ShipHook Developer.") }
        let checkout = try await Task.detached {
            try DeveloperGit.inspect(URL(fileURLWithPath: path, isDirectory: true))
        }.value
        guard project.slug?.caseInsensitiveCompare(checkout.slug) == .orderedSame else {
            throw DeveloperJobError("The checkout points to a different GitHub repository.")
        }
        return checkout
    }

    private static func requireHead(_ head: String, branch: String? = nil, checkout: DeveloperCheckout) throws {
        guard checkout.head == head, branch == nil || checkout.branch == branch else {
            throw DeveloperJobError("The checkout changed. Read git-status again before proceeding.")
        }
    }

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private static func invalidArguments() -> DeveloperJobError {
        DeveloperJobError("Invalid arguments. Use --cli help.")
    }

    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func jsonEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func encode(_ result: some Encodable) throws -> Data {
        try jsonEncoder().encode(result)
    }

    private static func writeLine(_ json: Data, to handle: FileHandle) throws {
        var data = json
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }
}
