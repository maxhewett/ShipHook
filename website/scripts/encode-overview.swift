import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

private let width = 1280
private let height = 720
private let fps: Int32 = 30
private let navy = CGColor(srgbRed: 0.067, green: 0.094, blue: 0.192, alpha: 1)
private let ink = CGColor(srgbRed: 0.09, green: 0.10, blue: 0.16, alpha: 1)
private let muted = CGColor(srgbRed: 0.77, green: 0.82, blue: 0.93, alpha: 1)
private let periwinkle = CGColor(srgbRed: 0.66, green: 0.74, blue: 1, alpha: 1)
private let blue = CGColor(srgbRed: 0.15, green: 0.22, blue: 0.42, alpha: 1)
private let backdrop = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [blue, navy] as CFArray, locations: [0, 1])!
private let white = CGColor(gray: 1, alpha: 1)

private struct Camera {
    var center: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var zoom: CGFloat = 1
}

private struct Pointer {
    let start: CGPoint
    let end: CGPoint
    var clicks = true
}

private struct Shot {
    let seconds: Int
    let label: String
    let title: [String]
    let caption: String
    var image: String?
    var from = Camera()
    var to = Camera()
    var pointer: Pointer?
    var wide = false
    var chapter: String?

    func draw(in context: CGContext, images: [String: CGImage], time: CGFloat) {
        context.drawRadialGradient(backdrop, startCenter: CGPoint(x: 986, y: 438), startRadius: 0,
                                   endCenter: CGPoint(x: 890, y: 355), endRadius: 1000,
                                   options: .drawsAfterEndLocation)
        guard let image, let screenshot = images[image] else {
            drawEndCard(in: context, logo: images["shiphook-icon"], time: time)
            return
        }
        drawScreen(in: context, image: screenshot, time: time)
        let enter = ease(time / 0.45)
        let offset = (1 - enter) * 16
        context.saveGState()
        context.translateBy(x: -offset, y: 0)
        context.setAlpha(enter)
        context.setFillColor(periwinkle)
        if wide {
            text(label, x: 64, y: 60, size: 18, color: periwinkle, in: context)
            text(title.joined(separator: " "), x: 64, y: 114, size: 43, bold: true, color: white, in: context)
        } else {
            context.fill(box(x: 64, y: 219, w: 35, h: 3))
            text(label, x: 64, y: 253, size: 21, color: periwinkle, in: context)
            for (index, row) in title.enumerated() {
                text(row, x: 64, y: 304 + CGFloat(index) * 58, size: 48, bold: true, color: white, in: context)
            }
        }
        context.restoreGState()
    }

    private func drawScreen(in context: CGContext, image: CGImage, time: CGFloat) {
        let stage = wide ? box(x: 64, y: 146, w: 1152, h: 515) : box(x: 433, y: 77, w: 789, h: 563)
        let movement = ease((time - 0.18) / min(CGFloat(seconds) * 0.66, 3.7))
        let camera = Camera(
            center: between(from.center, to.center, movement),
            zoom: between(from.zoom, to.zoom, movement)
        )
        let widthScale = stage.width / CGFloat(image.width)
        let fitScale = min(widthScale, stage.height / CGFloat(image.height))
        let scale = (wide ? widthScale : fitScale) * camera.zoom
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let target = CGRect(
            x: cameraOrigin(stage.minX...stage.maxX, size: size.width, center: camera.center.x),
            y: cameraOrigin(stage.minY...stage.maxY, size: size.height, center: 1 - camera.center.y),
            width: size.width, height: size.height
        )
        let clip = CGPath(roundedRect: stage, cornerWidth: 13, cornerHeight: 13, transform: nil)
        context.saveGState()
        context.addPath(clip)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: target)
        if let pointer {
            let progress = ease((time - 0.8) / (CGFloat(seconds) - 2.1))
            let point = between(pointer.start, pointer.end, progress)
            let location = CGPoint(x: target.minX + target.width * point.x,
                                   y: target.maxY - target.height * point.y)
            let clickTime = time - CGFloat(seconds) + 0.95
            context.setAlpha(ease(time / 0.42) * (1 - ease((time - CGFloat(seconds) + 0.7) / 0.5)))
            drawPointer(at: location, pulse: pointer.clicks ? clickTime : -1, in: context)
        }
        context.restoreGState()
    }

    private func drawEndCard(in context: CGContext, logo: CGImage?, time: CGFloat) {
        let rise = (1 - ease(time / 0.52)) * 12
        if let logo { context.draw(logo, in: box(x: 579, y: 148 + rise, w: 122, h: 122)) }
        text("ShipHook", x: 640, y: 362 + rise, size: 71, bold: true, centered: true, color: white, in: context)
        text("Build and release Mac apps as a team.", x: 640, y: 418 + rise, size: 30, centered: true, color: muted, in: context)
        text("shiphook.maxhewett.com/wiki", x: 640, y: 485 + rise, size: 26, centered: true, color: periwinkle, in: context)
    }
}

private func box(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect {
    CGRect(x: x, y: CGFloat(height) - y - h, width: w, height: h)
}

private func ease(_ time: CGFloat) -> CGFloat {
    let t = min(max(time, 0), 1)
    return t * t * (3 - 2 * t)
}

private func between(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

private func between(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    CGPoint(x: between(a.x, b.x, t), y: between(a.y, b.y, t))
}

private func cameraOrigin(_ range: ClosedRange<CGFloat>, size: CGFloat, center: CGFloat) -> CGFloat {
    let length = range.upperBound - range.lowerBound
    let midpoint = range.lowerBound + length / 2
    guard size > length else { return midpoint - size / 2 }
    return max(range.upperBound - size, min(range.lowerBound, midpoint - size * center))
}

private func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool = false,
                  centered: Bool = false, color: CGColor, in context: CGContext) {
    let font = CTFontCreateWithName((bold ? "AvenirNext-Bold" : "AvenirNext-DemiBold") as CFString, size, nil)
    let text = NSAttributedString(string: value, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
    ])
    let line = CTLineCreateWithAttributedString(text)
    let offset = centered ? CTLineGetTypographicBounds(line, nil, nil, nil) / 2 : 0
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x - offset, y: CGFloat(height) - y)
    CTLineDraw(line, context)
}

private func drawPointer(at point: CGPoint, pulse: CGFloat, in context: CGContext) {
    if (0...0.56).contains(pulse) {
        let progress = pulse / 0.56
        let radius = 9 + progress * 37
        context.setStrokeColor(white.copy(alpha: 1 - progress)!)
        context.setLineWidth(3)
        context.strokeEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }
    let shape = CGMutablePath()
    shape.move(to: point)
    for (dx, dy) in [(1.0, 26.0), (7, 20), (14, 31), (19, 28), (13, 18), (22, 17)] {
        shape.addLine(to: CGPoint(x: point.x + dx, y: point.y - dy))
    }
    shape.closeSubpath()
    context.addPath(shape)
    context.setFillColor(white)
    context.setStrokeColor(ink)
    context.setLineWidth(2)
    context.drawPath(using: .fillStroke)
}

private let timeline = [
    Shot(seconds: 5, label: "ShipHook Developer", title: ["Review your", "changes."],
         caption: "Review staged files and local diffs alongside commit history in ShipHook Developer.", image: "developer",
         from: Camera(zoom: 0.96), to: Camera(center: CGPoint(x: 0.69, y: 0.39), zoom: 1.24),
         pointer: Pointer(start: CGPoint(x: 0.48, y: 0.37), end: CGPoint(x: 0.65, y: 0.40), clicks: false),
         chapter: "Review your changes"),
    Shot(seconds: 4, label: "Git history", title: ["See what", "changed."],
         caption: "Browse commits, branches and file history without leaving the app.", image: "developer-history",
         from: Camera(center: CGPoint(x: 0.5, y: 0.34)), to: Camera(center: CGPoint(x: 0.53, y: 0.27), zoom: 1.12), wide: true),
    Shot(seconds: 6, label: "Run Working Copy  ·  ⌘R", title: ["Test before", "you push."],
         caption: "Press Command-R to send the current working copy to the build Mac. No new commit or push is needed.",
         image: "developer", from: Camera(center: CGPoint(x: 0.34, y: 0.25), zoom: 1.08),
         to: Camera(center: CGPoint(x: 0.24, y: 0.16), zoom: 1.61),
         pointer: Pointer(start: CGPoint(x: 0.40, y: 0.25), end: CGPoint(x: 0.238, y: 0.028)),
         chapter: "Run without pushing"),
    Shot(seconds: 5, label: "Build Activity", title: ["Sign on the", "build Mac."],
         caption: "ShipHook builds the snapshot in an isolated checkout, signs it with Developer ID and notarises it.",
         image: "developer-running", to: Camera(center: CGPoint(x: 0.77, y: 0.33), zoom: 1.47)),
    Shot(seconds: 5, label: "Private signed build", title: ["Run it on", "your Mac."],
         caption: "ShipHook Developer downloads and launches the signed app. Build Activity keeps the log and a private ZIP.",
         image: "developer-result", from: Camera(center: CGPoint(x: 0.64, y: 0.31), zoom: 1.12),
         to: Camera(center: CGPoint(x: 0.75, y: 0.25), zoom: 1.46)),
    Shot(seconds: 5, label: "Xcode integration", title: ["Hand off", "an archive."],
         caption: "Enable Xcode Handoff once. Product → Archive can then open the archive in ShipHook Developer.",
         image: "developer-xcode", to: Camera(center: CGPoint(x: 0.52, y: 0.32), zoom: 1.47),
         pointer: Pointer(start: CGPoint(x: 0.56, y: 0.34), end: CGPoint(x: 0.35, y: 0.39), clicks: false),
         chapter: "Hand off from Xcode"),
    Shot(seconds: 5, label: "Web dashboard", title: ["See what", "shipped."],
         caption: "Follow releases in the browser. Publish from the build Mac to GitHub Releases and Sparkle.",
         image: "dashboard-builds", from: Camera(center: CGPoint(x: 0.5, y: 0.39)),
         to: Camera(center: CGPoint(x: 0.6, y: 0.37), zoom: 1.15), wide: true, chapter: "Track releases"),
    Shot(seconds: 4, label: "", title: [],
         caption: "Set up ShipHook at shiphook.maxhewett.com/wiki.")
]

private enum FilmError: Error { case unreadableImage(String), encodingFailed }

private func readImage(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw FilmError.unreadableImage(url.lastPathComponent)
    }
    return image
}

private func makeContext(data: UnsafeMutableRawPointer?, bytesPerRow: Int) throws -> CGContext {
    guard let context = CGContext(data: data, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else {
        throw FilmError.encodingFailed
    }
    return context
}

private func timecode(_ seconds: Int) -> String {
    String(format: "%02d:%02d.000", seconds / 60, seconds % 60)
}

private func writePoster(images: [String: CGImage], to output: URL) throws {
    let context = try makeContext(data: nil, bytesPerRow: 0)
    timeline[0].draw(in: context, images: images, time: 2.8)
    guard let poster = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw FilmError.encodingFailed }
    CGImageDestinationAddImage(destination, poster, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw FilmError.encodingFailed }
}

private func encode(images: [String: CGImage], to output: URL) async throws {
    let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = true
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_450_000]
    ])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? FilmError.encodingFailed }
    writer.startSession(atSourceTime: .zero)
    var frame: Int64 = 0
    for shot in timeline {
        for index in 0..<(shot.seconds * Int(fps)) {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? FilmError.encodingFailed }
                try await Task.sleep(for: .milliseconds(5))
            }
            var next: CVPixelBuffer?
            guard let pool = adapter.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &next) == kCVReturnSuccess,
                  let buffer = next else { throw FilmError.encodingFailed }
            CVPixelBufferLockBaseAddress(buffer, [])
            do {
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                let context = try makeContext(data: CVPixelBufferGetBaseAddress(buffer), bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
                shot.draw(in: context, images: images, time: CGFloat(index) / CGFloat(fps))
            }
            guard adapter.append(buffer, withPresentationTime: CMTime(value: frame, timescale: fps)) else {
                throw writer.error ?? FilmError.encodingFailed
            }
            frame += 1
        }
    }
    writer.endSession(atSourceTime: CMTime(value: frame, timescale: fps))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? FilmError.encodingFailed }
}

@main
enum EncodeOverview {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            fputs("Usage: encode-overview CAPTURE_DIR OUTPUT_DIR\n", stderr)
            exit(EXIT_FAILURE)
        }
        let captures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        var images: [String: CGImage] = [:]
        for name in Set(timeline.compactMap(\.image)) {
            images[name] = try readImage(captures.appendingPathComponent(name + ".png"))
        }
        images["shiphook-icon"] = try readImage(output.appendingPathComponent("shiphook-icon.png"))
        try writePoster(images: images, to: output.appendingPathComponent("overview.jpg"))
        try await encode(images: images, to: output.appendingPathComponent("overview.mp4"))

        var elapsed = 0
        let captions = timeline.map { shot in
            let start = elapsed
            elapsed += shot.seconds
            let chapter = shot.chapter.map { "NOTE CHAPTER \($0)\n\n" } ?? ""
            return "\(chapter)\(timecode(start)) --> \(timecode(elapsed))\n\(shot.caption)\n"
        }.joined(separator: "\n")
        try ("WEBVTT\n\n" + captions).write(to: output.appendingPathComponent("overview.vtt"),
                                                  atomically: true, encoding: .utf8)
    }
}
