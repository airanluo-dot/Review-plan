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
            var density = AtlasDensity(camera: camera, size: size, separateSides: true)
            for i in indices.placements {
                let item = layout.placements[i]
                density.add(item.id, at: item.center, ordinal: item.sourceIndex)
            }
            summaries = density.groups
            if completeness < 1 {
                func include(_ key: String, value: CGFloat) {
                    guard let item = layout.placement(for: key) else { return }
                    for i in item.segmentRange { emphasizedEdges[i] = value }
                }
                for group in summaries { include(group.representative, value: group.growth) }
                if let selected { include(selected, value: 1) }
                if completeness == 0 { segments = emphasizedEdges.keys.sorted() }
            }
        }
        // Keep a clear gutter on both sides of the ruler at overview scale.
        let shift = max(0, 32 - Chronology.firstColumn * scale)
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
            if segment.isTerminal && detail < 1 {
                let sign: CGFloat = segment.to.x < 0 ? -1 : 1
                let middle = CGPoint(x: segment.to.x + sign * Chronology.cardSize.width / 2, y: segment.to.y)
                b.x = project(middle).x
            } else if segment.isTerminal && scale > s {
                let sign: CGFloat = segment.to.x < 0 ? -1 : 1
                let half = Chronology.cardSize.width / 2
                let point = CGPoint(x: segment.to.x + sign * half, y: segment.to.y)
                b.x = screen(point).x - sign * half * s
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
                    var gap = CGFloat.infinity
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
                let ticks = layout.axis.ticks(
                    in: region.minY...region.maxY, minimumSpacing: 54 / max(scale, 1e-120))
                for tick in ticks {
                    let y = screen(CGPoint(x: 0, y: tick.y)).y
                    if !y.isFinite || y < 8 || y > size.height - 8 { continue }
                    if pins.contains(where: { abs($0.point.y - y) < $0.radius + 11 }) { continue }
                    let labelWidth = min(114, max(40, CGFloat(tick.label.count) * 7.15 + 7))
                    let label = rect(at: CGPoint(x: x, y: y), width: labelWidth, height: 19)
                    if scale < 0.56 || nearbyBranches.contains(where: { $0.intersects(label) })
                        || labelWidth > 128 * s
                    {
                        line(
                            from: CGPoint(x: x - 5, y: y), to: CGPoint(x: x + 5, y: y), color: spineColor, width: 1);
                        continue
                    }
                    roundRect(label, radius: 5, fill: background)
                    text(
                        tick.label, in: label, size: 11, weight: tick.isMajor ? .semibold : .medium,
                        color: NSColor.labelColor.withAlphaComponent(highContrast ? 1 : 0.78), align: .center,
                        digits: true)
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
            let area = card(at: center, dimensions: Chronology.cardSize)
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
            let iconRect = CGRect(x: area.minX + 9 * s, y: center.y - 14 * s, width: 28 * s, height: 28 * s)
            let compact = rect(at: center, width: 12.25, height: 12.25)
            let icon = between(compact, iconRect.insetBy(dx: 5 * s, dy: 5 * s), amount)
            if amount > 0 {
                roundRect(iconRect, radius: 7 * s, fill: tint.withAlphaComponent(0.12 * amount))
            }
            symbol(item.symbol, in: icon, color: tint)
            let opacity = atlasEase(amount, from: 0.25, to: 1)
            if opacity > 0 {
                let textX = iconRect.maxX + 8 * s
                let w = area.maxX - textX - 8 * s
                let stampAlpha = atlasEase(s, from: 0.59, to: 0.75)
                let baseline = max(6, 9.5 * s)
                text(
                    item.title,
                    in: CGRect(x: textX, y: center.y - baseline * stampAlpha - 10 * s, width: w, height: 20 * s),
                    size: max(11.25, 13.5 * s), weight: .medium,
                    color: NSColor.labelColor.withAlphaComponent(opacity))
                if stampAlpha > 0 {
                    let stamp = layout.axis.caption(for: entry.date, scale: scale, calendar: calendar)
                    let pointSize = min(max(9.5, 11.25 * s), w / max(1, CGFloat(stamp.count) * 0.62))
                    text(
                        stamp, in: CGRect(x: textX, y: center.y + baseline - 8 * s, width: w, height: 16 * s),
                        size: pointSize,
                        color: NSColor.labelColor.withAlphaComponent((highContrast ? 1 : 0.76) * stampAlpha),
                        digits: true)
                }
            }
            hits.append(AtlasHit(ids: [item.id], frame: area, fold: nil))
        }
    }
}
#endif
