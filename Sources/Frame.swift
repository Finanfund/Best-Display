import AppKit
import Wallpaper
import Darwin
import ScreenCaptureKit

// Guard the optional framework before making any calls into its Swift ABI.
enum FrameSupport {
    static let available: Bool = {
        guard #available(macOS 26, *),
              let lib = dlopen("/System/Library/PrivateFrameworks/Wallpaper.framework/Wallpaper", RTLD_LAZY | RTLD_LOCAL)
        else { return false }
        let symbols: [String] = [
            "$s9Wallpaper0A16DisplayAssertionC9displayID10attributesACs6UInt32V_AA0aB10AttributesVtYaKcfCTu",
            "$s9Wallpaper0A16DisplayAssertionC5layerSo7CALayerCvg",
            "$s9Wallpaper0A17DisplayAttributesV11screenSaverACvgZ",
            "$s9Wallpaper0A25PresentationModeAssertionC08takeIdleD007displayD0ACXDAA0a7DisplayD0C_tYaKFZTu"
        ]
        return symbols.allSatisfy { dlsym(lib, $0) != nil }
    }()

    // A normal idle assertion can return a blank layer for the system default
    // wallpaper. Ask for an independent, live screen-saver preview instead.
    static func background(for id: ID) async throws -> WallpaperDisplayAssertion {
        if #available(macOS 27, *),
           dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                 "$s9Wallpaper0A17DisplayAttributesV_9isPreviewAcA11ContentTypeO_SbtcfC") != nil,
           let preview = try? await WallpaperDisplayAssertion(displayID: id,
               attributes: WallpaperDisplayAttributes(.screenSaver, isPreview: true)) {
            return preview
        }
        return try await WallpaperDisplayAssertion(displayID: id, attributes: .screenSaver)
    }

    static func permits(_ id: ID, builtin: Bool, state: Topology, starting: Bool) -> Bool {
        let usable = (starting ? state.awake : state.active.intersection(state.online)).subtracting(state.mirrors)
        return builtin && usable.contains(id) && !usable.subtracting([id]).isEmpty
    }

    // A single point of contact gives WindowServer no shared edge for cursor travel.
    // Keep configured Hot Corners clear, without reading or intercepting mouse events.
    static func separated(_ a: CGRect, _ b: CGRect) -> Bool {
        let dx = min(a.maxX,b.maxX) - max(a.minX,b.minX)
        let dy = min(a.maxY,b.maxY) - max(a.minY,b.minY)
        return dx < 0 || dy < 0 || (dx == 0 && dy == 0)
    }

    static func position(size: CGSize, externals: [CGRect], hot: Set<String>) -> CGPoint? {
        let corners = ["bl", "br", "tl", "tr"]
        for corner in corners.filter({ !hot.contains($0) }) + corners.filter({ hot.contains($0) }) {
            for screen in externals {
                let x = corner.last == "l" ? screen.minX - size.width : screen.maxX
                let y = corner.first == "b" ? screen.maxY : screen.minY - size.height
                let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                if externals.allSatisfy({ separated(rect, $0) }) { return rect.origin }
            }
        }
        return nil
    }
}

private final class FrameLayout {
    private var original: [ID: CGPoint]?
    private var applied: [ID: CGPoint]?
    private var updating = false
    private let id: ID
    init(_ id: ID) { self.id = id }

    private func move(_ origins: [ID: CGPoint]) throws {
        var ref: CGDisplayConfigRef?
        let failure = DisplayError("无法调整画框位置。")
        guard CGBeginDisplayConfiguration(&ref) == .success, let ref else { throw failure }
        for (display, point) in origins {
            guard CGConfigureDisplayOrigin(ref, display, Int32(point.x), Int32(point.y)) == .success else {
                CGCancelDisplayConfiguration(ref)
                throw failure
            }
        }
        guard CGCompleteDisplayConfiguration(ref, .init(rawValue: 0)) == .success else { throw failure }
    }

    func arrange() throws {
        guard !updating else { return }
        let state = try Topology.read()
        guard FrameSupport.permits(id, builtin: CGDisplayIsBuiltin(id) != 0, state: state, starting: false)
        else { throw DisplayError("已失去外屏连接。") }
        let others = state.active.subtracting(state.mirrors).subtracting([id]).sorted()
        let main = CGMainDisplayID()
        guard let base = others.contains(main) ? main : others.first else { return }
        let panel = CGDisplayBounds(id)
        if main != id && others.allSatisfy({ FrameSupport.separated(panel, CGDisplayBounds($0)) }) { return }
        let offset = CGDisplayBounds(base).origin
        let ordered = [base] + others.filter { $0 != base }
        let external = ordered.map { CGDisplayBounds($0).offsetBy(dx: -offset.x, dy: -offset.y) }
        let hot = Set(["tl","tr","bl","br"].filter {
            let key = "wvous-\($0)-corner" as CFString
            return (CFPreferencesCopyAppValue(key, "com.apple.dock" as CFString) as? NSNumber)?.intValue ?? 0 > 1
        })
        guard let destination = FrameSupport.position(size: panel.size, externals: external, hot: hot)
        else { throw DisplayError("没有可用的画框位置。") }
        let previous = Dictionary(uniqueKeysWithValues: (others + [id]).map { ($0, CGDisplayBounds($0).origin) })
        var next = Dictionary(uniqueKeysWithValues: zip(ordered,external.map(\.origin)))
        next[id] = destination
        updating = true
        defer { updating = false }
        try move(next)
        if original == nil { original = previous }
        applied = next
        guard others.allSatisfy({ FrameSupport.separated(CGDisplayBounds(id), CGDisplayBounds($0)) })
        else { throw DisplayError("系统未能分隔画框和桌面。") }
    }

    func restore() {
        guard let original, let applied, let state = try? Topology.read(),
              state.active.subtracting(state.mirrors) == Set(original.keys),
              applied.allSatisfy({ CGDisplayBounds($0.key).origin == $0.value }) else { return }
        try? move(original)
    }
}

private final class CanvasWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class PictureFrame {
    private var window: CanvasWindow?
    private var overlay: CanvasWindow?
    private let layout: FrameLayout
    private var still: CALayer?
    private var lastMinute = -1
    private var display: WallpaperDisplayAssertion?
    private var presentation: WallpaperPresentationModeAssertion?
    private var controllers: [NSViewController] = []
    private var top: NSLayoutConstraint?
    private var timer: Timer?
    private var lastClockKey = ""
    let id: ID
    var onInvalid: (() -> Void)?

    init(id: ID) { self.id = id; layout = FrameLayout(id) }

    private func screen(starting: Bool) -> NSScreen? {
        guard let state = try? Topology.read(),
              FrameSupport.permits(id, builtin: CGDisplayIsBuiltin(id) != 0, state: state, starting: starting)
        else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    func show() async throws {
        let unavailable = DisplayError("内屏画框需要开盖，并连接一台独立的外屏。")
        guard FrameSupport.available, screen(starting: true) != nil else { throw unavailable }
        try layout.arrange()
        try await Task.sleep(for: .milliseconds(250))
        guard screen(starting: true) != nil else { throw unavailable }
        let assertion = try await FrameSupport.background(for: id)
        guard screen(starting: true) != nil else { throw unavailable }
        // Use only the display-scoped presentation. No global idle/lock request.
        let idle = try await WallpaperPresentationModeAssertion.takeIdleAssertion(displayAssertion: assertion)
        guard let target = screen(starting: true) else { throw unavailable }
        let panel = CanvasWindow(contentRect: target.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let surface = NSView(frame: NSRect(origin: .zero, size: target.frame.size))
        surface.wantsLayer = true
        surface.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = surface
        assertion.layer.frame = surface.bounds
        assertion.layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        surface.layer?.addSublayer(assertion.layer)
        display = assertion
        presentation = idle
        window = panel
        // Keep the native clock in a separate transparent window. Snapshots
        // target only the app's background window, never the clock or desktop.
        let clock = CanvasWindow(contentRect: target.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        clock.backgroundColor = .clear
        clock.isOpaque = false
        clock.ignoresMouseEvents = true
        clock.hasShadow = false
        clock.hidesOnDeactivate = false
        clock.animationBehavior = .none
        clock.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        clock.collectionBehavior = panel.collectionBehavior
        clock.contentView?.appearance = NSAppearance(named: .darkAqua)
        overlay = clock
        try refreshClock(force: true)
        panel.setFrame(target.frame, display: true)
        panel.orderFrontRegardless()
        clock.setFrame(target.frame, display: true)
        clock.orderFrontRegardless()
        guard reconcile() else { throw unavailable }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.window != nil else { return }
                if !self.reconcile() { self.onInvalid?(); return }
                let minute = Int(Date().timeIntervalSince1970 / 60)
                if minute != self.lastMinute, let clock = self.controllers.last {
                    BDTickClock(clock)
                    self.lastMinute = minute
                }
                try? self.refreshClock(force: false)
            }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refreshClock(force: Bool) throws {
        guard let surface = overlay?.contentView else { return }
        let values = ["ClockFontIdentifier", "ClockFontWeight", "ShowClock"]
            .map { String(describing: CFPreferencesCopyAppValue($0 as CFString, "com.apple.loginwindow" as CFString)) }
        let saver = CFPreferencesCopyValue("showClock" as CFString, "com.apple.screensaver" as CFString,
                                           kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? Bool
        let key = values.joined() + String(describing: saver) + Locale.autoupdatingCurrent.identifier
        guard force || lastClockKey != key else { return }
        guard let views = BDClockControllers() else { throw DisplayError("系统日期和时钟组件不可用。") }
        lastClockKey = key
        controllers.forEach { $0.view.removeFromSuperview() }
        controllers = []
        top = nil
        guard saver != false, views.count == 2 else { return }
        controllers = views
        let date = views[0].view, clock = views[1].view
        for view in [date, clock] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
            view.centerXAnchor.constraint(equalTo: surface.centerXAnchor).isActive = true
        }
        let anchor = date.topAnchor.constraint(equalTo: surface.topAnchor, constant: max(34, surface.bounds.height * 0.07))
        top = anchor
        NSLayoutConstraint.activate([anchor, clock.topAnchor.constraint(equalTo: date.bottomAnchor, constant: -2)])
        surface.layoutSubtreeIfNeeded()
    }

    func reconcile() -> Bool {
        guard let panel = window, let target = screen(starting: false) else {
            window?.orderOut(nil)
            overlay?.orderOut(nil)
            return false
        }
        do { try layout.arrange() } catch { return false }
        if panel.frame != target.frame {
            panel.setFrame(target.frame, display: true, animate: false)
        }
        if overlay?.frame != target.frame { overlay?.setFrame(target.frame, display: true, animate: false) }
        top?.constant = max(34, target.frame.height * 0.07)
        return true
    }

    func setFrozen(_ freeze: Bool) async throws {
        guard #available(macOS 14.4, *), let panel = window, let surface = panel.contentView?.layer
        else { throw DisplayError("此系统暂不支持定格。") }
        if freeze {
            let content = try await SCShareableContent.currentProcess
            guard window === panel, let own = content.windows.first(where: {
                $0.windowID == CGWindowID(panel.windowNumber)
            }) else { throw DisplayError("无法读取画框背景。") }
            let filter = SCContentFilter(desktopIndependentWindow: own)
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = false
            let size = panel.convertToBacking(panel.frame).size
            config.width = Int(size.width)
            config.height = Int(size.height)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard window === panel else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let layer = CALayer()
            layer.frame = surface.bounds
            layer.autoresizingMask = [.layerHeightSizable, .layerWidthSizable]
            layer.contentsGravity = .resizeAspectFill
            layer.contents = image
            surface.addSublayer(layer)
            still = layer
            display?.layer.removeFromSuperlayer()
            CATransaction.commit()
            presentation = nil
            display = nil
        } else {
            let next = try await FrameSupport.background(for: id)
            guard window === panel, screen(starting: false) != nil else { return }
            let idle = try await WallpaperPresentationModeAssertion.takeIdleAssertion(displayAssertion: next)
            guard window === panel, screen(starting: false) != nil else { return }
            next.layer.frame = surface.bounds
            next.layer.autoresizingMask = [.layerHeightSizable, .layerWidthSizable]
            surface.addSublayer(next.layer)
            display = next
            presentation = idle
            still?.removeFromSuperlayer()
            still = nil
        }
    }

    func close() {
        still?.removeFromSuperlayer()
        still = nil
        timer?.invalidate()
        timer = nil
        overlay?.orderOut(nil)
        overlay = nil
        window?.orderOut(nil)
        controllers.forEach { $0.view.removeFromSuperview() }
        controllers = []
        top = nil
        display?.layer.removeFromSuperlayer()
        window = nil
        presentation = nil
        display = nil
        layout.restore()
    }
}
