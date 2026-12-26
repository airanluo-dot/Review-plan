import AppKit

// Finder draws the actual draggable objects and their localized names.
_ = NSApplication.shared
let size = NSSize(width: 640, height: 380)
let output = NSImage(size: size)
for scale in [1, 2] {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 380 * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { fatalError("Unable to create installer background") }
    bitmap.size = size
    guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("No graphics context") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    let density = CGFloat(scale)
    context.scaleBy(x: density / abs(context.ctm.a), y: density / abs(context.ctm.d))
    let bounds = NSRect(origin: .zero, size: size)
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.935, green: 0.955, blue: 0.985, alpha: 1),
        ending: NSColor(srgbRed: 0.991, green: 0.994, blue: 1, alpha: 1))!
    gradient.draw(in: bounds, angle: 90)
    func label(_ value: String, at y: CGFloat, points: CGFloat, weight: NSFont.Weight, ink: NSColor) {
        let string = NSAttributedString(
            string: value,
            attributes: [
                .font: NSFont.systemFont(ofSize: points, weight: weight), .foregroundColor: ink,
            ])
        let extent = string.size()
        string.draw(at: NSPoint(x: (size.width - extent.width) / 2, y: y - extent.height / 2))
    }
    label(
        "安装 ReviewPlan", at: 321, points: 24, weight: .semibold,
        ink: NSColor(srgbRed: 0.09, green: 0.13, blue: 0.22, alpha: 1))
    let arrow = NSBezierPath()
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 284, y: 205))
    arrow.line(to: NSPoint(x: 356, y: 205))
    arrow.move(to: NSPoint(x: 338, y: 223))
    arrow.line(to: NSPoint(x: 356, y: 205))
    arrow.line(to: NSPoint(x: 338, y: 187))
    NSColor(srgbRed: 0.13, green: 0.40, blue: 0.80, alpha: 1).setStroke()
    arrow.stroke()
    label(
        "将 ReviewPlan 拖到「应用程序」文件夹", at: 54, points: 15, weight: .medium,
        ink: NSColor(srgbRed: 0.24, green: 0.30, blue: 0.40, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    output.addRepresentation(bitmap)
}
guard CommandLine.arguments.count == 2, let data = output.tiffRepresentation else {
    fatalError("Missing TIFF output")
}
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
