import AppKit
import OSLog
import SwiftUI

func appLog(_ message: String) {
    Logger().error("\(message, privacy: .private)")
}

@main
@MainActor
final class LocalApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = LocalProxyModel()
    private let dock = SettingsDockProxyCoordinator.shared
    private var item: NSStatusItem!
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = LocalApplication()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        dock.activationRequested = { [weak self] in self?.showWindow() }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        model.stateChanged = { [weak self] in self?.updateMenu() }
        model.readV2Ray()
        model.loadCompany()
        updateMenu()
        showWindow()
    }

    private func updateMenu() {
        let running = model.running
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: true) { rect in
            RotaryDial.withGrid(in: rect, flipped: true) {
                if running {
                    RotaryDial.fillDiscWithCutouts(ink: .black)
                } else {
                    RotaryDial.strokeRing(ink: .black.withAlphaComponent(RotaryDial.idleOpacity))
                    RotaryDial.fillHoles(ink: .black) { _ in RotaryDial.idleOpacity }
                }
            }
            return true
        }
        image.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = running ? "XDial · \(model.useTUN ? "TUN · " : "")\(model.address)" : "XDial"
        let menu = NSMenu()
        menu.addItem(withTitle: "显示 XDial 控制面板", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(.separator())
        if running {
            menu.addItem(withTitle: "复制 SOCKS5h 地址", action: #selector(copySOCKS), keyEquivalent: "")
            menu.addItem(withTitle: "复制 HTTP 地址", action: #selector(copyHTTP), keyEquivalent: "")
        }
        menu.addItem(withTitle: model.actionTitle, action: #selector(toggle), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 XDial", action: #selector(quit), keyEquivalent: "q")
        for entry in menu.items where !entry.isSeparatorItem { entry.target = self }
        item.menu = menu
    }

    @objc private func showWindow() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 770, height: 740),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                 backing: .buffered, defer: false)
            panel.title = "XDial"
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: LocalProxyView(model: model))
            panel.contentMinSize = NSSize(width: 700, height: 600)
            panel.center()
            window = panel
        }
        dock.present()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        dock.dismiss()
        window?.contentView = nil
        window = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    @objc private func toggle() {
        if model.running { model.stop() } else { model.start() }
        if model.useTUN || model.message != nil || model.showVPNLogin || (!model.locked && !model.canStart) { showWindow() }
    }
    @objc private func copySOCKS() { model.copyAddress("socks5h") }
    @objc private func copyHTTP() { model.copyAddress("http") }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.applyingProxy else { return .terminateCancel }
        model.stop()
        if model.running {
            showWindow()
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.dismiss()
    }
}
