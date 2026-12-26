import AppKit
import StudyAtlas

extension AtlasPainter {
    func drawTree() {
        let canopy = projection.canopy
        let region = camera.visible(in: size, padding: 110)
        let visibleIDs = canopy.visible(in: region)
        let trail = Set(model.selected.map { projection.tree.chain(to: $0) } ?? [])
        let subject = model.selected != nil && model.selected != canopy.root
        let emphasis: CGFloat = highContrast ? 1 : 0.72
        let root = screen(.zero)
        // The three short root strokes terminate below the library, never at a data item.
        for end in [CGPoint(x: -65, y: 41), CGPoint(x: 0, y: 50), CGPoint(x: 65, y: 41)] {
            let point = screen(end)
            curve(
                AtlasCurve(root, screen(.init(x: 0, y: 39)), screen(.init(x: end.x * 0.52, y: 31)), point),
                color: NSColor.secondaryLabelColor.withAlphaComponent(0.5), width: max(1, min(3, 2 * scale)))
        }
        var linkBins = Set<Int>()
        for i in visibleIDs {
            let item = canopy.placements[i]
            guard let parent = item.parent else { continue }
            let from = screen(parent)
            let to = screen(item.center)
            let active = trail.contains(item.id)
            if scale < 0.04 && !active {
                // Adjacent stems occupy the same display pixel at overview scale.
                let x = min(max(to.x, -100), size.width + 100)
                let tag = Int(x.rounded()) * 32 + item.depth
                guard linkBins.insert(tag).inserted else { continue }
            }
            let ordered = active || model.highlights.contains(item.id)
            let color = active ? NSColor.controlAccentColor : hue(item.id)
            let alpha: CGFloat = subject && !ordered ? 0.28 : (active ? 1 : emphasis)
            let thickness = max(1, min(12, (item.depth == 1 ? 5.3 : (item.depth == 2 ? 3.9 : 2.35)) * scale))
            let reach = (from.y - to.y)
            let arm = AtlasCurve(
                from, CGPoint(x: from.x, y: from.y - reach * 0.64),
                CGPoint(x: to.x, y: to.y + reach * 0.58), to)
            if active { curve(arm, color: color.withAlphaComponent(0.105), width: thickness + 7) }
            curve(arm, color: color.withAlphaComponent(alpha), width: active ? thickness + 1 : thickness)
        }
        context.saveGState()
        context.setAlpha(1 - overviewOpacity)
        for i in visibleIDs {
            let item = canopy.placements[i]
            let point = screen(item.center)
            if isOverview { density.add(item.id, at: point, in: size) }
            if overviewOpacity >= 1 { continue }
            let area = rect(at: point, width: item.frame.width * labelScale, height: item.frame.height * labelScale)
            guard area.intersects(visible), let node = projection.tree.nodes[item.id] else { continue }
            let isRoot = item.depth == 0
            let emphasized = trail.contains(item.id)
            let active = item.id == model.selected
            let hovering = item.id == hovered
            let highlighted = model.highlights.contains(item.id)
            let color = isRoot ? NSColor.controlAccentColor : hue(item.id)
            let ink = active ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor
            let solid = active ? NSColor.controlAccentColor : background
            let edge =
                emphasized || highlighted
                ? NSColor.controlAccentColor
                : (hovering ? color : color.withAlphaComponent(node.isFile ? 0.42 : 0.7))
            let radius = (node.isFile ? 9 : area.height / (2 * labelScale)) * labelScale
            roundRect(
                area, radius: radius, fill: solid, border: edge,
                width: (hovering || emphasized || highlighted ? 2.1 : 1.05) * labelScale)
            if !active && !node.isFile {
                roundRect(area, radius: radius, fill: color.withAlphaComponent(isRoot || hovering ? 0.18 : 0.10))
            }
            if highlighted && !active {
                roundRect(area, radius: radius, fill: NSColor.findHighlightColor.withAlphaComponent(0.28))
            }
            let s = labelScale
            let symbolRect = CGRect(x: area.minX + 10 * s, y: point.y - 8.5 * s, width: 17 * s, height: 17 * s)
            symbol(node.symbol, in: symbolRect, color: active ? ink : color)
            let showArrow = !node.isFile && !node.children.isEmpty
            var tail = area.maxX - 8 * s
            var foldHit: CGRect?
            if showArrow {
                let target = CGRect(x: area.maxX - 25 * s, y: area.minY, width: 25 * s, height: area.height)
                foldHit = target
                symbol(
                    item.folded ? "chevron.up" : "chevron.down",
                    in: rect(at: .init(x: target.midX - 2 * s, y: point.y), width: 10 * s, height: 10 * s),
                    color: ink)
                tail = target.minX
            }
            if item.folded {
                let badge = CGRect(x: tail - 32 * s, y: area.minY, width: 32 * s, height: area.height)
                text(
                    "\(node.fileCount)", in: badge, size: 11 * s, weight: .medium, color: ink, align: .center,
                    digits: true)
                tail -= 32 * s
            }
            let titleFrame = CGRect(
                x: symbolRect.maxX + 5 * s, y: area.minY, width: tail - symbolRect.maxX - 5 * s, height: area.height
            )
            text(
                node.title, in: titleFrame, size: (isRoot ? 15.5 : (node.kind == .course ? 14.5 : 13.5)) * s,
                weight: isRoot || node.kind == .course ? .semibold : (node.isFile ? .regular : .medium), color: ink)
            if overviewOpacity < 0.5 { hits.append(AtlasHit(ids: [item.id], frame: area, fold: foldHit)) }
        }
        context.restoreGState()
    }
}
