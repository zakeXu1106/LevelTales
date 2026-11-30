import SwiftUI

/// Original, bundled vector illustrations share the same garden, character and palette across pages.
struct LibraryIllustration: View {
    let style: String
    let page: Int

    var body: some View {
        Canvas { context, size in
            let sx = size.width / 340
            let sy = size.height / 200
            var g = context
            g.scaleBy(x: sx, y: sy)
            let sky = Color(red: 0.91, green: 0.94, blue: 0.85)
            let green = Color(red: 0.27, green: 0.44, blue: 0.32)
            let sage = Color(red: 0.68, green: 0.78, blue: 0.58)
            let cream = Color(red: 1, green: 0.89, blue: 0.61)
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            func line(_ points: [CGPoint], _ color: Color, _ width: CGFloat) {
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for p in points.dropFirst() { path.addLine(to: p) }
                g.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            g.fill(Path(CGRect(x: 0, y: 0, width: 340, height: 200)), with: .color(sky))
            oval(225, 21, 44, 44, cream)
            oval(-76, 110, 320, 190, sage)
            oval(133, 91, 315, 185, Color(red: 0.59, green: 0.71, blue: 0.54))
            oval(-70, 151, 500, 123, Color(red: 0.83, green: 0.79, blue: 0.57))
            if style == "garden" {
                // Pip is a small round robin with a rust-red breast.
                line([CGPoint(x: 83, y: 148), CGPoint(x: 81, y: 162), CGPoint(x: 87, y: 162)], green, 2.5)
                line([CGPoint(x: 96, y: 147), CGPoint(x: 96, y: 163), CGPoint(x: 103, y: 162)], green, 2.5)
                oval(57, 106, 62, 48, green)
                oval(76, 107, 44, 39, Color(red: 0.79, green: 0.43, blue: 0.28))
                oval(58, 119, 36, 18, sage)
                oval(101, 115, 5, 5, .black)
                var beak = Path()
                beak.move(to: CGPoint(x: 117, y: 118))
                beak.addLine(to: CGPoint(x: 130, y: 122))
                beak.addLine(to: CGPoint(x: 117, y: 126))
                beak.closeSubpath()
                g.fill(beak, with: .color(cream))
                if page == 0 {
                    oval(161, 158, 15, 8, Color.brown)
                } else {
                    let top: CGFloat = page == 1 ? 127 : 97
                    line([CGPoint(x: 181, y: 164), CGPoint(x: 181, y: top)], green, 4)
                    oval(159, top + 8, 23, 12, green)
                    oval(182, top + 2, 20, 11, sage)
                    if page >= 2 {
                        for i in 0..<6 {
                            let angle = Double(i) * .pi / 3
                            oval(171 + CGFloat(cos(angle)) * 12, 87 + CGFloat(sin(angle)) * 12, 19, 19, cream)
                        }
                        oval(173, 89, 15, 15, .orange)
                        oval(211, 74, 13, 10, .orange)
                        oval(220, 68, 10, 15, .orange)
                        line([CGPoint(x: 221, y: 77), CGPoint(x: 227, y: 84)], green, 2)
                    }
                }
            } else {
                for x: CGFloat in [70, 125, 209] {
                    line([CGPoint(x: x, y: 149), CGPoint(x: x, y: 121)], green, 3)
                    oval(x - 15, 119, 16, 9, green)
                    oval(x, 113, 14, 10, sage)
                }
            }
        }
        .aspectRatio(1.7, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .accessibilityLabel(style == "garden" ? ["小皮与一颗种子", "花园里的幼芽", "小皮看着蝴蝶停在花上"][min(max(page, 0), 2)] : "绿色山丘和花园")
    }
}
