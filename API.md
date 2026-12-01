# ShipHook Agent API

ShipHook exposes an authenticated JSON API from the same agent that hosts the web UI.

Open `/api` in the web UI for interactive documentation, token generation, and “try it” requests.

## Authentication

Browser sessions use the same secure cookie as the main web UI.

Automation should use bearer tokens:

```sh
curl -H 'Authorization: Bearer shiphook_xxx' https://shiphook.example.com/api/v1/status
```

Create tokens from `/api` or from Account & Security in the web UI. Tokens are stored hashed and are only shown once. Existing tokens and name-only token creation remain legacy full-access for compatibility; new callers should pass explicit scopes.

## Endpoints

### `GET /api/v1/repositories`

Returns all configured repositories, their configuration, runtime state, recent builds, and recent releases.

### `GET /api/v1/repository?id=REPOSITORY_ID`

Returns one repository snapshot.

### `GET /api/v1/status?id=REPOSITORY_ID`

Returns one repository runtime status. Omit `id` to return the full dashboard snapshot.

### `GET /api/v1/log?id=REPOSITORY_ID&tail=200`

Returns the latest log tail as JSON. `tail` is clamped to `1...2000`.

Use `/api/log?repo=REPOSITORY_ID` from an authenticated browser session to download the full `.log` file.

### `POST /api/v1/check`

Triggers ShipHook to check for work. If a repository has a buildable update, this can start a build.

```json
{ "repositoryID": "repo-abc" }
```

Omit `repositoryID` to check all repositories.

### `POST /api/v1/build`

Alias for `check`, intended for callers that think in “trigger a build” terms.

### `POST /api/v1/pull`

Pulls the configured branch locally without publishing.

```json
{ "repositoryID": "repo-abc" }
```

### `POST /api/v1/reclone`

Deletes and reclones the configured local checkout. Requires `repositoryID`.

```json
{ "repositoryID": "repo-abc" }
```

### `POST /api/v1/restart`

Requests a soft restart of the ShipHook agent.

### `POST /api/v1/hard-restart`

Schedules a recovery restart that bypasses the main app state. Use this only when the main agent is wedged and ordinary status/command endpoints do not respond.

### `GET /api/v1/files/list?repositoryID=REPOSITORY_ID&path=Sources`

Lists visible files inside the configured checkout. Results are limited to 200 entries.

### `GET /api/v1/files/read?repositoryID=REPOSITORY_ID&path=README.md`

Reads a UTF-8 text file from the configured checkout.

Security limits:

- Paths must stay inside the repository checkout.
- Absolute paths and `..` are rejected.
- `.git` and `.shiphook` are blocked.
- Hidden files are skipped in directory listings.
- File reads are limited to 256 KB.
- Binary/non-UTF-8 files are rejected.

## Token Management

Token management endpoints require an authenticated browser session or an existing bearer token for the same admin.

### `POST /api/auth/tokens`

```json
{
  "name": "ci-runner",
  "scopes": ["status", "build"],
  "expiresInDays": 90
}
```

Returns the plaintext token once.

Scopes:

- `status`: repository list, repository detail, and runtime status.
- `files`: log and safe file-read/list APIs.
- `build`: check/build triggers.
- `pull`: pull and reclone triggers.
- `admin`: restart and dashboard administration commands.
- `tokens`: token management and account security state.

### `POST /api/auth/tokens/revoke`

```json
{ "id": "token-id" }
```

Revokes one of the current administrator’s API tokens.

## Audit Log

API token creation, token revocation, build/check/pull/reclone actions, hard restart requests, and other web UI actions are recorded in the web UI audit log.

## Developer jobs

The developer API uses project-bound bearer tokens. ShipHook Developer obtains and stores a token automatically after browser sign-in. To make a manual token, use **Account & Security → ShipHook Developer** or call `POST /api/auth/tokens` as an administrator with a `repositoryID` and `scopes: ["developer-test"]`. Add `developer-publish` for beta and stable publication and `developer-archive` for archive uploads. Use HTTPS for public servers. Developer also accepts HTTP on loopback and private networks.

For a local agent on a development Mac, use the [ShipHook Developer CLI and MCP guide](https://shiphook.maxhewett.com/wiki/agents/) with an opted-in project connection.

The app probes guided setup at `GET /api/v1/developer/setup` and starts setup at `POST /api/v1/developer/setup/start` with an `owner`, `repository`, `branch`, and `scheme`. A dashboard administrator approves the request in the browser. The existing developer sign-in poll returns a project token when cloning, inspection, and registration finish. The project response advertises `supportsPreviewBuilds` when the server supports the `preview` job action. Preview jobs use the `developer-test` scope and return a private, ad hoc signed ZIP.

`POST /api/v1/developer/run` takes a run UUID, a server-enabled `branch`, a pushed `baseCommit`, and a base64-encoded Git `patch` up to 12 MiB before encoding. `POST /api/v1/developer/run/stop?id=<UUID>` stops a queued or running job. Both require `developer-worktree` with `developer-test`. Working-copy jobs, logs, and downloads are visible to the submitting connection. A reverse proxy must accept the encoded request body, up to approximately 17 MiB.

To sign in from the companion, call `POST /api/v1/developer/sign-in/start` to get a request ID, a secret, and a verification code. The optional `project` query parameter preselects a project for browser approval. Open `/developer/connect?id=REQUEST_ID` in the user's browser to sign in and approve a project. Keep the secret in the client. Send the returned `id` and `secret` as JSON to `POST /api/v1/developer/sign-in/poll`. The response includes a `token` once approved. The sign-in request expires after ten minutes and the resulting credential expires after 90 days. Call `POST /api/v1/developer/sign-in/cancel` with the same JSON to cancel a pending request.

| Method | Path | Result |
| --- | --- | --- |
| GET | `/api/v1/developer/project` | Project identity, allowed branches, and token capabilities |
| GET | `/api/v1/developer/status` | Release mode, current check or build phase, timestamps, and announced appcast commits |
| GET | `/api/v1/developer/release-source` | Current GitHub release branch, full source SHA, and commit subject. Requires `developer-publish`. |
| GET | `/api/v1/developer/releases` | Latest 50 completed releases for the connected project |
| GET | `/api/v1/developer/build-log` | Latest release-pipeline log tail and status. Requires `developer-publish`. |
| POST | `/api/v1/developer/check` | Check the configured GitHub branch without building or publishing. Poll `status` for the result. |
| GET | `/api/v1/developer/jobs` | Recent jobs for this project, including state and download availability |
| POST | `/api/v1/developer/jobs` | Queue a private preview or test, beta release, or stable release |
| GET | `/api/v1/developer/log?id=JOB_ID` | UTF-8 tail of the job's console log |
| GET | `/api/v1/developer/download?id=JOB_ID` | ZIP of the signed and notarized app from a completed private test |

Send `repositoryID`, `branch`, the full Git commit SHA as `commit`, and `action` of `preview`, `test`, `beta`, or `stable`. Private build commits must be reachable from an allowed branch. Releases require the most recent source commit on the configured release branch. ShipHook walks past its generated appcast commits when resolving the source commit. The same request returns its existing job while queued or running. Terminal job states are `completed`, `skipped`, `failed`, and `cancelled`.

Check `supportsReleaseSource` in the project response to discover the release-source endpoint. Use the returned branch and SHA to open a release review from any local branch. ShipHook verifies the approved source again when the job starts.

ShipHook Developer’s executable accepts `--help` and `--cli --help`. In Developer, open **Server Status → Agent Access → Agent Commands** to copy the command with the installed path. Use `--cli projects` to find the saved project ID, `--cli publish PROJECT_ID stable` to prepare a release request from GitHub, and `--cli jobs PROJECT_ID` to find its build after approval. Use `--cli watch PROJECT_ID JOB_ID` for live JSON updates and `--cli log PROJECT_ID JOB_ID` for the job log. Call `job`, `wait`, and `log` in MCP for the same job information.

The corresponding app actions are **Build Preview** (`preview`), **Build for Testing** (`test`), **Publish Beta** (`beta`), and **Publish Stable** (`stable`). A direct API request using a publish-scoped token can publish immediately. Local CLI and MCP release requests go through approval in the Mac app before it sends this request. **Run Working Copy** uses its own endpoint and requires ShipHook 2.0 or later on the build Mac.

The optional `feedUpdates` field in developer status contains the latest announced appcast commit for each publishing branch of the GitHub repository. Treat each entry as a hint and verify it against Git before updating a checkout.

The project response can include `xcodeProject` with the repository and checkout-relative Xcode container path, and `xcodeSiblings` with the IDs, names, schemes, and release branches of other apps in that project. Each app requires its own approved connection to request builds or publish releases.

Archive upload requires an enabled bundle identifier and archive permission. Start with `POST /api/v1/developer/archive` and a JSON object containing the `.xcarchive` filename as `name` and the archive byte `size`. The response is an upload UUID. Send uncompressed tar bytes in chunks of up to 2 MiB to `POST /api/v1/developer/archive/chunk?id=UPLOAD_ID&offset=BYTE_OFFSET`. The response is the next byte offset. At the declared size, call `POST /api/v1/developer/archive/finish?id=UPLOAD_ID` to queue a private export. To discard an unfinished upload, call `POST /api/v1/developer/archive/cancel?id=UPLOAD_ID`. Package the contents of the archive starting with its root directory, as the companion does with `tar --format pax --no-mac-metadata -cf output.tar -C MyApp.xcarchive .`.
