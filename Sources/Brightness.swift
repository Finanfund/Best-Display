import AppKit
import IOKit
import Combine

struct LightReading: Equatable {
    enum Path { case native, ddc }
    let path: Path
    let level: Double
    let maximum: Int
    let automatic: Bool?
}

private enum NativeLight {
    typealias Test = @convention(c) (ID) -> Bool
    typealias Read = @convention(c) (ID, UnsafeMutablePointer<Float>) -> Int32
    typealias Write = @convention(c) (ID, Float) -> Int32
    typealias ReadAuto = @convention(c) (ID, UnsafeMutablePointer<Bool>) -> Int32
    typealias WriteAuto = @convention(c) (ID, Bool) -> Int32
    static let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                                RTLD_LAZY | RTLD_LOCAL)
    static func load<T>(_ name: String, _: T.Type) -> T? {
        guard let library, let p = dlsym(library, "DisplayServices" + name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    static let can = load("CanChangeBrightness", Test.self)
    static let read = load("GetBrightness", Read.self)
    static let write = load("SetBrightness", Write.self)
    static let hasAuto = load("HasAmbientLightCompensation", Test.self)
    static let readAuto = load("AmbientLightCompensationEnabled", ReadAuto.self)
    static let writeAuto = load("EnableAmbientLightCompensation", WriteAuto.self)

    static func probe(_ device: Device) -> LightReading? {
        var value: Float = -1
        guard can?(device.id) == true, write != nil, read?(device.id, &value) == 0,
              value.isFinite, (0...1).contains(value) else { return nil }
        var enabled = false
        let supported = device.builtin && hasAuto?(device.id) == true && writeAuto != nil
            && readAuto?(device.id, &enabled) == 0
        return LightReading(path: .native, level: Double(value), maximum: 100,
                            automatic: supported ? enabled : nil)
    }
}

// DDC/CI luminance only (VCP 0x10). Never guess by display enumeration order.
enum LuminanceDDC {
    static func packet(_ level: Int? = nil) -> [UInt8] {
        var bytes: [UInt8] = [0x82, 0x01, 0x10]
        if let level {
            let raw = UInt16(clamping: level)
            bytes = [0x84, 0x03, 0x10, UInt8(raw >> 8), UInt8(raw & 255)]
        }
        bytes.append(bytes.reduce(0x6e ^ 0x51, ^))
        return bytes
    }

    static func parse(_ bytes: [UInt8]) -> LightReading? {
        guard bytes.count == 11, bytes.starts(with: [0x6e, 0x88, 0x02, 0, 0x10, 0]),
              bytes.reduce(0x50, ^) == 0 else { return nil }
        let max = Int(bytes[6]) * 256 + Int(bytes[7])
        let value = Int(bytes[8]) * 256 + Int(bytes[9])
        guard max > 0, value <= max else { return nil }
        return LightReading(path: .ddc, level: Double(value) / Double(max), maximum: max, automatic: nil)
    }

    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias EDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> Int32
    typealias IO = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
    private static func load<T>(_ name: String, _: T.Type) -> T? {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVService" + name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    private static let create = load("CreateWithService", Create.self)
    private static let edid = load("CopyEDID", EDID.self)
    private static let send = load("WriteI2C", IO.self)
    private static let receive = load("ReadI2C", IO.self)

    private static func service(_ device: Device) -> CFTypeRef? {
        guard !device.builtin, let create, let edid, send != nil, receive != nil else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"),
                                            &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var matched: CFTypeRef?
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            guard IORegistryEntryCreateCFProperty(entry, "Location" as CFString, nil, 0)?
                    .takeRetainedValue() as? String == "External",
                  let service = create(nil, entry)?.takeRetainedValue() else { continue }
            var data: Unmanaged<CFData>?
            guard edid(service, &data) == 0, let data else { continue }
            let b = data.takeRetainedValue() as Data
            guard b.count >= 128, b.prefix(128).reduce(UInt8(0), &+) == 0,
                  UInt32(b[8]) << 8 | UInt32(b[9]) == device.vendor,
                  UInt32(b[11]) << 8 | UInt32(b[10]) == device.model else { continue }
            let serial = b[12...15].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if serial != 0 && device.serial != 0 && serial != device.serial { continue }
            guard matched == nil else { return nil }
            matched = service
        }
        return matched
    }

    private static func request(_ bytes: [UInt8], service: CFTypeRef) -> Bool {
        var buffer = bytes
        return buffer.withUnsafeMutableBytes {
            send?(service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count)) == 0
        }
    }

    static func read(_ device: Device) -> LightReading? {
        guard let service = service(device) else { return nil }
        for pause: UInt32 in [60000, 95000] {
            if request(packet(), service: service) {
                usleep(pause)
                var reply = [UInt8](repeating: 0, count: 11)
                let ok = reply.withUnsafeMutableBytes {
                    receive?(service, 0x37, 0, $0.baseAddress!, UInt32($0.count)) == 0
                }
                if ok, let result = parse(reply) { return result }
            }
            usleep(30000)
        }
        return nil
    }

    static func set(_ device: Device, raw: Int) -> Bool {
        guard let service = service(device) else { return false }
        return request(packet(raw), service: service)
    }
}

// One serial worker for monitor I/O. The main thread never waits on a DDC reply.
actor BrightnessBus {
    private func valid(_ device: Device) -> Bool {
        CGDisplayIsActive(device.id) != 0 && CGDisplayIsAsleep(device.id) == 0 && device.matchesHardware()
    }

    func read(_ device: Device) -> LightReading? {
        guard valid(device) else { return nil }
        return NativeLight.probe(device) ?? LuminanceDDC.read(device)
    }

    func write(_ device: Device, current: LightReading, level: Double) -> Bool {
        guard valid(device), level.isFinite else { return false }
        let value = min(1, max(0, level))
        switch current.path {
        case .native:
            return NativeLight.write?(device.id, Float(value)) == 0
        case .ddc:
            return LuminanceDDC.set(device, raw: Int((value * Double(current.maximum)).rounded()))
        }
    }

    func automatic(_ device: Device, enable: Bool, refresh: Bool) -> Bool {
        guard device.builtin, valid(device), let previous = NativeLight.probe(device)?.automatic,
              let set = NativeLight.writeAuto else { return false }
        if refresh && previous {
            guard set(device.id, false) == 0 else { return false }
            usleep(180000)
        }
        let target = refresh || enable
        guard valid(device) else {
            if refresh && previous && device.matchesHardware() { _ = set(device.id, true) }
            return false
        }
        let ok = set(device.id, target) == 0
        usleep(120000)
        if ok && NativeLight.probe(device)?.automatic == target { return true }
        if refresh && previous { _ = set(device.id, true) }
        return false
    }
}

@MainActor
final class BrightnessCenter: ObservableObject {
    @Published private(set) var levels = [ID: LightReading]()
    @Published private(set) var switching = Set<ID>()
    private var devices = [ID: Device]()
    private var pending = [ID: Double]()
    private var writing = Set<ID>()
    private let bus = BrightnessBus()
    private var scan: Task<Void, Never>?
    private var open = false
    var error: (String) -> Void = { _ in }

    func setOpen(_ visible: Bool, monitors: [Monitor]) {
        open = visible
        refresh(monitors)
    }

    func refresh(_ monitors: [Monitor]) {
        scan?.cancel()
        let active = monitors.filter(\.enabled).map(\.device)
        let next = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
        for id in devices.keys where next[id] != devices[id] {
            levels[id] = nil
            pending[id] = nil
        }
        devices = next
        guard open else { return }
        scan = Task { [weak self] in
            var initial = true
            while !Task.isCancelled {
                for device in active.sorted(by: { $0.builtin && !$1.builtin }) {
                    guard let self, !Task.isCancelled else { return }
                    let id = device.id
                    if !initial && self.levels[id]?.path != .native { continue }
                    if self.writing.contains(id) || self.switching.contains(id) { continue }
                    let result = await self.bus.read(device)
                    guard !Task.isCancelled else { return }
                    if !self.writing.contains(id), !self.switching.contains(id), self.levels[id] != result {
                        self.levels[id] = result
                    }
                }
                initial = false
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func adjust(_ device: Device, to value: Double) {
        let id = device.id
        guard devices[id] == device, !switching.contains(id), let light = levels[id] else { return }
        levels[id] = LightReading(path: light.path, level: value, maximum: light.maximum, automatic: light.automatic)
        pending[id] = value
        guard writing.insert(id).inserted else { return }
        Task {
            defer { writing.remove(id) }
            // Coalesce drag events, especially on slow DDC links.
            while devices[id] == device, let target = pending.removeValue(forKey: id) {
                let ok = await bus.write(device, current: light, level: target)
                guard devices[id] == device else { return }
                if !ok {
                    pending[id] = nil
                    levels[id] = nil
                    error("亮度设置失败，请重新检测显示器。")
                    return
                }
                try? await Task.sleep(for: .milliseconds(light.path == .ddc ? 100 : 40))
                if pending[id] == nil {
                    let actual = await bus.read(device)
                    if devices[id] == device && pending[id] == nil {
                        levels[id] = actual
                        if light.path == .ddc, let actual, abs(actual.level - target) > max(0.02, 1 / Double(light.maximum)) {
                            error("外屏未采用所选亮度，已显示实际读数。")
                        }
                    }
                }
            }
        }
    }

    func setAuto(_ device: Device, enabled: Bool, refresh: Bool = false) {
        let id = device.id
        guard devices[id] == device, levels[id]?.automatic != nil, !writing.contains(id),
              switching.insert(id).inserted else { return }
        Task {
            defer { switching.remove(id) }
            let ok = await bus.automatic(device, enable: enabled, refresh: refresh)
            let current = await bus.read(device)
            guard devices[id] == device else { return }
            levels[id] = current
            if !ok { error("未能确认自动亮度状态，请检查系统显示设置。") }
        }
    }
}
