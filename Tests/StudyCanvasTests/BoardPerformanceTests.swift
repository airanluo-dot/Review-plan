#if os(macOS)
import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import StudyCanvas

/// This measures AppKit layout and an offscreen bitmap copy, not display FPS.
/// Keep the environment, scale, sample count and workload in the test output.
final class BoardPerformanceTests: XCTestCase {
    func testDenseNativeComposition() async throws {
        guard ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"] != nil else {
            throw XCTSkip("设置 REVIEW_PLAN_EVIDENCE 可运行原生画布合成计时。")
        }
        try await measureBoard()
    }

    @MainActor private func measureBoard() async throws {
        _ = NSApplication.shared
        let items = (0..<10_000).map { index in
            CanvasItem(id: UUID(), title: "例题 \(index)", text: "求所有复数根，并代回原式检验。\n\n$$z^2+2z+5=0$$")
        }
        var layout = CanvasLayout()
        layout.include(items)
        layout.arrange(.grid, ids: layout.referencedIDs)
        let session = BoardSession(items: items, layout: layout, selection: items.first?.id)
        let rect = NSRect(x: 0, y: 0, width: 900, height: 600)
        session.updateSize(rect.size)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: BoardStage(session: session))
        host.frame = rect
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        let scale = window.backingScaleFactor
        for overview in [false, true] {
            if overview { session.perform(.fit) }
            let visible = session.state.visibleIndices.count
            if overview { XCTAssertEqual(visible, items.count) } else { XCTAssertLessThan(visible, 96) }
            var samples: [TimeInterval] = []
            for i in 0..<35 {
                let start = ProcessInfo.processInfo.systemUptime
                let factor: CGFloat = i % 10 < 5 ? 1.025 : 1 / 1.025
                session.zoom(factor, at: rect.centerPoint)
                await Task.yield()
                autoreleasepool {
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    host.cacheDisplay(in: rect, to: bitmap)
                }
                if i >= 5 { samples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000) }
            }
            if overview, let directory = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"],
                !directory.isEmpty
            {
                session.perform(.fit)
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                host.cacheDisplay(in: rect, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let folder = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try png.write(to: folder.appendingPathComponent("canvas-overview.png"), options: .atomic)
            }
            samples.sort()
            var usage = rusage()
            let collected = getrusage(RUSAGE_SELF, &usage)
            let peak = collected == 0 ? "\(Int(usage.ru_maxrss) / (1024 * 1024)) MiB" : "unavailable"
            let median = (samples[14] + samples[15]) / 2
            let p95 = samples[28]
            print(
                "Canvas AppKit offscreen 900x600pt @\(scale)x | nodes \(items.count) | initially visible \(visible) | 30 samples | median \(median) ms | p95 \(p95) ms | process peak RSS \(peak)"
            )
        }
        session.disconnect()
    }
}
#endif
