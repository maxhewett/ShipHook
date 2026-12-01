import Foundation
import SwiftUI

@main
enum ShipHookDeveloperEntry {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.first == "--cli" else {
            ShipHookDeveloperApp.main()
            return
        }
        Task {
            exit(await DeveloperAgentCLI.run(Array(arguments.dropFirst())))
        }
        dispatchMain()
    }
}

enum DeveloperAgentCLI {
    private static let usage = """
    ShipHook Developer --cli <command>

      projects
      status <project-id>
      git-status <project-id>
      check <project-id>
      jobs <project-id>
      build <project-id> <preview|test> <branch> <full-commit-sha>
      log <project-id> <job-id>
      download <project-id> <job-id> <zip-path>

    Enable local agent access for a connected project in ShipHook Developer’s Server Status.
    Commands write JSON to stdout. Failed commands return a nonzero exit status.
    """

    struct ProjectSummary: Encodable {
        let id: UUID
        let name: String
        let slug: String?
        let server: String

        init(_ project: SavedDeveloperProject) {
            id = project.id
            name = project.name
            slug = project.slug
            server = project.server
        }
    }

    struct ProjectStatus: Encodable {
        let project: ProjectSummary
        let releaseBranch: String
        let testBranches: [String]
        let signingNotice: String?
        let serverStatus: DeveloperProjectServerStatus?
    }

    struct GitStatus: Encodable {
        let branch: String
        let commit: String
        let stagedFiles: Int
        let unstagedFiles: Int
        let conflicts: Int
        let ahead: Int?
        let behind: Int?
    }

    static func run(_ arguments: [String]) async -> Int32 {
        if arguments.isEmpty || arguments == ["help"] || arguments == ["--help"] {
            print(usage)
            return 0
        }
        do {
            let data = UserDefaults.standard.data(forKey: SavedDeveloperProject.defaultsKey) ?? Data("[]".utf8)
            let projects = try JSONDecoder().decode([SavedDeveloperProject].self, from: data).filter { $0.agentAccess == true }
            try await execute(arguments, projects: projects)
            return 0
        } catch {
            try? write(["error": error.localizedDescription], to: .standardError)
            return 1
        }
    }

    private static func execute(_ arguments: [String], projects: [SavedDeveloperProject]) async throws {
        let command = arguments[0]
        if arguments == ["projects"] {
            try write(projects.map(ProjectSummary.init))
            return
        }
        let count: Int
        switch command {
        case "status", "git-status", "check", "jobs": count = 2
        case "log": count = 3
        case "download": count = 4
        case "build": count = 5
        default: throw DeveloperJobError("Unknown command. Use --cli help.")
        }
        guard arguments.count == count, let id = UUID(uuidString: arguments[1]) else {
            throw DeveloperJobError("Invalid arguments. Use --cli help and --cli projects.")
        }
        guard let saved = projects.first(where: { $0.id == id }) else {
            throw DeveloperJobError("This project is unavailable to agents. Enable local agent access in Server Status.")
        }
        if command == "git-status" {
            try await writeGitStatus(saved)
            return
        }
        guard let token = DeveloperCredentials.load(server: saved.credentialAccount) else {
            throw DeveloperJobError("Reconnect this project in ShipHook Developer.")
        }
        let api = try DeveloperAPI(address: saved.server, token: token)
        switch command {
        case "status":
            let project = try await api.project()
            let status = project.supportsServerCheck == true ? try await api.serverStatus() : project.serverStatus
            try write(ProjectStatus(project: ProjectSummary(saved), releaseBranch: project.releaseBranch,
                                    testBranches: project.testBranches, signingNotice: project.setupNotice, serverStatus: status))
        case "check":
            try await api.checkServer()
            try write(["accepted": true])
        case "jobs":
            try await write(api.jobs())
        case "build":
            guard let action = DeveloperJobAction(rawValue: arguments[2]), action == .preview || action == .test else {
                throw DeveloperJobError("Choose preview or test for a private build.")
            }
            let branch = arguments[3]
            let commit = arguments[4].lowercased()
            guard !branch.isEmpty, commit.utf8.count == 40,
                  commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw DeveloperJobError("Supply the pushed branch and its full commit SHA.")
            }
            let request = DeveloperJobRequest(repositoryID: saved.projectID, branch: branch, commit: commit, action: action)
            try await write(api.submit(request))
        case "log", "download":
            guard let jobID = UUID(uuidString: arguments[2]),
                  let job = try await api.jobs().first(where: { $0.id == jobID }) else {
                throw DeveloperJobError("No matching job in this project.")
            }
            if command == "log" {
                try await write(["jobID": jobID.uuidString, "log": api.log(for: job)])
            } else {
                let output = URL(fileURLWithPath: (arguments[3] as NSString).expandingTildeInPath).standardizedFileURL
                guard job.state == .completed, job.hasDownload, output.pathExtension.lowercased() == "zip" else {
                    throw DeveloperJobError("Choose a completed downloadable job and a .zip output path.")
                }
                try await api.download(job, to: output, replaceExisting: false)
                try write(["path": output.path])
            }
        default:
            throw DeveloperJobError("Unknown command. Use --cli help.")
        }
    }

    private static func writeGitStatus(_ project: SavedDeveloperProject) async throws {
        guard let path = project.checkoutPath else { throw DeveloperJobError("Link a local checkout in ShipHook Developer.") }
        let checkout = try await Task.detached {
            try DeveloperGit.inspect(URL(fileURLWithPath: path, isDirectory: true))
        }.value
        guard project.slug?.caseInsensitiveCompare(checkout.slug) == .orderedSame else {
            throw DeveloperJobError("The checkout points to a different GitHub repository.")
        }
        let counts: (Int?, Int?)
        if case let .counts(ahead, behind) = checkout.branchSync { counts = (ahead, behind) }
        else { counts = (nil, nil) }
        try write(GitStatus(branch: checkout.branch, commit: checkout.head,
                            stagedFiles: checkout.changes.filter(\.isStaged).count,
                            unstagedFiles: checkout.changes.filter(\.isUnstaged).count,
                            conflicts: checkout.changes.filter(\.isConflicted).count, ahead: counts.0, behind: counts.1))
    }

    private static func write(_ result: some Encodable, to handle: FileHandle = .standardOutput) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(result)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }
}
