import Foundation

struct PipelineOutcome {
    var builtSHA: String
    var version: String
    var artifactPath: String
    var log: String
    var logPath: String
    var skippedPublish: Bool
    var summary: String
    var releaseChannel: ReleaseChannel
}

private struct ReleaseNotesSource {
    var sha: String
    var title: String
    var message: String
    var commitURL: URL?
}

enum NotarizationError: LocalizedError {
    case invalidSubmission(String)

    var errorDescription: String? {
        switch self {
        case let .invalidSubmission(message):
            return message
        }
    }
}

enum PipelineStage {
    case syncing(String)
    case planningRelease
    case building
    case archiving
    case signing
    case notarizing
    case publishing

    var developerDescription: String {
        switch self {
        case let .syncing(detail): detail
        case .planningRelease: "Planning the release"
        case .building, .archiving: "Archiving in Xcode"
        case .signing: "Verifying signing"
        case .notarizing: "Notarizing with Apple"
        case .publishing: "Publishing the release"
        }
    }
}

private enum GitHubReleaseLookup {
    case exists
    case missing
    case unknown
}

struct PipelineRunner {
    private let commandRunner = ShellCommandRunner()
    private let processRunner: ProcessCommandRunner
    private let xcodeTools: XcodeTools

    init(cancellation: CommandCancellation? = nil) {
        processRunner = ProcessCommandRunner(cancellation: cancellation)
        xcodeTools = XcodeTools(cancellation: cancellation)
    }
    private let releasePlanner = ReleasePlanner()
    private let signingInspector = SigningInspector()

    func run(
        repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot,
        githubToken: String? = nil,
        pinnedChannel: ReleaseChannel? = nil,
        onStageChange: ((PipelineStage) -> Void)? = nil,
        onVersionResolved: ((AppVersion) -> Void)? = nil,
        onOutput: ((String) -> Void)? = nil
    ) throws -> PipelineOutcome {
        let workspaceRoot = FileManager.default.currentDirectoryPath
        let fileManager = FileManager.default
        let checkoutPath = repository.localCheckoutPath.expandingTildeInPath
        let workingDirectory = (repository.workingDirectory ?? checkoutPath).expandingTildeInPath
        let bundleIdentifier = repository.buildMode == .xcodeArchive
            ? try BundleIdentifierOverride.validated(repository.xcode?.bundleIdentifierOverride) : nil
        let bundledPublishScript = Bundle.main.url(forResource: "publish_sparkle_release", withExtension: "sh")?.path ?? ""
        let logsDirectory = "\(checkoutPath)/.shiphook/logs"
        let logPath = "\(logsDirectory)/\(repository.id)-latest.log"

        try fileManager.createDirectory(atPath: logsDirectory, withIntermediateDirectories: true, attributes: nil)
        try Data().write(to: URL(fileURLWithPath: logPath))

        var combinedLog = ""
        let appendOutput: (String) -> Void = { chunk in
            combinedLog.append(chunk)
            if let data = chunk.data(using: .utf8),
               let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: logPath)) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
            onOutput?(chunk)
        }

        let gitEnvironment = repository.usesManagedCheckout
            ? GitHubGitAuthentication.environment(owner: repository.owner, repository: repository.repo, token: githubToken)
            : [:]
        onStageChange?(.syncing("Fetching latest branch state"))
        let synchronizedSHA = try syncRepository(repository, checkoutPath: checkoutPath, sha: snapshot.sha, environment: gitEnvironment, onStageChange: onStageChange, onOutput: appendOutput)
        if pinnedChannel != nil {
            guard synchronizedSHA == snapshot.sha else {
                throw DeveloperJobError("The release branch moved. Review its current commit and submit a new release.")
            }
            let changed = try processRunner.run("/usr/bin/git", arguments: ["status", "--porcelain", "--untracked-files=no"], currentDirectory: checkoutPath).output
            guard changed.isEmpty else {
                throw DeveloperJobError("The release checkout has tracked changes. Clean the build Mac checkout before publishing.")
            }
        }
        let effectiveSnapshot = try resolvedSynchronizedSnapshot(
            for: repository,
            checkoutPath: checkoutPath,
            fallback: snapshot,
            synchronizedSHA: synchronizedSHA
        )

        let releaseNotesSource = try resolvedReleaseNotesSource(
            for: repository,
            snapshot: effectiveSnapshot,
            checkoutPath: checkoutPath
        )

        onStageChange?(.planningRelease)
        let snapshotChannel = pinnedChannel ?? requestedReleaseChannel(
            snapshotMessage: effectiveSnapshot.message,
            releaseNotesMessage: releaseNotesSource.message
        )
        var releasePlan = try releasePlanner.prepareRelease(for: repository, channel: snapshotChannel)
        var resolvedVersion = AppVersion(
            marketingVersion: releasePlan?.version.marketingVersion ?? makeVersion(for: repository, snapshot: effectiveSnapshot),
            buildVersion: releasePlan?.version.buildVersion ?? ""
        )
        let releaseChannel = pinnedChannel ?? resolvedReleaseChannel(requestedChannel: snapshotChannel, version: resolvedVersion)
        if releaseChannel != snapshotChannel {
            releasePlan = try releasePlanner.prepareRelease(for: repository, channel: releaseChannel)
            resolvedVersion = AppVersion(
                marketingVersion: releasePlan?.version.marketingVersion ?? makeVersion(for: repository, snapshot: effectiveSnapshot),
                buildVersion: releasePlan?.version.buildVersion ?? ""
            )
        }
        let version = resolvedVersion.marketingVersion
        let buildVersion = resolvedVersion.buildVersion
        onVersionResolved?(resolvedVersion)
        let releaseNotesPath = try resolvedReleaseNotesPath(
            for: repository,
            releaseNotesSource: releaseNotesSource,
            checkoutPath: checkoutPath,
            releaseChannel: releaseChannel,
            version: version
        )

        var baseEnvironment = repository.environment.merging([
            "SHIPHOOK_WORKSPACE_ROOT": workspaceRoot,
            "SHIPHOOK_GITHUB_ONLY_RELEASE": repository.githubOnlyReleases == true ? "1" : "0",
            "SHIPHOOK_REPO_ID": repository.id,
            "SHIPHOOK_REPO_NAME": repository.name,
            "SHIPHOOK_APP_NAME": inferredAppName(for: repository),
            "SHIPHOOK_GITHUB_OWNER": repository.owner,
            "SHIPHOOK_GITHUB_REPO": repository.repo,
            "SHIPHOOK_BRANCH": repository.branch,
            "SHIPHOOK_SHA": effectiveSnapshot.sha,
            "SHIPHOOK_SHORT_SHA": String(effectiveSnapshot.sha.prefix(7)),
            "SHIPHOOK_VERSION": version,
            "SHIPHOOK_BUILD_VERSION": buildVersion,
            "SHIPHOOK_RELEASE_CHANNEL": releaseChannel.rawValue,
            "SHIPHOOK_RELEASE_NAMESPACE": repository.releaseNamespace ?? "",
            "SHIPHOOK_FEED_BRANCH": repository.publishingBranch,
            "SHIPHOOK_LOCAL_CHECKOUT_PATH": checkoutPath,
            "SHIPHOOK_RELEASE_NOTES_PATH": releaseNotesPath,
            "SHIPHOOK_BUNDLED_PUBLISH_SCRIPT": bundledPublishScript,
            "SHIPHOOK_APPCAST_URL": releasePlan?.appcastURL ?? "",
            "SHIPHOOK_SPARKLE_DELTA_UPDATES": repository.sparkle?.deltaUpdatesEnabled == true ? "1" : "0",
        ]) { _, rhs in rhs }
        if pinnedChannel != nil || repository.releaseNamespace != nil || repository.feedBranch != nil {
            baseEnvironment["SHIPHOOK_PINNED_RELEASE"] = "1"
        }

        if let releasePlan, releasePlan.version.buildVersion != releasePlan.originalVersion.buildVersion {
            combinedLog += "Archiving with CURRENT_PROJECT_VERSION=\(releasePlan.version.buildVersion).\n"
        }
        if releaseChannel == .beta && pinnedChannel == nil {
            combinedLog += "Detected beta release channel from commit/release-notes markers.\n"
        }
        if let releasePlan, releasePlan.shouldSkipPublish {
            let skippedSummary = releasePlan.skipReason ?? "Skipped publish because the app version is not newer than the current appcast item."
            combinedLog += "\(skippedSummary)\n"

            if pinnedChannel == nil, bundleIdentifier == nil, try shouldReconcileMissingRelease(
                repository: repository,
                version: version,
                releaseChannel: releaseChannel,
                workingDirectory: workingDirectory
            ),
               let reconcileArtifact = findExistingArtifactForReconcile(
                   repository: repository,
                   checkoutPath: checkoutPath,
                   workingDirectory: workingDirectory,
                   version: version,
                   releaseChannel: releaseChannel
               ) {
                combinedLog += "Detected missing GitHub release for \(version); reconciling with \(URL(fileURLWithPath: reconcileArtifact).lastPathComponent).\n"
                var publishEnvironment = baseEnvironment.merging(gitEnvironment) { configured, _ in configured }
                publishEnvironment["SHIPHOOK_ARTIFACT_PATH"] = reconcileArtifact
                addGitHubTokenIfNeeded(githubToken, to: &publishEnvironment)
                onStageChange?(.publishing)
                _ = try commandRunner.run(repository.publishCommand, currentDirectory: workingDirectory, environment: publishEnvironment, onOutput: appendOutput)
                try verifyPublishedAppcast(
                    repository: repository,
                    checkoutPath: checkoutPath,
                    releaseChannel: releaseChannel,
                    expectedMarketingVersion: version,
                    expectedBuildVersion: buildVersion
                )
                let summary = "Reconciled missing GitHub release for \(version)"
                combinedLog += "\(summary)\n"
                return PipelineOutcome(
                    builtSHA: effectiveSnapshot.sha,
                    version: version,
                    artifactPath: reconcileArtifact,
                    log: combinedLog,
                    logPath: logPath,
                    skippedPublish: false,
                    summary: summary,
                    releaseChannel: releaseChannel
                )
            }

            return PipelineOutcome(
                builtSHA: effectiveSnapshot.sha,
                version: version,
                artifactPath: "",
                log: combinedLog,
                logPath: logPath,
                skippedPublish: true,
                summary: skippedSummary,
                releaseChannel: releaseChannel
            )
        }

        if try githubReleaseExists(
            repository: repository,
            version: version,
            releaseChannel: releaseChannel,
            workingDirectory: workingDirectory
        ) {
            let summary = "Skipping build because GitHub release \(repository.releaseTag(version: version, channel: releaseChannel)) already exists."
            combinedLog += "\(summary)\n"
            return PipelineOutcome(
                builtSHA: effectiveSnapshot.sha,
                version: version,
                artifactPath: "",
                log: combinedLog,
                logPath: logPath,
                skippedPublish: true,
                summary: summary,
                releaseChannel: releaseChannel
            )
        }

        let artifactPath: String
        switch repository.buildMode {
        case .xcodeArchive:
            try signingInspector.validateReleaseSigning(repository.signing)
            onStageChange?(.building)
            let buildVersion = releasePlan.flatMap { $0.version.buildVersion == $0.originalVersion.buildVersion ? nil : $0.version.buildVersion }

            func archive(_ buildRepository: RepositoryConfiguration, in directory: String) throws -> String {
                guard let buildXcode = buildRepository.xcode else {
                    throw DeveloperJobError("Missing Xcode build configuration for \(repository.name).")
                }
                let restoreBetaIcon = try prepareBetaSourceIconOverrideIfNeeded(
                    repository: buildRepository,
                    releaseChannel: releaseChannel,
                    checkoutPath: buildRepository.localCheckoutPath.expandingTildeInPath,
                    onOutput: appendOutput
                )
                defer {
                    do { try restoreBetaIcon?() }
                    catch { appendOutput("Warning: failed to restore source icon: \(error.localizedDescription)\n") }
                }
                var environment = baseEnvironment
                environment["SHIPHOOK_LOCAL_CHECKOUT_PATH"] = buildRepository.localCheckoutPath.expandingTildeInPath
                return try runXcodeBuild(
                    repository: buildRepository, buildXcode, workingDirectory: directory,
                    environment: environment, buildVersionOverride: buildVersion, onOutput: appendOutput
                ).artifactPath
            }

            if bundleIdentifier != nil {
                let worktree = FileManager.default.temporaryDirectory.appendingPathComponent("shiphook-archive-\(UUID().uuidString)")
                artifactPath = try withIsolatedArchiveCheckout(repository, revision: synchronizedSHA, worktree: worktree, onOutput: appendOutput, body: archive)
            } else {
                artifactPath = try archive(repository, in: workingDirectory)
            }
        case .shell:
            guard let shell = repository.shell else {
                throw NSError(domain: "ShipHook", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing shell build configuration for \(repository.name)."])
            }
            onStageChange?(.building)
            _ = try commandRunner.run(shell.command, currentDirectory: workingDirectory, environment: baseEnvironment, onOutput: appendOutput)
            artifactPath = shell.artifactPath.expandingTildeInPath
        }

        try applyBetaIconIfNeeded(
            artifactPath: artifactPath,
            repository: repository,
            releaseChannel: releaseChannel,
            checkoutPath: checkoutPath,
            onOutput: appendOutput
        )
        try applyReleaseChannelMetadata(
            artifactPath: artifactPath,
            releaseChannel: releaseChannel,
            onOutput: appendOutput
        )
        let expectedTeamID = repository.signing?.developmentTeam
        try normalizeCodeSigningIfNeeded(
            artifactPath: artifactPath,
            repository: repository,
            checkoutPath: checkoutPath,
            onOutput: appendOutput
        )
        onStageChange?(.signing)
        try signingInspector.verifyBuiltApp(at: artifactPath, expectedTeamID: expectedTeamID)
        try notarizeAndStapleAppIfNeeded(
            artifactPath: artifactPath,
            repository: repository,
            checkoutPath: checkoutPath,
            onStageChange: onStageChange,
            onOutput: appendOutput
        )

        var publishEnvironment = baseEnvironment.merging(gitEnvironment) { configured, _ in configured }
        publishEnvironment["SHIPHOOK_ARTIFACT_PATH"] = artifactPath
        addGitHubTokenIfNeeded(githubToken, to: &publishEnvironment)
        onStageChange?(.publishing)
        _ = try commandRunner.run(repository.publishCommand, currentDirectory: workingDirectory, environment: publishEnvironment, onOutput: appendOutput)
        try verifyPublishedAppcast(
            repository: repository,
            checkoutPath: checkoutPath,
            releaseChannel: releaseChannel,
            expectedMarketingVersion: version,
            expectedBuildVersion: buildVersion
        )
        postDiscordWebhookIfNeeded(
            repository: repository,
            snapshot: effectiveSnapshot,
            version: version,
            releaseChannel: releaseChannel,
            appcastURL: releasePlan?.appcastURL,
            artifactPath: artifactPath,
            releaseNotesSource: releaseNotesSource,
            onOutput: appendOutput
        )

        return PipelineOutcome(
            builtSHA: effectiveSnapshot.sha,
            version: version,
            artifactPath: artifactPath,
            log: combinedLog,
            logPath: logPath,
            skippedPublish: false,
            summary: "Published \(version) from \(effectiveSnapshot.sha.prefix(7))",
            releaseChannel: releaseChannel
        )
    }

    func runPrivateBuild(
        repository: RepositoryConfiguration,
        request: DeveloperJobRequest,
        directory: URL,
        githubToken: String? = nil,
        onStageChange: @escaping (DeveloperBuildStage) -> Void,
        onOutput: @escaping (String) -> Void
    ) throws -> String {
        guard var xcode = repository.xcode else {
            throw DeveloperJobError("Configure a shared Xcode scheme on the build Mac.")
        }
        let preview = request.action == .preview
        if !preview {
            guard let signing = repository.signing else {
                throw DeveloperJobError("Configure distribution signing and a notarization profile on the build Mac.")
            }
            try signingInspector.validateReleaseSigning(signing)
        }

        let checkout = URL(fileURLWithPath: repository.localCheckoutPath.expandingTildeInPath).resolvingSymlinksInPath()
        onStageChange(.fetching)
        let branchRef = "refs/heads/\(request.branch)"
        let remoteRef = "refs/remotes/origin/\(request.branch)"
        let gitEnvironment = repository.usesManagedCheckout
            ? GitHubGitAuthentication.environment(owner: repository.owner, repository: repository.repo, token: githubToken)
            : [:]
        _ = try processRunner.run("/usr/bin/git", arguments: ["fetch", "--no-tags", "origin", "+\(branchRef):\(remoteRef)"], currentDirectory: checkout.path, environment: gitEnvironment, onOutput: onOutput)
        let remoteTip = try processRunner.run("/usr/bin/git", arguments: ["rev-parse", "--verify", "\(remoteRef)^{commit}"], currentDirectory: checkout.path).output.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try processRunner.run("/usr/bin/git", arguments: ["merge-base", "--is-ancestor", request.commit, remoteTip], currentDirectory: checkout.path)
        } catch {
            throw DeveloperJobError("This commit is not available on the selected trusted branch. Push it and refresh the checkout.")
        }

        let archive = directory.appendingPathComponent("Build.xcarchive")
        defer { try? FileManager.default.removeItem(at: archive) }
        xcode.archivePath = archive.path
        let artifactName = URL(fileURLWithPath: xcode.artifactPath).lastPathComponent
        xcode.artifactPath = archive.appendingPathComponent("Products/Applications").appendingPathComponent(artifactName).path
        var privateRepository = repository
        privateRepository.xcode = xcode
        let patch = request.action == .workingCopy ? directory.appendingPathComponent("working.patch") : nil
        if patch != nil { onStageChange(.applying) }
        return try withIsolatedArchiveCheckout(
            privateRepository, revision: request.commit, worktree: directory.appendingPathComponent("checkout"),
            patch: patch, onOutput: onOutput
        ) { isolated, workingDirectory in
            guard let settings = isolated.xcode else {
                throw DeveloperJobError("The Xcode build configuration is missing.")
            }
            var environment = repository.environment
            environment["SHIPHOOK_WORKSPACE_ROOT"] = isolated.localCheckoutPath
            environment["SHIPHOOK_LOCAL_CHECKOUT_PATH"] = isolated.localCheckoutPath
            environment["SHIPHOOK_REPO_ID"] = repository.id
            environment["SHIPHOOK_BRANCH"] = request.branch
            environment["SHIPHOOK_SHA"] = request.commit
            environment["SHIPHOOK_SHORT_SHA"] = String(request.commit.prefix(7))
            environment["SHIPHOOK_BUILD_PURPOSE"] = patch != nil ? "working-copy" : (preview ? "preview" : "test")

            onStageChange(.archiving)
            let build = try runXcodeBuild(
                repository: isolated, settings, workingDirectory: workingDirectory, environment: environment,
                adHocSigning: preview, onOutput: onOutput
            )
            if preview {
                onStageChange(.verifyingPreview)
                _ = try processRunner.run("/usr/bin/codesign", arguments: [
                    "--verify", "--deep", "--strict", build.artifactPath
                ], currentDirectory: workingDirectory, onOutput: onOutput)
                return try packagePrivateApp(at: build.artifactPath, directory: directory, onStageChange: onStageChange)
            }
            if patch != nil, let expectedID = repository.xcode?.bundleIdentifierOverride ?? repository.developerArchiveBundleID,
               !expectedID.isEmpty {
                try BundleIdentifierOverride.verify(expectedID, at: build.artifactPath)
            }
            return try finishPrivateApp(at: build.artifactPath, repository: isolated, directory: directory, onStageChange: onStageChange, onOutput: onOutput)
        }
    }

    private func withIsolatedArchiveCheckout<Result>(
        _ repository: RepositoryConfiguration,
        revision: String,
        worktree: URL,
        patch: URL? = nil,
        onOutput: ((String) -> Void)?,
        body: (RepositoryConfiguration, String) throws -> Result
    ) throws -> Result {
        guard var xcode = repository.xcode else {
            throw DeveloperJobError("The Xcode build configuration is missing.")
        }
        let checkout = URL(fileURLWithPath: repository.localCheckoutPath.expandingTildeInPath, isDirectory: true).resolvingSymlinksInPath()
        let worktree = worktree.resolvingSymlinksInPath()
        defer {
            if (try? ProcessCommandRunner().run("/usr/bin/git", arguments: ["worktree", "remove", "--force", worktree.path], currentDirectory: checkout.path)) == nil {
                try? FileManager.default.removeItem(at: worktree)
            }
        }
        _ = try processRunner.run("/usr/bin/git", arguments: ["worktree", "add", "--detach", worktree.path, revision], currentDirectory: checkout.path, onOutput: onOutput)
        if let patch, try patch.resourceValues(forKeys: [.fileSizeKey]).fileSize != 0 {
            onOutput?("Applying the working-copy snapshot to the isolated checkout.\n")
            _ = try processRunner.run("/usr/bin/git", arguments: [
                "apply", "--index", "--binary", "--whitespace=nowarn", "--", patch.path
            ], currentDirectory: worktree.path, onOutput: onOutput)
        }
        if FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".gitmodules").path) {
            _ = try processRunner.run("/usr/bin/git", arguments: ["submodule", "update", "--init", "--recursive"], currentDirectory: worktree.path, onOutput: onOutput)
        }

        func resolved(_ path: String?, relativeTo base: URL) -> URL? {
            guard let path, !path.isEmpty else { return nil }
            let expanded = path.expandingTildeInPath
            return URL(fileURLWithPath: expanded, relativeTo: expanded.hasPrefix("/") ? nil : base)
                .standardizedFileURL.resolvingSymlinksInPath()
        }

        func rebase(_ original: URL) throws -> String {
            let root = checkout.path
            guard original.path == root || original.path.hasPrefix(root + "/") else {
                throw DeveloperJobError("This build needs its Xcode project, workspace, and working directory inside the Git checkout.")
            }
            let relative = String(original.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let mapped = worktree.appendingPathComponent(relative).resolvingSymlinksInPath()
            guard mapped.path == worktree.path || mapped.path.hasPrefix(worktree.path + "/") else {
                throw DeveloperJobError("A build path links outside the isolated checkout.")
            }
            return mapped.path
        }

        let originalWorkingDirectory = resolved(repository.workingDirectory, relativeTo: checkout) ?? checkout
        let workingDirectory = try rebase(originalWorkingDirectory)
        xcode.projectPath = try resolved(xcode.projectPath, relativeTo: originalWorkingDirectory).map(rebase)
        xcode.workspacePath = try resolved(xcode.sanitizedWorkspacePath, relativeTo: originalWorkingDirectory).map(rebase)
        // Archive outputs belong to the original build configuration so they survive worktree cleanup.
        xcode.archivePath = resolved(xcode.archivePath, relativeTo: originalWorkingDirectory)?.path ?? xcode.archivePath
        xcode.artifactPath = resolved(xcode.artifactPath, relativeTo: originalWorkingDirectory)?.path ?? xcode.artifactPath

        var isolated = repository
        isolated.localCheckoutPath = worktree.path
        isolated.workingDirectory = workingDirectory
        isolated.xcode = xcode
        return try body(isolated, workingDirectory)
    }

    func exportPrivateArchive(
        repository: RepositoryConfiguration,
        directory: URL,
        onStageChange: @escaping (DeveloperBuildStage) -> Void,
        onOutput: @escaping (String) -> Void
    ) throws -> String {
        guard let expectedID = repository.developerArchiveBundleID, !expectedID.isEmpty,
              let signing = repository.signing, let team = signing.developmentTeam, !team.isEmpty else {
            throw DeveloperJobError("Configure an archive bundle identifier and Developer ID team for this project.")
        }
        try signingInspector.validateReleaseSigning(signing)
        let archive = directory.appendingPathComponent("Imported.xcarchive", isDirectory: true)
        let source = directory.appendingPathComponent("source.tar")
        let archiveHandle = try FileHandle(forReadingFrom: source)
        let header = try archiveHandle.read(upToCount: 512) ?? Data()
        try archiveHandle.close()
        guard header.count == 512, header[257..<262].elementsEqual("ustar".utf8),
              header.starts(with: [46, 47, 0]) || header.starts(with: "PaxHeader/currentdir".utf8) else {
            throw DeveloperJobError("The upload is not an uncompressed ShipHook archive.")
        }
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        onStageChange(.checkingArchive)
        _ = try processRunner.run("/usr/bin/tar", arguments: [
            "-xf", source.path, "-C", archive.path, "--keep-old-files", "--no-same-owner", "--no-same-permissions",
            "--no-mac-metadata", "--no-acls", "--no-xattrs", "--no-fflags"
        ], currentDirectory: directory.path, onOutput: onOutput)
        let archiveRoot = archive.resolvingSymlinksInPath().path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var traversalError: Error?
        let entries = FileManager.default.enumerator(at: archive, includingPropertiesForKeys: keys, errorHandler: { _, error in
            traversalError = error
            return false
        })
        var extractedSize = 0
        while let entry = entries?.nextObject() as? URL {
            let info = try entry.resourceValues(forKeys: Set(keys))
            guard entry.resolvingSymlinksInPath().path.hasPrefix(archiveRoot + "/"),
                  info.isDirectory == true || info.isRegularFile == true || info.isSymbolicLink == true else {
                throw DeveloperJobError("The uploaded archive contains an unsupported file or a link outside the archive.")
            }
            if info.isRegularFile == true {
                let size = info.fileSize ?? 0
                guard size <= DeveloperArchiveUpload.maximumSize - extractedSize else {
                    throw DeveloperJobError("The extracted archive is too large.")
                }
                extractedSize += size
            }
        }
        if let traversalError { throw traversalError }

        let infoURL = archive.appendingPathComponent("Info.plist")
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), options: [], format: nil) as? [String: Any]
        let properties = info?["ApplicationProperties"] as? [String: Any]
        guard properties?["CFBundleIdentifier"] as? String == expectedID,
              let relativePath = properties?["ApplicationPath"] as? String, relativePath.hasPrefix("Applications/") else {
            throw DeveloperJobError("The archive does not contain the bundle identifier configured for this project.")
        }
        let products = archive.appendingPathComponent("Products", isDirectory: true).resolvingSymlinksInPath()
        let app = products.appendingPathComponent(relativePath).resolvingSymlinksInPath()
        guard products.path.hasPrefix(archiveRoot + "/"), app.path.hasPrefix(products.path + "/"),
              app.pathExtension == "app", Bundle(url: app)?.bundleIdentifier == expectedID else {
            throw DeveloperJobError("The archive’s app bundle does not match the configured identifier.")
        }

        let options = directory.appendingPathComponent("ExportOptions.plist")
        var exportSettings = ["method": "developer-id", "teamID": team, "destination": "export"]
        if signing.codeSignStyle == .manual, let identity = signing.codeSignIdentity {
            exportSettings["signingStyle"] = "manual"
            exportSettings["signingCertificate"] = identity
        }
        try PropertyListSerialization.data(fromPropertyList: exportSettings, format: .xml, options: 0).write(to: options)
        let export = directory.appendingPathComponent("export", isDirectory: true)
        onStageChange(.exportingArchive)
        _ = try xcodeTools.run(.xcodebuild, arguments: [
            "-exportArchive", "-archivePath", archive.path, "-exportPath", export.path, "-exportOptionsPlist", options.path
        ], currentDirectory: directory.path, environment: repository.environment, onOutput: onOutput)
        let applications = try FileManager.default.contentsOfDirectory(at: export, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard applications.count == 1, let exported = applications.first,
              Bundle(url: exported)?.bundleIdentifier == expectedID else {
            throw DeveloperJobError("Xcode did not export the configured app.")
        }
        return try finishPrivateApp(at: exported.path, repository: repository, directory: directory, normalizeSigning: false, onStageChange: onStageChange, onOutput: onOutput)
    }

    private func finishPrivateApp(
        at path: String,
        repository: RepositoryConfiguration,
        directory: URL,
        normalizeSigning: Bool = true,
        onStageChange: @escaping (DeveloperBuildStage) -> Void,
        onOutput: @escaping (String) -> Void
    ) throws -> String {
        onStageChange(.signing)
        if normalizeSigning {
            try normalizeCodeSigningIfNeeded(artifactPath: path, repository: repository, checkoutPath: directory.path, onOutput: onOutput)
        }
        try signingInspector.verifyBuiltApp(at: path, expectedTeamID: repository.signing?.developmentTeam)
        let signature = try processRunner.run("/usr/bin/codesign", arguments: ["--display", "--verbose=4", path], currentDirectory: directory.path).output
        guard signature.split(separator: "\n").contains(where: { $0.hasPrefix("Authority=Developer ID Application:") }) else {
            throw DeveloperJobError("The app must be signed with a Developer ID Application identity.")
        }
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent(".shiphook")) }
        try notarizeAndStapleAppIfNeeded(artifactPath: path, repository: repository, checkoutPath: directory.path, onStageChange: { _ in
            onStageChange(.notarizing)
        }, onOutput: onOutput)

        return try packagePrivateApp(at: path, directory: directory, onStageChange: onStageChange)
    }

    private func packagePrivateApp(at path: String, directory: URL, onStageChange: (DeveloperBuildStage) -> Void) throws -> String {
        let app = URL(fileURLWithPath: path)
        guard app.pathExtension == "app", let info = Bundle(url: app)?.infoDictionary else {
            throw DeveloperJobError("The build did not produce the configured macOS app. Check that the app target is installed by the Archive action.")
        }
        onStageChange(.packaging)
        let pendingZIP = directory.appendingPathComponent("pending.zip")
        defer { try? FileManager.default.removeItem(at: pendingZIP) }
        _ = try processRunner.run("/usr/bin/ditto", arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", path, pendingZIP.path], currentDirectory: directory.path)
        try FileManager.default.moveItem(at: pendingZIP, to: directory.appendingPathComponent("app.zip"))
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private func addGitHubTokenIfNeeded(_ token: String?, to environment: inout [String: String]) {
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return
        }

        if environment["GH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            environment["GH_TOKEN"] = token
        }
        if environment["GITHUB_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            environment["GITHUB_TOKEN"] = token
        }
    }

    private func verifyPublishedAppcast(
        repository: RepositoryConfiguration,
        checkoutPath: String,
        releaseChannel: ReleaseChannel,
        expectedMarketingVersion: String,
        expectedBuildVersion: String
    ) throws {
        guard repository.githubOnlyReleases != true else { return }
        let appcastPath = "\(checkoutPath)/\(repository.channelDirectory(releaseChannel))/appcast.xml"

        guard FileManager.default.fileExists(atPath: appcastPath) else {
            throw NSError(
                domain: "ShipHook",
                code: 810,
                userInfo: [NSLocalizedDescriptionKey: "Publish command completed, but expected appcast was not written to \(appcastPath)."]
            )
        }

        let appcast = try String(contentsOfFile: appcastPath, encoding: .utf8)
        let expectedShortVersion = "<sparkle:shortVersionString>\(expectedMarketingVersion)</sparkle:shortVersionString>"
        guard appcast.contains(expectedShortVersion) else {
            throw NSError(
                domain: "ShipHook",
                code: 811,
                userInfo: [NSLocalizedDescriptionKey: "Publish command completed, but \(URL(fileURLWithPath: appcastPath).lastPathComponent) does not contain version \(expectedMarketingVersion)."]
            )
        }

        if !expectedBuildVersion.isEmpty {
            let expectedBuild = "<sparkle:version>\(expectedBuildVersion)</sparkle:version>"
            guard appcast.contains(expectedBuild) else {
                throw NSError(
                    domain: "ShipHook",
                    code: 812,
                    userInfo: [NSLocalizedDescriptionKey: "Publish command completed, but \(URL(fileURLWithPath: appcastPath).lastPathComponent) does not contain build \(expectedBuildVersion)."]
                )
            }
        }

        if let notifications = repository.notifications,
           (notifications.postOnSuccess || notifications.postOnFailure),
           let webhookURL = notifications.discordWebhookURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !webhookURL.isEmpty {
            _ = webhookURL
        }
    }

    private func syncRepository(
        _ repository: RepositoryConfiguration,
        checkoutPath: String,
        sha: String,
        environment: [String: String],
        onStageChange: ((PipelineStage) -> Void)?,
        onOutput: ((String) -> Void)?
    ) throws -> String {
        try cleanShipHookVersionMutationIfNeeded(repository, checkoutPath: checkoutPath, onOutput: onOutput)

        let commands = [
            ("Fetching origin/\(repository.branch)", ["fetch", "origin", repository.branch, "--tags"]),
            ("Checking out branch \(repository.branch)", ["checkout", repository.branch]),
            ("Fast-forwarding branch \(repository.branch)", ["pull", "--ff-only", "origin", repository.branch]),
            ("Verifying local HEAD", ["rev-parse", "HEAD"]),
        ]

        try commands.forEach { item in
            onStageChange?(.syncing(item.0))
            _ = try processRunner.run("git", arguments: item.1, currentDirectory: checkoutPath, environment: environment, onOutput: onOutput)
        }

        let currentHead = try processRunner
            .run("git", arguments: ["rev-parse", "HEAD"], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var sourceHead = currentHead
        while true {
            let message = try processRunner.run("git", arguments: ["show", "-s", "--format=%B", sourceHead], currentDirectory: checkoutPath).output
            guard ShipHookFeedCommit.isManaged(message),
                  let parent = try? processRunner.run("git", arguments: ["rev-parse", "--verify", "\(sourceHead)^1"], currentDirectory: checkoutPath).output.trimmingCharacters(in: .whitespacesAndNewlines) else {
                break
            }
            sourceHead = parent
        }
        if sourceHead != sha {
            onOutput?("Branch advanced during sync from \(String(sha.prefix(7))) to \(String(sourceHead.prefix(7))); using the synchronized source commit.\n")
        }
        return sourceHead
    }

    private func resolvedSynchronizedSnapshot(
        for repository: RepositoryConfiguration,
        checkoutPath: String,
        fallback: GitHubBranchSnapshot,
        synchronizedSHA: String
    ) throws -> GitHubBranchSnapshot {
        guard synchronizedSHA != fallback.sha else {
            return fallback
        }

        let message = try processRunner
            .run("git", arguments: ["log", "-1", "--format=%B", synchronizedSHA], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let committedAtRaw = try processRunner
            .run("git", arguments: ["log", "-1", "--format=%cI", synchronizedSHA], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let formatter = ISO8601DateFormatter()
        let committedAt = formatter.date(from: committedAtRaw)
        let htmlURL = URL(string: "https://github.com/\(repository.owner)/\(repository.repo)/commit/\(synchronizedSHA)")

        return GitHubBranchSnapshot(
            sha: synchronizedSHA,
            committedAt: committedAt ?? fallback.committedAt,
            message: message.isEmpty ? fallback.message : message,
            htmlURL: htmlURL ?? fallback.htmlURL
        )
    }

    private func runXcodeBuild(
        repository: RepositoryConfiguration,
        _ xcode: XcodeBuildConfiguration,
        workingDirectory: String,
        environment: [String: String],
        buildVersionOverride: String? = nil,
        adHocSigning: Bool = false,
        onOutput: ((String) -> Void)?
    ) throws -> (artifactPath: String, log: String) {
        let fileManager = FileManager.default
        let archivePath = xcode.archivePath.expandingTildeInPath
        let artifactPath = xcode.artifactPath.expandingTildeInPath
        let derivedDataPath = "\(repository.localCheckoutPath.expandingTildeInPath)/.shiphook/derived-data/\(repository.id)"

        try fileManager.createDirectory(
            at: URL(fileURLWithPath: archivePath).deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )
        try fileManager.createDirectory(
            at: URL(fileURLWithPath: derivedDataPath),
            withIntermediateDirectories: true,
            attributes: nil
        )

        var arguments: [String] = []
        if let workspacePath = xcode.sanitizedWorkspacePath?.expandingTildeInPath, !workspacePath.isEmpty {
            arguments += ["-workspace", workspacePath]
        } else if let projectPath = xcode.projectPath?.expandingTildeInPath, !projectPath.isEmpty {
            arguments += ["-project", projectPath]
        } else {
            throw NSError(domain: "ShipHook", code: 2, userInfo: [NSLocalizedDescriptionKey: "Either workspacePath or projectPath must be set."])
        }

        arguments += [
            "-scheme", xcode.scheme,
            "-configuration", xcode.configuration,
            "-derivedDataPath", derivedDataPath,
            "archive",
            "-archivePath", archivePath
        ]
        if adHocSigning {
            arguments += [
                "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=-",
                "DEVELOPMENT_TEAM=", "PROVISIONING_PROFILE_SPECIFIER=", "AD_HOC_CODE_SIGNING_ALLOWED=YES"
            ]
        } else {
            arguments += signingOverrideArguments(for: repository)
        }
        if let buildVersionOverride {
            arguments.append("CURRENT_PROJECT_VERSION=\(buildVersionOverride)")
        }

        let bundleIdentifier = try BundleIdentifierOverride.validated(xcode.bundleIdentifierOverride)
        if let bundleIdentifier {
            let settingsOutput = try xcodeTools.run(
                .xcodebuild, arguments: arguments + ["-showBuildSettings", "-json"],
                currentDirectory: workingDirectory, environment: environment
            ).output
            let data = try extractJSONData(from: settingsOutput)
            let settings = try JSONDecoder().decode([BundleIdentifierOverride.TargetSettings].self, from: data)
            try BundleIdentifierOverride.apply(
                bundleIdentifier, xcode: xcode, settings: settings,
                checkout: URL(fileURLWithPath: repository.localCheckoutPath, isDirectory: true)
            )
            onOutput?("Archiving the app with bundle ID \(bundleIdentifier).\n")
        }

        let archiveResult = try xcodeTools.run(.xcodebuild, arguments: arguments, currentDirectory: workingDirectory, environment: environment, onOutput: onOutput)
        if let bundleIdentifier { try BundleIdentifierOverride.verify(bundleIdentifier, at: artifactPath) }
        return (artifactPath, archiveResult.output)
    }

    private func cleanShipHookVersionMutationIfNeeded(
        _ repository: RepositoryConfiguration,
        checkoutPath: String,
        onOutput: ((String) -> Void)?
    ) throws {
        try cleanShipHookGeneratedDocsIfNeeded(checkoutPath: checkoutPath, onOutput: onOutput)

        guard repository.buildMode == .xcodeArchive, let xcode = repository.xcode else {
            return
        }

        let statusOutput = try processRunner
            .run("git", arguments: ["status", "--porcelain"], currentDirectory: checkoutPath)
            .output

        let changedPaths = statusOutput
            .split(separator: "\n")
            .compactMap { line -> String? in
                guard line.count >= 4 else { return nil }
                return String(line.dropFirst(3))
            }

        guard changedPaths.count == 1,
              let changedPath = changedPaths.first,
              let projectPath = xcode.projectPath?.expandingTildeInPath else {
            return
        }

        let pbxprojPath = "\(projectPath)/project.pbxproj"
        let relativePBXProjPath = makeRelativePath(pbxprojPath, from: checkoutPath)
        guard changedPath == relativePBXProjPath else {
            return
        }

        let diffOutput = try processRunner
            .run("git", arguments: ["diff", "--", pbxprojPath], currentDirectory: checkoutPath)
            .output

        let onlyVersionSettingsChanged = diffOutput
            .split(separator: "\n")
            .allSatisfy { line in
                let text = String(line)
                guard text.hasPrefix("+") || text.hasPrefix("-") else {
                    return true
                }
                if text.hasPrefix("+++") || text.hasPrefix("---") {
                    return true
                }
                return text.contains("MARKETING_VERSION = ") || text.contains("CURRENT_PROJECT_VERSION = ")
            }

        guard onlyVersionSettingsChanged else {
            return
        }

        onOutput?("Restoring ShipHook-managed version bump before syncing repository.\n")
        _ = try processRunner.run(
            "git",
            arguments: ["restore", pbxprojPath],
            currentDirectory: checkoutPath,
            onOutput: onOutput
        )
    }

    private func cleanShipHookGeneratedDocsIfNeeded(
        checkoutPath: String,
        onOutput: ((String) -> Void)?
    ) throws {
        let statusOutput = try processRunner
            .run("git", arguments: ["status", "--porcelain", "-z", "--untracked-files=all"], currentDirectory: checkoutPath)
            .output

        var trackedPathsToRestore: [String] = []
        var untrackedPathsToRemove: [String] = []

        var records = statusOutput.split(separator: "\0").makeIterator()
        while let record = records.next() {
            guard record.count >= 4 else { continue }
            let status = record.prefix(2)
            if status.contains("R") || status.contains("C") {
                _ = records.next()
                continue
            }
            let path = String(record.dropFirst(3))

            guard isShipHookGeneratedDocsPath(path) else {
                continue
            }

            if status == "??" {
                untrackedPathsToRemove.append(path)
            } else {
                trackedPathsToRestore.append(path)
            }
        }

        if !trackedPathsToRestore.isEmpty {
            onOutput?("Restoring ShipHook-managed appcast documentation before syncing repository.\n")
            _ = try processRunner.run(
                "git",
                arguments: ["restore", "--"] + trackedPathsToRestore,
                currentDirectory: checkoutPath,
                onOutput: onOutput
            )
        }

        for path in untrackedPathsToRemove {
            let absolutePath = "\(checkoutPath)/\(path)"
            guard FileManager.default.fileExists(atPath: absolutePath) else {
                continue
            }
            onOutput?("Removing generated ShipHook file \(path) before syncing repository.\n")
            try FileManager.default.removeItem(atPath: absolutePath)
        }
    }

    private func isShipHookGeneratedDocsPath(_ relativePath: String) -> Bool {
        let path = relativePath.split(separator: "/")
        let feedPath = path.starts(with: ["docs", "apps"]) && path.count > 3
            ? path.dropFirst(3) : path.dropFirst()
        guard path.first == "docs" else { return false }
        let channelPath = feedPath.first == "beta" ? feedPath.dropFirst() : feedPath
        return channelPath.elementsEqual(["appcast.xml"]) || channelPath.first == "release-notes"
    }

    private func resolvedReleaseNotesSource(
        for repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot,
        checkoutPath: String
    ) throws -> ReleaseNotesSource {
        let snapshotTitle = snapshot.message
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "Release"

        let isMergeCommit = (try? isMergeCommit(snapshot.sha, at: checkoutPath)) ?? false
        guard isMergeCommit else {
            return ReleaseNotesSource(
                sha: snapshot.sha,
                title: snapshotTitle,
                message: snapshot.message,
                commitURL: snapshot.htmlURL
            )
        }

        let fallback = try nearestNonMergeCommit(for: repository, startingAt: snapshot.sha, in: checkoutPath)
        guard let fallback, !fallback.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ReleaseNotesSource(
                sha: snapshot.sha,
                title: snapshotTitle,
                message: snapshot.message,
                commitURL: snapshot.htmlURL
            )
        }

        return fallback
    }

    private func isMergeCommit(_ sha: String, at checkoutPath: String) throws -> Bool {
        let parents = try processRunner
            .run("git", arguments: ["show", "-s", "--format=%P", sha], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
        return parents.count > 1
    }

    private func nearestNonMergeCommit(
        for repository: RepositoryConfiguration,
        startingAt sha: String,
        in checkoutPath: String
    ) throws -> ReleaseNotesSource? {
        let output = try processRunner
            .run("git", arguments: ["log", "--no-merges", "-n", "1", "--format=%H%x1f%s%x1f%b", sha], currentDirectory: checkoutPath)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !output.isEmpty else {
            return nil
        }

        let fields = output.components(separatedBy: "\u{1f}")
        guard let sha = fields.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sha.isEmpty else {
            return nil
        }

        let title = fields.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Release"
        let body = fields.dropFirst(2).joined(separator: "\u{1f}")
        let message = ([title] + [body.trimmingCharacters(in: .whitespacesAndNewlines)])
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let commitURL: URL?
        if !repository.owner.isEmpty, !repository.repo.isEmpty {
            commitURL = URL(string: "https://github.com/\(repository.owner)/\(repository.repo)/commit/\(sha)")
        } else {
            commitURL = nil
        }
        return ReleaseNotesSource(sha: sha, title: title, message: message, commitURL: commitURL)
    }

    private func resolvedReleaseNotesPath(
        for repository: RepositoryConfiguration,
        releaseNotesSource: ReleaseNotesSource,
        checkoutPath: String,
        releaseChannel: ReleaseChannel,
        version: String
    ) throws -> String {
        if let configuredPath = repository.releaseNotesPath?.expandingTildeInPath,
           !configuredPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return configuredPath
        }

        if repository.preferExistingReleaseNotesFile,
           let existingPath = existingReleaseNotesPath(
               for: repository,
               checkoutPath: checkoutPath,
               releaseChannel: releaseChannel,
               version: version
           ) {
            return existingPath
        }

        let releaseNotesDirectory = "\(checkoutPath)/.shiphook/release-notes"
        let releaseNotesPath = "\(releaseNotesDirectory)/\(repository.id)-\(sanitizedFilenameComponent(version)).html"
        let title = releaseNotesSource.title.nilIfEmpty ?? "Release \(version)"

        let html = makeReleaseNotesHTML(
            title: title,
            version: version,
            message: releaseNotesSource.message,
            shortSHA: String(releaseNotesSource.sha.prefix(7)),
            commitURL: releaseNotesSource.commitURL
        )

        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: releaseNotesDirectory),
            withIntermediateDirectories: true,
            attributes: nil
        )
        try html.write(to: URL(fileURLWithPath: releaseNotesPath), atomically: true, encoding: .utf8)
        return releaseNotesPath
    }

    private func existingReleaseNotesPath(
        for repository: RepositoryConfiguration,
        checkoutPath: String,
        releaseChannel: ReleaseChannel,
        version: String
    ) -> String? {
        let normalizedVersion = sanitizedFilenameComponent(version)
        let path = "\(checkoutPath)/\(repository.channelDirectory(releaseChannel))/release-notes/\(normalizedVersion).html"

        guard FileManager.default.fileExists(atPath: path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0 else {
            return nil
        }
        return path
    }

    private func makeReleaseNotesHTML(
        title: String,
        version: String,
        message: String,
        shortSHA: String,
        commitURL: URL?
    ) -> String {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let paragraphs = trimmedMessage
            .components(separatedBy: CharacterSet.newlines)
            .split(whereSeparator: { $0.allSatisfy(\.isWhitespace) })
            .map { block in
                block
                    .map { line in line.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .map(\.htmlEscaped)
                    .joined(separator: "<br>")
            }
            .filter { !$0.isEmpty }

        let bodyHTML = paragraphs.isEmpty
            ? "<p>No release notes were provided for this build.</p>"
            : paragraphs.map { "<p>\($0)</p>" }.joined(separator: "\n")

        let commitLine: String
        if let commitURL {
            commitLine = #"<p><strong>Commit:</strong> <a href="\#(commitURL.absoluteString.htmlEscaped)">\#(shortSHA.htmlEscaped)</a></p>"#
        } else {
            commitLine = "<p><strong>Commit:</strong> \(shortSHA.htmlEscaped)</p>"
        }

        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(title.htmlEscaped) - Release Notes</title>
          <style>
            :root { color-scheme: light dark; }
            body {
              margin: 0;
              padding: 32px 20px 48px;
              font: 16px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
              background: #f4f6f8;
              color: #0f1720;
            }
            main {
              max-width: 760px;
              margin: 0 auto;
              padding: 28px;
              border-radius: 22px;
              background: rgba(255, 255, 255, 0.86);
              box-shadow: 0 20px 60px rgba(15, 23, 32, 0.10);
            }
            h1 { margin: 0 0 6px; font-size: 30px; line-height: 1.15; }
            .meta { margin: 0 0 24px; color: #52606d; font-size: 14px; }
            p { margin: 0 0 16px; }
            a { color: #0a67a3; text-decoration: none; }
            a:hover { text-decoration: underline; }
            @media (prefers-color-scheme: dark) {
              body { background: #0b1015; color: #edf2f7; }
              main {
                background: rgba(15, 23, 32, 0.88);
                box-shadow: 0 24px 70px rgba(0, 0, 0, 0.45);
              }
              .meta { color: #9fb0c2; }
              a { color: #73c3ff; }
            }
          </style>
        </head>
        <body>
          <main>
            <h1>\(title.htmlEscaped)</h1>
            <p class="meta">Version \(version.htmlEscaped)</p>
            \(bodyHTML)
            \(commitLine)
          </main>
        </body>
        </html>
        """
    }

    private func sanitizedFilenameComponent(_ string: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = string.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let sanitized = String(scalars)
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return sanitized.isEmpty ? "release" : sanitized
    }

    private func makeRelativePath(_ path: String, from root: String) -> String {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let pathURL = URL(fileURLWithPath: path)
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        let pathComponents = pathURL.standardizedFileURL.pathComponents

        guard pathComponents.starts(with: rootComponents) else {
            return pathURL.path
        }

        return pathComponents.dropFirst(rootComponents.count).joined(separator: "/")
    }

    private func postDiscordWebhookIfNeeded(
        repository: RepositoryConfiguration,
        snapshot: GitHubBranchSnapshot,
        version: String,
        releaseChannel: ReleaseChannel,
        appcastURL: String?,
        artifactPath: String,
        releaseNotesSource: ReleaseNotesSource,
        onOutput: ((String) -> Void)?
    ) {
        guard let notifications = repository.notifications,
              notifications.postOnSuccess,
              let webhookURL = notifications.discordWebhookURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !webhookURL.isEmpty else {
            return
        }

        guard let url = URL(string: webhookURL) else {
            onOutput?("Skipping Discord webhook: invalid URL.\n")
            return
        }

        let channelLabel = releaseChannel == .beta ? "beta" : "stable"
        let releaseNotesSummary = summarizedReleaseNotesText(from: releaseNotesSource.message)
        let fields: [[String: Any]] = [
            ["name": "Repository", "value": "\(repository.owner)/\(repository.repo)", "inline": true],
            ["name": "Commit", "value": String(snapshot.sha.prefix(7)), "inline": true],
            ["name": "Channel", "value": channelLabel.capitalized, "inline": true],
            ["name": "Artifact", "value": URL(fileURLWithPath: artifactPath).lastPathComponent, "inline": true],
            ["name": "Appcast", "value": appcastURL ?? "N/A", "inline": false],
            ["name": "Release Notes", "value": releaseNotesSummary, "inline": false],
        ]

        let payload: [String: Any] = [
            "content": "ShipHook published **\(repository.name)** \(version) on the **\(channelLabel)** channel.",
            "embeds": [[
                "title": "\(repository.name) \(version)",
                "description": releaseNotesSource.title,
                "url": releaseNotesSource.commitURL?.absoluteString ?? snapshot.htmlURL?.absoluteString ?? "",
                "color": releaseChannel == .beta ? 16_717_567 : 5_768_191,
                "fields": fields,
            ]]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            onOutput?("Skipping Discord webhook: could not encode payload.\n")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data

        let semaphore = DispatchSemaphore(value: 0)
        var requestError: Error?
        var responseCode: Int?

        URLSession.shared.dataTask(with: request) { _, response, error in
            requestError = error
            responseCode = (response as? HTTPURLResponse)?.statusCode
            semaphore.signal()
        }.resume()

        semaphore.wait()

        if let requestError {
            onOutput?("Discord webhook failed: \(requestError.localizedDescription)\n")
            return
        }

        guard let responseCode, (200..<300).contains(responseCode) else {
            onOutput?("Discord webhook failed with HTTP \(responseCode ?? -1).\n")
            return
        }

        onOutput?("Posted Discord webhook notification.\n")
    }

    private func summarizedReleaseNotesText(from message: String) -> String {
        let collapsed = message
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !collapsed.isEmpty else {
            return "No release notes were provided."
        }

        if collapsed.count <= 900 {
            return collapsed
        }

        let truncated = collapsed.prefix(897)
        return "\(truncated)..."
    }

    private func normalizeCodeSigningIfNeeded(
        artifactPath: String,
        repository: RepositoryConfiguration,
        checkoutPath: String,
        onOutput: ((String) -> Void)?
    ) throws {
        guard
            let signing = repository.signing,
            signing.codeSignStyle == .manual,
            let identity = signing.codeSignIdentity,
            !identity.isEmpty
        else {
            return
        }

        _ = try processRunner.run(
            "/usr/bin/codesign",
            arguments: [
                "--force",
                "--deep",
                "--sign", identity,
                "--timestamp",
                "--options", "runtime",
                "--preserve-metadata=identifier,entitlements,requirements,flags",
                artifactPath
            ],
            currentDirectory: checkoutPath,
            onOutput: onOutput
        )
    }

    private func notarizeAndStapleAppIfNeeded(
        artifactPath: String,
        repository: RepositoryConfiguration,
        checkoutPath: String,
        onStageChange: ((PipelineStage) -> Void)?,
        onOutput: ((String) -> Void)?
    ) throws {
        guard let profile = repository.signing?.notarizationProfile, !profile.isEmpty else {
            return
        }

        let fileManager = FileManager.default
        let notarizationDirectory = "\(checkoutPath)/.shiphook/notarization"
        let appName = URL(fileURLWithPath: artifactPath).deletingPathExtension().lastPathComponent
        let uploadPath = "\(notarizationDirectory)/\(appName)-notary.zip"

        try fileManager.createDirectory(
            at: URL(fileURLWithPath: notarizationDirectory),
            withIntermediateDirectories: true,
            attributes: nil
        )
        if fileManager.fileExists(atPath: uploadPath) {
            try fileManager.removeItem(atPath: uploadPath)
        }

        onStageChange?(.notarizing)
        _ = try processRunner.run(
            "ditto",
            arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", artifactPath, uploadPath],
            currentDirectory: checkoutPath,
            onOutput: onOutput
        )
        let submitResult = try xcodeTools.run(
            .xcrun,
            arguments: ["notarytool", "submit", uploadPath, "--keychain-profile", profile, "--wait", "--output-format", "json"],
            currentDirectory: checkoutPath,
            environment: repository.environment,
            onOutput: onOutput
        )
        try validateNotarizationSubmission(
            submitResult.output,
            profile: profile,
            checkoutPath: checkoutPath,
            environment: repository.environment,
            onOutput: onOutput
        )
        _ = try xcodeTools.run(
            .xcrun,
            arguments: ["stapler", "staple", artifactPath],
            currentDirectory: checkoutPath,
            environment: repository.environment,
            onOutput: onOutput
        )
        _ = try xcodeTools.run(
            .xcrun,
            arguments: ["stapler", "validate", artifactPath],
            currentDirectory: checkoutPath,
            environment: repository.environment,
            onOutput: onOutput
        )
    }

    private func validateNotarizationSubmission(
        _ output: String,
        profile: String,
        checkoutPath: String,
        environment: [String: String],
        onOutput: ((String) -> Void)?
    ) throws {
        guard
            let data = output.data(using: .utf8),
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return
        }

        let status = (json["status"] as? String) ?? ""
        if status.caseInsensitiveCompare("Accepted") == .orderedSame {
            return
        }

        let submissionID = (json["id"] as? String) ?? ""
        var message = "Apple notarization failed with status \(status.isEmpty ? "Unknown" : status)."

        if !submissionID.isEmpty {
            let logResult = try? xcodeTools.run(
                .xcrun,
                arguments: ["notarytool", "log", submissionID, "--keychain-profile", profile, "--output-format", "json"],
                currentDirectory: checkoutPath,
                environment: environment,
                onOutput: onOutput
            )
            if let logOutput = logResult?.output,
               let logMessage = summarizeNotaryLog(logOutput),
               !logMessage.isEmpty {
                message += "\n\(logMessage)"
            } else {
                message += "\nSubmission ID: \(submissionID)"
            }
        }

        throw NotarizationError.invalidSubmission(message)
    }

    private func summarizeNotaryLog(_ output: String) -> String? {
        guard
            let data = output.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var lines: [String] = []
        if let status = json["status"] as? String, !status.isEmpty {
            lines.append("Notary status: \(status)")
        }
        if let issues = json["issues"] as? [[String: Any]], !issues.isEmpty {
            for issue in issues.prefix(6) {
                let path = (issue["path"] as? String) ?? "unknown path"
                let message = (issue["message"] as? String) ?? "Unknown notarization issue"
                lines.append("\(path): \(message)")
            }
        }

        if lines.isEmpty {
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return lines.joined(separator: "\n")
    }

    private func applyBetaIconIfNeeded(
        artifactPath: String,
        repository: RepositoryConfiguration,
        releaseChannel: ReleaseChannel,
        checkoutPath: String,
        onOutput: ((String) -> Void)?
    ) throws {
        guard releaseChannel == .beta else {
            return
        }
        guard
            let iconPath = repository.sparkle?.betaIconPath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !iconPath.isEmpty
        else {
            return
        }

        let sourcePath = iconPath.expandingTildeInPath
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourcePath) else {
            throw NSError(
                domain: "ShipHook",
                code: 830,
                userInfo: [NSLocalizedDescriptionKey: "Beta icon file does not exist at \(sourcePath)."]
            )
        }

        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard sourceURL.pathExtension.lowercased() == "icns" else {
            // Non-.icns beta icon overrides are handled before archive by replacing source icon files.
            return
        }

        let resourcesDirectory = URL(fileURLWithPath: artifactPath).appendingPathComponent("Contents/Resources", isDirectory: true)
        try fileManager.createDirectory(at: resourcesDirectory, withIntermediateDirectories: true, attributes: nil)
        let destinationURL = resourcesDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destinationURL)

        let infoPlistURL = URL(fileURLWithPath: artifactPath).appendingPathComponent("Contents/Info.plist")
        guard let infoPlist = NSMutableDictionary(contentsOf: infoPlistURL) else {
            throw NSError(
                domain: "ShipHook",
                code: 832,
                userInfo: [NSLocalizedDescriptionKey: "Could not load app Info.plist to apply beta icon at \(infoPlistURL.path)."]
            )
        }

        let iconBaseName = sourceURL.deletingPathExtension().lastPathComponent
        infoPlist["CFBundleIconFile"] = iconBaseName
        infoPlist["CFBundleIconName"] = iconBaseName
        guard infoPlist.write(to: infoPlistURL, atomically: true) else {
            throw NSError(
                domain: "ShipHook",
                code: 833,
                userInfo: [NSLocalizedDescriptionKey: "Could not update Info.plist with beta icon settings."]
            )
        }

        onOutput?("Applied beta icon \(sourceURL.lastPathComponent) to \(URL(fileURLWithPath: artifactPath).lastPathComponent).\n")
    }

    private func applyReleaseChannelMetadata(
        artifactPath: String,
        releaseChannel: ReleaseChannel,
        onOutput: ((String) -> Void)?
    ) throws {
        let infoPlistURL = URL(fileURLWithPath: artifactPath).appendingPathComponent("Contents/Info.plist")
        guard let infoPlist = NSMutableDictionary(contentsOf: infoPlistURL) else {
            throw NSError(
                domain: "ShipHook",
                code: 840,
                userInfo: [NSLocalizedDescriptionKey: "Could not load app Info.plist to apply release channel metadata at \(infoPlistURL.path)."]
            )
        }

        // Persist a single boolean marker for beta builds.
        if releaseChannel == .beta {
            infoPlist["ShipHookIsBetaBuild"] = true
        } else {
            infoPlist.removeObject(forKey: "ShipHookIsBetaBuild")
        }

        guard infoPlist.write(to: infoPlistURL, atomically: true) else {
            throw NSError(
                domain: "ShipHook",
                code: 841,
                userInfo: [NSLocalizedDescriptionKey: "Could not update Info.plist with release channel metadata."]
            )
        }

        onOutput?("Embedded release channel metadata in app Info.plist (\(releaseChannel.rawValue)).\n")
    }

    private func prepareBetaSourceIconOverrideIfNeeded(
        repository: RepositoryConfiguration,
        releaseChannel: ReleaseChannel,
        checkoutPath: String,
        onOutput: ((String) -> Void)?
    ) throws -> (() throws -> Void)? {
        guard releaseChannel == .beta else {
            return nil
        }
        guard repository.buildMode == .xcodeArchive, let xcode = repository.xcode else {
            return nil
        }
        guard
            let configuredPath = repository.sparkle?.betaIconPath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !configuredPath.isEmpty
        else {
            return nil
        }

        let sourcePath = configuredPath.expandingTildeInPath
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourcePath) else {
            throw NSError(
                domain: "ShipHook",
                code: 834,
                userInfo: [NSLocalizedDescriptionKey: "Configured beta icon file does not exist at \(sourcePath)."]
            )
        }

        let sourceURL = URL(fileURLWithPath: sourcePath)
        let sourceExtension = sourceURL.pathExtension.lowercased()
        guard sourceExtension == "icon" else {
            return nil
        }

        let destinationPath = try resolveSourceIconPath(
            repository: repository,
            xcode: xcode,
            checkoutPath: checkoutPath,
            expectedExtension: sourceExtension
        )
        let destinationURL = URL(fileURLWithPath: destinationPath)
        let backupURL = destinationURL.appendingPathExtension("shiphook-backup")
        let destinationExists = fileManager.fileExists(atPath: destinationURL.path)

        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        if destinationExists {
            try fileManager.copyItem(at: destinationURL, to: backupURL)
        }
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        onOutput?("Applied beta source icon override \(sourceURL.lastPathComponent) -> \(destinationURL.lastPathComponent) before archive.\n")

        return {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            if destinationExists, fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.moveItem(at: backupURL, to: destinationURL)
                onOutput?("Restored source icon \(destinationURL.lastPathComponent) after beta build.\n")
            } else if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }
        }
    }

    private func resolveSourceIconPath(
        repository: RepositoryConfiguration,
        xcode: XcodeBuildConfiguration,
        checkoutPath: String,
        expectedExtension: String
    ) throws -> String {
        let settings = try fetchBuildSettings(xcode: xcode, environment: repository.environment)
        let sourceRoot = (settings["SRCROOT"] ?? checkoutPath).expandingTildeInPath
        let appIconName = settings["ASSETCATALOG_COMPILER_APPICON_NAME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let appIconName, !appIconName.isEmpty,
           let namedMatch = findFirstMatchingFile(
               under: sourceRoot,
               fileName: "\(appIconName).\(expectedExtension)",
               excluding: repository.sparkle?.betaIconPath?.expandingTildeInPath
           ) {
            return namedMatch
        }

        if let preferredMatch = findPreferredFile(
            under: sourceRoot,
            withExtension: expectedExtension,
            preferredBaseName: appIconName,
            excluding: repository.sparkle?.betaIconPath?.expandingTildeInPath
        ) {
            return preferredMatch
        }

        throw NSError(
            domain: "ShipHook",
            code: 835,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate a source .\(expectedExtension) icon to override in \(sourceRoot)."]
        )
    }

    private func fetchBuildSettings(xcode: XcodeBuildConfiguration, environment: [String: String]) throws -> [String: String] {
        var arguments: [String] = []
        let commandDirectory: String
        if let workspacePath = xcode.sanitizedWorkspacePath?.expandingTildeInPath, !workspacePath.isEmpty {
            arguments += ["-workspace", workspacePath]
            commandDirectory = URL(fileURLWithPath: workspacePath).deletingLastPathComponent().path
        } else if let projectPath = xcode.projectPath?.expandingTildeInPath, !projectPath.isEmpty {
            arguments += ["-project", projectPath]
            commandDirectory = URL(fileURLWithPath: projectPath).deletingLastPathComponent().path
        } else {
            throw NSError(
                domain: "ShipHook",
                code: 836,
                userInfo: [NSLocalizedDescriptionKey: "Cannot inspect build settings without project or workspace path."]
            )
        }

        arguments += ["-scheme", xcode.scheme, "-configuration", xcode.configuration, "-showBuildSettings", "-json"]
        let output = try xcodeTools.run(.xcodebuild, arguments: arguments, currentDirectory: commandDirectory, environment: environment).output
        let data = try extractJSONData(from: output)
        let decoded = try JSONDecoder().decode([PipelineBuildSettingsResponse].self, from: data)
        return decoded.first?.buildSettings ?? [:]
    }

    private func extractJSONData(from output: String) throws -> Data {
        if let data = output.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }

        for marker in ["[", "{"] {
            for index in output.indices where output[index] == Character(marker) {
                let slice = output[index...]
                guard let data = String(slice).data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    continue
                }
                return data
            }
        }

        throw CocoaError(.coderReadCorrupt)
    }

    private func findFirstMatchingFile(under root: String, fileName: String, excluding excludedPath: String?) -> String? {
        guard let enumerator = FileManager.default.enumerator(atPath: root) else {
            return nil
        }

        let normalizedExcluded = excludedPath?.expandingTildeInPath
        for case let relativePath as String in enumerator {
            let absolutePath = "\(root)/\(relativePath)"
            if let normalizedExcluded, absolutePath == normalizedExcluded {
                continue
            }
            if URL(fileURLWithPath: absolutePath).lastPathComponent == fileName {
                return absolutePath
            }
        }
        return nil
    }

    private func findFirstFile(under root: String, withExtension pathExtension: String, excluding excludedPath: String?) -> String? {
        guard let enumerator = FileManager.default.enumerator(atPath: root) else {
            return nil
        }

        let normalizedExcluded = excludedPath?.expandingTildeInPath
        for case let relativePath as String in enumerator {
            let absolutePath = "\(root)/\(relativePath)"
            if let normalizedExcluded, absolutePath == normalizedExcluded {
                continue
            }
            if URL(fileURLWithPath: absolutePath).pathExtension.lowercased() == pathExtension {
                return absolutePath
            }
        }
        return nil
    }

    private func findPreferredFile(
        under root: String,
        withExtension pathExtension: String,
        preferredBaseName: String?,
        excluding excludedPath: String?
    ) -> String? {
        guard let enumerator = FileManager.default.enumerator(atPath: root) else {
            return nil
        }

        let normalizedExcluded = excludedPath?.expandingTildeInPath
        var candidates: [String] = []
        for case let relativePath as String in enumerator {
            let absolutePath = "\(root)/\(relativePath)"
            if let normalizedExcluded, absolutePath == normalizedExcluded {
                continue
            }
            if URL(fileURLWithPath: absolutePath).pathExtension.lowercased() == pathExtension.lowercased() {
                candidates.append(absolutePath)
            }
        }

        guard !candidates.isEmpty else {
            return nil
        }

        let preferred = preferredBaseName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func score(_ path: String) -> Int {
            let lowerPath = path.lowercased()
            let baseName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased()
            var value = 0

            if let preferred, !preferred.isEmpty {
                if baseName == preferred {
                    value += 120
                } else if baseName.contains(preferred) {
                    value += 70
                }
            }

            if baseName.contains("appicon") {
                value += 50
            }
            if lowerPath.contains(".xcassets/") {
                value += 35
            }
            if lowerPath.contains("/assets") {
                value += 10
            }
            return value
        }

        return candidates.sorted { lhs, rhs in
            let lhsScore = score(lhs)
            let rhsScore = score(rhs)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.count < rhs.count
        }.first
    }

    private func resolvedReleaseChannel(requestedChannel: ReleaseChannel, version: AppVersion) -> ReleaseChannel {
        if requestedChannel == .beta {
            return .beta
        }

        if hasBetaVersionMarker(version.marketingVersion) || hasBetaVersionMarker(version.buildVersion) {
            return .beta
        }

        return .stable
    }

    private func hasBetaVersionMarker(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return false
        }

        if trimmed.contains("beta") || trimmed.contains("pre") || trimmed.contains("rc") {
            return true
        }

        return trimmed.hasPrefix("b")
    }

    private func requestedReleaseChannel(snapshotMessage: String, releaseNotesMessage: String) -> ReleaseChannel {
        if releaseChannel(for: snapshotMessage) == .beta || releaseChannel(for: releaseNotesMessage) == .beta {
            return .beta
        }
        return .stable
    }

    private func shouldReconcileMissingRelease(
        repository: RepositoryConfiguration,
        version: String,
        releaseChannel: ReleaseChannel,
        workingDirectory: String
    ) throws -> Bool {
        switch try githubReleaseLookup(
            repository: repository,
            version: version,
            releaseChannel: releaseChannel,
            workingDirectory: workingDirectory
        ) {
        case .exists:
            return false
        case .missing:
            return true
        case .unknown:
            return false
        }
    }

    private func findExistingArtifactForReconcile(
        repository: RepositoryConfiguration,
        checkoutPath: String,
        workingDirectory: String,
        version: String,
        releaseChannel: ReleaseChannel
    ) -> String? {
        let appName = inferredAppName(for: repository)
        let suffix = releaseChannel == .beta ? "-beta" : ""
        let expectedZip = "\(appName)-\(version)\(suffix).zip"

        let fm = FileManager.default
        let candidateDirectories = [
            "\(checkoutPath)/\(repository.artifactDirectory)",
            "\(workingDirectory)/\(repository.artifactDirectory)",
        ]
        for directory in candidateDirectories {
            let path = "\(directory.expandingTildeInPath)/\(expectedZip)"
            if fm.fileExists(atPath: path) {
                return path
            }
        }

        if let artifactPath = repository.xcode?.artifactPath.expandingTildeInPath,
           fm.fileExists(atPath: artifactPath) {
            return artifactPath
        }
        if let artifactPath = repository.shell?.artifactPath.expandingTildeInPath,
           fm.fileExists(atPath: artifactPath) {
            return artifactPath
        }
        return nil
    }

    private func inferredAppName(for repository: RepositoryConfiguration) -> String {
        if let appName = repository.xcode?.appName.trimmingCharacters(in: .whitespacesAndNewlines),
           !appName.isEmpty {
            return appName
        }
        let trimmedName = repository.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        return repository.repo
    }

    private func githubReleaseExists(
        repository: RepositoryConfiguration,
        version: String,
        releaseChannel: ReleaseChannel,
        workingDirectory: String
    ) throws -> Bool {
        switch try githubReleaseLookup(
            repository: repository,
            version: version,
            releaseChannel: releaseChannel,
            workingDirectory: workingDirectory
        ) {
        case .exists:
            return true
        case .missing, .unknown:
            return false
        }
    }

    private func githubReleaseLookup(
        repository: RepositoryConfiguration,
        version: String,
        releaseChannel: ReleaseChannel,
        workingDirectory: String
    ) throws -> GitHubReleaseLookup {
        guard commandExists("gh", currentDirectory: workingDirectory) else {
            return .unknown
        }
        guard (try? processRunner.run("gh", arguments: ["auth", "status"], currentDirectory: workingDirectory)) != nil else {
            return .unknown
        }

        let tag = repository.releaseTag(version: version, channel: releaseChannel)
        do {
            _ = try processRunner.run(
                "gh",
                arguments: ["release", "view", tag, "--repo", "\(repository.owner)/\(repository.repo)", "--json", "id"],
                currentDirectory: workingDirectory,
            )
            return .exists
        } catch let CommandError.nonZeroExit(result) {
            let output = result.output.lowercased()
            if output.contains("not found") || output.contains("http 404") {
                return .missing
            }
            return .unknown
        } catch {
            return .unknown
        }
    }

    private func commandExists(_ command: String, currentDirectory: String) -> Bool {
        do {
            _ = try processRunner.run("/usr/bin/which", arguments: [command], currentDirectory: currentDirectory)
            return true
        } catch {
            return false
        }
    }

    private func signingOverrideArguments(for repository: RepositoryConfiguration) -> [String] {
        guard let signing = repository.signing else {
            return []
        }

        var parts: [String] = []
        parts.append("CODE_SIGN_STYLE=\(signing.codeSignStyle.rawValue.capitalized)")
        if let team = signing.developmentTeam, !team.isEmpty {
            parts.append("DEVELOPMENT_TEAM=\(team)")
        }
        if signing.codeSignStyle == .manual,
           let identity = signing.codeSignIdentity,
           !identity.isEmpty {
            parts.append("CODE_SIGN_IDENTITY=\(identity)")
        }
        return parts
    }

    private func makeVersion(for repository: RepositoryConfiguration, snapshot: GitHubBranchSnapshot) -> String {
        let shortSHA = String(snapshot.sha.prefix(7))
        let date = snapshot.committedAt ?? Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        switch repository.versionStrategy {
        case .shortSHA:
            return shortSHA
        case .shortSHATimestamp:
            formatter.dateFormat = "yyyyMMddHHmm"
            return "\(formatter.string(from: date))-\(shortSHA)"
        case .dateAndShortSHA:
            formatter.dateFormat = "yyyy-MM-dd"
            return "\(formatter.string(from: date))-\(shortSHA)"
        }
    }
}

private struct PipelineBuildSettingsResponse: Decodable {
    var buildSettings: [String: String]
}

private extension String {
    var expandingTildeInPath: String {
        (self as NSString).expandingTildeInPath
    }

    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private func releaseChannel(for snapshot: GitHubBranchSnapshot) -> ReleaseChannel {
    releaseChannel(for: snapshot.message)
}

private func releaseChannel(for message: String) -> ReleaseChannel {
    let lowercasedMessage = message.lowercased()
    let betaMarkers = ["[beta]", "[shiphook beta]", "[pre-release]", "[prerelease]"]
    return betaMarkers.contains(where: { lowercasedMessage.contains($0) }) ? .beta : .stable
}
