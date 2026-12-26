import Foundation

/// A bounded drawing plan in document indices, independent of AppKit.
/// For a tree, paths index placements. On a timeline they index segments.
/// A summary uses its representative's real geometry in either projection.
public struct AtlasTrace: Sendable {
    struct Key: Equatable {
        let revision: UUID
        let axis: Chronology.Axis?
        let camera: AtlasCamera
        let size: CGSize
        let selected: String?
    }

    let key: Key?
    public let paths: [Int]
    public let labels: [Int]
    public let pins: [Int]
    let markers: [AtlasDensity.Group]
    let emphasis: [Int: CGFloat]
    let supports: [Int: CGFloat]
    let completeness: CGFloat
    public var summaryCount: Int { markers.reduce(0) { $0 + ($1.ids.isEmpty ? 0 : 1) } }

    public init(
        tree source: Canopy, camera: AtlasCamera, size: CGSize, selected: String? = nil,
        fold: CanopyFold.Frame? = nil
    ) {
        let canopy = fold?.layout ?? source
        key =
            fold == nil
            ? Key(revision: canopy.revision, axis: nil, camera: camera, size: size, selected: selected) : nil
        let scale = camera.scale
        let isOverview = scale < AtlasLabels.overviewLimit
        func placement(_ i: Int) -> Canopy.Placement { fold?.placement(at: i) ?? canopy.placements[i] }
        let region = camera.visible(in: size, padding: 130)
        var visibleIDs = fold?.visible(in: region) ?? canopy.visible(in: region)
        let completeness = atlasEase(scale, from: 0.16, to: 0.39)
        var summaries = [AtlasDensity.Group]()
        var emphasizedEdges = [Int: CGFloat]()
        var supports = [Int: CGFloat]()
        if isOverview {
            var density = AtlasDensity(camera: camera, size: size, capacity: visibleIDs.count)
            for i in visibleIDs {
                let node = placement(i)
                density.add(
                    node.id, at: node.center, ordinal: node.ordinal, tier: node.id == selected ? 4 : node.priority,
                    disclosure: fold?.opacity(at: i) ?? 1)
            }
            summaries = density.markers
        }
        // At small scales draw only the union of the represented paths.
        // Share each stem, preserve ancestor links and keep selection exact.
        if completeness < 1 {
            func include(_ key: String, value: CGFloat) {
                var current = canopy.index(for: key)
                while let i = current {
                    current = canopy.placements[i].parentIndex
                    if let old = emphasizedEdges[i], old >= value { break }
                    emphasizedEdges[i] = max(emphasizedEdges[i] ?? 0, value)
                    if let stem = canopy.placements[i].stem, let r = canopy.index(for: stem.representative) {
                        supports[r] = max(supports[r] ?? 0, value)
                    }
                }
            }
            for group in summaries { include(group.representative, value: group.growth) }
            if let selected { include(selected, value: 1) }
            if completeness == 0 && !emphasizedEdges.isEmpty {
                visibleIDs = Set(emphasizedEdges.keys).union(supports.keys).sorted()
            }
        }
        if let selected, let i = canopy.index(for: selected),
            canopy.placements[i].stem != nil, !visibleIDs.contains(i)
        {
            visibleIDs.append(i)
        }

        self.paths = visibleIDs
        self.labels = isOverview ? [] : visibleIDs
        pins = []
        markers = summaries
        emphasis = emphasizedEdges
        self.supports = supports
        self.completeness = completeness
    }

    public init(timeline layout: Chronology.Layout, camera: AtlasCamera, size: CGSize, selected: String? = nil) {
        key = Key(revision: layout.revision, axis: layout.axis, camera: camera, size: size, selected: selected)
        let scale = camera.scale
        let isOverview = scale < AtlasLabels.overviewLimit
        let completeness = atlasEase(scale, from: 0.16, to: 0.39)
        let indices = layout.visible(
            in: camera.visible(in: size, padding: isOverview ? 140 : 15),
            minimumDistance: 4 / scale, selected: selected, includeBranches: completeness > 0)
        var summaries = [AtlasDensity.Group]()
        var emphasizedEdges = [Int: CGFloat]()
        var segments = indices.segments
        if isOverview {
            var density = AtlasDensity(
                camera: camera, size: size, separateSides: true, capacity: indices.placements.count)
            for i in indices.placements {
                let item = layout.placements[i]
                density.add(item.id, at: item.center, ordinal: item.sourceIndex, tier: item.id == selected ? 1 : 0)
            }
            summaries = density.markers
            if completeness < 1 {
                func include(_ key: String, value: CGFloat) {
                    guard let item = layout.placement(for: key) else { return }
                    for i in item.segmentRange { emphasizedEdges[i] = value }
                }
                for group in summaries { include(group.representative, value: group.growth) }
                if let selected { include(selected, value: 1) }
                // A coalesced background path may have a different owner.
                // Always include each visible summary's own exact route.
                if completeness == 0 {
                    segments = emphasizedEdges.keys.sorted()
                } else {
                    let existing = Set(segments)
                    segments += emphasizedEdges.keys.filter { !existing.contains($0) }.sorted()
                }
            }
        }

        self.paths = segments
        self.labels = isOverview ? [] : indices.placements
        pins = indices.pins
        markers = summaries
        emphasis = emphasizedEdges
        supports = [:]
        self.completeness = completeness
    }
}
