import AppKit
import Darwin

typealias ID = CGDirectDisplayID

// Resolve undocumented entry points only when present.
enum Bridge {
    typealias Toggle = @convention(c) (OpaquePointer, ID, Bool) -> Int32
    typealias List = @convention(c) (UInt32, UnsafeMutablePointer<ID>, UnsafeMutablePointer<UInt32>) -> Int32
    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func resolve<T>(_ name: String, as: T.Type) -> T? {
        for prefix in ["CGS", "SLS"] {
            if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), prefix + name)
                ?? sky.flatMap({ dlsym($0, prefix + name) }) {
                return unsafeBitCast(symbol, to: T.self)
            }
        }
        return nil
    }
    static let toggle = resolve("ConfigureDisplayEnabled", as: Toggle.self)
    static let list = resolve("GetDisplayList", as: List.self)
    typealias Count = @convention(c) (ID, UnsafeMutablePointer<Int32>) -> Void
    typealias Describe = @convention(c) (ID, Int32, UnsafeMutableRawPointer, Int32) -> Void
    typealias Configure = @convention(c) (OpaquePointer, ID, Int32) -> Void
    static let count = resolve("GetNumberOfDisplayModes", as: Count.self)
    static let describe = resolve("GetDisplayModeDescriptionOfLength", as: Describe.self)
    static let configure = resolve("ConfigureDisplayMode", as: Configure.self)

    static func extraModes(_ id: ID) -> [Choice: Int32] {
        guard let count, let describe, configure != nil else { return [:] }
        var total: Int32 = 0
        count(id, &total)
        guard (1...4096).contains(total) else { return [:] }
        var result = [Choice: Int32]()
        // Check the 212-byte description against its own index, size, pixel
        // dimensions and scale. Ignore unrecognized layouts on future OSes.
        var bytes = [UInt32](repeating: 0, count: 53)
        for index in 0..<total {
            bytes.withUnsafeMutableBytes { data in
                data.initializeMemory(as: UInt8.self, repeating: 0)
                describe(id, index, data.baseAddress!, 212)
                func field(_ offset: Int) -> Int { Int(data.load(fromByteOffset: offset, as: UInt32.self)) }
                let w = field(8), h = field(12)
                guard field(0) == Int(index), field(184) == 212,
                      (1...16384).contains(w), (1...16384).contains(h),
                      field(200) == w * 2, field(204) == h * 2,
                      data.load(fromByteOffset: 208, as: Float.self) == 2 else { return }
                let rate = Double(field(188)) / 65536
                guard rate < 2000 else { return }
                let size = Resolution(width: w, height: h, pixelsWide: w * 2, pixelsHigh: h * 2)
                let choice = Choice(size, rate)
                if result[choice] == nil { result[choice] = index }
            }
        }
        return result
    }

    static func knownIDs() -> [ID] {
        var ids = [ID](repeating: 0, count: 64)
        var n: UInt32 = 0
        guard let list, list(64, &ids, &n) == 0, n <= 64 else { return [] }
        return Array(ids.prefix(Int(n))).filter { $0 != 0 }
    }
}

struct Resolution: Hashable {
    let width, height, pixelsWide, pixelsHigh: Int
    var hidpi: Bool { pixelsWide > width && pixelsHigh > height }
    var title: String { "\(width) × \(height)" }
    var buffer: String { "\(pixelsWide) × \(pixelsHigh)" }
}

struct Choice: Hashable {
    let size: Resolution
    let milliHz: Int
    init(_ size: Resolution, _ hz: Double) {
        self.size = size
        milliHz = hz.isFinite && hz > 0 && hz < 10000 ? Int((hz * 1000).rounded()) : 0
    }
    init(_ mode: CGDisplayMode) {
        self.init(Resolution(width: mode.width, height: mode.height, pixelsWide: mode.pixelWidth,
                             pixelsHigh: mode.pixelHeight), mode.refreshRate)
    }
    var rate: String {
        guard milliHz != 0 else { return "系统自动" }
        let fraction = String(format: "%03d", milliHz % 1000)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
        return "\(milliHz / 1000)" + (fraction.isEmpty ? "" : "." + fraction) + " Hz"
    }
    var label: String { "\(size.title) · \(size.hidpi ? "HiDPI · " : "")\(rate)" }
}

enum ModeSource {
    case standard(CGDisplayMode)
    case extended(Int32)
}

struct Catalog {
    let current: Choice?
    private(set) var modes = [Choice: ModeSource]()
    init(_ id: ID) {
        let live = CGDisplayCopyDisplayMode(id)
        current = live.map(Choice.init)
        let expanded = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        for options in [nil, expanded] as [CFDictionary?] {
            let available = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
            for mode in available where mode.width > 0 && mode.height > 0 {
                let key = Choice(mode)
                if case .standard(let old) = modes[key], old.isUsableForDesktopGUI() {
                    continue
                }
                modes[key] = .standard(mode)
            }
        }
        if let live, let current { modes[current] = .standard(live) }
        for (key, index) in Bridge.extraModes(id) where modes[key] == nil {
            modes[key] = .extended(index)
        }
    }

    func extended(_ choice: Choice) -> Bool {
        if case .extended = modes[choice] { return true }
        return false
    }

    func sizes(hidpi: Bool) -> [Resolution] {
        Set(modes.keys.map(\.size)).filter { $0.hidpi == hidpi }.sorted {
            ($0.width, $0.height, $0.pixelsWide, $0.pixelsHigh) > ($1.width, $1.height, $1.pixelsWide, $1.pixelsHigh)
        }
    }
    func choices(_ size: Resolution) -> [Choice] {
        modes.keys.filter { $0.size == size }.sorted { $0.milliHz > $1.milliHz }
    }
}
