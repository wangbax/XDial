import SwiftUI

// Scope animations to interaction state. A dashboard-wide transaction would
// also animate the live samples, timers and the log's once-a-second refresh.
enum LocalMotion {
    static let hover = Animation.easeOut(duration: 0.13)
    static let press = Animation.easeOut(duration: 0.075)
    static let release = Animation.smooth(duration: 0.18)
    static let selection = Animation.snappy(duration: 0.21, extraBounce: 0)
    static let disclosure = Animation.smooth(duration: 0.23)
    static let panel = Animation.smooth(duration: 0.27)
}

private struct InteractionMotion<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct PressFeedback: ViewModifier {
    let pressed: Bool
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let down = enabled && pressed
        content
            .scaleEffect(down && !reduceMotion ? scale : 1)
            .opacity(down ? 0.74 : 1)
            .interactionMotion(down ? LocalMotion.press : LocalMotion.release, value: down)
            .contentShape(Rectangle())
    }
}

struct LocalPressStyle: ButtonStyle {
    var scale: CGFloat = 0.965

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressFeedback(configuration.isPressed, scale: scale)
    }
}

// Animate only arriving content. Departing diagnostics must tear down their
// tasks immediately, and the system owns sheet focus and dismissal.
private struct DashboardEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        let ready = appeared || reduceMotion
        content
            .opacity(ready ? 1 : 0.35)
            .offset(y: ready ? 0 : 7)
            .interactionMotion(LocalMotion.release, value: appeared)
            .onAppear { appeared = true }
    }
}

extension View {
    func interactionMotion<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(InteractionMotion(animation: animation, value: value))
    }

    func pressFeedback(_ pressed: Bool, scale: CGFloat = 0.965) -> some View {
        modifier(PressFeedback(pressed: pressed, scale: scale))
    }

    func dashboardEntrance() -> some View {
        modifier(DashboardEntrance())
    }
}
