import SwiftUI

extension View {
    func glassSection() -> some View {
        self
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(0.1))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.08), radius: 18, y: 10)
    }
}

struct GlassActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(configuration.isPressed ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(.thickMaterial))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(configuration.isPressed ? 0.26 : 0.14))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(configuration.isPressed ? 0.04 : 0.1), radius: 10, y: 6)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

struct ShipHookTargetPicker: View {
    struct Target: Identifiable {
        let id: String
        let name: String
        let scheme: String?
        let branch: String?
        var needsConnection = false

        var detail: String {
            [scheme == name ? nil : scheme, branch].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    let current: Target
    let targets: [Target]
    var fillsWidth = false
    var isBusy = false
    let select: (String) -> Void
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 7) {
                Text("Target").font(.caption).foregroundStyle(.secondary)
                Text(current.name).font(.caption.weight(.semibold)).lineLimit(1)
                if fillsWidth { Spacer(minLength: 0) }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.055), in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Build Target")
        .accessibilityValue(current.name)
        .help("Switch Xcode targets")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Build Targets").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 7)
                if isBusy {
                    Label("Finish the current operation to switch targets.", systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(targets) { target in targetRow(target) }
                    }
                }
                .frame(height: CGFloat(min(targets.count, 5)) * 44)
            }
            .padding(10)
            .frame(width: 300)
        }
    }

    private func targetRow(_ target: Target) -> some View {
        let selected = target.id == current.id
        return Button {
            isPresented = false
            if !selected { select(target.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "app").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name).font(.callout.weight(.medium)).lineLimit(1)
                    if !target.detail.isEmpty {
                        Text(target.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                } else if target.needsConnection {
                    Text("Connect…").font(.caption).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 41)
            .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy && !selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(target.name)
    }
}
