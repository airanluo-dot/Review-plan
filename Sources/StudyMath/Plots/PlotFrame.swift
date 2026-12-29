import Foundation

/// A device-independent, bounded vector frame. No NSView, actor or layout
/// state is needed to prepare a frame on a worker thread.
public struct PlotFrame: Sendable {
    public struct Layer: Sendable {
        public let series: PlotSeries
        public let paths: [[CGPoint]]
        public let holes: [CGPoint]
        public let endpoints: [CGPoint]
        public let incomplete: Bool
        public let sampleCount: Int
    }

    public let window: GraphWindow
    public let size: CGSize
    public let layers: [Layer]
    public let xTicks: [Double]
    public let yTicks: [Double]

    public init(window: GraphWindow, series: [PlotSeries], size: CGSize, compact: Bool = false) throws {
        guard size.width.isFinite && size.height.isFinite, size.width >= 1 && size.height >= 1,
            size.width <= 32_768, size.height <= 32_768, series.count <= FunctionPlot.limit,
            series.allSatisfy({ (0.5...5).contains($0.style.thickness) })
        else {
            throw RealFailure.unsupported("画面大小或函数数量超出范围")
        }
        self.window = window
        self.size = size
        xTicks = GraphWindow.ticks(window.horizontal, count: Int(size.width / (compact ? 52 : 76)))
        yTicks = GraphWindow.ticks(window.vertical, count: Int(size.height / (compact ? 36 : 56)))
        let count = max(48, min(4096, Int(ceil(size.width * (compact ? 0.75 : 1.0)))))
        var layers = [Layer]()
        for line in series where line.style.visible {
            try Task.checkCancellation()
            let profile = line.function.profile(in: window.horizontal)
            let cuts = profile.breaks.map(\.x).filter(window.horizontal.contains).sorted()
            var tracer = CurveTracer(
                function: line.function, window: window, size: size, intervals: count, cuts: cuts,
                budget: count * (compact ? 5 : 9) + 128)
            let unresolved = profile.needsMoreSamples(in: window.horizontal, count: count)
            if !unresolved { try tracer.trace() }
            var holes = profile.breaks.compactMap { boundary -> CGPoint? in
                guard boundary.kind == .hole, let y = boundary.limit, window.vertical.contains(y),
                    window.horizontal.contains(boundary.x)
                else { return nil }
                let p = window.position(of: CGPoint(x: boundary.x, y: y))
                return CGPoint(x: size.width * p.x, y: size.height * p.y)
            }
            for boundary in profile.breaks where window.horizontal.contains(boundary.x) {
                for y in boundary.open where window.vertical.contains(y) {
                    let p = window.position(of: CGPoint(x: boundary.x, y: y))
                    holes.append(CGPoint(x: size.width * p.x, y: size.height * p.y))
                }
            }
            let endpoints = profile.breaks.compactMap { point -> CGPoint? in
                guard point.kind == .boundary || point.kind == .possibleJump || point.included != nil,
                    window.horizontal.contains(point.x)
                else { return nil }
                let exact = point.included ?? point.limit
                let sampled = point.open.isEmpty ? line.function.sample(point.x) : nil
                guard let y = exact ?? sampled, window.vertical.contains(y)
                else { return nil }
                let unit = window.position(of: CGPoint(x: point.x, y: y))
                return CGPoint(x: size.width * unit.x, y: size.height * unit.y)
            }
            layers.append(
                Layer(
                    series: line, paths: tracer.paths, holes: holes, endpoints: endpoints,
                    incomplete: tracer.samples >= tracer.budget || unresolved, sampleCount: tracer.samples))
        }
        self.layers = layers
    }

    public func screenPoint(x: Double, y: Double) -> CGPoint {
        let unit = window.position(of: CGPoint(x: x, y: y))
        return CGPoint(x: size.width * unit.x, y: size.height * unit.y)
    }
}

private struct CurveTracer {
    let function: BoundFunction
    let window: GraphWindow
    let size: CGSize
    let intervals: Int
    let cuts: [Double]
    let budget: Int
    var samples = 0
    var paths = [[CGPoint]]()
    var path = [CGPoint]()

    mutating func trace() throws {
        if cuts.isEmpty, let polynomial = PolynomialSampler(function.term),
            (window.minX == 0 || abs(window.minX) > 1e-44), (window.maxX == 0 || abs(window.maxX) > 1e-44)
        {
            try tracePolynomial(polynomial)
            return
        }
        var x0 = window.minX
        var y0 = sample(x0)
        var boundary = 0
        for i in 1...intervals {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            if samples >= budget { break }
            let x1 = i == intervals ? window.maxX : window.minX + Double(i) / Double(intervals) * window.width
            let y1 = sample(x1)
            while boundary < cuts.count, cuts[boundary] < x0 { boundary += 1 }
            if boundary < cuts.count && cuts[boundary] <= x1 {
                // Never join samples across a known pole, removable hole or
                // piecewise boundary, even when the two endpoints coincide.
                flush()
            } else {
                segment(from: x0, y0, to: x1, y1, depth: 0)
            }
            x0 = x1
            y0 = y1
        }
        flush()
    }

    private mutating func tracePolynomial(_ sampler: PolynomialSampler) throws {
        var x0 = window.minX
        var y0 = sample(x0)
        let count = Double(intervals)
        let scale = Double(size.height) / window.height
        for i in stride(from: 1, through: intervals, by: 2) {
            if i % 64 == 1 { try Task.checkCancellation() }
            guard samples <= budget - 4 else { samples = budget; break }
            let x1 = i == intervals ? window.maxX : window.minX + Double(i) / count * window.width
            let x2 = i + 1 >= intervals ? window.maxX : window.minX + Double(i + 1) / count * window.width
            let points = SIMD4(x0 + (x1 - x0) / 2, x1, x1 + (x2 - x1) / 2, x2)
            let y = (window.maxY - sampler.values(at: points)) * scale
            samples += i == intervals ? 2 : 4
            segment(from: x0, y0, to: x1, y[1], depth: 0, midpoint: y[0])
            if i < intervals { segment(from: x1, y[1], to: x2, y[3], depth: 0, midpoint: y[2]) }
            x0 = x2
            y0 = y[3]
        }
        flush()
    }

    /// Convert to viewport coordinates before clipping. Values far beyond the
    /// graphics domain cannot be passed to Core Graphics or a Metal-backed view.
    private mutating func sample(_ x: Double) -> Double? {
        guard samples < budget else { return nil }
        samples += 1
        guard let y = function.sample(x) else { return nil }
        let p = (window.maxY - y) / window.height * size.height
        guard p.isFinite else { return nil }
        return p
    }

    private mutating func segment(
        from x0: Double, _ y0: Double?, to x1: Double, _ y1: Double?, depth: Int, midpoint: Double? = nil
    ) {
        guard x1 > x0 else { flush(); return }
        let x = x0 + (x1 - x0) / 2
        let mid = midpoint ?? sample(x)
        if let a = y0, let b = y1, let m = mid {
            if (a < 0 && b < 0 && m < 0) || (a > size.height && b > size.height && m > size.height) {
                flush()
                return
            }
            let deviation = abs(m - (a / 2 + b / 2))
            if deviation < 0.4 {
                append(x0, a, x1, b)
                return
            }
        } else if y0 == nil && y1 == nil && mid == nil {
            flush()
            return
        }
        // A jump does not become a vertical stroke at the refinement limit.
        guard depth < 7, samples < budget, x > x0, x < x1 else { flush(); return }
        segment(from: x0, y0, to: x, mid, depth: depth + 1)
        segment(from: x, mid, to: x1, y1, depth: depth + 1)
    }

    private mutating func append(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        let a = (x0 - window.minX) / window.width * size.width
        let b = (x1 - window.minX) / window.width * size.width
        func clipped(_ x: Double, _ y: Double) -> CGPoint? {
            if (0...size.height).contains(y) { return CGPoint(x: x, y: y) }
            let edge: CGFloat = y < 0 ? 0 : size.height
            guard y1 != y0, (y1 - y0).isFinite else { return nil }
            let t = (edge - y0) / (y1 - y0)
            guard t.isFinite, (0...1).contains(t) else { return nil }
            return CGPoint(x: a + t * (b - a), y: edge)
        }
        guard let start = clipped(a, y0), let end = clipped(b, y1) else { flush(); return }
        if path.last != start { flush(); path.append(start) }
        path.append(end)
        if end.y != y1 { flush() }
    }

    private mutating func flush() {
        if path.count > 1 { paths.append(path) }
        path = []
    }
}
