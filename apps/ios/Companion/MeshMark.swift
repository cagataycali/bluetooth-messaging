import SwiftUI

/// Three connected nodes: the app's mark.
struct MeshMark: View {
    var color = Color.accentColor
    var body: some View {
        Canvas { c, s in
            let p = [CGPoint(x: 0.2, y: 0.74), CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.82, y: 0.66)].map { CGPoint(x: $0.x * s.width, y: $0.y * s.height) }
            var l = Path()
            l.addLines(p)
            c.stroke(l, with: .color(color), style: .init(lineWidth: s.width * 0.07, lineCap: .round, lineJoin: .round))
            for (i, q) in p.enumerated() {
                let r = s.width * (i == 1 ? 0.15 : 0.12)
                c.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
