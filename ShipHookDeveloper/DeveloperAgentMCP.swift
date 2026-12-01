import CoreFoundation
import Foundation

enum DeveloperAgentMCP {
    private struct Argument {
        let name: String
        let description: String
        let kind: Kind

        enum Kind {
            case text, optionalText
            case choice([String], defaultValue: String? = nil)
            case integer(ClosedRange<Int>)
            case files
        }

        init(_ name: String, _ description: String, _ kind: Kind = .text) {
            self.name = name
            self.description = description
            self.kind = kind
        }

        var defaultValue: String? {
            if case let .choice(_, value) = kind { return value }
            return nil
        }

        var required: Bool {
            switch kind {
            case .integer, .optionalText: return false
            default: break
            }
            return defaultValue == nil
        }

        var schema: [String: Any] {
            var result: [String: Any] = ["description": description]
            switch kind {
            case .text, .optionalText:
                result["type"] = "string"
            case let .choice(options, value):
                result["type"] = "string"
                result["enum"] = options
                if let value { result["default"] = value }
            case let .integer(range):
                result["type"] = "integer"
                result["minimum"] = range.lowerBound
                result["maximum"] = range.upperBound
            case .files:
                result["type"] = "array"
                result["items"] = ["type": "string"]
                result["minItems"] = 1
            }
            return result
        }

        func positionalValues(_ value: Any?) throws -> [String] {
            guard let value else {
                if let defaultValue { return [defaultValue] }
                if !required { return [] }
                throw invalidParameter
            }
            switch kind {
            case .text, .optionalText:
                if let text = value as? String { return [text] }
            case let .choice(options, _):
                if let text = value as? String, options.contains(text) { return [text] }
            case let .integer(range):
                if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let integer = value as? Int, range.contains(integer) { return [String(integer)] }
            case .files:
                if let paths = value as? [String], !paths.isEmpty { return paths }
            }
            throw invalidParameter
        }

        private var invalidParameter: DeveloperJobError { DeveloperJobError("Invalid or missing argument: \(name).") }
    }

    private struct Tool {
        let command: String
        let description: String
        let arguments: [Argument]
        let readOnly: Bool

        init(_ command: String, _ description: String, _ arguments: [Argument] = [], readOnly: Bool = true) {
            self.command = command
            self.description = description
            self.arguments = command == "projects" ? [] : [DeveloperAgentMCP.project] + arguments
            self.readOnly = readOnly
        }

        var name: String { command.replacingOccurrences(of: "-", with: "_") }

        var definition: [String: Any] {
            let properties = Dictionary(uniqueKeysWithValues: arguments.map { ($0.name, $0.schema) })
            return [
                "name": name,
                "description": description,
                "inputSchema": [
                    "type": "object",
                    "properties": properties,
                    "required": arguments.filter(\.required).map(\.name),
                    "additionalProperties": false
                ],
                "annotations": ["readOnlyHint": readOnly]
            ]
        }

        func execute(_ values: [String: Any]) async throws -> String {
            guard Set(values.keys).isSubset(of: Set(arguments.map(\.name))) else {
                throw DeveloperJobError("Unexpected tool argument.")
            }
            let positional = try arguments.flatMap { try $0.positionalValues(values[$0.name]) }
            let result = try await DeveloperAgentCLI.execute([command] + positional)
            return String(decoding: result, as: UTF8.self)
        }
    }

    private static let project = Argument("project_id", "Saved project UUID returned by projects.")
    private static let modernVersion = "2026-07-28"
    private static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static var serverInfo: [String: String] {
        ["name": "shiphook-developer", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"]
    }
    private static let job = Argument("job_id", "Build job UUID.")
    private static let branch = Argument("branch", "Source or currently checked-out branch, as required by the action.")
    private static let head = Argument("expected_head", "Full checkout commit from git_status.")
    private static let sha = Argument("commit", "Full 40-character SHA of a pushed source commit.")
    private static let path = Argument("path", "Repository-relative file path.")
    private static let files = Argument("paths", "Repository-relative file paths.", .files)
    private static let tools: [Tool] = [
        Tool("projects", "List ShipHook projects that opted into local agent access."),
        Tool("status", "Read connection permissions, configured branches, server activity, and recent build status."),
        Tool("releases", "List completed releases for the project, including releases started on the build Mac."),
        Tool("release-changes", "Read the Git comparison between the last release tag and the linked checkout's HEAD."),
        Tool("build-log", "Read the latest release-pipeline status and log tail, with a publish-scoped connection."),
        Tool("jobs", "List Developer build jobs visible to this connection."),
        Tool("job", "Read a single build job and its terminal or in-progress state.", [job]),
        Tool("wait", "Wait for a job to finish. Supply a short timeout to keep the tool call responsive.",
             [job, Argument("timeout_seconds", "Maximum wait in seconds.", .integer(1...3600))]),
        Tool("log", "Read a build job's log tail and diagnostics.", [job]),
        Tool("release-source", "Read the current source commit for the configured GitHub release branch."),
        Tool("check", "Ask the build Mac to check GitHub without building or publishing.", readOnly: false),
        Tool("build", "Start a private preview (ad hoc) or test (signed and notarized) build.", [
            Argument("action", "Private build mode.", .choice(["preview", "test"])), branch, sha
        ], readOnly: false),
        Tool("download", "Save a completed private build to a new ZIP path.", [job, Argument("output", "New local ZIP file path.")], readOnly: false),
        Tool("publish", "Prepare a release request for human approval in the Mac app. Does not submit a build or publish.", [
            Argument("action", "Release channel.", .choice(["beta", "stable"])),
            Argument("branch", "Optional release branch. Supply commit as well to pin it.", .optionalText),
            Argument("commit", "Optional full release SHA. Omit both branch and commit to use the current GitHub release source.", .optionalText)
        ], readOnly: false),
        Tool("publish-requests", "List this project's pending release requests."),
        Tool("run", "Upload uncommitted source to the build Mac for a private build.", [branch, head], readOnly: false),
        Tool("stop", "Cancel a queued or running working-copy job.", [job], readOnly: false),
        Tool("import-archive", "Upload a local Xcode archive for a private test build.", [
            Argument("archive", "Local .xcarchive path.")
        ], readOnly: false),
        Tool("git-status", "Read the linked checkout, unpushed state, changes, conflicts and index fingerprint."),
        Tool("git-log", "Read Git history or commits waiting to push.", [
            Argument("scope", "Commit history selection.", .choice(["history", "outgoing"], defaultValue: "history")),
            Argument("limit", "Maximum commits to return.", .integer(1...500))
        ]),
        Tool("git-diff", "Read a staged or unstaged file diff.", [
            Argument("scope", "Diff selection.", .choice(["staged", "unstaged"])), path
        ]),
        Tool("git-fetch", "Fetch refs from the checkout's existing Git origin.", readOnly: false),
        Tool("git-pull", "Pull the current branch with fast-forward as the default.", [
            branch, head, Argument("strategy", "Integration strategy chosen by the operator.", .choice(["ff-only", "merge", "rebase"], defaultValue: "ff-only"))
        ], readOnly: false),
        Tool("git-stage", "Stage the selected paths.", [branch, head, files], readOnly: false),
        Tool("git-unstage", "Unstage the selected paths.", [branch, head, files], readOnly: false),
        Tool("git-commit", "Commit the reviewed index if its fingerprint and checkout still match.", [
            branch, head, Argument("index_fingerprint", "Fingerprint returned by git_status."), Argument("message", "Commit message.")
        ], readOnly: false),
        Tool("git-branch", "Create and switch to a branch.", [branch, head, Argument("new_branch", "Name for the new local branch.")], readOnly: false),
        Tool("git-switch", "Switch to an existing local branch.", [branch, head, Argument("target_branch", "Existing local branch.")], readOnly: false),
        Tool("git-resolve", "Stage one side of a conflicted file.", [
            head, path, Argument("side", "Conflict side selected by the operator.", .choice(["ours", "theirs"]))
        ], readOnly: false),
        Tool("git-finish", "Continue or abort the current Git operation.", [
            head, Argument("operation", "Current operation.", .choice(["merge", "rebase", "cherry-pick", "revert"])),
            Argument("action", "Whether to continue or abort.", .choice(["continue", "abort"]))
        ], readOnly: false),
        Tool("git-push-review", "Fetch and review the exact push, version warnings, and monitored targets.", readOnly: false),
        Tool("git-push", "Push a reviewed commit after operator confirmation. A monitored branch can publish a release.", [
            Argument("confirmation", "Confirmation value returned by git_push_review.")
        ], readOnly: false)
    ]

    static func run() async {
        while let line = readLine() {
            let value: Any
            do {
                value = try JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed])
            } catch {
                respond(id: NSNull(), error: (-32700, "Parse error"))
                continue
            }
            guard let request = value as? [String: Any], request["jsonrpc"] as? String == "2.0",
                  let method = request["method"] as? String else {
                respond(id: NSNull(), error: (-32600, "Invalid Request"))
                continue
            }
            guard let id = request["id"] else { continue }
            if !(id is String) {
                guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), id is Int else {
                    respond(id: NSNull(), error: (-32600, "Invalid request ID"))
                    continue
                }
            }
            await handle(method, id: id, params: request["params"] as? [String: Any])
        }
    }

    private static func handle(_ method: String, id: Any, params: [String: Any]?) async {
        let metadata = params?["_meta"] as? [String: Any]
        let version = metadata?["io.modelcontextprotocol/protocolVersion"] as? String
        let isModern = version == modernVersion
        if let version, !isModern {
            send(["jsonrpc": "2.0", "id": id, "error": [
                "code": -32022, "message": "Unsupported protocol version",
                "data": ["supported": [modernVersion] + legacyVersions, "requested": version]
            ]])
            return
        }
        switch method {
        case "server/discover":
            respond(id: id, result: [
                "resultType": "complete", "supportedVersions": [modernVersion],
                "capabilities": ["tools": [:]], "_meta": ["io.modelcontextprotocol/serverInfo": serverInfo]
            ])
        case "initialize":
            guard let requested = params?["protocolVersion"] as? String else {
                respond(id: id, error: (-32602, "A protocol version is required."))
                return
            }
            respond(id: id, result: [
                "protocolVersion": legacyVersions.contains(requested) ? requested : legacyVersions[0],
                "serverInfo": serverInfo,
                "capabilities": ["tools": ["listChanged": false]]
            ])
        case "tools/list":
            var result: [String: Any] = ["tools": tools.map(\.definition)]
            if isModern { result["resultType"] = "complete" }
            respond(id: id, result: result)
        case "tools/call":
            guard let params, let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }),
                  params["arguments"] == nil || params["arguments"] is [String: Any] else {
                respond(id: id, error: (-32602, "Unknown tool or invalid tool arguments."))
                return
            }
            do {
                let text = try await tool.execute(params["arguments"] as? [String: Any] ?? [:])
                respond(id: id, result: toolResult(text, isError: false, isModern: isModern))
            } catch {
                respond(id: id, result: toolResult(error.localizedDescription, isError: true, isModern: isModern))
            }
        case "ping":
            respond(id: id, result: isModern ? ["resultType": "complete"] : [:])
        default:
            respond(id: id, error: (-32601, "Method not found"))
        }
    }

    private static func toolResult(_ text: String, isError: Bool, isModern: Bool) -> [String: Any] {
        var result: [String: Any] = ["content": [["type": "text", "text": text]], "isError": isError]
        if isModern { result["resultType"] = "complete" }
        return result
    }

    private static func respond(id: Any, result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func respond(id: Any, error: (code: Int, message: String)) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    }

    private static func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}
