#if DEBUG && SHIPHOOK_MEDIA
import AppKit
import ScreenCaptureKit

@MainActor
enum MediaCapture {
    static var output: URL {
        guard let directory = ProcessInfo.processInfo.environment["SHIPHOOK_MEDIA_OUTPUT"], !directory.isEmpty else {
            fatalError("Set SHIPHOOK_MEDIA_OUTPUT to a scratch directory before launching this build.")
        }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }

    static var recordsFilm: Bool {
        ProcessInfo.processInfo.environment["SHIPHOOK_MEDIA_RECORD"] == "1"
    }

    static var demoWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && ($0.contentView?.bounds.width ?? 0) > 750 }
    }

    static func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
        NSApp.activate()
        demoWindow?.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(350))
    }

    static func screenshot(_ name: String) throws {
        guard let window = demoWindow else { throw CocoaError(.fileWriteUnknown) }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), output.appendingPathComponent(name + ".png").path]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0 else {
            throw error("Window capture failed. Enable Screen Recording for the app running the capture script.")
        }
    }

    static func record(_ name: String, showingCursor: Bool = false, perform: () async throws -> Void) async throws {
        guard let window = demoWindow else { throw error("The demo window is unavailable.") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let source = content.windows.first(where: { $0.windowID == window.windowNumber }) else {
            throw error("ScreenCaptureKit could not find the demo window.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let configuration = SCStreamConfiguration()
        let pixelsPerPoint = Double(window.backingScaleFactor)
        configuration.width = Int((source.frame.width * pixelsPerPoint).rounded()) & ~1
        configuration.height = Int((source.frame.height * pixelsPerPoint).rounded()) & ~1
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 5
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.showsCursor = showingCursor
        configuration.backgroundColor = NSColor(srgbRed: 0.06, green: 0.08, blue: 0.14, alpha: 1).cgColor

        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = output.appendingPathComponent(name + ".mov")
        settings.outputFileType = .mov
        settings.videoCodecType = .h264
        let delegate = RecordingDelegate()
        let recording = SCRecordingOutput(configuration: settings, delegate: delegate)
        try stream.addRecordingOutput(recording)
        try await stream.startCapture()
        var events = delegate.events.makeAsyncIterator()
        do {
            guard try await events.next() == .started else { throw error("Recording did not start.") }
            try await perform()
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
        guard try await events.next() == .finished else { throw error("Recording did not finish.") }
    }

    static func moveCursor(to location: CGPoint, in window: NSWindow) async throws {
        guard let screen = NSScreen.screens.first else { return }
        let target = window.convertPoint(toScreen: location)
        let end = CGPoint(x: target.x, y: screen.frame.maxY - target.y)
        let start = CGEvent(source: nil)?.location ?? end
        for step in 1...22 {
            let t = Double(step) / 22
            let progress = t * t * (3 - 2 * t)
            CGWarpMouseCursorPosition(CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress))
            try await Task.sleep(for: .milliseconds(17))
        }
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

    private static func error(_ description: String) -> CocoaError {
        CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: description])
    }
}

private final class RecordingDelegate: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
    enum Event { case started, finished }
    let (events, continuation) = AsyncThrowingStream<Event, Error>.makeStream()

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.yield(.started)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.yield(.finished)
        continuation.finish()
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        continuation.finish(throwing: error)
    }
}
#endif
