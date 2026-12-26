#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import StudyMath

final class LongLectureNativeTests: XCTestCase {
    /// Exercise the SwiftUI task, nested scroll layout and real NSView creation
    /// with a synthetic, single-block transcript, including one equation per row.
    func testOnlyVisibleLectureSectionsBecomeTextViews() async throws {
        let source = (1...2400).map { "第 \($0) 行 · 观察 $x_{n+1}=x_n+2$，记录前五项。\n" }.joined()
        let sections = try ReadingSection.plan(source)
        XCTAssertEqual(sections.count, 75)
        try await inspect(source, totalSections: sections.count)
    }

    @MainActor private func inspect(_ source: String, totalSections: Int) async throws {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let clock = ContinuousClock()
        let begin = clock.now
        let host = NSHostingView(
            rootView: ScrollView {
                LazyVStack(alignment: .leading) {
                    VStack(alignment: .leading) {
                        Text("等差数列").font(.title2)
                        MathText(source, size: 17)
                    }.padding()
                }
            }.frame(width: rect.width, height: rect.height)
                .background(Color(nsColor: .textBackgroundColor)))
        host.frame = rect
        window.contentView = host
        var rendered: [ReadingScroll] = []
        // A task started by SwiftUI must return to the main executor before
        // its first page is visible. No single-machine timing threshold is used.
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            rendered = readers(in: host)
            if !rendered.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        } while begin.duration(to: clock.now) < .seconds(10)
        let elapsed = begin.duration(to: clock.now)
        XCTAssertTrue(rendered.contains { $0.reader.string.contains("第 1 行") })
        XCTAssertLessThan(rendered.count, totalSections)
        print("StudyMath • rows=2400 sections=\(totalSections) mounted=\(rendered.count) first-view=\(elapsed)")
        if let path = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent("math-lecture.png"), options: .atomic)
        }
    }

    @MainActor private func readers(in view: NSView) -> [ReadingScroll] {
        if let reader = view as? ReadingScroll { return [reader] }
        return view.subviews.flatMap { readers(in: $0) }
    }
}
#endif
