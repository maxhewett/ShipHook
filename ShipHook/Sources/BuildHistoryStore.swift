import Foundation

struct RepositoryPollCheckpoint: Codable, Equatable {
    private let remote: String
    private let branch: String
    let sha: String

    init(repository: RepositoryConfiguration, sha: String) {
        remote = "\(repository.owner)/\(repository.repo)".lowercased()
        branch = repository.branch
        self.sha = sha
    }

    func matches(_ repository: RepositoryConfiguration) -> Bool {
        self == Self(repository: repository, sha: sha)
    }
}

enum RepositoryPollDecision: Equatable {
    case build, setBaseline, unchanged, alreadyPublished

    static func evaluate(
        sha: String,
        repository: RepositoryConfiguration,
        checkpoint: RepositoryPollCheckpoint?,
        runtime: RepositoryRuntimeState,
        history: [BuildRecord]
    ) -> Self {
        if history.contains(where: { $0.sha == sha }) { return .alreadyPublished }
        let matchesSource = checkpoint?.matches(repository) == true
        if runtime.lastBuiltSHA == sha || (matchesSource && checkpoint?.sha == sha) { return .unchanged }
        if !matchesSource && history.isEmpty && runtime.lastSeenSHA == nil && !repository.buildOnFirstSeen {
            return .setBaseline
        }
        return .build
    }
}

struct BuildHistoryStore {
    private let fileManager = FileManager.default

    private var appSupportDirectory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("ShipHook", isDirectory: true)
    }

    private var historyURL: URL {
        appSupportDirectory.appendingPathComponent("build-history.json")
    }

    private var checkpointsURL: URL {
        appSupportDirectory.appendingPathComponent("poll-checkpoints.json")
    }

    func loadPollCheckpoints() throws -> [String: RepositoryPollCheckpoint] {
        guard fileManager.fileExists(atPath: checkpointsURL.path) else { return [:] }
        return try JSONDecoder().decode([String: RepositoryPollCheckpoint].self, from: Data(contentsOf: checkpointsURL))
    }

    func savePollCheckpoints(_ checkpoints: [String: RepositoryPollCheckpoint]) throws {
        try fileManager.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(checkpoints).write(to: checkpointsURL, options: .atomic)
    }

    func loadHistory() throws -> [BuildRecord] {
        guard fileManager.fileExists(atPath: historyURL.path) else {
            return []
        }

        let data = try Data(contentsOf: historyURL)
        return try JSONDecoder().decode([BuildRecord].self, from: data)
    }

    func saveHistory(_ history: [BuildRecord]) throws {
        try fileManager.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true, attributes: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(history)
        try data.write(to: historyURL, options: .atomic)
    }
}
