import AppKit
import SwiftUI
precondition(LuminanceDDC.packet() == [0x82, 0x01, 0x10, 0xac])
precondition(LuminanceDDC.packet(45) == [0x84, 3, 0x10, 0, 45, 0x85])
var vcp: [UInt8] = [0x6e, 0x88, 0x02, 0, 0x10, 0, 0, 100, 0, 48]
vcp.append(vcp.reduce(0x50, ^))
precondition(LuminanceDDC.parse(vcp)?.level == 0.48)
vcp[10] ^= 0x04
precondition(LuminanceDDC.parse(vcp) == nil)
vcp[3] = 1
vcp[10] = vcp.prefix(10).reduce(0x50, ^)
precondition(LuminanceDDC.parse(vcp) == nil)
precondition(LuminanceDDC.parse([UInt8](repeating: 0, count: 11)) == nil)
print("PASS luminance DDC commands, unsupported feature and invalid response")
let single = Topology(active: [1], online: [1, 2], awake: [1], mirrors: [])
precondition(!single.canDisable(1) && !single.canDisable(2))
let pair = Topology(active: [1,2], online: [1,2], awake: [1,2], mirrors: [])
precondition(pair.canDisable(1) && pair.canDisable(2))
let mirror = Topology(active: [1,2], online: [1,2], awake: [1,2], mirrors: [1,2])
precondition(!mirror.canDisable(1))
precondition(FrameSupport.permits(1, builtin: true, state: pair, starting: true))
precondition(!FrameSupport.permits(1, builtin: false, state: pair, starting: true))
precondition(!FrameSupport.permits(1, builtin: true, state: single, starting: false))
precondition(!FrameSupport.permits(1, builtin: true, state: mirror, starting: true))
print("System screen saver bridge:", FrameSupport.available)
let outside = CGRect(x: 0, y: 0, width: 1600, height: 900)
let inside = CGRect(x: -1280, y: 220, width: 1280, height: 832)
precondition(!FrameSupport.separated(inside, outside))
let isolated = FrameSupport.position(size: inside.size, externals: [outside], hot: ["tl","br","tr"])
precondition(isolated == CGPoint(x: -1280,y: 900))
precondition(FrameSupport.separated(CGRect(origin: isolated!,size: inside.size),outside))
let secondary = outside.offsetBy(dx: -1600,dy: 0)
let multiple = FrameSupport.position(size: inside.size, externals: [outside, secondary], hot: ["br"])
precondition(multiple == CGPoint(x: -2880,y: 900))
precondition(FrameSupport.position(size: inside.size, externals: [], hot: []) == nil)
print("PASS disjoint screen edges and hot corner preference")
let size = Resolution(width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160)
precondition(size.hidpi && Choice(size, 59.94).rate == "59.94 Hz")
precondition(Choice(size, 59.94) != Choice(size, 60) && Choice(size, 0).rate == "系统自动")
precondition(!Resolution(width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080).hidpi)
let live = try Topology.read()
print("Switch available:", Bridge.toggle != nil, "List:", Bridge.knownIDs())
for id in Bridge.knownIDs() {
    print(id, "active", CGDisplayIsActive(id), "online", CGDisplayIsOnline(id), "sleep", CGDisplayIsAsleep(id), "built-in", CGDisplayIsBuiltin(id), "mirror", CGDisplayIsInMirrorSet(id), "vendor", CGDisplayVendorNumber(id), "model", CGDisplayModelNumber(id), "hasMode", CGDisplayCopyDisplayMode(id) != nil)
}
for screen in NSScreen.screens {
    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
    let catalog = Catalog(id)
    print(screen.localizedName, id, catalog.current?.label ?? "?", "total", catalog.modes.count)
    let sizes = catalog.sizes(hidpi: true)
    precondition(Set((sizes + catalog.sizes(hidpi: false)).flatMap { catalog.choices($0) }) == Set(catalog.modes.keys))
    let target = Device(id, name: screen.localizedName)
    if let current = catalog.current, live.awake.contains(id), !live.mirrors.contains(id) {
        precondition(Control.matches(.mode(current), on: target))
        if let alternate = catalog.modes.keys.first(where: { $0 != current && $0.size.hidpi }) {
            try Control.apply(.mode(alternate), to: target, dryRun: true)
            print("Mode staged and cancelled")
        }
        let extras = catalog.modes.keys.filter { catalog.extended($0) }
        for choice in extras {
            try Control.apply(.mode(choice), to: target, dryRun: true)
        }
        print("Extended modes staged and cancelled:", extras.count)
        if live.canDisable(id), Bridge.toggle != nil {
            try Control.apply(.enabled(false), to: target, dryRun: true)
            print("Disable staged and cancelled")
        }
        precondition(Control.matches(.mode(current), on: target))
    }
    print("HiDPI", sizes.count, "resolutions,", sizes.reduce(0) { $0 + catalog.choices($1).count }, "choices")
    for size in sizes.prefix(6) {
        print(size.title, catalog.choices(size).map(\.rate))
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    if FrameSupport.available {
        let clock = BDClockControllers()
        print("Native clock components:", clock?.count ?? -1)
        precondition(clock?.count == 2 || clock?.count == 0)
    }
    let store = DisplayStore()
    store.reload()
    store.lights.setOpen(true, monitors: store.monitors)
    RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    for monitor in store.monitors {
        let reading = store.lights.levels[monitor.id]
        print("Brightness", monitor.device.builtin ? "internal" : "external",
              reading.map { "\($0.path) \(Int(($0.level * 100).rounded()))%" } ?? "hidden",
              "auto:", reading?.automatic as Any)
        if !monitor.device.builtin { precondition(reading?.automatic == nil) }
    }
    store.lights.setOpen(false, monitors: store.monitors)
    precondition(store.error == nil && Set(store.monitors.filter(\.enabled).map(\.id)) == live.active)
    for (name, scheme, reduced) in [("panel", ColorScheme.dark, false), ("light", .light, false), ("reduced", .dark, true)] {
    let view = NSHostingView(rootView: DisplayPanel(store: store).background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, scheme).environment(\._accessibilityReduceTransparency, reduced))
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = view
    window.setContentSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    print("Panel:", view.bounds.size, store.monitors.map { $0.device.name })
    precondition(view.bounds.width == 368 && view.bounds.height > 100)
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".local/\(name).png"))
    }
}

// Simulate display changes, including failures, without submitting a real configuration.
MainActor.assumeIsolated {
    guard let panel = Bridge.knownIDs().first(where: { CGDisplayIsBuiltin($0) != 0 }),
          let external = live.active.first(where: { CGDisplayIsBuiltin($0) == 0 }) else {
        print("Skipping two-screen simulation: no laptop and external display pair")
        return
    }
    let together = Set([panel, external])
    var active = together
    var online = together
    var lidClosed = false
    var failures = 0
    var enables = 0
    var closes = 0
    var driver = DisplayDriver()
    driver.lidClosed = { lidClosed }
    driver.read = { Topology(active: active, online: online, awake: active, mirrors: []) }
    driver.apply = { change, device in
        precondition(device.id == panel)
        guard case .enabled(let enabled) = change else { preconditionFailure() }
        if enabled {
            enables += 1
            if failures > 0 { failures -= 1; throw DisplayError("模拟失败") }
            active.insert(panel)
            online.insert(panel)
        } else {
            active.remove(panel)
            online.remove(panel)
        }
    }
    driver.matches = { change, device in
        guard case .enabled(let enabled) = change else { return false }
        return enabled == active.contains(device.id)
    }
    func waitUntil(_ predicate: () -> Bool, limit: Double = 5) {
        let end = Date().addingTimeInterval(limit)
        while !predicate(), Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
        precondition(predicate(), "Simulated operation timed out")
    }
    let store = DisplayStore(driver: driver)
    store.closePanel = { closes += 1 }
    store.start()
    let builtIn = store.monitors.first { $0.id == panel }!
    store.request(.enabled(false), for: builtIn)
    waitUntil { store.pending != nil }
    precondition(store.busy && !active.contains(panel) && NSApp.modalWindow == nil)
    let anchored = NSHostingView(rootView: DisplayPanel(store: store))
    anchored.sizingOptions = [.intrinsicContentSize]
    let testWindow = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    testWindow.contentView?.addSubview(anchored)
    for (x, y, width, height) in [(0,0,1600,1200), (0,0,1600,900), (-1280,80,1280,720), (0,-480,640,480), (0,0,320,240)] {
        let bounds = CGRect(x: x, y: y, width: width, height: height)
        let safe = bounds.insetBy(dx: 0, dy: 26)
        let layout = PanelLayout(visible: safe, menuBottom: bounds.maxY - 26, centerX: bounds.maxX - 60)
        anchored.rootView = DisplayPanel(store: store, available: layout.area.size)
        anchored.layoutSubtreeIfNeeded()
        let height = anchored.fittingSize.height
        let frame = layout.frame(height: height)
        testWindow.setFrame(frame, display: false)
        anchored.frame = CGRect(origin: .zero, size: frame.size)
        print("Panel fit:", width, bounds.height, height, frame)
        precondition(height >= 100 && height <= layout.area.height && safe.contains(frame))
        precondition(frame.maxY == safe.maxY - 6 && frame.maxY == layout.frame(height: 260).maxY)
    }
    let view = NSHostingView(rootView: DisplayPanel(store: store)
        .background(Color(nsColor: .windowBackgroundColor)).environment(\._accessibilityReduceTransparency, true))
    let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    window.setContentSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".local/confirmation.png"))
    store.respond(keep: true)
    waitUntil { !store.busy }
    store.screenChanged()
    precondition(enables == 0)
    // An inactive stale online ID must not suppress recovery. Drop the first attempt.
    active.remove(external)
    lidClosed = true
    store.screenChanged()
    precondition(enables == 0)
    lidClosed = false
    failures = 1
    store.screenChanged()
    precondition(enables == 1)
    waitUntil { active.contains(panel) }
    store.screenChanged()
    precondition(enables == 2)
    print("PASS kept change, lid guard, unplug, failed restore and watchdog retry")
    active = together
    online = together
    store.request(.enabled(false), for: builtIn)
    waitUntil { store.pending != nil }
    active.remove(external)
    online.remove(external)
    store.screenChanged()
    waitUntil { !store.busy }
    precondition(active == [panel] && enables == 3 && store.pending == nil)
    print("PASS unplug during countdown")
    active = together
    online = together
    let quick = DisplayStore(driver: driver, timeoutSeconds: 0.2)
    quick.closePanel = { closes += 1 }
    quick.request(.enabled(false), for: builtIn)
    waitUntil { !quick.busy }
    precondition(active == together && enables == 4 && quick.pending == nil)
    store.request(.enabled(false), for: builtIn)
    waitUntil { store.pending != nil }
    store.respond(keep: false)
    waitUntil { !store.busy }
    precondition(active == together && enables == 5 && closes == 0 && NSApp.modalWindow == nil)
    print("PASS timeout, explicit revert, no modal or panel dismissal")
    // Start while the internal display is already off. Do not send a notification.
    active = [external]
    online = active
    let relaunched = DisplayStore(driver: driver)
    relaunched.start()
    active = []
    online = []
    waitUntil { active.contains(panel) }
    precondition(enables == 6)
    relaunched.screenChanged()
    print("PASS relaunch with panel disabled, missed unplug notification")
}
