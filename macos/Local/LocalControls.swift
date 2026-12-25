import SwiftUI

extension View {
    func dashboardCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return background {
            shape.fill(XDialPalette.surface)
                .shadow(color: XDialPalette.textPrimary.opacity(0.045), radius: 8, y: 3)
        }.overlay { shape.strokeBorder(XDialPalette.divider.opacity(0.65)).allowsHitTesting(false) }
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
                        in: Capsule())
            .contentShape(Rectangle())
            .pressFeedback(configuration.isPressed)
    }
}

private struct SegmentStyle: ButtonStyle {
    let selected: Bool
    let prominent: Bool
    let indicator: Namespace.ID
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
        .frame(maxWidth: .infinity, minHeight: prominent ? 30 : 25)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill)
                    .matchedGeometryEffect(id: "selection", in: indicator)
            }
        }
        .contentShape(Rectangle())
        .pressFeedback(configuration.isPressed)
    }
}

/// Keep the selected route readable while editing is locked during a connection.
struct LocalSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [(Value, String)]
    @Namespace private var indicator
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { value, label in
                let selected = selection == value
                Button(label) { selection = value }
                    .lineLimit(1).truncationMode(.middle).help(label)
                    .buttonStyle(SegmentStyle(selected: selected, prominent: prominent, indicator: indicator))
                    .accessibilityLabel("\(title) · \(label)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .interactionMotion(LocalMotion.selection, value: selection)
        .padding(3)
        .background(XDialPalette.canvas,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(XDialPalette.divider.opacity(enabled ? 0.9 : 0.45))
        }
    }
}

struct LocalIconButton: View {
    let symbol: String
    let label: String
    var active = false
    var rotation: Double = 0
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .rotationEffect(.degrees(rotation))
                .contentTransition(.opacity)
                .interactionMotion(LocalMotion.release, value: symbol)
                .frame(width: 28, height: 26)
                .foregroundStyle(active ? XDialPalette.selection : XDialPalette.textSecondary)
                .background(active ? XDialPalette.selection.opacity(0.11) :
                            hover ? XDialPalette.divider.opacity(0.6) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(LocalPressStyle(scale: 0.89))
        .interactionMotion(LocalMotion.hover, value: hover)
        .interactionMotion(LocalMotion.release, value: active)
        .help(label).accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

struct LocalDivider: View {
    var body: some View {
        Rectangle().fill(XDialPalette.divider.opacity(0.85)).frame(height: 1)
    }
}

struct DashboardIcon: View {
    let symbol: String
    var color: Color = XDialPalette.accent
    var size: CGFloat = 38

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(color).frame(width: size, height: size)
            .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: size * 0.31, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct DashboardBadge: View {
    let title: String
    var symbol: String? = nil
    var color: Color = XDialPalette.accent

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(color)
        .padding(.horizontal, 10).frame(height: 24)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct DashboardEmpty: View {
    let symbol: String
    let title: String
    var detail: String = ""

    var body: some View {
        VStack(spacing: 9) {
            DashboardIcon(symbol: symbol, size: 46)
            Text(title).font(.system(size: 15, weight: .semibold))
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12)).foregroundStyle(XDialPalette.textSecondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DashboardNote: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "info.circle").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11)).lineSpacing(2)
        .foregroundStyle(XDialPalette.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 5)
    }
}
