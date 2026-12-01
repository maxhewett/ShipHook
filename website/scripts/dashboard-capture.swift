import AppKit
import WebKit

@MainActor
final class DashboardCapture: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let input: URL
    let brand: URL
    let viewport = NSSize(width: 1440, height: 960)
    private var window: NSWindow!
    private var browser: WKWebView!

    init(input: URL, brand: URL) {
        self.input = input
        self.brand = brand
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try openDashboard()
        } catch {
            fail(error)
        }
    }

    func openDashboard() throws {
        var template = try String(contentsOf: input.appendingPathComponent("dashboard.html"), encoding: .utf8)
        for name in ["glyph-dark", "glyph-light", "developer-glyph-dark", "developer-glyph-light"] {
            let data = try Data(contentsOf: brand.appendingPathComponent(name + ".png"))
            template = template.replacingOccurrences(of: "/assets/\(name).png", with: "data:image/png;base64,\(data.base64EncodedString())")
        }
        let fixture = try String(contentsOf: input.appendingPathComponent("dashboard.json"), encoding: .utf8)
        let source = """
        const captureSnapshot = \(fixture);
        window.fetch = async (url, options = {}) => {
            if (url === '/api/state' && (!options.method || options.method === 'GET')) {
                return new Response(JSON.stringify(captureSnapshot), { headers: { 'Content-Type': 'application/json' } });
            }
            return new Response('{}', { status: 404 });
        };
        """
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        browser = WKWebView(frame: NSRect(origin: .zero, size: viewport), configuration: configuration)
        browser.navigationDelegate = self
        window = NSWindow(contentRect: browser.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = browser
        window.center()
        window.orderFront(nil)
        browser.loadHTMLString(template, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do {
                try await waitFor("document.body.innerText.includes('Published 2.4.0 to Stable')")
                _ = try await webView.evaluateJavaScript("document.querySelector('#release-guide[open]')?.close()")
                try await capture("dashboard")
                try await click("[data-action=set-pane][data-pane=builds]")
                try await waitFor("!document.querySelector('#pane-builds').hidden")
                try await capture("dashboard-builds")
                try await click("[data-action=set-pane][data-pane=status]")
                window.appearance = NSAppearance(named: .aqua)
                try await waitFor("matchMedia('(prefers-color-scheme: light)').matches && !document.querySelector('#pane-status').hidden")
                try await capture("dashboard-light")
                NSApplication.shared.terminate(nil)
            } catch {
                fail(error)
            }
        }
    }

    private func click(_ selector: String) async throws {
        let script = "(() => { const button = document.querySelector('\(selector)'); if (!button) return false; button.click(); return true; })()"
        guard try await browser.evaluateJavaScript(script) as? Bool == true else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Missing dashboard control: \(selector)"])
        }
    }

    private func waitFor(_ condition: String) async throws {
        for _ in 0..<40 {
            if try await browser.evaluateJavaScript(condition) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Dashboard did not render: \(condition)"])
    }

    private func capture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(350))
        let target = WKSnapshotConfiguration()
        target.rect = NSRect(origin: .zero, size: viewport)
        target.snapshotWidth = NSNumber(value: Double(viewport.width))
        let image = try await browser.takeSnapshot(configuration: target)
        guard let data = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: data),
              let png = representation.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: input.appendingPathComponent(name + ".png"))
    }

    private func fail(_ error: Error) -> Never {
        FileHandle.standardError.write(Data("Dashboard capture failed: \(error.localizedDescription)\n".utf8))
        exit(EXIT_FAILURE)
    }
}

@main
enum RunCapture {
    @MainActor
    static func main() {
        guard CommandLine.arguments.count == 3 else {
            fputs("Usage: dashboard-capture CAPTURE_DIR BRAND_DIR\n", stderr)
            exit(EXIT_FAILURE)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        let capture = DashboardCapture(
            input: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true),
            brand: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        )
        app.delegate = capture
        withExtendedLifetime(capture) { app.run() }
    }
}
