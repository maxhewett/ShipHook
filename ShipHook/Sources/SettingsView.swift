import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var updater: AppUpdater
    @State private var launchAtLoginError: String?
    @State private var showsWebAccounts = false
    @State private var dashboardLocalAddress = ""

    var body: some View {
        TabView {
            settingsTab {
                generalPanel
            }
            .tabItem { Label("General", systemImage: "gearshape") }

            settingsTab {
                launchAtLoginPanel
                webDashboardPanel
            }
            .tabItem { Label("Automation", systemImage: "bolt") }

            settingsTab {
                updatePanel
            }
            .tabItem { Label("Updates", systemImage: "sparkles") }

            settingsTab {
                filesPanel
            }
            .tabItem { Label("Files", systemImage: "folder") }
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(
            ZStack {
                LinearGradient(
                    colors: [Color.white.opacity(0.09), Color.cyan.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Rectangle()
                    .fill(.ultraThinMaterial.opacity(0.74))
                RadialGradient(
                    colors: [Color.cyan.opacity(0.20), Color.clear],
                    center: .topTrailing,
                    startRadius: 12,
                    endRadius: 420
                )
            }
        )
        .overlay(alignment: .bottomTrailing) {
            if appState.hasUnsavedChanges {
                Button {
                    appState.saveConfiguration()
                } label: {
                    Label("Save Changes", systemImage: "square.and.arrow.down.fill")
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                }
                .buttonStyle(GlassActionButtonStyle())
                .padding(.trailing, 24)
                .padding(.bottom, 24)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
            }
        }
        .onAppear {
            appState.refreshLaunchAtLoginStatus()
        }
    }

    private func settingsTab<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.12))
        }
        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)
    }

    private var generalPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("General", systemImage: "slider.horizontal.3")
                .font(.title3.bold())

            HStack(alignment: .top, spacing: 14) {
                settingsField(
                    title: "Poll Interval (Seconds)",
                    symbol: "timer",
                    text: Binding(
                        get: { String(Int(appState.configuration.pollIntervalSeconds)) },
                        set: {
                            guard let seconds = Double($0) else { return }
                            appState.configuration.pollIntervalSeconds = seconds
                        }
                    ),
                    prompt: "300"
                )

                tokenField
            }

            Text("GitHub token is optional for public repositories, recommended for rate limits, and required for private repositories.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Link(destination: URL(string: "https://github.com/settings/tokens/new")!) {
                    Label("Create Token", systemImage: "link")
                        .font(.caption.weight(.semibold))
                }
                Link(destination: URL(string: "https://docs.github.com/authentication/keeping-your-account-and-data-secure/creating-a-personal-access-token")!) {
                    Label("Token Help", systemImage: "book")
                        .font(.caption.weight(.semibold))
                }
                Spacer()
            }
            Text("ShipHook stores this token in Keychain. The field is write-only: after saving, leave it blank to keep the stored token or enter a new token to replace it.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 14) {
                settingsStepper(
                    title: "Builds to Keep",
                    symbol: "externaldrive.badge.timemachine",
                    value: Binding(
                        get: { max(1, appState.configuration.generatedDataRetentionCount) },
                        set: { newValue in
                            appState.configuration.generatedDataRetentionCount = max(1, newValue)
                        }
                    ),
                    range: 1...50
                )
                settingsStepper(
                    title: "Auto Pause After Fails",
                    symbol: "pause.circle",
                    value: Binding(
                        get: { max(1, appState.configuration.autoPauseFailureCount) },
                        set: { newValue in
                            appState.configuration.autoPauseFailureCount = max(1, newValue)
                        }
                    ),
                    range: 1...20
                )
            }

            Text("ShipHook automatically prunes old generated archives/logs/notarisation/release-note temp files after each build. Build history is never pruned.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .glassSection()
    }

    private var launchAtLoginPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Launch at Login", systemImage: "power")
                .font(.title3.bold())

            Toggle(isOn: Binding(
                get: { appState.launchesAtLogin },
                set: { newValue in
                    do {
                        try appState.setLaunchAtLogin(newValue)
                        launchAtLoginError = nil
                    } catch {
                        launchAtLoginError = error.localizedDescription
                        appState.refreshLaunchAtLoginStatus()
                    }
                }
            )) {
                Text("Open ShipHook automatically when you log in")
            }
            .toggleStyle(.switch)

            if let message = launchAtLoginError ?? appState.launchAtLoginStatusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(launchAtLoginError == nil ? Color.secondary : Color.red)
            }
        }
        .glassSection()
    }

    private var webDashboardPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Web Dashboard", systemImage: "globe")
                .font(.title3.bold())

            Toggle(isOn: Binding(
                get: { appState.configuration.webDashboardEnabled },
                set: { appState.configuration.webDashboardEnabled = $0 }
            )) {
                Text("Enable the web dashboard")
            }
            .toggleStyle(.switch)

            HStack(alignment: .top, spacing: 14) {
                settingsField(
                    title: "Port",
                    symbol: "network",
                    text: Binding(
                        get: { String(appState.configuration.webDashboardPort) },
                        set: {
                            guard let port = Int($0) else { return }
                            appState.configuration.webDashboardPort = port
                        }
                    ),
                    prompt: "8787"
                )

                summaryItem(
                    title: "URL",
                    value: appState.webDashboardURLString ?? "Not running",
                    symbol: "link"
                )
            }

            HStack(alignment: .bottom, spacing: 14) {
                settingsField(
                    title: "Local network address (optional)",
                    symbol: "network",
                    text: $dashboardLocalAddress,
                    prompt: "Private IPv4 address of this Mac"
                )
                .onSubmit(applyDashboardLocalAddress)

                Button("Apply", action: applyDashboardLocalAddress)
                    .disabled(dashboardLocalAddress == (appState.configuration.webDashboardLocalAddress ?? "")
                              || (!dashboardLocalAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  && !ShipHookServerAddress.isPrivateIPv4(dashboardLocalAddress.trimmingCharacters(in: .whitespacesAndNewlines))))
            }
            Text("Leave blank for localhost. Enter this Mac’s private IP to test from another Mac on your network.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(appState.webDashboardStatusMessage)
                .font(.caption)
                .foregroundStyle(appState.webDashboardURLString == nil ? Color.secondary : Color.green)

            HStack {
                Button {
                    appState.openWebDashboard()
                } label: {
                    Label("Open Dashboard", systemImage: "safari")
                }
                .buttonStyle(GlassActionButtonStyle())
                .disabled(appState.webDashboardURLString == nil)

                Button {
                    showsWebAccounts = true
                } label: {
                    Label("Web Accounts…", systemImage: "person.crop.circle.badge.plus")
                }
                .buttonStyle(GlassActionButtonStyle())

                Spacer()
            }
        }
        .glassSection()
        .onAppear { dashboardLocalAddress = appState.configuration.webDashboardLocalAddress ?? "" }
        .onChange(of: appState.configuration.webDashboardLocalAddress) { _, address in
            dashboardLocalAddress = address ?? ""
        }
        .sheet(isPresented: $showsWebAccounts) {
            DesktopWebAccountsView().environmentObject(appState)
        }
    }

    private var updatePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Updates", systemImage: "sparkles")
                .font(.title3.bold())

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Update Channel", systemImage: updater.selectedChannel.symbolName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(updater.selectedChannel == .beta ? .orange : .secondary)

                    Picker("Update Channel", selection: Binding(
                        get: { updater.selectedChannel },
                        set: { updater.setUpdateChannel($0) }
                    )) {
                        ForEach(AppUpdater.UpdateChannel.allCases) { channel in
                            Text(channel.label).tag(channel)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                summaryItem(title: "Feed", value: updater.feedURLString.isEmpty ? "Not configured" : updater.feedURLString, symbol: "link")
                summaryItem(title: "Public Key", value: updater.hasPublicKey ? "Installed" : "Missing", symbol: "key")
            }

            Text(updater.isConfigured ? "ShipHook is configured for Sparkle self-updates." : "ShipHook still needs a valid Sparkle feed and public key to self-update.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if updater.selectedChannel == .beta {
                Label("Beta channel is enabled. Updates will come from the beta appcast feed.", systemImage: "flask.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .glassSection()
    }

    private var filesPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Files", systemImage: "folder")
                .font(.title3.bold())

            summaryItem(title: "Config Location", value: appState.configPath, symbol: "doc.text")

            HStack {
                Button {
                    appState.openConfigInFinder()
                } label: {
                    Label("Reveal Config", systemImage: "folder.badge.gearshape")
                }
                .buttonStyle(GlassActionButtonStyle())

                Button {
                    appState.loadConfiguration()
                } label: {
                    Label("Reload Config", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                }
                .buttonStyle(GlassActionButtonStyle())

                Spacer()
            }
        }
        .glassSection()
    }

    private func applyDashboardLocalAddress() {
        let address = dashboardLocalAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || ShipHookServerAddress.isPrivateIPv4(address) else { return }
        dashboardLocalAddress = address
        appState.configuration.webDashboardLocalAddress = address.isEmpty ? nil : address
    }

    private func settingsField(title: String, symbol: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tokenField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("GitHub Token", systemImage: "key.horizontal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            SecureField(
                appState.hasStoredGlobalGitHubToken ? "Stored in Keychain" : "github_pat_...",
                text: Binding(
                    get: { appState.configuration.githubToken ?? "" },
                    set: { appState.configuration.githubToken = $0.isEmpty ? nil : $0 }
                )
            )
            .textFieldStyle(.roundedBorder)
            Label(
                appState.hasStoredGlobalGitHubToken ? "Token stored in Keychain" : "No token stored",
                systemImage: appState.hasStoredGlobalGitHubToken ? "checkmark.seal.fill" : "key.slash"
            )
            .font(.caption)
            .foregroundStyle(appState.hasStoredGlobalGitHubToken ? .green : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func settingsStepper(title: String, symbol: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Stepper(value: value, in: range) {
                    Text("\(value.wrappedValue)")
                        .font(.body.monospacedDigit())
                        .frame(minWidth: 28, alignment: .trailing)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryItem(title: String, value: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DesktopWebAccountsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var accounts: [DesktopWebAccount] = []
    @State private var username = ""
    @State private var baseURL = ""
    @State private var invite: URL?
    @State private var inviteError: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Web Accounts").font(.title2.bold())
            if accounts.isEmpty {
                Text("Create the first administrator to sign in to the web dashboard.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(accounts) { account in
                            HStack {
                                Text(account.username)
                                Spacer()
                                Text(account.needsSetup ? "Pending setup" : "Administrator")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxHeight: 140)
            }

            TextField("Username", text: $username)
            TextField("Dashboard URL (optional)", text: $baseURL)
            Text("Web accounts have administrator access. The invite lets the recipient set their password. Use the dashboard URL the recipient can reach.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let invite {
                HStack {
                    Button(copied ? "Copied" : "Copy Invite Link") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(invite.absoluteString, forType: .string)
                    }
                    Link("Open Invite", destination: invite)
                }
            }
            if let inviteError {
                Text(inviteError).foregroundStyle(.red)
            }

            HStack {
                Button("Create Invite") { createInvite() }
                    .buttonStyle(.borderedProminent)
                    .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(24)
        .frame(width: 470)
        .onAppear { accounts = appState.desktopWebAccounts() }
    }

    private func createInvite() {
        do {
            invite = try appState.inviteDesktopWebAccount(username: username, baseURL: baseURL)
            accounts = appState.desktopWebAccounts()
            username = ""
            inviteError = nil
            copied = false
        } catch {
            inviteError = error.localizedDescription
        }
    }
}
