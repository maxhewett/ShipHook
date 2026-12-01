import Foundation

@MainActor
final class DeveloperJobStore {
    private let root = ConfigStore().appSupportDirectory.appendingPathComponent("Developer Builds", isDirectory: true)
    private let fileManager = FileManager.default
    private struct Upload {
        var repositoryID: String
        var tokenID: String
        var input: DeveloperArchiveUpload
        var received: Int
        var updatedAt: Date
    }
    private var uploads: [UUID: Upload] = [:]
    private(set) var jobs: [DeveloperJob] = []

    init() {
        guard let folders = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            let metadata = folder.appendingPathComponent("job.json")
            if !fileManager.fileExists(atPath: metadata.path) {
                if ["source.tar", "working.patch"].contains(where: { fileManager.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
                    try? fileManager.removeItem(at: folder)
                }
                continue
            }
            guard let data = try? Data(contentsOf: metadata),
                  var job = try? JSONDecoder().decode(DeveloperJob.self, from: data),
                  job.id == id else { continue }
            if !job.state.isFinished {
                job.state = .failed
                job.detail = "The build Mac restarted before the job finished."
                removeSource(for: job.id)
                update(job)
            } else {
                jobs.append(job)
            }
        }
    }

    func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func enqueue(_ request: DeveloperJobRequest) throws -> DeveloperJob {
        if let matching = jobs.first(where: { $0.request == request && !$0.state.isFinished }) { return matching }
        let job = DeveloperJob(id: UUID(), request: request, createdAt: Date(), state: .queued, detail: "Waiting for the build Mac")
        let folder = directory(for: job.id)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try add(job)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        return job
    }

    func enqueueWorkingCopy(_ input: DeveloperWorkingCopyBuild, repositoryID: String, tokenID: String) throws -> DeveloperJob {
        let request = DeveloperJobRequest(
            repositoryID: repositoryID, branch: input.branch, commit: input.baseCommit, action: .workingCopy
        )
        if let existing = jobs.first(where: { $0.id == input.id }) {
            guard existing.request == request, canAccess(existing, tokenID: tokenID) else { throw DeveloperJobError("That run ID is already in use.") }
            return existing
        }
        let job = DeveloperJob(id: input.id, request: request, createdAt: Date(), state: .queued,
                               detail: "Waiting to build the working copy")
        let folder = directory(for: job.id)
        guard !fileManager.fileExists(atPath: folder.path) else { throw DeveloperJobError("That run ID is already in use.") }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try input.patch.write(to: folder.appendingPathComponent("working.patch"))
            try tokenID.write(to: folder.appendingPathComponent("run-owner"), atomically: true, encoding: .utf8)
            try add(job)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        return job
    }

    func canAccess(_ job: DeveloperJob, tokenID: String) -> Bool {
        guard job.request.action == .workingCopy else { return true }
        let owner = try? String(contentsOf: directory(for: job.id).appendingPathComponent("run-owner"), encoding: .utf8)
        return owner == tokenID
    }

    func beginUpload(_ input: DeveloperArchiveUpload, repositoryID: String, tokenID: String) throws -> UUID {
        for (id, upload) in uploads where Date().timeIntervalSince(upload.updatedAt) > 3600 {
            try? fileManager.removeItem(at: directory(for: id))
            uploads.removeValue(forKey: id)
        }
        guard uploads.count < 4 else { throw DeveloperJobError("The archive upload queue is full.") }
        guard input.size > 0, input.size <= DeveloperArchiveUpload.maximumSize,
              !input.name.isEmpty, input.name.utf8.count <= 255,
              !input.name.contains("/"), !input.name.contains(where: \.isNewline),
              input.name.hasSuffix(".xcarchive") else {
            throw DeveloperJobError("Choose an Xcode archive up to 512 MiB.")
        }
        let id = UUID()
        let folder = directory(for: id)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try Data().write(to: folder.appendingPathComponent("source.tar"))
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        uploads[id] = Upload(repositoryID: repositoryID, tokenID: tokenID, input: input, received: 0, updatedAt: Date())
        return id
    }

    func writeChunk(id: UUID, tokenID: String, offset: Int, data: Data) throws -> Int {
        guard var upload = uploads[id], upload.tokenID == tokenID else {
            throw DeveloperJobError("The archive upload is unavailable.")
        }
        guard offset == upload.received, !data.isEmpty, data.count <= DeveloperArchiveUpload.chunkSize,
              data.count <= upload.input.size - offset else {
            throw DeveloperJobError("The archive upload was interrupted. Start the upload again.")
        }
        let handle = try FileHandle(forWritingTo: directory(for: id).appendingPathComponent("source.tar"))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
        upload.received += data.count
        upload.updatedAt = Date()
        uploads[id] = upload
        return upload.received
    }

    func finishUpload(id: UUID, tokenID: String) throws -> DeveloperJob {
        guard let upload = uploads[id], upload.tokenID == tokenID,
              upload.received == upload.input.size else {
            throw DeveloperJobError("Finish uploading the archive before starting the job.")
        }
        let request = DeveloperJobRequest(repositoryID: upload.repositoryID, branch: "", commit: "", action: .test, archiveName: upload.input.name)
        let job = DeveloperJob(id: id, request: request, createdAt: Date(), state: .queued, detail: "Waiting to export the archive")
        try add(job)
        uploads.removeValue(forKey: id)
        return job
    }

    func cancelUpload(id: UUID, tokenID: String) {
        guard uploads[id]?.tokenID == tokenID else { return }
        try? fileManager.removeItem(at: directory(for: id))
        uploads.removeValue(forKey: id)
    }

    func removeSource(for id: UUID) {
        let folder = directory(for: id)
        for path in ["source.tar", "working.patch", "Imported.xcarchive", "export", "Build.xcarchive", "ExportOptions.plist", ".shiphook", "checkout", "pending.zip"] {
            try? fileManager.removeItem(at: folder.appendingPathComponent(path))
        }
    }

    func update(_ job: DeveloperJob) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        if job.state.isFinished {
            do {
                try save(job)
            } catch {
                NSLog("Could not save ShipHook developer job %@: %@", job.id.uuidString, error.localizedDescription)
            }
        }
    }

    func jobs(for repositoryID: String) -> [DeveloperJob] {
        jobs.filter { $0.request.repositoryID == repositoryID }.sorted { $0.createdAt > $1.createdAt }
    }

    func prune(repositoryID: String, keep: Int) {
        let oldJobs = jobs(for: repositoryID).filter { $0.state.isFinished }.dropFirst(max(1, keep))
        for job in oldJobs {
            do {
                try fileManager.removeItem(at: directory(for: job.id))
                jobs.removeAll { $0.id == job.id }
            } catch {
                NSLog("Could not remove ShipHook developer job %@: %@", job.id.uuidString, error.localizedDescription)
            }
        }
    }

    private func save(_ job: DeveloperJob) throws {
        let data = try JSONEncoder().encode(job)
        try data.write(to: directory(for: job.id).appendingPathComponent("job.json"), options: .atomic)
    }

    private func add(_ job: DeveloperJob) throws {
        guard jobs.lazy.filter({ !$0.state.isFinished }).count < 25 else {
            throw DeveloperJobError("The build queue is full. Try again after a job finishes.")
        }
        try save(job)
        jobs.append(job)
    }
}
