import SwiftUI

/// A small hardware silhouette with a landscape drawn at the screen's actual scale.
struct DisplayGlyph: View {
    let laptop: Bool
    let enabled: Bool
    var body: some View {
        Canvas { context, size in
            let metal = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.gray, Color(white: 0.87), Color(white: 0.58)]),
                startPoint: CGPoint(x: 0, y: 25), endPoint: CGPoint(x: 0, y: 34))
            if !laptop {
                context.fill(Path(CGRect(x: 19, y: 25, width: 10, height: 7)), with: metal)
            }
            let base = CGRect(x: laptop ? 0 : 14, y: laptop ? 29 : 31, width: laptop ? 48 : 20, height: laptop ? 3 : 2)
            context.fill(Path(roundedRect: base, cornerRadius: 1.5), with: metal)
            let frame = CGRect(x: laptop ? 4 : 2, y: laptop ? 3 : 1, width: laptop ? 40 : 44, height: 26)
            let bezel = Path(roundedRect: frame, cornerRadius: 3)
            context.stroke(bezel, with: .color(.gray.opacity(0.8)), lineWidth: 1)
            context.fill(bezel, with: .color(Color(white: 0.09)))
            guard enabled else { return }
            context.clip(to: Path(roundedRect: frame.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 1.8))
            let sky: [Color] = laptop ? [.indigo, .pink, .orange] : [.blue, .cyan, .mint]
            context.fill(bezel, with: .linearGradient(Gradient(colors: sky),
                startPoint: .zero, endPoint: CGPoint(x: 35, y: 22)))
            for i in 0...1 {
                let y = CGFloat(i) * 6
                var wave = Path()
                wave.move(to: CGPoint(x: 0, y: 18 + y))
                wave.addCurve(to: CGPoint(x: 48, y: 4 + y), control1: CGPoint(x: 24, y: 31 + y),
                              control2: CGPoint(x: 24, y: 1 + y))
                wave.addLine(to: CGPoint(x: 48, y: 34))
                wave.addLine(to: CGPoint(x: 0, y: 34))
                let colors: [Color] = laptop ? [.purple, .indigo] : [.blue, .indigo]
                context.fill(wave, with: .color(colors[i].opacity(0.83)))
            }
        }.frame(width: 48, height: 34).accessibilityHidden(true)
    }
}
