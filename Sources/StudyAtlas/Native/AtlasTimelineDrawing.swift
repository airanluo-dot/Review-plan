#if os(macOS)
import AppKit

extension AtlasPainter {
    func drawTimeline(_ layout: Chronology.Layout) {
        let x = screen(.zero).x
        let spineColor = NSColor.secondaryLabelColor
        let spineVisible = x > -100 && x < size.width + 100
        let s = labelScale
        if spineVisible {
            line(
                from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: size.height),
                color: spineColor.withAlphaComponent(0.64),
                width: highContrast ? 2.7 : 1.75)
        }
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
        // Keep a clear gutter on both sides of the ruler at overview scale.
        let shift = AtlasDensity.gutter(for: Chronology.firstColumn, scale: scale)
        func project(_ world: CGPoint) -> CGPoint {
            var value = screen(world)
            if world.x != 0 { value.x += world.x > 0 ? shift : -shift }
            return value
        }
        var active = [AtlasCurve]()
        var nearbyBranches = [CGRect]()
        let clip = visible.insetBy(dx: -12, dy: -12)
        for i in segments {
            let segment = layout.segments[i]
            let a = project(segment.from)
            var b = project(segment.to)
            if segment.isTerminal && (detail < 1 || scale > s) {
                let sign: CGFloat = segment.to.x < 0 ? -1 : 1
                let half = Chronology.cardSize.width / 2
                let middle = CGPoint(x: segment.to.x + sign * half, y: segment.to.y)
                let halfWidth = isOverview ? 0 : labels.card(at: .zero, dimensions: Chronology.cardSize).width / 2
                b.x = project(middle).x - sign * halfWidth
            }
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
                min(a.y, b.y) <= clip.maxY && max(a.y, b.y) >= clip.minY && min(a.x, b.x) <= clip.maxX
                    && max(a.x, b.x) >= clip.minX
            else { continue }
            if spineVisible && scale >= 0.56 && min(abs(a.x - x), abs(b.x - x)) < 64 {
                nearbyBranches.append(
                    CGRect(
                        x: min(a.x, b.x) - 3, y: min(a.y, b.y) - 3,
                        width: abs(b.x - a.x) + 6, height: abs(b.y - a.y) + 6))
            }
            let width = b.x - a.x
            let curveValue = AtlasCurve(
                a, CGPoint(x: a.x + width * 0.54, y: a.y), CGPoint(x: b.x - width * 0.54, y: b.y), b)
            if selected == segment.id { active.append(curveValue); continue }
            let tint = hue(segment.id)
            let strength = max(completeness, emphasizedEdges[i] ?? 0)
            curve(
                curveValue, color: tint.withAlphaComponent((highContrast ? 0.94 : 0.65) * strength),
                width: max(1, min(3, scale * 2)))
        }
        flushBranches()
        for arm in active { curve(arm, color: NSColor.controlAccentColor.withAlphaComponent(0.13), width: 7) }
        flushBranches()
        for arm in active { curve(arm, color: .controlAccentColor, width: 2.6) }
        flushBranches()

        var pins = [(point: CGPoint, color: NSColor, chosen: Bool, radius: CGFloat)]()
        if spineVisible {
            let selectedY = selected.flatMap { layout.placement(for: $0) }.map {
                screen(.init(x: 0, y: $0.axisY)).y
            }
            for (j, i) in indices.pins.enumerated() {
                let event = layout.placements[i]
                let y = screen(CGPoint(x: 0, y: event.axisY)).y
                guard y >= -12 && y <= size.height + 12 else { continue }
                let chosen = event.id == selected
                // Ring diameters follow the actual free distance. Keep the
                // selected instant readable even inside a coincident cluster.
                var radius: CGFloat = chosen ? 7 : 5.5
                if !chosen {
                    // Use true neighboring instants, not the subset left by
                    // subpixel culling, for a stable radius during panning.
                    var gap = layout.pinIntervals[event.sourceIndex] * layout.axis.pointsPerSecond * scale
                    if j > 0 {
                        gap = min(gap, abs(event.axisY - layout.placements[indices.pins[j - 1]].axisY) * scale)
                    }
                    if j + 1 < indices.pins.count {
                        gap = min(gap, abs(event.axisY - layout.placements[indices.pins[j + 1]].axisY) * scale)
                    }
                    radius *= atlasEase(gap, from: 5.5, to: 15)
                    radius = min(radius, max(0, (gap - 1) * 0.5))
                    if let selectedY { radius = min(radius, max(0, abs(y - selectedY) - 8)) }
                }
                if radius > 0 {
                    pins.append((CGPoint(x: x, y: y), chosen ? .controlAccentColor : hue(event.id), chosen, radius))
                }
            }
            let region = camera.visible(in: size)
            if region.minY.isFinite && region.maxY.isFinite {
                let ticks = layout.axis.ruler(in: region.minY...region.maxY, scale: scale)
                for mark in ticks {
                    let tick = mark.tick
                    let y = screen(CGPoint(x: 0, y: tick.y)).y
                    let border = min(y, size.height - y)
                    guard border > 0 else { continue }
                    var clearance = CGFloat.infinity
                    for pin in pins { clearance = min(clearance, abs(pin.point.y - y) - pin.radius) }
                    guard clearance > 0 else { continue }
                    let weight = mark.opacity * atlasEase(border, from: 0, to: 14)
                    let labelWidth = min(114, max(40, CGFloat(tick.label.count) * 7.15 + 7))
                    let label = rect(at: CGPoint(x: x, y: y), width: labelWidth, height: 19)
                    var room = min(
                        atlasEase(scale, from: 0.56, to: 0.70), atlasEase(clearance, from: 11, to: 19),
                        atlasEase(128 * s - labelWidth, from: 0, to: 8))
                    for branch in nearbyBranches where room > 0 {
                        let dx = max(branch.minX - label.maxX, label.minX - branch.maxX)
                        let dy = max(branch.minY - label.maxY, label.minY - branch.maxY)
                        room = min(room, atlasEase(max(dx, dy), from: 0, to: 6))
                    }
                    if room < 1 {
                        let ink = spineColor.withAlphaComponent(
                            weight * (1 - room) * atlasEase(clearance, from: 1, to: 5))
                        line(from: CGPoint(x: x - 5, y: y), to: CGPoint(x: x + 5, y: y), color: ink, width: 1)
                    }
                    if room > 0 {
                        context.saveGState()
                        context.setAlpha(weight * room)
                        roundRect(label, radius: 5, fill: background)
                        text(
                            tick.label, in: label, size: 11, weight: tick.isMajor ? .semibold : .medium,
                            color: NSColor.labelColor.withAlphaComponent(highContrast ? 1 : 0.78),
                            align: .center, digits: true)
                        context.restoreGState()
                    }
                }
            }
            for pin in pins {
                disc(pin.point, radius: pin.radius, fill: background)
                disc(pin.point, radius: pin.radius * 0.77, fill: pin.color)
                disc(pin.point, radius: pin.radius * 0.29, fill: background)
            }
        }
        if isOverview { drawDensity(summaries); return }
        let calendar = Calendar.current
        let amount = detail
        for i in indices.placements {
            let entry = layout.placements[i]
            let center = screen(entry.center)
            let metrics = labels.event(at: center)
            let area = metrics.card
            guard visible.intersects(area), let item = tree.nodes[entry.id] else { continue }
            let active = selected == entry.id
            let match = highlights.contains(entry.id)
            let tint = hue(entry.id)
            let edge: NSColor =
                active || match
                ? .controlAccentColor
                : (hovered == entry.id ? tint : (highContrast ? .secondaryLabelColor : .separatorColor))
            let radius = min(area.height / 2, 8.5 + amount * (11 * s - 8.5))
            roundRect(area, radius: radius, fill: background, border: edge, width: (active || match ? 2 : 1) * s)
            if active || match || hovered == entry.id {
                roundRect(
                    area, radius: radius,
                    fill: (match ? NSColor.findHighlightColor : NSColor.controlAccentColor)
                        .withAlphaComponent(match ? 0.22 : 0.09))
            }
            if amount > 0 {
                roundRect(metrics.iconBackground, radius: 7 * s, fill: tint.withAlphaComponent(0.12 * amount))
            }
            symbol(item.symbol, in: metrics.icon, color: tint)
            if labels.titleOpacity > 0 {
                text(
                    item.title, in: metrics.title, size: metrics.titleSize, weight: .medium,
                    color: NSColor.labelColor.withAlphaComponent(labels.titleOpacity))
            }
            if labels.stampOpacity > 0 {
                let stamp = layout.axis.caption(for: entry.date, scale: scale, calendar: calendar)
                let pointSize = min(metrics.stamp.height, metrics.stamp.width / max(1, CGFloat(stamp.count) * 0.62))
                text(
                    stamp, in: metrics.stamp, size: pointSize,
                    color: NSColor.labelColor.withAlphaComponent((highContrast ? 1 : 0.76) * labels.stampOpacity),
                    digits: true)
            }
            hits.append(AtlasHit(ids: [item.id], frame: area, fold: nil))
        }
    }
}
#endif
