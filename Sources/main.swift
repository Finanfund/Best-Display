import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = DisplayStore()
    private final class MenuPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
    private let panel = MenuPanel(contentRect: .zero, styleMask: [.borderless],
                                  backing: .buffered, defer: false)
    private lazy var host = NSHostingView(rootView: DisplayPanel(store: store))
    private var targetID: NSNumber?
    private var trailing: CGFloat = 48
    private var observation: AnyCancellable?
    private var settle: Task<Void, Never>?
    private var item: NSStatusItem?
    private var refresh: Timer?
    private var wantsPanel = false
    private var outsideClick: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Best Display")
                ?? NSImage(systemSymbolName: "display", accessibilityDescription: "Best Display")
            button.image?.isTemplate = true
            button.toolTip = "Best Display"
            button.target = self
            button.sendAction(on: .leftMouseDown)
            button.action = #selector(togglePanel)
        }
        store.start()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 20
        backdrop.layer?.masksToBounds = true
        host.sizingOptions = [.intrinsicContentSize]
        backdrop.addSubview(host)
        panel.contentView = backdrop
        observation = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.positionPanel() }
        }
        store.closePanel = { [weak self] in self?.hidePanel() }
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changed),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        if CommandLine.arguments.contains("--picture-frame") {
            store.toggleFrame(returnToOff: CommandLine.arguments.contains("--return-off"))
        }
    }

    @objc private func togglePanel() {
        if wantsPanel {
            hidePanel()
        } else {
            wantsPanel = true
            store.reload()
            store.lights.setOpen(true, monitors: store.monitors)
            NSApp.activate(ignoringOtherApps: true)
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? item?.button?.window?.screen
            targetID = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            if let screen { trailing = screen.frame.maxX - mouse.x }
            positionPanel()
            panel.makeKeyAndOrderFront(nil)
            // Other applications and the desktop only. AppKit dispatches the
            // status item, panel controls and native menu clicks to us locally.
            outsideClick = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, self.wantsPanel else { return }
                // The system menu bar can forward this same mouse-down to
                // the status item. Let its action own the entire click.
                let point = NSEvent.mouseLocation
                if event.type == .leftMouseDown, let button = self.item?.button, let window = button.window {
                    let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
                    if rect.insetBy(dx: -2, dy: -2).contains(point) { return }
                    if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
                       point.y >= screen.frame.maxY - NSStatusBar.system.thickness - 2,
                       abs(screen.frame.maxX - self.trailing - point.x) <= rect.width / 2 + 2 { return }
                }
                self.hidePanel()
            }
        }
    }

    private func hidePanel() {
        if let outsideClick {
            NSEvent.removeMonitor(outsideClick)
            self.outsideClick = nil
        }
        wantsPanel = false
        store.lights.setOpen(false, monitors: store.monitors)
        settle?.cancel()
        panel.orderOut(nil)
    }

    private func positionPanel() {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let candidates = NSScreen.screens.filter {
            guard store.frameActive, let n = $0.deviceDescription[key] as? NSNumber else { return true }
            return CGDisplayIsBuiltin(n.uint32Value) == 0
        }
        guard wantsPanel, let screen = candidates.first(where: {
            ($0.deviceDescription[key] as? NSNumber) == targetID
        }) ?? candidates.first else { return }
        targetID = screen.deviceDescription[key] as? NSNumber
        let button = item?.button
        if let button, let window = button.window {
            let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            if screen.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)),
               abs(screen.frame.maxY - anchor.maxY) < 12 {
                trailing = screen.frame.maxX - anchor.midX
            }
        }
        let layout = PanelLayout(visible: screen.visibleFrame,
                                 menuBottom: screen.frame.maxY - max(NSStatusBar.system.thickness, screen.safeAreaInsets.top),
                                 centerX: screen.frame.maxX - trailing)
        if host.rootView.available != layout.area.size {
            host.rootView = DisplayPanel(store: store, available: layout.area.size)
        }
        host.layoutSubtreeIfNeeded()
        let frame = layout.frame(height: host.fittingSize.height)
        if frame != panel.frame { panel.setFrame(frame, display: true, animate: false) }
        host.frame = CGRect(origin: .zero, size: frame.size)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    @objc private func changed() {
        store.checkFrame()
        // Screen bounds and the menu bar's new anchor can arrive on different turns.
        positionPanel()
        settle?.cancel()
        if wantsPanel {
            settle = Task { @MainActor [weak self] in
                for ms in [80, 220, 600, 900] {
                    do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
                    self?.positionPanel()
                }
            }
        }
        refresh?.invalidate()
        refresh = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.store.screenChanged()
                self?.positionPanel()
            }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
