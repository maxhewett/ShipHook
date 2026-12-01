<img width="150" height="auto" alt="ShipHook" src="https://github.com/user-attachments/assets/fa580c86-0523-4f2c-a59c-383469e47f00" />

# ShipHook

ShipHook is a macOS app used to automate signing & deployment of other macOS apps. ShipHook monitors GitHub repositories and then builds, signs & notarises apps. Once notarised, ShipHook utilises the Sparkle framework to push app updates via appcast.xml hosted on GitHub pages. The main use case for ShipHook is to replace the manual step of signing & building apps when multiple collaborators are working on a macOS app. This allows everyone to test, build, and collaborate via git, but only automate the last step when a build is ready for deployment.

## Screenshots
### App
<img width="1232" height="884" alt="shpreview" src="https://github.com/user-attachments/assets/2c64a5ea-e7a7-4335-be06-0981b829daf6" />

### webUI
<img width="1575" height="1067" alt="login webui" src="https://github.com/user-attachments/assets/f6e5ff7e-2847-4327-9793-e81fe54751c7" />
<img width="1575" height="1067" alt="main webui" src="https://github.com/user-attachments/assets/a072b6c4-3003-4cb3-8aaf-8a3dc709ed6b" />
<img width="1575" height="1067" alt="settings webui" src="https://github.com/user-attachments/assets/e3d93365-fe44-4f0e-9b2a-56ef23b92648" />


## Project Layout

- [Website and wiki](website/README.md): public site, media regeneration, and Docker deployment
- [`ShipHook.xcodeproj`](/Users/max/Developer/ShipHook/ShipHook.xcodeproj): app target and Xcode package configuration
- [`ShipHook/Sources`](/Users/max/Developer/ShipHook/ShipHook/Sources): SwiftUI app, polling, orchestration, Sparkle updater, and shell execution
- [`ShipHook/Resources/SampleConfig.json`](/Users/max/Developer/ShipHook/ShipHook/Resources/SampleConfig.json): starter config copied to Application Support on first launch
- [`publish_sparkle_release.sh`](/Users/max/Developer/ShipHook/publish_sparkle_release.sh): reusable Sparkle/appcast publishing script
- [`DEVELOPER_ID_SETUP.md`](/Users/max/Developer/ShipHook/DEVELOPER_ID_SETUP.md): how to create and install a `Developer ID Application` certificate
- [`SHIPHOOK_APP_INTEGRATION.md`](/Users/max/Developer/ShipHook/SHIPHOOK_APP_INTEGRATION.md): how target apps should integrate with ShipHook, Sparkle What's New, and delta updates

## ShipHook Developer

Build the **ShipHook Developer** scheme to run the companion app. It runs on macOS 26 or later and connects to the dashboard on your ShipHook build Mac. Select a commit in **History** to read its metadata, review individual changes, or browse its file tree. In **Working Copy**, filter the staged and unstaged trees, stage files or individual hunks, and write or amend a commit. Fetch, pull, push, and stash are available in the repository toolbar. Branch, tag, stash, and commit actions are available from their menus. Pull request checks and the lookup of GitHub commit authors use your GitHub CLI session.

The Git status bar shows operations in progress and commits waiting to push. Open the waiting commits badge to inspect them and edit the latest unpublished commit’s message. If your branch has diverged from origin, use the Pull menu to merge or rebase. Resolve conflicts in **Working Copy** by choosing a side or editing the file and staging your resolution, then use **Continue** or **Abort** in the operation banner.

Before pushing a managed release branch, Developer checks the version and build number in the commits being pushed and shows which apps the build Mac is monitoring on that branch. If the release versions are unchanged, you can return to the working copy or confirm the push anyway. **ShipHook Developer → Settings → Push** controls version checks, warnings about monitored branches, and whether Developer automatically replays outgoing commits over incoming ShipHook appcast updates. Other incoming changes use the normal pull and conflict controls.

1. On the build Mac, enable the Web Dashboard and create a web account under **Settings → Automation → Web Accounts**. Set the server’s GitHub credentials if it needs access to a private repository.
2. In Developer, choose **Add Server**. Use `http://localhost:8787` on the build Mac or the server’s HTTPS URL. For private-network HTTP, enter the build Mac’s private IPv4 address under **Settings → Automation → Web Dashboard**, click **Apply**, save, and use the displayed URL.
3. Choose your local GitHub checkout, confirm the scheme and branch, and click **Add Project**. Sign in to ShipHook in the browser and approve the project. ShipHook clones the pushed branch on the build Mac, detects the bundle ID, and configures signing from the available identities and profiles. Choose a signing identity or profile in the browser when the server has several.
4. Commit and push through Xcode, ShipHook Developer’s repository toolbar, or your regular Git client. Choose **Build Preview** from the build menu to archive a pushed commit and download a private, ad hoc signed ZIP without Apple distribution credentials.
5. When you’re ready to distribute, configure a Developer ID Application identity and notarization profile on the build Mac. Choose **Build for Testing** for a private notarized ZIP, or **Publish Beta** or **Publish Stable** to create a GitHub Release. Publishing needs GitHub access on the build Mac. Enable Sparkle feeds during approval for apps already set up to use Sparkle.

Use the project switcher at the top of the sidebar (⇧⌘O) to search saved projects, add a project, or connect one that already exists on the build Mac. The app remembers the server and checkout for each project and keeps project credentials in Keychain.

### Run a working copy

Choose **Run Working Copy** from the build menu or press **⌘R** to build, sign, notarize, and launch the current working copy. The same menu offers **Check Server** to inspect the configured GitHub branch without starting a build and private builds from a pushed commit. The toolbar shows the current build or server status. If the server prompts for approval, select **Allow running uncommitted source on the build Mac** for the project. This grants the connection permission to run the project’s modified build scripts on the build Mac.

Run includes staged, unstaged, and non-ignored untracked files. It uses a pushed ancestor on a branch enabled on the build Mac and sends up to 12 MiB of changes. The local index and refs stay intact. The server applies the snapshot in an isolated checkout and returns a private ZIP. **Stop** cancels the build or quits the downloaded app, and the toolbar status opens the run log. Run requires a Developer ID identity and notarization profile. Use **Build Preview** for ad hoc testing from a pushed commit.

### Xcode Archive handoff

Install and open **ShipHook Developer** on the development Mac. Link the checkout, then click **Enable Xcode Handoff** under **Xcode Archives**. ShipHook adds an Archive post-action to the selected scheme or creates a personal **ShipHook Archive** scheme for an automatically generated app scheme. Select the scheme shown in ShipHook and choose **Product → Archive** in Xcode. ShipHook Developer opens with the archive and source commit. Use **Choose Archive** to import an existing `.xcarchive` file.

To enable uploaded archives, set **Bundle Identifier for Archive Imports** in repository setup, configure the Developer ID team and notarization profile, then grant the developer token archive permission. ShipHook exports the archive with Developer ID, verifies the app's bundle identifier and signing team, notarizes it, and returns a private ZIP. Archive imports accept up to 512 MiB. Allow at least 2 MiB per request if the server uses a reverse proxy.

Developer build logs and ZIPs are retained using the server's generated data retention count. Give developer tokens only to people you trust with the signed builds and logs for that project. Additional test branches can execute the project's build scripts on the build Mac.

### Use ShipHook Developer from an agent

Connect the project in the app and turn on **Allow local agent access** under **Server Status**. Use **Copy Agent Status Command** for the installed executable path and project ID.

```sh
developer="/Applications/ShipHook Developer.app/Contents/MacOS/ShipHook Developer"
"$developer" --cli projects
"$developer" --cli status PROJECT_ID
"$developer" --cli git-status PROJECT_ID
"$developer" --cli build PROJECT_ID preview main FULL_COMMIT_SHA
"$developer" --cli jobs PROJECT_ID
"$developer" --cli log PROJECT_ID JOB_ID
"$developer" --cli download PROJECT_ID JOB_ID ./preview.zip
```

The CLI runs under your macOS account and uses the opted-in project’s saved connection. It emits JSON and keeps the credential in Keychain. Git writes, working-copy and archive uploads, and publishing have separate project permissions. See the [wiki instructions for AI agents](website/guide/agents.html) for push reviews, build queries and Git recovery commands.

## Web Dashboard Accounts

In the ShipHook Mac app, open **Settings → Automation → Web Accounts** and create an invite for the first or any additional administrator. Open or copy the link so the recipient can set their password. For an invite to another Mac, use the dashboard URL the recipient can reach. If an older client or a script needs a manual developer token, create one under **Account & Security → ShipHook Developer** in the web dashboard.

## Multiple Apps in One Repository

In **Add Repository or App**, choose the checkout, then select one shared Xcode Archive scheme per app. For a repository already managed by ShipHook, use **Add App from This Checkout** on its header or from the repository row’s context menu. Each selection becomes its own entry with a source branch, signing settings, build history, and release destination.

- Each app has its own stable and beta Sparkle feeds. For a namespace such as `editor`, the default paths are `docs/apps/editor/appcast.xml` and `docs/apps/editor/beta/appcast.xml`. Set the app target's `SUFeedURL` to its stable feed URL and use the Sparkle key that matches that target's `SUPublicEDKey`.
- Each app gets its own GitHub tags, such as `editor-v1.2.3` and `editor-v1.2.3-beta`, so both apps can release the same version in one GitHub repository. Existing single-app configurations keep their current feeds and tags.
- Set **Appcast Publishing Branch** to the branch that serves the `/docs` folder in GitHub Pages when it differs from the source branch. ShipHook commits the feed and notes there and tags the source commit used for the release.

App helpers and extensions can stay in their parent app's scheme. Use separate schemes for independently distributed apps.

### Release ShipHook Developer from this repository

1. Update the build Mac to ShipHook 2.0.1 or later. In the existing **ShipHook** entry, choose **Add App from This Checkout** and select the **ShipHook Developer** scheme. The wizard copies the signing defaults and Pages branch from the existing entry.
2. Confirm **Appcast Publishing Branch** is `main`. This repo’s Pages workflow already publishes the contents of `docs/` from `main`, including both appcasts. Confirm the Developer ID identity, notarization profile, and Sparkle private key on the build Mac. Both targets use the existing ShipHook Sparkle public key.
3. Select the new **ShipHook Developer** entry and click **Check Now** to publish the first release from the pushed branch. It starts in manual release mode. Keep it there to release Developer separately or enable monitoring when you want it to publish on pushes.
4. Install the **ShipHook Developer** ZIP from its GitHub release. In that app’s menu, choose **Check for Updates…** or select the **Stable** or **Beta** update channel.

| App | Stable GitHub tag | Stable appcast in the repo |
| --- | --- | --- |
| ShipHook | `v2.0.1` | `docs/appcast.xml` |
| ShipHook Developer | `shiphook-developer-v1.0.1` | `docs/apps/shiphook-developer/appcast.xml` |

Beta tags add `-beta` and beta feeds live in a `beta/` folder next to each stable feed. Developer releases stay under their own tags in GitHub Releases. The repository’s **Latest** link remains the server download.

### App Bundle ID

Use **Bundle ID Override** when adding an app or under **Build Automation** for an existing app. Leave the field blank to use the Xcode target setting. An override applies to the selected app in new source builds, including private test builds. ShipHook verifies the ID in the archive before notarization or publishing. For updates to an existing release, use that app’s existing bundle ID.

## What ShipHook Automates

1. Poll GitHub for new commits on configured branches.
2. Ignore ShipHook-managed appcast commits marked with `[shiphook skip]`.
3. Queue builds so only one repository pipeline runs at a time.
4. Sync the local checkout to the latest GitHub branch state without detaching `HEAD`.
5. Detect beta releases from commit markers and route them to a separate beta feed.
6. Inspect the target project and plan the next Sparkle-safe build version.
7. Build using `xcodebuild archive` or a custom shell command.
8. Publish the release artifact, appcast, and optional appcast commit push.
9. Surface live pipeline phase, status, and log output in the app.

When a GitHub branch’s history is rewritten, the build Mac can recover a clean checkout whose current commits were previously on origin. It saves the previous tip under `shiphook-backup/` before switching to the new branch tip. Local-only commits and tracked changes require review before recovery.

## Versioning ShipHook

Bump the marketing version and set `CURRENT_PROJECT_VERSION` in both configurations of the target you’re releasing. Use `date -u +%y%m%d%H%M` for the build number. The About panels and web sign-in page display the UTC build stamp as `DDMMYYHHMM`. Sparkle uses the sortable year-first bundle version so updates remain ordered across month and year boundaries.

## Dashboard Features

- Multiple repositories in a single config
- Guided add-repository wizard
- Default appcast URL inference using `https://<owner>.github.io/<repo>/appcast.xml`
- Release build planning against the latest appcast item
- Local signing identity detection
- Per-repo signing overrides
- Live log tailing from `.shiphook/logs/<repo-id>-latest.log`
- Reset for stale in-progress build state
- Organizer-visible Xcode archive output
- Automatic Sparkle release notes generated from the triggering commit message
- Beta channel support triggered by commit markers

## Configuration

On first launch, ShipHook writes config to:

```text
~/Library/Application Support/ShipHook/config.json
```

You can manage that config from the ShipHook dashboard instead of editing JSON directly.

Each repository supports:

- GitHub owner, repo, branch
- local checkout path
- optional working directory and release notes path override
- `xcodeArchive` build mode
- `shell` build mode
- per-repo environment values
- Sparkle appcast URL and auto-increment build behavior
- release mode: automated background releases or manual check-only releases
- signing overrides for team, identity, and sign style
- a publish command fed by ShipHook environment variables

## Publish Environment

ShipHook injects these environment variables into publish commands:

```text
SHIPHOOK_WORKSPACE_ROOT
SHIPHOOK_REPO_ID
SHIPHOOK_REPO_NAME
SHIPHOOK_APP_NAME
SHIPHOOK_GITHUB_OWNER
SHIPHOOK_GITHUB_REPO
SHIPHOOK_BRANCH
SHIPHOOK_SHA
SHIPHOOK_SHORT_SHA
SHIPHOOK_VERSION
SHIPHOOK_RELEASE_CHANNEL
SHIPHOOK_RELEASE_NAMESPACE
SHIPHOOK_FEED_BRANCH
SHIPHOOK_LOCAL_CHECKOUT_PATH
SHIPHOOK_RELEASE_NOTES_PATH
SHIPHOOK_ARTIFACT_PATH
SHIPHOOK_APPCAST_URL
SHIPHOOK_SPARKLE_DELTA_UPDATES
SHIPHOOK_BUNDLED_PUBLISH_SCRIPT
```

If `Release Notes Path Override` is empty, ShipHook generates an HTML release-notes page from the commit title and body for the SHA being published, then sets `SHIPHOOK_RELEASE_NOTES_PATH` to that generated file automatically.

The bundled publish script uses that HTML file for Sparkle's release notes link and What's New window. GitHub release bodies are created from Markdown/plain text; HTML release-note documents are converted before `gh release create` so GitHub does not show the raw HTML page source.

If the commit message contains `[beta]`, `[shiphook beta]`, `[pre-release]`, or `[prerelease]`, ShipHook sets `SHIPHOOK_RELEASE_CHANNEL=beta` and publishes to the beta channel instead of stable.

## Example Publish Command

```sh
bash "$SHIPHOOK_BUNDLED_PUBLISH_SCRIPT" \
  --version "$SHIPHOOK_VERSION" \
  --artifact "$SHIPHOOK_ARTIFACT_PATH" \
  --app-name "ExampleApp" \
  --repo-owner "$SHIPHOOK_GITHUB_OWNER" \
  --repo-name "$SHIPHOOK_GITHUB_REPO" \
  --channel "$SHIPHOOK_RELEASE_CHANNEL" \
  --release-notes "$SHIPHOOK_RELEASE_NOTES_PATH" \
  --docs-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH/docs" \
  --releases-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH/release-artifacts" \
  --working-dir "$SHIPHOOK_LOCAL_CHECKOUT_PATH"
```

Beta builds publish to:

- `docs/beta/appcast.xml`
- `docs/beta/release-notes/...`
- GitHub prereleases tagged like `v1.5.1-beta`

## Appcast Commit Loop Prevention

`publish_sparkle_release.sh` can commit and push `appcast.xml` updates back to the repo. Those commits are tagged like:

```text
chore(shiphook): update appcast for AppName 1.2.3 [shiphook skip]
```

ShipHook ignores commits containing `[shiphook skip]` or `[skip shiphook]`, which prevents infinite rebuild loops.

## App Compatibility

Point app developers at [`SHIPHOOK_APP_INTEGRATION.md`](/Users/max/Developer/ShipHook/SHIPHOOK_APP_INTEGRATION.md) for the target-app setup checklist, including Sparkle feed keys, the What's New window, manual release mode, versioned release notes, and delta-update requirements.

## Signing

For Sparkle-distributed macOS apps, ShipHook expects `Developer ID Application` signing for release archives.

Use:

- [`DEVELOPER_ID_SETUP.md`](/Users/max/Developer/ShipHook/DEVELOPER_ID_SETUP.md) to create and install the certificate
- the signing section in the dashboard to pick the local identity
- manual signing overrides when the target project does not already archive correctly on its own

## ShipHook Self-Updates

Both apps use `SPUStandardUpdaterController` with the feed and public key embedded in their own Info.plist. Open **Check for Updates…** from either app’s menu. ShipHook also offers it in the menu bar. See [AppUpdater.swift](ShipHook/Sources/AppUpdater.swift).

## Build

ShipHook uses an installed Xcode for checkout inspection and builds, even when macOS has selected the standalone Command Line Tools. If Xcode is missing, the checkout wizard can open its Mac App Store page or select an installation in another folder. If Xcode needs its first-launch setup, open it from the wizard, complete setup, and retry inspection.

```sh
xcodebuild -project /Users/max/Developer/ShipHook/ShipHook.xcodeproj \
  -scheme ShipHook \
  -configuration Debug \
  -derivedDataPath /Users/max/Developer/ShipHook/.build-xcode \
  build
```

## Sparkle Integration Snippet

ShipHook uses the same Sparkle pattern you would use in a normal SwiftUI app:

```swift
import Sparkle

@MainActor
final class AppUpdater: ObservableObject {
    private let updaterController: SPUStandardUpdaterController?

    init() {
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }
}
```
