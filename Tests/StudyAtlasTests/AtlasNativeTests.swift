#if os(macOS)
import AppKit
import StudyAtlas
import StudyCore
import XCTest

/// This uses the production renderer and a bounded, flipped AppKit context.
/// It does not open an application library or rasterize a world-sized image.
final class AtlasNativeTests: XCTestCase {
    func testAllVisibleFilesAndExtremeMagnifications() async throws {
        try await MainActor.run {
            let tree = try AtlasTree(
                catalog: Catalog(files: [:]),
                loose: (0..<20).map { "笔记第\($0)页.txt" })
            let canopy = try Canopy(tree: tree)
            let surface = try Surface()
            var camera = AtlasCamera()
            camera.fitTree(canopy.bounds, size: surface.size)
            let hits = surface.paint(
                .tree(canopy), tree: tree, camera: camera, appearance: .accessibilityHighContrastAqua)
            XCTAssertEqual(Set(hits.flatMap(\.ids)), Set(tree.order))
            for (i, hit) in hits.enumerated() {
                XCTAssertFalse(hits.dropFirst(i + 1).contains { $0.frame.intersects(hit.frame) })
            }
            try surface.save("atlas-contrast-tree")
            let key = tree.files[7]
            let point = try XCTUnwrap(canopy.placement(for: key)).center
            camera.focus(on: point, scale: 1)
            let pivot = CGPoint(x: surface.size.width / 2, y: surface.size.height / 2)
            for e in [0.16, 3.04, 11, 125, 399.9, 0, -399.9, 0] {
                camera.zoom(by: e - camera.exponent, at: pivot, size: surface.size)
                let visible = surface.paint(
                    .tree(canopy), tree: tree, camera: camera,
                    appearance: .darkAqua, selected: key)
                XCTAssertTrue(visible.contains { $0.ids.contains(key) })
                XCTAssertTrue(visible.allSatisfy { $0.frame.intersects(surface.bounds) && $0.frame.width.isFinite })
            }
        }
    }

    func testDenseFrameHasUniqueHitsAndStableDatePins() async throws {
        try await MainActor.run {
            let tree = try AtlasTree(catalog: Catalog(files: [:]), loose: (0..<250).map { "观测记录 \($0).txt" })
            let date = Date(timeIntervalSince1970: 1778068800)
            let series = Chronology(
                events: tree.files.enumerated().map { i, id in
                    .init(id: id, date: date.addingTimeInterval(Double(i / 5) * 60))
                })
            let surface = try Surface()
            var view = TimeViewport()
            let small = view.fit(series, size: surface.size)
            let overview = surface.paint(.timeline(small), tree: tree, camera: view.camera)
            XCTAssertEqual(Set(overview.flatMap(\.ids)), Set(tree.files))
            XCTAssertEqual(overview.flatMap(\.ids).count, tree.files.count)
            let key = series.events[122]
            view.focus(key.date)
            for e in [4.4, 7.0, 29, 200, 600, 4.4] {
                view.stretch(to: e, near: key.date, size: surface.size, in: series)
                let layout = view.layout(in: series, size: surface.size)
                let visible = surface.paint(
                    .timeline(layout), tree: tree, camera: view.camera,
                    appearance: .accessibilityHighContrastDarkAqua, selected: key.id)
                let original = try XCTUnwrap(layout.placement(for: key.id))
                XCTAssertEqual(original.date, key.date)
                XCTAssertEqual(original.axisY, 0, accuracy: 0.00001)
                XCTAssertTrue(visible.contains { $0.single == key.id })
                XCTAssertTrue(visible.allSatisfy { $0.frame.intersects(surface.bounds) && $0.frame.midX.isFinite })
            }
            try surface.save("atlas-contrast-timeline")
        }
    }

    func testNativeVectorFrameCosts() async throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]),
            loose: (0..<1000).map { "课程 \($0/40)/笔记第\($0)页.txt" })
        let canopy = try Canopy(tree: tree)
        let date = Date(timeIntervalSince1970: 1778068800)
        let series = Chronology(
            events: tree.files.enumerated().map { i, id in
                .init(id: id, date: date.addingTimeInterval(Double(i / 4) * 86400))
            })
        try await MainActor.run {
            let surface = try Surface()
            var camera = AtlasCamera()
            camera.fitTree(canopy.bounds, size: surface.size)
            let visible = surface.paint(.tree(canopy), tree: tree, camera: camera)
            XCTAssertEqual(Set(visible.flatMap(\.ids)), Set(tree.order))
            try surface.save("atlas-overview-1000")
            let center = CGPoint(x: surface.size.width / 2, y: surface.size.height / 2)
            var view = TimeViewport()
            let first = view.fit(series, size: surface.size)
            _ = surface.paint(.timeline(first), tree: tree, camera: view.camera)
            try surface.save("atlas-timeline-1000")
            for name in ["tree", "timeline"] {
                var times = [Double]()
                for i in 0..<40 {
                    autoreleasepool {
                        let start = DispatchTime.now().uptimeNanoseconds
                        if name == "tree" {
                            camera.zoom(by: i < 20 ? 0.33 : -0.33, at: center, size: surface.size)
                            _ = surface.paint(.tree(canopy), tree: tree, camera: camera)
                        } else {
                            view.stretch(
                                to: Double(i < 20 ? i : 39 - i) * 0.45,
                                near: series.events[500].date, size: surface.size, in: series)
                            let next = view.layout(in: series, size: surface.size)
                            _ = surface.paint(.timeline(next), tree: tree, camera: view.camera)
                        }
                        times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                    }
                }
                times.sort()
                print(
                    String(
                        format: "ATLAS_NATIVE %@ files=1000 frames=40 median_ms=%.3f p95_ms=%.3f", name, times[19],
                        times[37]))
                XCTAssertEqual(times.count, 40)
            }
        }
    }
}

@MainActor private final class Surface {
    let size = CGSize(width: 1024, height: 528)
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    let bitmap: NSBitmapImageRep
    let context: NSGraphicsContext

    init() throws {
        _ = NSApplication.shared
        let image = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 528,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap = image
        let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image)).cgContext
        cg.translateBy(x: 0, y: 528)
        cg.scaleBy(x: 1, y: -1)
        context = NSGraphicsContext(cgContext: cg, flipped: true)
    }

    func paint(
        _ content: AtlasContent, tree: AtlasTree, camera: AtlasCamera, appearance name: NSAppearance.Name = .aqua,
        selected: String? = nil
    ) -> [AtlasHit] {
        guard let appearance = NSAppearance(named: name) else { XCTFail("Missing native appearance"); return [] }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        var hits = [AtlasHit]()
        appearance.performAsCurrentDrawingAppearance {
            hits = content.draw(
                in: context.cgContext, size: size, appearance: appearance, tree: tree, camera: camera,
                selected: selected)
        }
        return hits
    }

    func save(_ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["REVIEW_PLAN_EVIDENCE"], !directory.isEmpty else {
            return
        }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        context.cgContext.flush()
        let snapshot = try XCTUnwrap(context.cgContext.makeImage())
        let image = NSBitmapImageRep(cgImage: snapshot)
        let bytes = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try bytes.write(to: url.appendingPathComponent(name + ".png"), options: .atomic)
    }
}
#endif
