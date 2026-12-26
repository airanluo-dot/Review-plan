#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import StudyCanvas

/// Opt-in, synthetic macOS screenshots. No personal library is resolved.
final class BoardEvidenceTests: XCTestCase {
    func testBoardInAppKitHostingView() async throws {
        guard let directory = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"], !directory.isEmpty else {
            throw XCTSkip("设置 REVIEW_PLAN_EVIDENCE 可保存虚构资料画布截图。")
        }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await drawBoard(size: CGSize(width: 836, height: 570), appearance: .aqua,
                            output: folder.appendingPathComponent("canvas-light.png"))
        try await drawBoard(size: CGSize(width: 836, height: 570), appearance: .darkAqua,
                            output: folder.appendingPathComponent("canvas-dark.png"))
        try await drawBoard(size: CGSize(width: 836, height: 570), appearance: .aqua, zoom: 2,
                            output: folder.appendingPathComponent("canvas-zoom.png"))
        try await drawBoard(size: CGSize(width: 836, height: 570), appearance: .aqua, stress: true,
                            output: folder.appendingPathComponent("canvas-long.png"))
        try await drawBoard(size: CGSize(width: 350, height: 520), appearance: .accessibilityHighContrastAqua,
                            output: folder.appendingPathComponent("canvas-narrow.png"))
    }

    @MainActor private func drawBoard(size: CGSize, appearance name: NSAppearance.Name, zoom: CGFloat = 1,
                                      stress: Bool = false, output: URL) async throws {
        _ = NSApplication.shared
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var items = [
            CanvasItem(id: UUID(), title: "定义", text: #"设 $i^2=-1$。若判别式小于零，实系数二次方程的两个根互为共轭复数。"#),
            CanvasItem(id: UUID(), title: "例题 · 配方法", text: "求方程的所有根。\n\n$$z^2+2z+5=0$$"),
            CanvasItem(id: UUID(), title: "分步推导", text: #"**第一步**　移项并补全平方。"# + "\n\n$$(z+1)^2=-4$$")
        ]
        var layout = CanvasLayout()
        layout.include(items)
        layout.addNote(#"先写出 $z+1=\pm 2i$，再把 $1$ 移到等号右边。最后检查两根的和与积。"#,
                       centeredAt: CGPoint(x: 528, y: 348))
        if stress {
            items[0] = CanvasItem(id: items[0].id, title: String(repeating: "中英混排 Study ", count: 12),
                                  text: String(repeating: "设复数 $z=a+bi$。试求 $z^2$ 的实部和虚部。\n\n", count: 18))
            items[1] = CanvasItem(id: items[1].id, title: "较长公式",
                                  text: "$$" + String(repeating: "x_1+x_2+", count: 16) + "x_n$$")
            items.removeLast()
        }
        layout.viewport.zoom(factor: zoom, at: CGPoint(x: 24, y: 24))
        let rect = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        let host = NSHostingView(rootView: StudyBoard(items: items, layout: .constant(layout), selection: .constant(items[0].id)))
        host.frame = rect
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        await Task.yield()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        appearance.performAsCurrentDrawingAppearance {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            host.cacheDisplay(in: rect, to: bitmap)
        }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertFalse(png.isEmpty)
        try png.write(to: output, options: .atomic)
    }
}
#endif
