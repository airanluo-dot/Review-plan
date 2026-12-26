#if os(macOS)
import AppKit

extension AtlasPainter {
    func drawTree(_ canopy: Canopy) {
        let region = camera.visible(in: size, padding: 130)
        var visibleIDs = canopy.visible(in: region)
        let completeness = atlasEase(scale, from: 0.16, to: 0.39)
        var summaries = [AtlasDensity.Group]()
        var emphasizedEdges = [Int: CGFloat]()
        if isOverview {
            var density = AtlasDensity(camera: camera, size: size)
            for i in visibleIDs {
                let node = canopy.placements[i]
                density.add(node.id, at: node.center, ordinal: i, tier: node.priority)
            }
            summaries = density.groups
        }
        // At small scales draw only the union of the represented paths.
        // Share each stem, preserve ancestor links and keep selection exact.
        if completeness < 1 {
            func include(_ key: String, value: CGFloat) {
                for node in tree.chain(to: key) {
                    guard let i = canopy.index(for: node) else { continue }
                    emphasizedEdges[i] = max(emphasizedEdges[i] ?? 0, value)
                    if let stem = canopy.placements[i].stem, let r = canopy.index(for: stem.representative) {
                        emphasizedEdges[r] = max(emphasizedEdges[r] ?? 0, value)
                    }
                }
            }
            for group in summaries { include(group.representative, value: group.growth) }
            if let selected { include(selected, value: 1) }
            if completeness == 0 && !emphasizedEdges.isEmpty { visibleIDs = emphasizedEdges.keys.sorted() }
        }
        if let selected, let i = canopy.index(for: selected),
            canopy.placements[i].stem != nil, !visibleIDs.contains(i)
        {
            visibleIDs.append(i)
        }
        let trail = Set(selected.map { tree.chain(to: $0) } ?? [])
        let subject = selected != nil && selected != canopy.root
        let emphasis: CGFloat = highContrast ? 1 : 0.72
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
            let strength = emphasizedEdges.isEmpty ? 1 : max(completeness, emphasizedEdges[i] ?? 0)
            let alpha: CGFloat = (subject && !active && !match ? 0.30 : (active ? 1 : emphasis)) * strength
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
            if transform.yScale > labelScale, drawsBranch,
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
                    let ink = hue(stem.representative).withAlphaComponent((subject ? 0.30 : emphasis) * strength)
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
            if transform.yScale > labelScale || isOverview || item.stem == nil && branch.d.y != item.frame.maxY {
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
        if isOverview { drawDensity(summaries); return }
        let amount = detail
        let s = labelScale
        for i in visibleIDs {
            let item = canopy.placements[i]
            let point = screen(item.center)
            let area = card(at: point, dimensions: item.frame.size)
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
            let radius = node.isFile ? min(area.height * 0.5, 8.5 + amount * (9 * s - 8.5)) : area.height * 0.5
            roundRect(
                area, radius: radius, fill: solid, border: edge,
                width: (hovering || emphasized || highlighted ? 2.1 : 1.05) * labelScale)
            if !active && !node.isFile {
                roundRect(area, radius: radius, fill: color.withAlphaComponent(isRoot || hovering ? 0.18 : 0.10))
            }
            if highlighted && !active {
                roundRect(area, radius: radius, fill: NSColor.findHighlightColor.withAlphaComponent(0.28))
            }
            let normal = CGRect(x: area.minX + 10 * s, y: point.y - 8.5 * s, width: 17 * s, height: 17 * s)
            let compact = rect(at: point, width: 12.25, height: 12.25)
            let icon = between(compact, normal, amount)
            symbol(node.symbol, in: icon, color: active ? ink : color)
            var foldHit: CGRect?
            let opacity = atlasEase(amount, from: 0.32, to: 1)
            if opacity > 0 {
                let showArrow = !node.isFile && !node.children.isEmpty
                var tail = area.maxX - 8 * s
                let textInk = ink.withAlphaComponent(opacity)
                if showArrow {
                    let target = CGRect(x: area.maxX - 25 * s, y: area.minY, width: 25 * s, height: area.height)
                    if opacity > 0.45 { foldHit = target }
                    symbol(
                        item.folded ? "chevron.up" : "chevron.down",
                        in: rect(at: .init(x: target.midX - 2 * s, y: point.y), width: 10 * s, height: 10 * s),
                        color: ink, opacity: opacity)
                    tail = target.minX
                }
                if item.folded {
                    let badge = CGRect(x: tail - 32 * s, y: area.minY, width: 32 * s, height: area.height)
                    if badge.minX > icon.maxX {
                        text(
                            "\(node.fileCount)", in: badge, size: 11 * s, weight: .medium, color: textInk,
                            align: .center, digits: true)
                    }
                    tail -= 32 * s
                }
                let start = icon.maxX + 5 * s
                let titleFrame = CGRect(x: start, y: area.minY, width: tail - start, height: area.height)
                text(
                    node.title, in: titleFrame,
                    size: max(10.75, (isRoot ? 15.5 : (node.kind == .course ? 14.5 : 13.5)) * s),
                    weight: isRoot || node.kind == .course ? .semibold : (node.isFile ? .regular : .medium),
                    color: textInk)
            }
            hits.append(AtlasHit(ids: [item.id], frame: area, fold: foldHit))
        }
    }
}
#endif
