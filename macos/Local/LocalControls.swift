import SwiftUI

extension View {
    func localSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return background(XDialPalette.surface, in: shape)
            .overlay { shape.strokeBorder(XDialPalette.divider.opacity(0.7)) }
    }
}

struct LocalActionStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = prominent ? XDialPalette.surface : XDialPalette.accent
        let fill = prominent ? XDialPalette.primaryAction : XDialPalette.accent.opacity(0.09)
        return configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(enabled ? ink : XDialPalette.disabled)
            .padding(.horizontal, prominent ? 18 : 12)
            .frame(height: prominent ? 34 : 28)
            .background(enabled ? fill : XDialPalette.divider.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct SegmentStyle: ButtonStyle {
    let selected: Bool
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = prominent ? XDialPalette.surface : XDialPalette.selection
        let fill = prominent ? XDialPalette.selection : XDialPalette.selection.opacity(0.13)
        return HStack(spacing: 3) {
            if selected && !prominent {
                Image(systemName: "checkmark").font(.caption2.bold()).accessibilityHidden(true)
            }
            configuration.label
        }
        .font(.system(size: 12).weight(selected ? .semibold : .regular))
        .foregroundStyle(selected ? ink : (enabled ? XDialPalette.textSecondary : XDialPalette.disabled))
        .frame(maxWidth: .infinity, minHeight: prominent ? 28 : 24)
        .background(selected ? fill : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

/// Keep the selected route readable while editing is locked during a connection.
struct LocalSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [(Value, String)]
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { value, label in
                let selected = selection == value
                Button(label) { selection = value }
                    .buttonStyle(SegmentStyle(selected: selected, prominent: prominent))
                    .accessibilityLabel("\(title) · \(label)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(XDialPalette.canvas,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(XDialPalette.divider.opacity(enabled ? 0.9 : 0.45))
        }
    }
}

struct LocalIconButton: View {
    let symbol: String
    let label: String
    var active = false
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .foregroundStyle(active ? XDialPalette.selection : XDialPalette.textSecondary)
                .background(active ? XDialPalette.selection.opacity(0.11) :
                            hover ? XDialPalette.divider.opacity(0.6) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

struct LocalDivider: View {
    var body: some View {
        Rectangle().fill(XDialPalette.divider.opacity(0.85)).frame(height: 1)
    }
}
