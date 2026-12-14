import AppKit
import Combine
import IOKit

struct DisplayDriver {
    var read = Topology.read
    var apply: (Change, Device) throws -> Void = { try Control.apply($0, to: $1) }
    var matches = Control.matches
    var lidClosed: () -> Bool = {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }
}

struct PendingChange {
    let message: String
    let deadline: Date
}

@MainActor
final class DisplayStore: ObservableObject {
    let lights = BrightnessCenter()
    private var lightUpdates: AnyCancellable?
    @Published private(set) var monitors: [Monitor] = []
    @Published private(set) var error: String?
    private var disabled = [ID: Device]()
    @Published private(set) var busy = false
    @Published private(set) var pending: PendingChange?
    @Published var notice: String?
    private var answer: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var nextAttempt = Date.distantPast
    private var attempts = 0
    private let driver: DisplayDriver
    private let timeoutSeconds: TimeInterval
    var closePanel: () -> Void = {}
    @Published private(set) var frameActive = false
    @Published private(set) var frozen = false
    @Published private(set) var changingMotion = false
    private var frame: PictureFrame?
    private var restoreOff: Device?

    var canShowFrame: Bool {
        FrameSupport.available && monitors.contains { !$0.device.builtin && $0.enabled && !$0.mirrored }
    }

    func toggleMotion() {
        guard let frame, frameActive, !busy, !changingMotion else { return }
        let requested = !frozen
        changingMotion = true
        notice = nil
        Task { @MainActor in
            defer { changingMotion = false }
            do {
                try await frame.setFrozen(requested)
                if self.frame === frame { frozen = requested }
            } catch {
                if self.frame === frame { notice = "无法更改画框播放状态。\(error.localizedDescription)" }
            }
        }
    }

    func toggleFrame(returnToOff: Bool = false) {
        guard !busy else { return }
        if frameActive { endFrame(restore: true); return }
        guard canShowFrame, let panel = monitors.first(where: { $0.device.builtin }),
              !panel.mirrored, !driver.lidClosed() else {
            notice = "请打开电脑上盖，并连接一台非镜像的外屏。"
            return
        }
        busy = true
        notice = nil
        Task { @MainActor [self] in
            defer { busy = false; screenChanged() }
            let canvas = PictureFrame(id: panel.id)
            do {
                let before = try driver.read()
                guard !before.awake.subtracting(before.mirrors).subtracting([panel.id]).isEmpty
                else { throw DisplayError("需要一块已唤醒的独立外屏。") }
                if !before.active.contains(panel.id) {
                    try driver.apply(.enabled(true), panel.device)
                    restoreOff = panel.device
                    guard await waitFor(.enabled(true), on: panel.device) else {
                        throw DisplayError("内屏还没有就绪，请检查上盖和显示设置。")
                    }
                }
                canvas.onInvalid = { [weak self] in self?.endFrame(restore: false) }
                try await canvas.show()
                if returnToOff { restoreOff = panel.device }
                frame = canvas
                frameActive = true
            } catch {
                canvas.close()
                endFrame(restore: true)
                notice = "无法启动系统屏保。\(error.localizedDescription)"
            }
        }
    }

    func checkFrame() {
        if let frame, !frame.reconcile() { endFrame(restore: false) }
    }

    func endFrame(restore: Bool) {
        let previous = frame
        frame = nil
        previous?.close()
        frameActive = false
        frozen = false
        let old = restoreOff
        restoreOff = nil
        if restore, let panel = old, let state = try? driver.read(), state.canDisable(panel.id) {
            do {
                try driver.apply(.enabled(false), panel)
                disabled[panel.id] = panel
                watchPanel()
            } catch { notice = "画框已关闭，内屏保持开启。\(error.localizedDescription)" }
        }
        reload()
    }

    init(driver: DisplayDriver = DisplayDriver(), timeoutSeconds: TimeInterval = 15) {
        self.driver = driver
        self.timeoutSeconds = timeoutSeconds
        lights.error = { [weak self] message in self?.notice = message }
        lightUpdates = lights.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func reload() {
        do {
            let state = try driver.read()
            let main = CGMainDisplayID()
            var names = [ID: String]()
            for screen in NSScreen.screens {
                if let key = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    names[key.uint32Value] = screen.localizedName
                }
            }
            if !busy {
                for id in state.active { disabled.removeValue(forKey: id) }
            }
            // Some systems return unpopulated display slots. Only remember screens
            // we switched off ourselves, or identified, attached devices.
            let known = Bridge.knownIDs().filter { id in
                CGDisplayIsBuiltin(id) != 0 || (CGDisplayVendorNumber(id) != 0 && CGDisplayModelNumber(id) != 0)
            }
            let ids = state.online.union(state.active).union(disabled.keys).union(known)
            let ordered = ids.sorted { ($0 == main ? 0 : 1, $0) < ($1 == main ? 0 : 1, $1) }
            monitors = ordered.map { id in
                let active = state.active.contains(id)
                let mirrored = state.mirrors.contains(id)
                return Monitor(device: disabled[id] ?? Device(id, name: names[id]),
                               isMain: id == main, enabled: active, mirrored: mirrored,
                               canDisable: state.canDisable(id), catalog: active ? Catalog(id) : nil)
            }
            error = nil
            lights.refresh(monitors)
        } catch {
            self.error = error.localizedDescription
            monitors = []
            lights.refresh([])
        }
    }

    func screenChanged() {
        checkFrame()
        checkRecovery()
        if !busy || pending != nil { reload() }
    }

    // Also cover a panel already off when the app was relaunched with the lid open.
    func start() {
        reload()
        guard monitors.contains(where: { $0.enabled && !$0.device.builtin }),
              let panel = monitors.first(where: { !$0.enabled && $0.device.builtin }),
              !driver.lidClosed() else { return }
        disabled[panel.id] = panel.device
        watchPanel()
    }

    // A lost or coalesced notification must not leave the laptop without a desktop.
    private func watchPanel() {
        watchdog?.cancel()
        attempts = 0
        nextAttempt = .distantPast
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                guard let self, self.disabled.values.contains(where: { $0.builtin }) else { return }
                self.checkRecovery()
            }
        }
    }

    private func checkRecovery() {
        guard let panel = disabled.values.first(where: { $0.builtin }),
              let state = try? driver.read() else { return }
        if state.active.contains(panel.id) {
            if attempts > 0 || !busy {
                disabled.removeValue(forKey: panel.id)
                if attempts > 0 { notice = "外屏已断开，内建显示屏已恢复。" }
                attempts = 0
                reload()
            }
            return
        }
        // Sleeping displays still count. Inactive online slots do not.
        guard state.active.intersection(state.online).isEmpty else {
            attempts = 0
            nextAttempt = .distantPast
            return
        }
        guard Date() >= nextAttempt, !driver.lidClosed() else { return }
        attempts += 1
        nextAttempt = Date().addingTimeInterval(attempts < 4 ? 1.4 : 8)
        do {
            try driver.apply(.enabled(true), panel)
            if pending != nil { respond(keep: false) }
        } catch {
            notice = "正在重试恢复内建显示屏。\(error.localizedDescription)"
        }
    }

    func request(_ change: Change, for monitor: Monitor) {
        guard !busy else { return }
        if frameActive, case .enabled(false) = change {
            if monitor.device.builtin { endFrame(restore: false) }
            else if !monitors.contains(where: { !$0.device.builtin && $0.enabled && $0.id != monitor.id && !$0.mirrored }) {
                endFrame(restore: false)
            }
        }
        let undo: Change?
        let description: String
        switch change {
        case .enabled(let enabled):
            guard enabled != monitor.enabled else { return }
            undo = enabled ? nil : .enabled(true)
            description = "已关闭「\(monitor.device.name)」"
        case .mode(let choice):
            guard let old = CGDisplayCopyDisplayMode(monitor.id).map(Choice.init),
                  old != choice else { return }
            undo = .mode(old)
            description = "\(monitor.device.name) · \(choice.label)"
        }
        busy = true
        notice = nil
        Task { @MainActor in
            defer { busy = false; screenChanged() }
            let device = monitor.device
            do {
                try driver.apply(change, device)
                if case .enabled(false) = change {
                    disabled[device.id] = device
                    if device.builtin { watchPanel() }
                }
                let succeeded = await waitFor(change, on: device)
                guard let undo else {
                    if !succeeded { notice = "未检测到屏幕恢复，请检查连接或打开电脑上盖。" }
                    return
                }
                if succeeded {
                    reload()
                    if await confirm(description), driver.matches(change, device) { return }
                }
                if !driver.matches(undo, device) { try driver.apply(undo, device) }
                if !(await waitFor(undo, on: device)) {
                    notice = "未能确认已还原。请退出 Best Display 以恢复会话设置。"
                } else if !succeeded {
                    notice = "系统没有切换到所选状态，已还原。"
                }
            } catch {
                notice = error.localizedDescription + "\n如需恢复原设置，请退出 Best Display。"
            }
        }
    }

    private func waitFor(_ change: Change, on device: Device) async -> Bool {
        for attempt in 0..<12 {
            try? await Task.sleep(nanoseconds: attempt == 0 ? 600_000_000 : 220_000_000)
            if driver.matches(change, device) { return true }
        }
        return false
    }

    private func confirm(_ description: String) async -> Bool {
        await withCheckedContinuation { continuation in
            answer = continuation
            pending = PendingChange(message: description, deadline: Date().addingTimeInterval(timeoutSeconds))
            timeout = Task { @MainActor [weak self, timeoutSeconds] in
                do { try await Task.sleep(for: .seconds(timeoutSeconds), clock: .continuous) }
                catch { return }
                self?.respond(keep: false)
            }
        }
    }

    func respond(keep: Bool) {
        guard let pending, let answer else { return }
        timeout?.cancel()
        timeout = nil
        self.answer = nil
        self.pending = nil
        answer.resume(returning: keep && Date() < pending.deadline)
    }
}
