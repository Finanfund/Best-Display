import AppKit

struct DisplayError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Device: Equatable {
    let id: ID
    let vendor, model, serial: UInt32
    let builtin: Bool
    let name: String
    init(_ id: ID, name: String? = nil) {
        self.id = id
        vendor = CGDisplayVendorNumber(id)
        model = CGDisplayModelNumber(id)
        serial = CGDisplaySerialNumber(id)
        builtin = CGDisplayIsBuiltin(id) != 0
        self.name = builtin ? "内建显示屏" : name ?? "显示器 \(id)"
    }
    func matchesHardware() -> Bool {
        Device(id, name: name) == self
    }
}

struct Topology {
    let active: Set<ID>
    let online: Set<ID>
    let awake: Set<ID>
    let mirrors: Set<ID>

    static func read() throws -> Self {
        var ids = [ID](repeating: 0, count: 64)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(64, &ids, &n) == .success, n < 64 else {
            throw DisplayError("无法获取活动显示器。")
        }
        let active = Set(ids.prefix(Int(n)))
        guard CGGetOnlineDisplayList(64, &ids, &n) == .success, n < 64 else {
            throw DisplayError("无法获取在线显示器。")
        }
        let online = Set(ids.prefix(Int(n)))
        let awake = active.intersection(online).filter { CGDisplayIsAsleep($0) == 0 && CGDisplayIsActive($0) != 0 }
        return Topology(active: active, online: online, awake: awake,
                        mirrors: online.filter { CGDisplayIsInMirrorSet($0) != 0 })
    }

    func canDisable(_ id: ID) -> Bool {
        awake.contains(id) && !mirrors.contains(id) && !awake.subtracting(mirrors).subtracting([id]).isEmpty
    }
}

struct Monitor: Identifiable {
    let device: Device
    let isMain, enabled, mirrored, canDisable: Bool
    let catalog: Catalog?
    var id: ID { device.id }
}

enum Change {
    case enabled(Bool)
    case mode(Choice)
}

enum Control {
    static func apply(_ change: Change, to device: Device, dryRun: Bool = false) throws {
        let id = device.id
        let topology = try Topology.read()
        let stale = DisplayError("显示器连接已变化，请重新打开菜单。")
        var selected: ModeSource?
        switch change {
        case .enabled(let enable):
            guard Bridge.toggle != nil else { throw DisplayError("当前 macOS 不提供单屏开关。") }
            if enable {
                if topology.active.contains(id) { return }
                if topology.online.contains(id) && !device.matchesHardware() { throw stale }
            } else {
                guard device.matchesHardware(), topology.canDisable(id) else {
                    throw DisplayError("请保留另一块已唤醒、非镜像的屏幕。")
                }
            }
        case .mode(let choice):
            guard topology.awake.contains(id), !topology.mirrors.contains(id),
                  device.matchesHardware(), let mode = Catalog(id).modes[choice] else { throw stale }
            selected = mode
        }

        var ref: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&ref)
        guard begin == .success, let ref else { throw DisplayError("无法开始配置（\(begin.rawValue)）。") }
        let result: Int32
        if case .enabled(let enable) = change, let toggle = Bridge.toggle {
            result = toggle(ref, id, enable)
        } else if case .standard(let mode) = selected {
            result = CGConfigureDisplayWithDisplayMode(ref, id, mode, nil).rawValue
        } else if case .extended(let index) = selected, let configure = Bridge.configure {
            // The private call has no documented status. Check commit and read back the actual mode.
            configure(ref, id, index)
            result = 0
        } else {
            CGCancelDisplayConfiguration(ref)
            throw stale
        }
        guard result == 0 else {
            CGCancelDisplayConfiguration(ref)
            throw DisplayError("系统拒绝了这次配置（\(result)）。")
        }
        if dryRun {
            guard CGCancelDisplayConfiguration(ref) == .success else { throw DisplayError("取消预检失败。") }
            return
        }
        // kCGConfigureForAppOnly = 0. WindowServer restores session settings on process exit.
        let status = CGCompleteDisplayConfiguration(ref, CGConfigureOption(rawValue: 0))
        guard status == .success else { throw DisplayError("未能应用设置（\(status.rawValue)），请退出全屏模式后再试。") }
    }

    static func matches(_ change: Change, on device: Device) -> Bool {
        guard let topology = try? Topology.read() else { return false }
        switch change {
        case .enabled(false): return !topology.active.contains(device.id) && !topology.awake.isEmpty
        case .enabled(true): return topology.active.contains(device.id) && device.matchesHardware()
        case .mode(let mode):
            return topology.active.contains(device.id) && device.matchesHardware()
                && CGDisplayCopyDisplayMode(device.id).map(Choice.init) == mode
        }
    }
}
