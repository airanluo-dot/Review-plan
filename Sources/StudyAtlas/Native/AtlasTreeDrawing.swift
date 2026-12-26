#if os(macOS)
import AppKit

extension AtlasPainter {
    func drawTree(_ canopy: Canopy) {
        let region = camera.visible(in: size, padding: 130)
        var visibleIDs = canopy.visible(in: region)
        // An off-screen selected leaf can share a visible length of stem.
        if let selected, let i = canopy.index(for: selected),
            canopy.placements[i].stem != nil, !visibleIDs.contains(i)
        {
            visibleIDs.append(i)
        }
        let trail = Set(selected.map { tree.chain(to: $0) } ?? [])
        let subject = selected != nil && selected != canopy.root
        let emphasis: CGFloat = highContrast ? 1 : 0.72
        let root = screen(.zero)
        // The three short root strokes terminate below the library, never at a data item.
        for end in [CGPoint(x: -65, y: 41), CGPoint(x: 0, y: 50), CGPoint(x: 65, y: 41)] {
            let point = screen(end)
            curve(
                AtlasCurve(root, screen(.init(x: 0, y: 39)), screen(.init(x: end.x * 0.52, y: 31)), point),
                color: NSColor.secondaryLabelColor.withAlphaComponent(0.5), width: max(1, min(3, 2 * scale)))
        }
        var bins = CanopyStrokeBins(in: visible.insetBy(dx: -14, dy: -14))
        var trunks = Set<String>()
        let chosen = selected
        // A shared trunk is drawn just once, followed by the active route so
        // its color never disappears under another branch.
        var emphasized = [(AtlasCurve, CGFloat)]()
        func drawArm(_ arm: AtlasCurve, color: NSColor, width: CGFloat, active: Bool) {
            if active { emphasized.append((arm, width)) } else { curve(arm, color: color, width: width) }
        }
        for i in visibleIDs {
            let item = canopy.placements[i]
            guard let branch = item.branch, let parent = item.parent else { continue }
            let active = chosen != nil && trail.contains(item.id)
            let arm = AtlasCurve(screen(branch.a), screen(branch.b), screen(branch.c), screen(branch.d))
            let match = highlights.contains(item.id)
            let tint = active ? NSColor.controlAccentColor : hue(item.id)
            let alpha: CGFloat = subject && !active && !match ? 0.30 : (active ? 1 : emphasis)
            let color = tint.withAlphaComponent(alpha)
            let thickness = max(1, min(12, (item.depth == 1 ? 5.3 : (item.depth == 2 ? 3.9 : 2.35)) * scale))
            let representsStem = item.stem?.representative == item.id
            let drawsBranch = item.stem == nil || representsStem || active
            if drawsBranch && (active || match || bins.accept(arm, layer: item.depth)) {
                drawArm(arm, color: color, width: thickness, active: active)
            }
            // At very high zoom, keep the topology legible when text reaches
            // its ergonomic size limit. Never allocate a world-sized bitmap.
            let from = screen(parent)
            if camera.rowScale > labelScale, drawsBranch,
                let id = tree.nodes[item.id]?.parent, active || trunks.insert(id).inserted
            {
                drawArm(AtlasCurve(from, from, arm.a, arm.a), color: color, width: thickness, active: active)
            }
            var tip = arm.d
            var weight = thickness
            if let stem = item.stem, let twig = item.twig {
                let a = screen(twig.a)
                let top = screen(stem.top)
                if representsStem {
                    let ink = hue(stem.representative).withAlphaComponent(subject ? 0.30 : emphasis)
                    drawArm(AtlasCurve(arm.d, arm.d, top, top), color: ink, width: thickness * 0.69, active: false)
                }
                if active {
                    drawArm(AtlasCurve(arm.d, arm.d, a, a), color: color, width: thickness * 0.69, active: true)
                }
                weight = min(thickness, max(1, scale * 2.1))
                tip = screen(twig.d)
                let sprout = AtlasCurve(a, screen(twig.b), screen(twig.c), tip)
                drawArm(sprout, color: color, width: weight, active: active)
            }
            if camera.rowScale > labelScale || isOverview || item.stem == nil && branch.d.y != item.frame.maxY {
                let to = screen(item.center)
                drawArm(AtlasCurve(tip, tip, to, to), color: color, width: weight, active: active)
            }
        }
        flushBranches()
        for (arm, width) in emphasized {
            curve(arm, color: NSColor.controlAccentColor.withAlphaComponent(0.105), width: width + 7)
        }
        flushBranches()
        for (arm, width) in emphasized { curve(arm, color: .controlAccentColor, width: width + 1) }
        flushBranches()
        context.saveGState()
        context.setAlpha(1 - overviewOpacity)
        for i in visibleIDs {
            let item = canopy.placements[i]
            let point = screen(item.center)
            if isOverview { density.add(item.id, at: item.center) }
            if overviewOpacity >= 1 { continue }
            let area = rect(at: point, width: item.frame.width * labelScale, height: item.frame.height * labelScale)
            guard area.intersects(visible), let node = tree.nodes[item.id] else { continue }
            let isRoot = item.depth == 0
            let emphasized = trail.contains(item.id)
            let active = item.id == selected
            let hovering = item.id == hovered
            let highlighted = highlights.contains(item.id)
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
            let iconOpacity = max(0, min(1, (s - 0.65) / 0.18))
            if iconOpacity > 0 {
                symbol(node.symbol, in: symbolRect, color: (active ? ink : color).withAlphaComponent(iconOpacity))
            }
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
            let start = area.minX + (10 + 22 * iconOpacity) * s
            let titleFrame = CGRect(x: start, y: area.minY, width: tail - start, height: area.height)
            text(
                node.title, in: titleFrame,
                size: max(11.25, (isRoot ? 15.5 : (node.kind == .course ? 14.5 : 13.5)) * s),
                weight: isRoot || node.kind == .course ? .semibold : (node.isFile ? .regular : .medium), color: ink)
            if overviewOpacity < 0.5 { hits.append(AtlasHit(ids: [item.id], frame: area, fold: foldHit)) }
        }
        context.restoreGState()
    }
}
#endif
