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
    private var awaitingTermination = false
    private var terminationApproved = false

    static func main() {
        let app = NSApplication.shared
        let delegate = LocalApplication()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        dock.activationRequested = { [weak self] in self?.showWindow() }
        installKeyboardCommands()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        model.stateChanged = { [weak self] in self?.updateMenu() }
        model.loginRequested = { [weak self] in self?.showWindow() }
        VPNClientIdentity.configure()
        model.readV2Ray()
        model.loadCompany()
        updateMenu()
        showWindow()
    }

    private func installKeyboardCommands() {
        let bar = NSMenu()
        let app = NSMenu(title: "XDial")
        app.addItem(withTitle: "关闭面板", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "退出 XDial", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "XDial", action: nil, keyEquivalent: "").submenu = app
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        bar.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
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
        menu.autoenablesItems = false
        menu.addItem(withTitle: "显示 XDial 控制面板", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(.separator())
        if running {
            menu.addItem(withTitle: "复制 SOCKS5h 地址", action: #selector(copySOCKS), keyEquivalent: "")
            menu.addItem(withTitle: "复制 HTTP 地址", action: #selector(copyHTTP), keyEquivalent: "")
        }
        menu.addItem(withTitle: model.actionTitle, action: #selector(toggle), keyEquivalent: "").isEnabled = !model.busy
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 XDial", action: #selector(quit), keyEquivalent: "q")
        for entry in menu.items where !entry.isSeparatorItem { entry.target = self }
        item.menu = menu
    }

    @objc private func showWindow() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 708),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            panel.title = "XDial"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.titlebarSeparatorStyle = .none
            panel.isMovableByWindowBackground = true
            panel.backgroundColor = XDialPalette.canvasNSColor
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: LocalProxyView(model: model) { [weak panel] pinned in
                panel?.level = pinned ? .floating : .normal
            })
            panel.contentMinSize = NSSize(width: 860, height: 566)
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
        guard !model.busy else { return }
        if model.running { model.stop() } else { model.start() }
        if model.useTUN || model.message != nil || model.showVPNLogin || (!model.locked && !model.canStart) { showWindow() }
    }
    @objc private func copySOCKS() { model.copyAddress("socks5h") }
    @objc private func copyHTTP() { model.copyAddress("http") }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationApproved { return .terminateNow }
        guard !awaitingTermination else { return .terminateCancel }
        // As in XDialApp, leave AppKit's nested quit loop so MainActor can
        // finish the pending operation, then request the final exit once.
        awaitingTermination = true
        Task {
            terminationApproved = await model.prepareForTermination()
            awaitingTermination = false
            if terminationApproved { sender.terminate(nil) } else { showWindow() }
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.dismiss()
    }
}
