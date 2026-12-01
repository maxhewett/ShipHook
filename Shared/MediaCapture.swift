#if DEBUG && SHIPHOOK_MEDIA
import AppKit

@MainActor
enum MediaCapture {
    static var output: URL {
        guard let directory = ProcessInfo.processInfo.environment["SHIPHOOK_MEDIA_OUTPUT"], !directory.isEmpty else {
            fatalError("Set SHIPHOOK_MEDIA_OUTPUT to a scratch directory before launching this build.")
        }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }

    static func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
        NSApp.activate(ignoringOtherApps: true)
        demoWindow?.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
    }

    private static var demoWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && ($0.contentView?.bounds.width ?? 0) > 750 }
    }

    static func screenshot(_ name: String) throws {
        guard let window = demoWindow,
              let frame = window.contentView?.superview,
              let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
        else { throw CocoaError(.fileWriteUnknown) }
        window.displayIfNeeded()
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        guard let image = bitmap.cgImage,
              let context = CGContext(data: nil, width: image.width, height: image.height,
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        // The cached view is rectangular. Restore the window's corners in the exported image.
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let radius = 22 * bounds.width / frame.bounds.width
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.draw(image, in: bounds)
        guard let rounded = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: rounded).representation(using: .png, properties: [:])
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    static func finish(_ work: () async throws -> Void) async {
        do {
            try await work()
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data("Media capture failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
#endif
