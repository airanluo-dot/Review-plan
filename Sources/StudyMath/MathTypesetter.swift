import Foundation

/// Native measurement is injected at the leaf. The exact same spacing,
/// collision handling and vector paths run in command-line regression tests.
struct MathTypesetter {
    let measure: (String, MathFace, CGFloat) -> GlyphExtent

    func layout(_ node: MathNode, _ style: MathStyle) -> MathBox {
        switch node {
        case .symbol(let value, let kind):
            let large = kind == .large && value != "lim"
            let integral = kind == .integral
            let multiplier: CGFloat = integral ? (style.display ? 1.75 : 1.25) : (large && style.display ? 1.42 : 1)
            let box = glyph(value, face: kind == .variable ? .italic : .roman, size: style.em * multiplier)
            guard large || integral else { return box }
            var centered = MathBox()
            centered.place(box, x: 0, y: style.axis - (box.ascent - box.descent) / 2)
            return centered
        case .space(let em): return MathBox(width: em * style.em)
        case .row(let children): return row(children, style)
        case .scripts(let base, let lower, let upper): return scripts(base, lower, upper, style)
        case .fraction(let a, let b): return fraction(a, b, style)
        case .root(let index, let body): return radical(index, body, style)
        case .delimiters(let open, let inner, let close):
            let pad: CGFloat
            if case .grid = inner { pad = 0.19 } else { pad = 0.065 }
            return fences(open, layout(inner, style), close, style, padding: pad)
        case .grid(let kind, let rows):
            let body = grid(rows, kind, style)
            return kind == .cases ? fences("{", body, "", style, padding: 0.19) : body
        case .accent(let kind, let node): return accented(kind, node, style)
        }
    }

    private func glyph(_ text: String, face: MathFace, size: CGFloat, height: CGFloat = 0) -> MathBox {
        let metrics = measure(text, face, size)
        let scale = max(1, height / max(1, metrics.ascent + metrics.descent))
        let mark = MathMark(
            shape: .glyph(text, face: face, size: size, verticalScale: scale),
            origin: CGPoint(x: metrics.xOffset, y: 0)
        )
        return MathBox(
            width: metrics.width, ascent: metrics.ascent * scale,
            descent: metrics.descent * scale, marks: [mark])
    }

    private func row(_ children: [MathNode], _ style: MathStyle) -> MathBox {
        var result = MathBox()
        var previous: SymbolKind?
        for (i, child) in children.enumerated() {
            var kind = child.kind
            // Unary signs in -b and x=-2 stay with their operands.
            if kind == .binary
                && (previous == nil || previous == .binary || previous == .relation || previous == .punctuation
                    || i == children.count - 1)
            {
                kind = .normal
            }
            let space: CGFloat
            if previous == nil {
                space = 0
            } else if previous == .relation || kind == .relation {
                space = style.em * 0.26
            } else if previous == .binary || kind == .binary {
                space = style.em * 0.20
            } else if previous == .punctuation || previous == .large || previous == .integral
                || previous == .function || kind == .function
            {
                space = style.em * 0.14
            } else {
                space = 0
            }
            result.place(layout(child, style), x: result.width + space)
            previous = kind
        }
        return result
    }

    private func fraction(_ top: MathNode, _ bottom: MathNode, _ style: MathStyle) -> MathBox {
        let a = layout(top, style.fraction)
        let b = layout(bottom, style.fraction)
        let gap = style.em * (style.display ? 0.18 : 0.13) + style.rule / 2
        let width = max(a.width, b.width) + 0.3 * style.em
        var box = MathBox(width: width)
        box.place(a, x: (width - a.width) / 2, y: style.axis + gap + a.descent)
        box.place(b, x: (width - b.width) / 2, y: style.axis - gap - b.ascent)
        box.stroke(
            [CGPoint(x: style.rule, y: style.axis), CGPoint(x: width - style.rule, y: style.axis)],
            thickness: style.rule)
        return box
    }

    private func scripts(_ base: MathNode, _ lower: MathNode?, _ upper: MathNode?, _ style: MathStyle) -> MathBox {
        let body = layout(base, style)
        let sub = lower.map { layout($0, style.script) }
        let sup = upper.map { layout($0, style.script) }
        let em = style.em
        if base.kind == .large && style.display {
            let width = max(body.width, sub?.width ?? 0, sup?.width ?? 0)
            var box = MathBox(width: width)
            box.place(body, x: (width - body.width) / 2)
            if let sup { box.place(sup, x: (width - sup.width) / 2, y: body.ascent + em * 0.13 + sup.descent) }
            if let sub { box.place(sub, x: (width - sub.width) / 2, y: -body.descent - em * 0.13 - sub.ascent) }
            return box
        }

        let offset = body.width + em * 0.05
        var box = body
        var top = max(0.39 * em + (sup?.descent ?? 0), body.ascent - em * 0.22)
        var bottom = -max(0.24 * em, body.descent + (sub?.ascent ?? 0) - em * 0.28)
        if let sup, let sub {
            let gap = (top - sup.descent) - (bottom + sub.ascent)
            let correction = max(0, em * 0.16 - gap) / 2
            top += correction
            bottom -= correction
        }
        if let sup { box.place(sup, x: offset, y: top) }
        if let sub { box.place(sub, x: offset, y: bottom) }
        box.width += em * 0.04
        return box
    }

    private func radical(_ index: MathNode?, _ value: MathNode, _ style: MathStyle) -> MathBox {
        let body = layout(value, style)
        let degree = index.map { layout($0, style.script.script) }
        let em = style.em
        let offset = max(style.rule, (degree?.width ?? 0) - em * 0.2)
        let x = offset + em * 0.82
        let top = max(body.ascent, em * 0.58) + em * 0.15
        let bottom = -body.descent - 0.05 * em
        let foot = bottom + (top - bottom) * 0.37
        var box = MathBox()
        box.place(body, x: x)
        if let degree { box.place(degree, x: 0, y: foot + em * 0.12 + degree.descent) }
        box.stroke(
            [
                CGPoint(x: offset, y: foot - 0.08 * em),
                CGPoint(x: offset + em * 0.16, y: foot),
                CGPoint(x: offset + em * 0.34, y: bottom),
                CGPoint(x: offset + em * 0.66, y: top),
                CGPoint(x: x + body.width + 0.1 * em, y: top),
            ], thickness: style.rule)
        box.width += em * 0.04
        return box
    }

    private func fences(
        _ open: String, _ body: MathBox, _ close: String, _ style: MathStyle, padding: CGFloat
    ) -> MathBox {
        let height = max(
            0.94 * style.em, 2 * max(body.ascent - style.axis, body.descent + style.axis) + style.em * 0.08)
        var result = MathBox()
        func placeFence(_ symbol: String) {
            guard !symbol.isEmpty else { return }
            let box = glyph(symbol, face: .roman, size: style.em, height: height)
            result.place(box, x: result.width, y: style.axis - (box.ascent - box.descent) / 2)
        }
        let pad = style.em * padding
        placeFence(open)
        result.place(body, x: result.width + (open.isEmpty ? 0 : pad))
        if !close.isEmpty { result.width += pad }
        placeFence(close)
        return result
    }

    private func grid(_ rows: [[MathNode]], _ kind: MathGridKind, _ style: MathStyle) -> MathBox {
        guard let first = rows.first else { return MathBox() }
        let cells = rows.map { row in row.map { layout($0, style) } }
        var widths = [CGFloat](repeating: 0, count: first.count)
        var ascents: [CGFloat] = [], descents: [CGFloat] = []
        for row in cells {
            for (j, cell) in row.enumerated() { widths[j] = max(widths[j], cell.width) }
            ascents.append(max(style.em * 0.7, row.map(\.ascent).max() ?? 0))
            descents.append(max(style.em * 0.2, row.map(\.descent).max() ?? 0))
        }
        let gap = style.em * 0.35
        let height = ascents.reduce(0, +) + descents.reduce(0, +) + gap * CGFloat(rows.count - 1)
        var y = style.axis + height / 2
        var grid = MathBox(ascent: y, descent: height - y)
        for (i, row) in cells.enumerated() {
            y -= ascents[i]
            var x: CGFloat = 0
            for (j, cell) in row.enumerated() {
                let offset: CGFloat, spacing: CGFloat
                switch kind {
                case .matrix:
                    offset = (widths[j] - cell.width) / 2
                    spacing = 0.85
                case .cases:
                    offset = 0
                    spacing = 1
                case .aligned:
                    let left = j.isMultiple(of: 2)
                    offset = left ? widths[j] - cell.width : 0
                    spacing = left ? 0.26 : 1.5
                }
                grid.place(cell, x: x + offset, y: y)
                x += widths[j] + style.em * spacing
            }
            y -= descents[i] + gap
        }
        return grid
    }

    private func accented(_ accent: Accent, _ node: MathNode, _ style: MathStyle) -> MathBox {
        let body = layout(node, style)
        let em = style.em
        let minWidth = max(body.width, em * 0.4) + 2 * style.rule
        var result = MathBox(width: minWidth)
        result.place(body, x: (minWidth - body.width) / 2)
        let y = accent == .underline ? -body.descent - em * 0.12 : body.ascent + em * 0.13
        let start = CGPoint(x: style.rule, y: y)
        let end = CGPoint(x: minWidth - style.rule, y: y)
        switch accent {
        case .dot:
            result.stroke(
                [CGPoint(x: minWidth / 2, y: y), CGPoint(x: minWidth / 2, y: y + 0.01 * em)],
                thickness: 0.12 * em)
        case .hat:
            result.stroke([start, CGPoint(x: minWidth / 2, y: y + 0.15 * em), end], thickness: style.rule)
        case .vec:
            result.stroke([start, end], thickness: style.rule)
            result.stroke(
                [
                    CGPoint(x: end.x - 0.16 * em, y: y + 0.09 * em), end,
                    CGPoint(x: end.x - 0.16 * em, y: y - 0.09 * em),
                ], thickness: style.rule)
        case .overline, .underline: result.stroke([start, end], thickness: style.rule)
        }
        return result
    }
}
