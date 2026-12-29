import XCTest

@testable import StudyMath

final class MathTypesetterTests: XCTestCase {
    private static let measure: @Sendable (String, MathFace, CGFloat) -> GlyphExtent = { text, face, size in
        let offset: CGFloat = face == .italic ? size * 0.03 : 0
        return GlyphExtent(
            width: CGFloat(text.count) * size * 0.55 + offset, ascent: 0.73 * size,
            descent: size * 0.19, xOffset: offset)
    }
    private let typesetter = MathTypesetter(measure: MathTypesetterTests.measure)

    private func layout(_ value: String, size: CGFloat = 20, display: Bool = true) throws -> MathBox {
        try typesetter.layout(MathSyntax.parse(value).root, MathStyle(size: size, display: display))
    }

    func testInlineBaselineAndDisplayFractionClearance() throws {
        let inline = try layout(#"x=\frac{1}{2}"#, display: false)
        XCTAssertEqual(inline.marks[0].origin.y, 0)
        XCTAssertEqual(inline.marks[1].origin.y, 0)
        let display = try layout(#"\frac{1}{2}"#)
        XCTAssertGreaterThan(display.height, inline.height)
        guard case .stroke(let points, let thickness) = display.marks[2].shape else {
            return XCTFail("Missing fraction rule")
        }
        XCTAssertEqual(points.first?.y, 5)
        XCTAssertGreaterThan(display.marks[0].origin.y - 20 * 0.19, 5 + thickness / 2)
        XCTAssertLessThan(display.marks[1].origin.y + 20 * 0.73, 5 - thickness / 2)
    }

    func testSumHasStackedLimitsAndIntegralSideScripts() throws {
        let sum = try layout(#"\sum_{1}^{n}"#)
        let integral = try layout(#"\int_{1}^{n}"#)
        let inline = try layout(#"\sum_{1}^{n}"#, display: false)
        XCTAssertGreaterThan(sum.marks[1].origin.y, sum.marks[0].origin.y)
        XCTAssertLessThan(sum.marks[2].origin.y, sum.marks[0].origin.y)
        XCTAssertLessThan(sum.marks[1].origin.x, sum.width / 2)
        for box in [integral, inline] {
            XCTAssertGreaterThan(box.marks[1].origin.x, box.width / 2)
            XCTAssertGreaterThan(box.marks[1].origin.y, box.marks[2].origin.y)
        }
    }

    func testMatrixCentersEntriesAndStretchesFences() throws {
        let box = try layout(#"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#)
        XCTAssertEqual(box.marks.count, 6)
        XCTAssertEqual(box.marks[1].origin.y, box.marks[2].origin.y)
        XCTAssertEqual(box.marks[1].origin.x, box.marks[3].origin.x)
        XCTAssertGreaterThan(box.marks[1].origin.y, box.marks[3].origin.y)
        guard case .glyph("(", _, _, let scale) = box.marks[0].shape else {
            return XCTFail("Missing matrix delimiter")
        }
        XCTAssertGreaterThan(scale, 2)
    }

    func testPiecewiseAndAlignedColumnOrigins() throws {
        func origins(_ glyph: String, in box: MathBox) -> [CGPoint] {
            box.marks.compactMap { mark in
                guard case .glyph(let value, _, _, _) = mark.shape, glyph == value else { return nil }
                return mark.origin
            }
        }
        let piecewise = try layout(#"\begin{cases}12&x<0\\1&x\geq 0\end{cases}"#)
        XCTAssertEqual(origins("{", in: piecewise).count, 1)
        XCTAssertTrue(origins("}", in: piecewise).isEmpty)
        for glyph in ["1", "x"] {
            let positions = origins(glyph, in: piecewise)
            XCTAssertEqual(positions.count, 2)
            XCTAssertEqual(positions.first?.x, positions.last?.x)
        }
        let steps = try layout(#"\begin{aligned}2x+3&=11\\2x&=8\\x&=4\end{aligned}"#)
        let positions = origins("=", in: steps)
        XCTAssertEqual(positions.count, 3)
        XCTAssertEqual(Set(positions.map(\.x)).count, 1)
        XCTAssertEqual(Set(positions.map(\.y)).count, 3)
        XCTAssertEqual(positions.map(\.y), positions.map(\.y).sorted(by: >))
    }

    func testComplexDerivationsHaveNoClippedGlyphsOrStrokesAtMultipleSizes() throws {
        let derivations = [
            #"z^2+2z+5=0"#, #"(z+1)^2=z^2+2z+1=-4"#, #"z+1=\pm 2i"#, #"z=-1\pm 2i"#,
            #"ax^2+bx+c=0"#, #"a\ne 0"#, #"(2ax+b)^2=b^2-4ac"#, #"2ax+b=\pm\sqrt{b^2-4ac}"#,
            #"x=\frac{-b\pm\sqrt{b^2-4ac}}{2a}"#,
            #"\sqrt[3]{\frac{1}{\frac{\alpha_i^2}{2}+\sqrt{\beta}}}"#,
            #"\sum_{k=1}^{n}\int_0^{\pi}\sin(kx)\,dx"#,
            #"\left\{\begin{bmatrix}x_{1}^n&\frac{1}{2}\\\sqrt{a}&\theta\end{bmatrix}\right\}"#,
            #"\vec{x}+\hat{a}+\overline{z}+\dot{y}+\underline{b}"#,
            #"\text{实数}\quad x\in\mathbb{R}"#,
            #"\begin{cases}\frac{x_1^2}{2}&x\in[-1,0)\\\sqrt{x}&x\in(0,1]\end{cases}"#,
            #"\begin{aligned}f(x)&=\sqrt{\frac{x^2}{3}}\\&=\frac{|x|}{\sqrt{3}}\end{aligned}"#,
        ]
        for source in derivations {
            for display in [true, false] {
                for size: CGFloat in [10, 17, 42, 96] {
                    let box = try layout(source, size: size, display: display)
                    assertEnclosesAllMarks(box, message: source)
                }
            }
        }
    }

    private func assertEnclosesAllMarks(_ box: MathBox, message: String) {
        let epsilon = 0.00001
        XCTAssertTrue(box.width.isFinite && box.width > 0 && box.height.isFinite && box.height > 0, message)
        func check(x: CGFloat, y: CGFloat) {
            XCTAssertGreaterThanOrEqual(x, -epsilon, message)
            XCTAssertLessThanOrEqual(x, box.width + epsilon, message)
            XCTAssertGreaterThanOrEqual(y, -box.descent - epsilon, message)
            XCTAssertLessThanOrEqual(y, box.ascent + epsilon, message)
        }
        for mark in box.marks {
            let x = mark.origin.x, y = mark.origin.y
            switch mark.shape {
            case .glyph(let value, let face, let size, let scale):
                let bounds = Self.measure(value, face, size)
                check(x: x - bounds.xOffset, y: y - bounds.descent * scale)
                check(x: x - bounds.xOffset + bounds.width, y: y + bounds.ascent * scale)
            case .stroke(let points, let thickness):
                for point in points {
                    check(x: x + point.x - thickness / 2, y: y + point.y - thickness / 2)
                    check(x: x + point.x + thickness / 2, y: y + point.y + thickness / 2)
                }
            }
        }
    }

    func testLongExpressionRetainsEveryMarkAndScalesWithoutWrapping() throws {
        let expression = String(repeating: "a+", count: 300) + "x"
        let standard = try layout(expression)
        let large = try layout(expression, size: 40)
        XCTAssertEqual(standard.marks.count, 601)
        XCTAssertGreaterThan(standard.width, 5000)
        XCTAssertEqual(large.width, 2 * standard.width, accuracy: 0.001)
        XCTAssertEqual(large.height, 2 * standard.height, accuracy: 0.001)
    }
}
