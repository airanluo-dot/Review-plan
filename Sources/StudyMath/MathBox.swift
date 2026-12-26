import Foundation

enum MathFace: Equatable { case roman, italic }

/// Width incorporates side-bearings. The glyph's baseline starts at xOffset.
struct GlyphExtent {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    var xOffset: CGFloat = 0
}

struct MathMark {
    enum Shape {
        case glyph(String, face: MathFace, size: CGFloat, verticalScale: CGFloat)
        case stroke([CGPoint], thickness: CGFloat)
    }
    let shape: Shape
    var origin: CGPoint = .zero
}

/// All coordinates are in points, relative to the baseline, positive y going up.
/// Every composite reports an envelope that encloses both ink and advance.
struct MathBox {
    var width: CGFloat = 0
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var marks: [MathMark] = []
    var height: CGFloat { ascent + descent }

    mutating func place(_ box: MathBox, x: CGFloat, y: CGFloat = 0) {
        width = max(width, x + box.width)
        ascent = max(ascent, y + box.ascent)
        descent = max(descent, box.descent - y)
        for var mark in box.marks {
            mark.origin.x += x
            mark.origin.y += y
            marks.append(mark)
        }
    }

    mutating func stroke(_ points: [CGPoint], thickness: CGFloat) {
        let radius = thickness / 2
        for p in points {
            width = max(width, p.x + radius)
            ascent = max(ascent, p.y + radius)
            descent = max(descent, radius - p.y)
        }
        marks.append(MathMark(shape: .stroke(points, thickness: thickness)))
    }
}

struct MathStyle {
    let em: CGFloat
    let display: Bool
    private let minimum: CGFloat
    var axis: CGFloat { em * 0.25 }
    var rule: CGFloat { em * 0.055 }

    init(size: CGFloat, display: Bool) {
        em = min(144, max(6, size.isFinite ? size : 17))
        minimum = em * 0.48
        self.display = display
    }

    private init(em: CGFloat, minimum: CGFloat) {
        self.em = max(minimum, em)
        self.minimum = minimum
        display = false
    }

    var script: Self { .init(em: em * 0.72, minimum: minimum) }
    var fraction: Self { .init(em: display ? em : em * 0.8, minimum: minimum) }
}
