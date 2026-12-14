// Compile-time declarations only. The macOS Wallpaper framework supplies
// the implementation. Never link a local implementation of these types.
import QuartzCore

@frozen public enum ContentType {
    case desktop, screenSaver
}

public struct WallpaperDisplayAttributes {
    public init(_ content: ContentType, isPreview: Bool) { fatalError() }
    public static var screenSaver: Self { fatalError() }
}

public final class WallpaperDisplayAssertion {
    public init(displayID: UInt32, attributes: WallpaperDisplayAttributes) async throws { fatalError() }
    public var layer: CALayer { fatalError() }
}

public final class WallpaperPresentationModeAssertion {
    public static func takeIdleAssertion(displayAssertion: WallpaperDisplayAssertion) async throws -> Self {
        fatalError()
    }
}
