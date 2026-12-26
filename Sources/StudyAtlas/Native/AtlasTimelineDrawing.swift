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
        let indices = layout.visible(
            in: camera.visible(in: size, padding: isOverview ? 130 : 15),
            minimumDistance: 4 / scale, selected: selected)
        var active = [AtlasCurve]()
        var nearbyBranches = [CGRect]()
        let clip = visible.insetBy(dx: -12, dy: -12)
        for i in indices.segments {
            let segment = layout.segments[i]
            let a = screen(segment.from)
            var b = screen(segment.to)
            if segment.isTerminal && scale > s {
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
            curve(
                curveValue, color: tint.withAlphaComponent(highContrast ? 0.94 : 0.65),
                width: max(1, min(3, scale * 2)))
        }
        flushBranches()
        for arm in active { curve(arm, color: NSColor.controlAccentColor.withAlphaComponent(0.13), width: 7) }
        flushBranches()
        for arm in active { curve(arm, color: .controlAccentColor, width: 2.6) }
        flushBranches()

        var pins = [Int: (CGPoint, NSColor, Bool)]()
        if spineVisible {
            for i in indices.pins {
                let event = layout.placements[i]
                let y = screen(CGPoint(x: 0, y: event.axisY)).y
                guard y >= -10 && y <= size.height + 10 else { continue }
                let bin = Int((y / 4).rounded())
                if pins[bin]?.2 != true {
                    let chosen = event.id == selected
                    pins[bin] = (CGPoint(x: x, y: y), chosen ? .controlAccentColor : hue(event.id), chosen)
                }
            }
            let region = camera.visible(in: size)
            if region.minY.isFinite && region.maxY.isFinite {
                let ticks = layout.axis.ticks(
                    in: region.minY...region.maxY, minimumSpacing: 54 / max(scale, 1e-120))
                for tick in ticks {
                    let y = screen(CGPoint(x: 0, y: tick.y)).y
                    if !y.isFinite || y < 8 || y > size.height - 8 { continue }
                    let bin = Int((y / 4).rounded())
                    if (bin - 3...bin + 3).contains(where: { pins[$0] != nil }) { continue }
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
            for (_, pin) in pins {
                disc(pin.0, radius: pin.2 ? 8 : 5.75, fill: background)
                disc(pin.0, radius: pin.2 ? 6 : 4.25, fill: pin.1)
                disc(pin.0, radius: pin.2 ? 2.5 : 1.5, fill: background)
            }
        }
        context.saveGState()
        context.setAlpha(1 - overviewOpacity)
        let calendar = Calendar.current
        for i in indices.placements {
            let entry = layout.placements[i]
            let center = screen(entry.center)
            if isOverview { density.add(entry.id, at: entry.center) }
            if overviewOpacity >= 1 { continue }
            let area = rect(
                at: center, width: Chronology.cardSize.width * s, height: Chronology.cardSize.height * s)
            guard visible.intersects(area), let item = tree.nodes[entry.id] else { continue }
            let active = selected == entry.id
            let match = highlights.contains(entry.id)
            let tint = hue(entry.id)
            let edge: NSColor =
                active || match
                ? .controlAccentColor
                : (hovered == entry.id ? tint : (highContrast ? .secondaryLabelColor : .separatorColor))
            roundRect(area, radius: 11 * s, fill: background, border: edge, width: (active || match ? 2 : 1) * s)
            if active || match || hovered == entry.id {
                roundRect(
                    area, radius: 11 * s,
                    fill: (match ? NSColor.findHighlightColor : NSColor.controlAccentColor)
                        .withAlphaComponent(match ? 0.22 : 0.09))
            }
            let iconRect = CGRect(x: area.minX + 9 * s, y: center.y - 14 * s, width: 28 * s, height: 28 * s)
            roundRect(iconRect, radius: 7 * s, fill: tint.withAlphaComponent(0.12))
            symbol(item.symbol, in: iconRect.insetBy(dx: 5 * s, dy: 5 * s), color: tint)
            let textX = iconRect.maxX + 8 * s
            let w = area.maxX - textX - 8 * s
            let baseline = max(6, 9.5 * s)
            text(
                item.title, in: CGRect(x: textX, y: center.y - baseline - 10 * s, width: w, height: 20 * s),
                size: max(11.25, 13.5 * s), weight: .medium)
            let stamp = layout.axis.caption(for: entry.date, scale: scale, calendar: calendar)
            let pointSize = min(max(9.5, 11.25 * s), w / max(1, CGFloat(stamp.count) * 0.62))
            text(
                stamp, in: CGRect(x: textX, y: center.y + baseline - 8 * s, width: w, height: 16 * s),
                size: pointSize,
                weight: .regular,
                color: NSColor.labelColor.withAlphaComponent(highContrast ? 1 : 0.76), digits: true)
            if overviewOpacity < 0.5 { hits.append(AtlasHit(ids: [item.id], frame: area, fold: nil)) }
        }
        context.restoreGState()
    }
}
#endif
