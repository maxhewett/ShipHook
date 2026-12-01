import SwiftUI
import AppKit

@main
struct ShipHookApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var updater = AppUpdater()

    #if DEBUG && SHIPHOOK_MEDIA
    init() {
        if ProcessInfo.processInfo.environment["SHIPHOOK_MEDIA_DASHBOARD_ONLY"] == "1" {
            do {
                try AppState().exportWebsiteDashboard()
                exit(EXIT_SUCCESS)
            } catch {
                FileHandle.standardError.write(Data("Dashboard export failed: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }
    #endif

    var body: some Scene {
        #if !(DEBUG && SHIPHOOK_MEDIA)
        ShipHookMenuBar(status: appState.menuBarStatus) { _ in
            MenuBarContentView()
                .environmentObject(appState)
                .environmentObject(updater)
        }
        #endif

        Window("ShipHook", id: "main") {
            ContentView()
                .environmentObject(appState)
                .environmentObject(updater)
                #if DEBUG && SHIPHOOK_MEDIA
                .preferredColorScheme(.dark)
                .allowsHitTesting(false)
                .task { await appState.captureWebsiteMedia() }
                #else
                .task {
                    BetaBranding.applyBetaApplicationIconIfNeeded()
                }
                #endif
        }
        #if !(DEBUG && SHIPHOOK_MEDIA)
        .windowStyle(.hiddenTitleBar)
        #endif
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        #if DEBUG && SHIPHOOK_MEDIA
        .defaultSize(width: 1240, height: 800)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        #endif

        #if !(DEBUG && SHIPHOOK_MEDIA)
        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(updater)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About ShipHook", action: ShipHookVersion.showAboutPanel)
                Button("Check for Updates...") {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }
        }
        #endif
    }
}

private enum BetaBranding {
    private static var didApply = false
    private static let preferredResourceNames = [
        "shiphook-beta-appicon",
        "shiphookbetaicon",
        "AppIconBeta",
        "ShipHookBetaIcon",
    ]

    static func applyBetaApplicationIconIfNeeded() {
        guard !didApply else {
            return
        }
        didApply = true

        guard AppBuildChannel.current == .beta else {
            return
        }

        for name in preferredResourceNames {
            if let image = loadImage(named: name) {
                NSApplication.shared.applicationIconImage = image
                break
            }
        }
    }

    private static func loadImage(named baseName: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: baseName, withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        if let url = Bundle.main.url(forResource: baseName, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        return nil
    }
}

private struct MenuBarContentView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var updater: AppUpdater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ShipHook")
                .font(.headline)

            ForEach(appState.configuration.repositories, id: \.id) { repo in
                let state = appState.repoStates[repo.id] ?? .initial(id: repo.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(repo.name)
                    Text(state.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Button("Check Now") {
                appState.triggerManualPoll()
            }

            Button("Open Dashboard") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("Settings...") {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("Check for Updates...") {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
        .padding(12)
    }
}
