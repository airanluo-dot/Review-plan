import Foundation

/// Semantic zoom is derived entirely from the current camera. A map can pan
/// under the pointer without items snapping to a grid attached to the window.
/// Neighboring resolutions crossfade. Only the dominant layer accepts input.
public struct AtlasDensity: Sendable {
    public struct Group: Sendable {
        public fileprivate(set) var ids: [String]
        private let tile: CGPoint
        private let pitch: CGSize
        private var sum: CGPoint
        private let size: CGSize
        private var containsVisible: Bool

        fileprivate init(id: String, point: CGPoint, tile: CGPoint, pitch: CGSize, size: CGSize) {
            self.size = size
            containsVisible = CGRect(origin: .zero, size: size).contains(point)
            ids = [id]
            sum = point
            self.tile = tile
            self.pitch = pitch
        }

        fileprivate mutating func append(_ id: String, point: CGPoint) {
            ids.append(id)
            if !containsVisible { containsVisible = CGRect(origin: .zero, size: size).contains(point) }
            sum.x += point.x
            sum.y += point.y
        }

        public var frame: CGRect {
            let n = CGFloat(ids.count)
            let width = min(
                max(18, pitch.width - 4), ids.count == 1 ? 24 : max(31, CGFloat(String(ids.count).count) * 8 + 16))
            let height = min(24, max(12, pitch.height - 3))
            // Keep summaries near their members, inside non-overlapping tiles.
            let dx = max(0, (pitch.width - width) * 0.5 - 1)
            let dy = max(0, (pitch.height - height) * 0.5 - 1)
            func center(_ average: CGFloat, _ middle: CGFloat, _ radius: CGFloat, _ half: CGFloat, _ limit: CGFloat)
                -> CGFloat
            {
                let goal = containsVisible ? max(half, min(limit - half, average)) : average
                let c = min(middle + radius, max(middle - radius, goal))
                // A cell mostly outside the window can still contain a visible
                // member. Leave a clickable intersection on that edge.
                return containsVisible ? max(1 - half, min(limit + half - 1, c)) : c
            }
            let x = center(sum.x / n, tile.x, dx, width / 2, size.width)
            let y = center(sum.y / n, tile.y, dy, height / 2, size.height)
            return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        }
    }

    fileprivate struct Cell: Hashable, Sendable { let x: CGFloat; let y: CGFloat }

    public struct Layer: Sendable {
        public let opacity: CGFloat
        public let interactive: Bool
        public fileprivate(set) var groups = [Group]()
        fileprivate var buckets = [Cell: Int]()
        fileprivate let unit: CGSize?
    }

    private let camera: AtlasCamera
    private let size: CGSize
    private let separateSides: Bool
    public private(set) var layers: [Layer]

    public init(camera: AtlasCamera, size: CGSize, separateSides: Bool = false) {
        self.camera = camera
        self.size = size
        self.separateSides = separateSides
        // A last layer of individual icons sits exactly at the file positions.
        var amount = max(0, log2(0.42) - camera.exponent)
        if let origin = camera.fittedExponent {
            let start = log2(0.42) - origin
            if start >= 0.5 {
                amount += (start.rounded() - start) * min(1, amount / start)
            }
        }
        let level = floor(amount)
        let t = CGFloat(min(1, max(0, (amount - level - 0.28) / 0.44)))
        let mix = t * t * (3 - 2 * t)
        func tile(_ step: Double) -> CGSize? {
            guard step >= 1 else { return nil }
            let power = CGFloat(exp2(step - 1))
            return CGSize(width: 272 * power, height: 158 * power)
        }
        layers = mix == 1 ? [] : [Layer(opacity: 1 - mix, interactive: mix < 0.5, unit: tile(level))]
        if mix > 0 {
            layers.append(Layer(opacity: mix, interactive: mix >= 0.5, unit: tile(level + 1)))
        }
    }

    public mutating func add(_ id: String, at world: CGPoint) {
        let point = camera.project(world, size: size)
        guard point.x >= -125, point.x <= size.width + 125,
            point.y >= -80, point.y <= size.height + 80
        else { return }
        let scale = camera.scale
        for i in layers.indices {
            guard let unit = layers[i].unit else {
                let diameter = min(27, max(14, scale * 64))
                let pitch = CGSize(width: diameter + 1, height: diameter)
                layers[i].groups.append(Group(id: id, point: point, tile: point, pitch: pitch, size: size))
                continue
            }
            // A half-tile origin keeps left and right timeline branches
            // distinct even when the entire domain fits in just a few pixels.
            let x = separateSides ? floor(world.x / unit.width) + 0.5 : (world.x / unit.width).rounded()
            let distinctTiers = camera.rowScale > scale && camera.rowScale >= 0.4
            let pitchY = unit.height * scale / camera.rowScale
            let y = distinctTiers ? world.y : (world.y / pitchY).rounded()
            let cell = Cell(x: x, y: y)
            if let index = layers[i].buckets[cell] {
                layers[i].groups[index].append(id, point: point)
            } else {
                let center = camera.project(
                    CGPoint(x: x * unit.width, y: distinctTiers ? y : y * pitchY), size: size)
                guard center.x.isFinite, center.y.isFinite else { continue }
                layers[i].buckets[cell] = layers[i].groups.count
                let pitch = CGSize(width: unit.width * scale, height: distinctTiers ? 29 : unit.height * scale)
                layers[i].groups.append(Group(id: id, point: point, tile: center, pitch: pitch, size: size))
            }
        }
    }
}
