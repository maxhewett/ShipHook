import AppKit
import SwiftUI

@MainActor
final class MenuBarStatus: ObservableObject {
    enum Style {
        case shipHook
        case developer

        var title: String { self == .shipHook ? "ShipHook" : "ShipHook Developer" }
        var assetPrefix: String { self == .shipHook ? "LaunchHookMenuBar" : "DeveloperMenuBar" }
        var steadyActivityFrame: Int { self == .shipHook ? 5 : 2 }

        var sequence: [(index: Int, milliseconds: Int64)] {
            switch self {
            case .shipHook:
                [(0, 240), (1, 80), (2, 80), (3, 80), (4, 80), (5, 180), (4, 80), (3, 80), (2, 80), (1, 80)]
            case .developer:
                [(0, 200), (1, 80), (2, 150), (3, 90), (4, 80), (5, 160), (6, 90), (7, 90)]
            }
        }
    }

    @Published private(set) var image: NSImage
    @Published private(set) var activity: String?
    let title: String

    private let idleImage: NSImage
    private let steadyActivityImage: NSImage
    private let frames: [(image: NSImage, duration: Duration)]
    private var animation: Task<Void, Never>?
    private var displayOptionsObserver: NSObjectProtocol?
    private var reduceMotion: Bool

    init(style: Style) {
        title = style.title
        let idle = Self.templateImage(named: style.assetPrefix + "Light")
            ?? NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        idle.isTemplate = true
        idleImage = idle
        image = idle

        let sequence = style.sequence
        let frameCount = (sequence.map(\.index).max() ?? 0) + 1
        let images = (0..<frameCount).map {
            Self.templateImage(named: style.assetPrefix + "Frame\($0)")
        }
        frames = sequence.map { (images[$0.index] ?? idle, .milliseconds($0.milliseconds)) }
        steadyActivityImage = images[style.steadyActivityFrame] ?? idle
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        displayOptionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                guard self.reduceMotion != reduceMotion else { return }
                self.reduceMotion = reduceMotion
                self.updateAnimation()
            }
        }
    }

    deinit {
        animation?.cancel()
        if let displayOptionsObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(displayOptionsObserver)
        }
    }

    func setActivity(_ activity: String?) {
        guard self.activity != activity else { return }
        let wasActive = self.activity != nil
        self.activity = activity
        if wasActive != (activity != nil) { updateAnimation() }
    }

    private func updateAnimation() {
        animation?.cancel()
        animation = nil
        guard activity != nil else {
            image = idleImage
            return
        }
        if reduceMotion {
            image = steadyActivityImage
            return
        }

        animation = Task { [weak self, frames] in
            while !Task.isCancelled {
                for frame in frames {
                    guard !Task.isCancelled, self != nil else { return }
                    self?.image = frame.image
                    do {
                        try await Task.sleep(for: frame.duration)
                    } catch {
                        return
                    }
                }
            }
        }
    }

    private static func templateImage(named name: String) -> NSImage? {
        guard let image = NSImage(named: NSImage.Name(name))?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }
}

struct ShipHookMenuBar<Content: View>: Scene {
    @ObservedObject var status: MenuBarStatus
    @ViewBuilder let menu: (String?) -> Content

    var body: some Scene {
        let activity = status.activity
        let title = activity.map { "\(status.title), \($0)" } ?? status.title
        MenuBarExtra {
            menu(activity)
        } label: {
            Image(nsImage: status.image)
                .accessibilityLabel(title)
                .help(title)
        }
    }
}
