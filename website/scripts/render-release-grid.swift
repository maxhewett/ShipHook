import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

@MainActor
private final class ReleaseGridRenderer: NSObject, WKNavigationDelegate {
    private let source: URL
    private let output: URL
    private let canvas = CGRect(x: 0, y: 0, width: 1600, height: 900)
    private var window: NSWindow!
    private var browser: WKWebView!

    init(source: URL, output: URL) {
        self.source = source
        self.output = output
    }

    func render() {
        browser = WKWebView(frame: canvas)
        browser.navigationDelegate = self
        window = NSWindow(contentRect: canvas, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = browser
        window.orderBack(nil)
        browser.loadFileURL(source, allowingReadAccessTo: source.deletingLastPathComponent().deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do {
                let imagesReady = try await browser.callAsyncJavaScript(
                    """
                    await Promise.all(Array.from(document.images, image => image.decode()));
                    return Array.from(document.images).every(image => image.naturalWidth > 0);
                    """, arguments: [:], in: nil, contentWorld: .page
                ) as? Bool
                guard imagesReady == true else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The grid is missing a screenshot or icon."])
                }
                try await Task.sleep(for: .milliseconds(350))
                let configuration = WKSnapshotConfiguration()
                configuration.rect = canvas
                configuration.snapshotWidth = NSNumber(value: Double(canvas.width))
                let snapshot = try await browser.takeSnapshot(configuration: configuration)
                var bounds = canvas
                guard let image = snapshot.cgImage(forProposedRect: &bounds, context: nil, hints: nil),
                      let context = CGContext(data: nil, width: 3200, height: 1800, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
                guard let result = context.makeImage(),
                      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, result, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                print("Rendered 3200 × 1800 release grid at \(output.path)")
                exit(EXIT_SUCCESS)
            } catch {
                fail(error)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        fail(error)
    }

    private func fail(_ error: any Error) -> Never {
        FileHandle.standardError.write(Data("Release grid export failed: \(error.localizedDescription)\n".utf8))
        exit(EXIT_FAILURE)
    }
}

@main
private enum RenderReleaseGrid {
    @MainActor
    static func main() {
        guard CommandLine.arguments.count == 3 else {
            fputs("Usage: render-release-grid SOURCE_HTML OUTPUT_PNG\n", stderr)
            exit(EXIT_FAILURE)
        }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let renderer = ReleaseGridRenderer(source: source, output: output)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        renderer.render()
        withExtendedLifetime(renderer) { app.run() }
    }
}
