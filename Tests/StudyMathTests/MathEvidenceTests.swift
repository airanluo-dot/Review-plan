#if os(macOS)
import AppKit
import XCTest
@testable import StudyMath

/// Only known synthetic text is rendered. No library or user state is read.
final class MathEvidenceTests: XCTestCase {
    private static let example = #"""
        ## 二次方程与复数根
        设 $i^2=-1$。若 $\Delta=b^2-4ac<0$，两个根互为共轭复数。
        先由 $z^2+2z+5=0$ 配方，得 $(z+1)^2=-4$，再求出 $z=-1\pm 2i$。
        $$x=\frac{-b\pm\sqrt{b^2-4ac}}{2a}$$
        ### 求和、积分与矩阵
        $$\sum_{k=1}^{n}k=\frac{n(n+1)}{2}\qquad\int_0^{\pi}\sin(x)\,dx=2$$
        $$A=\begin{pmatrix}\alpha&\beta\\\gamma&\delta\end{pmatrix}\qquad\sqrt[3]{\frac{1}{1+\frac{x_i^2}{2}}}$$
        行内分数 $\frac{1}{2}$ 和 $\sqrt{x^2+y^2}$ 应跟随文字基线，后续仍可选中。
        **错误定位**　$\unknown{q}$　下一式 $e^{i\pi}+1=0$ 仍然可读。
        ### 分段函数、推导与半开区间
        $$f(x)=\begin{cases}x^2 & x<0 \\ \sqrt{x} & x\geq 0\end{cases}$$
        $$\begin{aligned}2x+3&=11\\2x&=8\\x&=4\end{aligned}$$
        $$[0,1)\cup(2,3]$$
        """#

    func testNativeReadingSheet() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let cases: [(NSAppearance.Name, String, CGFloat, CGFloat)] = [
                (.aqua, "light", 750, 19), (.darkAqua, "dark", 750, 19),
                (.aqua, "highlight", 750, 19),
                (.accessibilityHighContrastAqua, "narrow", 310, 21),
                (.accessibilityHighContrastAqua, "narrow-end", 310, 21),
            ]
            for (name, suffix, width, pointSize) in cases {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                let scroll = ReadingScroll(frame: NSRect(x: 0, y: 0, width: width, height: 620))
                scroll.appearance = appearance
                scroll.update(
                    markdown: Self.example, size: pointSize,
                    highlight: suffix == "highlight" ? #"\frac"# : "", onLink: nil)
                let size = scroll.measure(width: width)
                XCTAssertGreaterThan(size.height, 250)
                let rect = NSRect(x: 0, y: 0, width: size.width + 72, height: size.height + 72)
                let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = appearance
                let root = NSView(frame: rect)
                root.wantsLayer = true
                window.contentView = root
                scroll.frame = NSRect(origin: NSPoint(x: 36, y: 36), size: size)
                root.addSubview(scroll)
                let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: rect))
                appearance.performAsCurrentDrawingAppearance {
                    root.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
                    root.layoutSubtreeIfNeeded()
                    if suffix == "narrow-end" {
                        let end = scroll.reader.frame.width - scroll.documentVisibleRect.width
                        scroll.contentView.scroll(to: NSPoint(x: end, y: 0))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        XCTAssertGreaterThan(scroll.documentVisibleRect.minX, 0)
                    }
                    root.displayIfNeeded()
                    root.cacheDisplay(in: rect, to: bitmap)
                }
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                XCTAssertFalse(png.isEmpty)
                if let path = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"], !path.isEmpty {
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try png.write(to: folder.appendingPathComponent("math-\(suffix).png"), options: .atomic)
                }
            }
        }
    }
}
#endif
