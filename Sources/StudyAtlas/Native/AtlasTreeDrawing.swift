#if os(macOS)
import AppKit

extension AtlasPainter {
    func drawTree(_ canopy: Canopy, fold: CanopyFold.Frame? = nil) {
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
                for node in tree.chain(to: key) {
                    guard let i = canopy.index(for: node) else { continue }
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
        let trail = Set(selected.map { tree.chain(to: $0) } ?? [])
        let subject = selected != nil && selected != canopy.root
        let emphasis: CGFloat = highContrast ? 1 : 0.43 + 0.29 * completeness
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
            let item = placement(i)
            guard let branch = item.branch, let parent = item.parent else { continue }
            let active = chosen != nil && trail.contains(item.id)
            let arm = AtlasCurve(screen(branch.a), screen(branch.b), screen(branch.c), screen(branch.d))
            let match = highlights.contains(item.id)
            let tint = active ? NSColor.controlAccentColor : hue(item.id)
            let revealed = fold?.opacity(at: i) ?? 1
            let strength = (emphasizedEdges.isEmpty ? 1 : max(completeness, emphasizedEdges[i] ?? 0)) * revealed
            let support = max(strength, (supports[i] ?? 0) * revealed)
            if support <= 0 { continue }
            let alpha: CGFloat = subject && !active && !match ? 0.30 : (active ? 1 : emphasis)
            let color = tint.withAlphaComponent(alpha * support)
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
                // A representative may be needed only as the shared base
                // of another file's path. Don't draw its own outgoing stub.
                // Trace just the prefix to represented endpoints. Equal
                // segments share a single stroke in the path batch.
                let stroke = hue(stem.representative)
                let baseOpacity = subject ? 0.30 : emphasis
                if representsStem && (completeness > 0 || emphasizedEdges.isEmpty) {
                    let top = screen(stem.top)
                    let ink = stroke.withAlphaComponent(
                        baseOpacity * revealed * (emphasizedEdges.isEmpty ? 1 : completeness))
                    drawArm(AtlasCurve(arm.d, arm.d, top, top), color: ink, width: thickness * 0.69, active: false)
                }
                if strength <= 0 { continue }
                if active || strength > completeness {
                    let ink = active ? color : stroke.withAlphaComponent(baseOpacity * strength)
                    drawArm(AtlasCurve(arm.d, arm.d, a, a), color: ink, width: thickness * 0.69, active: active)
                }
                weight = min(thickness, max(1, scale * 2.1))
                tip = screen(twig.d)
                let sprout = AtlasCurve(a, screen(twig.b), screen(twig.c), tip)
                drawArm(sprout, color: tint.withAlphaComponent(alpha * strength), width: weight, active: active)
            }
            if transform.yScale > labelScale || detail < 1 || item.stem == nil && branch.d.y != item.frame.maxY {
                let to = screen(item.center)
                drawArm(
                    AtlasCurve(tip, tip, to, to), color: tint.withAlphaComponent(alpha * strength), width: weight,
                    active: active)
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
            let item = placement(i)
            let point = screen(item.center)
            let area = labels.card(at: point, dimensions: item.frame.size)
            guard area.intersects(visible), let node = tree.nodes[item.id] else { continue }
            let opacityOfNode = fold?.opacity(at: i) ?? 1
            if opacityOfNode <= 0 { continue }
            if fold != nil { context.saveGState(); context.setAlpha(opacityOfNode) }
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
            let icon = labels.icon(in: area, timeline: false)
            symbol(node.symbol, in: icon, color: active ? ink : color)
            var foldHit: CGRect?
            let opacity = labels.titleOpacity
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
                    let fraction = fold?.badge(at: i) ?? 1
                    let badge = CGRect(
                        x: tail - 32 * s * fraction, y: area.minY, width: 32 * s * fraction, height: area.height)
                    if fraction > 0 && badge.minX > icon.maxX {
                        text(
                            "\(node.fileCount)", in: badge, size: 11 * s, weight: .medium,
                            color: ink.withAlphaComponent(opacity * fraction),
                            align: .center, digits: true)
                    }
                    tail -= 32 * s * fraction
                }
                let start = icon.maxX + 5 * s
                let titleFrame = CGRect(x: start, y: area.minY, width: tail - start, height: area.height)
                text(
                    node.title, in: titleFrame,
                    size: max(10.75, (isRoot ? 15.5 : (node.kind == .course ? 14.5 : 13.5)) * s),
                    weight: isRoot || node.kind == .course ? .semibold : (node.isFile ? .regular : .medium),
                    color: textInk)
            }
            if fold != nil { context.restoreGState() }
            if opacityOfNode >= 0.5 { hits.append(AtlasHit(ids: [item.id], frame: area, fold: foldHit)) }
        }
    }
}
#endif
