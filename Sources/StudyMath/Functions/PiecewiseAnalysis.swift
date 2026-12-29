import Foundation

/// For linear predicates, testing each open interval and each boundary once
/// completely describes first-match precedence. Split quadratic branches at
/// their vertices as well, so every nonconstant image is monotone.
struct PiecewiseAnalysis {
    private struct Rule {
        let tests: [(Polynomial, Relation)]
        let output: Branch
    }

    private struct Branch {
        let polynomial: Polynomial
        let radical: Bool

        init?(_ term: RealTerm) {
            let body: RealTerm
            if case .function(.sqrt, let inner) = term {
                body = inner; radical = true
            } else {
                body = term; radical = false
            }
            guard let form = RationalForm.extract(body)?.reduced(), form.bottom == .one,
                form.exclusions?.isEmpty == true, form.top.degree <= (radical ? 1 : 2)
            else { return nil }
            polynomial = form.top
        }

        func boundaryValue(at x: ExactFraction) -> ExactFraction? {
            guard let y = polynomial.evaluated(at: x) else { return nil }
            return radical ? y.root(2) : y
        }

        func image(of input: Span, using representative: ExactFraction) -> Span? {
            if input.singleton || polynomial.degree == 0 {
                return boundaryValue(at: representative).map(Span.point)
            }
            guard let derivative = polynomial.derivative()?.evaluated(at: representative), derivative != .zero
            else {
                return nil
            }
            let start = input.lower.flatMap(boundaryValue)
            let end = input.upper.flatMap(boundaryValue)
            if input.lower != nil && start == nil || input.upper != nil && end == nil { return nil }
            return derivative > .zero ? Span(start, end) : Span(end, start)
        }
    }

    private struct Piece {
        let interval: Span
        let branch: Branch?
        let representative: ExactFraction
    }
    private let boundaries: [ExactFraction]
    private let pieces: [Piece]

    init?(_ expression: RealTerm) {
        guard case .cases(let branches, let fallback) = expression else { return nil }
        var edges = Set<ExactFraction>()
        var rules = [Rule]()
        let items = branches + (fallback.map { [RealBranch(conditions: [], value: $0)] } ?? [])
        for statement in items {
            var tests = [(Polynomial, Relation)]()
            for check in statement.conditions {
                let difference = RealTerm.binary(.subtract, check.left, check.right)
                guard let form = RationalForm.extract(difference)?.reduced(), form.exclusions?.isEmpty == true,
                    form.bottom == .one, form.top.degree <= 1
                else { return nil }
                if form.top.degree == 1 {
                    guard let cut = form.top[0].negative.divided(by: form.top[1]) else { return nil }
                    edges.insert(cut)
                }
                tests.append((form.top, check.relation))
            }
            guard let output = Branch(statement.value) else { return nil }
            let p = output.polynomial
            if p.degree == 2 {
                guard let twice = p[2].multiplied(by: .two), let vertex = p[1].negative.divided(by: twice) else {
                    return nil
                }
                edges.insert(vertex)
            } else if output.radical && p.degree == 1 {
                guard let edge = p[0].negative.divided(by: p[1]) else { return nil }
                edges.insert(edge)
            }
            guard edges.count <= 48 else { return nil }
            rules.append(.init(tests: tests, output: output))
        }
        let bounds = edges.sorted()
        var cells = [Piece]()
        for i in 0...(bounds.count * 2) {
            let span: Span
            let x: ExactFraction
            if !i.isMultiple(of: 2) {
                x = bounds[i / 2]
                span = .point(x)
            } else {
                let a = i == 0 ? nil : bounds[i / 2 - 1]
                let b = i / 2 == bounds.count ? nil : bounds[i / 2]
                span = Span(a, b)
                guard let point = span.midpoint else { return nil }
                x = point
            }
            var branch: Branch?
            for rule in rules {
                var matches = true
                for (poly, relation) in rule.tests {
                    guard let y = poly.evaluated(at: x) else { return nil }
                    if !relation.holds(y.value, 0) { matches = false; break }
                }
                if !matches { continue }
                if rule.output.radical {
                    guard let input = rule.output.polynomial.evaluated(at: x) else { return nil }
                    if input < .zero { break }
                }
                branch = rule.output
                break
            }
            cells.append(Piece(interval: span, branch: branch, representative: x))
        }
        boundaries = bounds
        pieces = cells
    }

    var profile: FunctionProfile {
        var result = FunctionProfile()
        var domain = [Span](), image = [Span]()
        for piece in pieces {
            guard let branch = piece.branch else { continue }
            domain.append(piece.interval)
            if let span = branch.image(of: piece.interval, using: piece.representative) { image.append(span) }
        }
        result.domain = Span.describe(domain)
        if domain.count == image.count { result.range = Span.describe(image) }
        result.completeBreaks = true
        for (i, edge) in boundaries.enumerated() {
            let left = pieces[2 * i].branch, right = pieces[2 * i + 2].branch, point = pieces[2 * i + 1].branch
            let a = left?.boundaryValue(at: edge), b = right?.boundaryValue(at: edge)
            let y = point?.boundaryValue(at: edge)
            if (left != nil && a == nil) || (right != nil && b == nil) || (point != nil && y == nil) {
                result.completeBreaks = false
                result.breaks.append(FunctionBreak(edge.value, label: edge.description, kind: .boundary))
                continue
            }
            if a == b && b == y { continue }
            if a == b, let a {
                result.breaks.append(
                    FunctionBreak(
                        edge.value, label: edge.description, kind: .hole,
                        limit: a.value, included: y?.value))
            } else {
                let open = Set([a, b].compactMap { $0 }.filter { $0 != y }).sorted().map(\.value)
                let jump = a != nil && b != nil || (!open.isEmpty && y != nil)
                result.breaks.append(
                    FunctionBreak(
                        edge.value, label: edge.description,
                        kind: jump ? .jump : .boundary, included: y?.value, open: open))
            }
        }
        return result
    }

    func solve(_ target: ExactFraction) -> RealSolutions {
        var isolated = Set<ExactFraction>()
        var intervals = [Span]()
        for piece in pieces {
            guard let branch = piece.branch else { continue }
            if branch.radical && target < .zero { continue }
            guard let y = branch.radical ? target.multiplied(by: target) : target,
                let poly = branch.polynomial.adding(Polynomial([y.negative]))
            else { return .undetermined }
            if poly.isZero {
                if piece.interval.singleton {
                    isolated.insert(piece.representative)
                } else {
                    intervals.append(piece.interval)
                }
                continue
            }
            guard let roots = poly.roots() else { return .undetermined }
            for root in roots {
                guard let value = root.fraction else { return .undetermined }
                if piece.interval.contains(value) { isolated.insert(value) }
            }
        }
        if !intervals.isEmpty { return .infinite(domain: Span.describe(intervals + isolated.map(Span.point))) }
        return isolated.isEmpty ? .none : .finite(isolated.sorted().map(RealRoot.init))
    }
}

private struct Span {
    let lower: ExactFraction?
    var upper: ExactFraction?
    var closedLower: Bool
    var closedUpper: Bool

    init(_ lower: ExactFraction?, _ upper: ExactFraction?, closed: Bool = false) {
        self.lower = lower
        self.upper = upper
        closedLower = closed
        closedUpper = closed
    }
    static func point(_ x: ExactFraction) -> Span { Span(x, x, closed: true) }
    var singleton: Bool { lower != nil && lower == upper }

    func contains(_ value: ExactFraction) -> Bool {
        if let lower, value < lower || value == lower && !closedLower { return false }
        if let upper, value > upper || value == upper && !closedUpper { return false }
        return true
    }

    var midpoint: ExactFraction? {
        if let lower, let upper { return lower.adding(upper)?.divided(by: .two) }
        if let lower { return lower.adding(.one) }
        if let upper { return upper.adding(.one.negative) }
        return .zero
    }

    private var text: String {
        if lower == nil && upper == nil { return "ℝ" }
        if singleton, let lower { return "{\(lower)}" }
        let a = (closedLower ? "[" : "(") + (lower?.description ?? "−∞")
        let b = (upper?.description ?? "+∞") + (closedUpper ? "]" : ")")
        return a + ", " + b
    }

    private mutating func merge(_ next: Span) -> Bool {
        if let upper, let lower = next.lower {
            if upper < lower || (upper == lower && !closedUpper && !next.closedLower) { return false }
        }
        if let current = upper, let bound = next.upper {
            if current == bound { closedUpper = closedUpper || next.closedUpper }
            if current < bound { upper = bound; closedUpper = next.closedUpper }
        } else {
            upper = nil; closedUpper = false
        }
        return true
    }

    static func describe(_ spans: [Span]) -> String {
        let ordered = spans.sorted {
            if $0.lower == $1.lower { return $0.closedLower && !$1.closedLower }
            guard let a = $0.lower else { return true }
            guard let b = $1.lower else { return false }
            return a < b
        }
        guard var last = ordered.first else { return "∅" }
        var pieces = [String]()
        for span in ordered.dropFirst() {
            if !last.merge(span) { pieces.append(last.text); last = span }
        }
        pieces.append(last.text)
        return pieces.joined(separator: " ∪ ")
    }
}
