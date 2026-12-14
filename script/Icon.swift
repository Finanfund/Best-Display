import SwiftUI

@main
struct Icon {
    @MainActor static func main() throws {
        let face = ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.22, blue: 0.52), .indigo, .purple],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.35), lineWidth: 0.6))
                .frame(width: 48, height: 48)
                .shadow(color: .black.opacity(0.27), radius: 1.3, y: 1)
            DisplayGlyph(laptop: false, enabled: true).scaleEffect(0.86)
                .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
        }.frame(width: 58, height: 58)
        let renderer = ImageRenderer(content: face)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                renderer.scale = CGFloat(size * scale) / 58
                let suffix = scale == 2 ? "@2x" : ""
                let file = URL(fileURLWithPath: ".local/BestDisplay.iconset/icon_\(size)x\(size)\(suffix).png")
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: file)
            }
        }
    }
}
