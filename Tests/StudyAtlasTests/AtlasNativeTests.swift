#if os(macOS)
import AppKit
@testable import StudyAtlas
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
                XCTAssertTrue(
                    visible.contains { $0.single == key.id },
                    "Missing selected hit at \(e) stops, center \(view.camera.project(original.center,size:surface.size))"
                )
                XCTAssertTrue(visible.allSatisfy { $0.frame.intersects(surface.bounds) && $0.frame.midX.isFinite })
            }
            try surface.save("atlas-contrast-timeline")
        }
    }

    func testLargeContinuousZoomFrames() async throws {
        try await measureContinuousZoom(count: 10_000)
    }

    func testNativeZoomAtLibraryFileLimit() async throws {
        try await measureContinuousZoom(count: ContentPath.maxFiles)
    }

    private func measureContinuousZoom(count: Int) async throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]),
            loose: (0..<count).map { "专题 \($0 / 50)/课堂笔记 \($0).txt" })
        let canopy = try Canopy(tree: tree)
        let series = Chronology(
            events: tree.files.enumerated().map { i, key in
                .init(id: key, date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i / 5) * 86400))
            })
        try await MainActor.run {
            let surface = try Surface()
            let pivot = CGPoint(x: 520, y: 256)
            var treeCamera = AtlasCamera()
            treeCamera.fitTree(canopy.bounds, size: surface.size)
            var view = TimeViewport()
            let first = view.fit(series, size: surface.size)
            for name in ["tree", "timeline"] {
                let fitted = name == "tree" ? AtlasContent.tree(canopy) : AtlasContent.timeline(first)
                let camera = name == "tree" ? treeCamera : view.camera
                let expected = name == "tree" ? tree.order : tree.files
                let overview = surface.paint(fitted, tree: tree, camera: camera)
                XCTAssertEqual(Set(overview.flatMap(\.ids)), Set(expected))
                XCTAssertEqual(overview.flatMap(\.ids).count, expected.count)
                try surface.save("atlas-\(name)-\(count)")
                var costs = [Double]()
                #if DEBUG
                let steps = count == ContentPath.maxFiles ? 6 : 12
                #else
                let steps = 60
                #endif
                for i in 0..<steps {
                    let targets = autoreleasepool {
                        let start = DispatchTime.now().uptimeNanoseconds
                        let hits: [AtlasHit]
                        if name == "tree" {
                            treeCamera.zoom(by: i < steps / 2 ? 0.02 : -0.02, at: pivot, size: surface.size)
                            hits = surface.paint(.tree(canopy), tree: tree, camera: treeCamera)
                        } else {
                            let value = Double(min(i + 1, steps - 1 - i)) * 0.02
                            view.setExpansion(value, at: pivot, size: surface.size, in: series)
                            let layout = view.resolve(in: series, size: surface.size)
                            hits = surface.paint(.timeline(layout), tree: tree, camera: view.camera)
                        }
                        costs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                        return hits
                    }
                    XCTAssertFalse(targets.isEmpty)
                    for (j, hit) in targets.enumerated() {
                        XCTAssertFalse(targets.dropFirst(j + 1).contains { $0.frame.intersects(hit.frame) })
                    }
                }
                costs.sort()
                print(
                    String(
                        format: "ATLAS_NATIVE %@ files=%d frames=%d median_ms=%.3f p95_ms=%.3f",
                        name, count, steps, costs[(steps - 1) / 2], costs[Int(ceil(Double(steps) * 0.95)) - 1]))
            }
        }
    }

    func testContinuousTransitionHasOnlyOneHitPerFile() async throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]),
            loose: (0..<320).map { "练习 \($0).txt" })
        let canopy = try Canopy(tree: tree)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let series = Chronology(events: tree.files.map { .init(id: $0, date: date) })
        let timeline = series.layout(height: 380, expansion: 0, reversed: false, anchor: date)
        try await MainActor.run {
            let surface = try Surface()
            for (name, content) in [("tree", AtlasContent.tree(canopy)), ("timeline", .timeline(timeline))] {
                var camera = AtlasCamera()
                let target = name == "tree" ? CGPoint(x: 0, y: canopy.bounds.midY) : CGPoint(x: 0, y: 0)
                for scale in [0.18, 0.31, 0.39, 0.41999, 0.42, 0.42001, 0.48, 0.55, 0.59, 0.62, 0.69, 0.71, 1.0] {
                    camera.focus(on: target, scale: scale)
                    let hits = surface.paint(content, tree: tree, camera: camera)
                    let ids = hits.flatMap(\.ids)
                    XCTAssertFalse(hits.isEmpty)
                    XCTAssertEqual(Set(ids).count, ids.count)
                    for (i, hit) in hits.enumerated() {
                        XCTAssertTrue(hit.ids.contains(hit.representative))
                        XCTAssertFalse(
                            hits.dropFirst(i + 1).contains { $0.frame.intersects(hit.frame) },
                            "\(name) @\(scale) \(hit.frame)")
                    }
                    if [0.18, 0.42, 0.55, 0.62, 0.71].contains(scale) {
                        try surface.save("atlas-\(name)-zoom-\(Int(scale*100))")
                    }
                }
            }
        }
    }

    func testNativeFolderDisclosureDoesNotProduceDoubleTargets() async throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]), loose: (0..<80).map { "单元\($0 / 20)/复习材料 \($0).txt" } + ["讲义/附录/提纲.md"])
        let id = try XCTUnwrap(tree.byPath["单元2"])
        let compact = try Canopy(tree: tree, folded: [id])
        let expanded = try Canopy(tree: tree)
        let opening = try XCTUnwrap(CanopyFold(from: compact, to: expanded))
        try await MainActor.run {
            let surface = try Surface()
            var camera = AtlasCamera()
            camera.fitTree(compact.bounds, size: surface.size)
            var destination = AtlasCamera()
            destination.fitTree(expanded.bounds, size: surface.size)
            for i in 0...22 {
                let step = opening.frame(at: CGFloat(i) / 22)
                let lens = camera.interpolating(to: destination, progress: step.cameraProgress)
                let hits = surface.paint(
                    .folding(step), tree: tree, camera: lens, appearance: .darkAqua, selected: id)
                XCTAssertTrue(hits.contains { $0.ids.contains(id) })
                let keys = hits.flatMap(\.ids)
                XCTAssertEqual(Set(keys).count, keys.count)
                for (j, hit) in hits.enumerated() {
                    XCTAssertFalse(hits.dropFirst(j + 1).contains { $0.frame.intersects(hit.frame) })
                }
                if i.isMultiple(of: 11) { try surface.save("atlas-fold-\(i)") }
            }
        }
    }

    func testRepeatedSystemSymbolsRetainShapeOrientationAndBackingDensity() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let source = try XCTUnwrap(NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil))
            let options = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
                .applying(.init(paletteColors: [.systemBlue]))
            let icon = try XCTUnwrap(source.withSymbolConfiguration(options))
            for resolution in [1, 2] {
                let side = 40 * resolution
                let stride = 12 * side
                let context = try XCTUnwrap(
                    CGContext(
                        data: nil, width: 3 * side, height: side, bitsPerComponent: 8,
                        bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                            | CGBitmapInfo.byteOrder32Big.rawValue))
                context.clear(CGRect(x: 0, y: 0, width: 3 * side, height: side))
                context.translateBy(x: 0, y: CGFloat(side))
                context.scaleBy(x: CGFloat(resolution), y: -CGFloat(resolution))
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                let target = CGRect(x: 8, y: 8, width: 24, height: 24)
                icon.draw(
                    in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                var batch = AtlasSymbols()
                for offset: CGFloat in [40, 80] {
                    batch.draw(icon, in: target.offsetBy(dx: offset, dy: 0), opacity: 1, context: context)
                }
                context.flush()
                let image = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                var ink = 0, difference = 0, repeats = 0
                for y in 0..<side {
                    for index in 0..<(side * 4) {
                        let i = y * stride + index
                        let a = Int(image[i]), b = Int(image[i + side * 4]), c = Int(image[i + side * 8])
                        ink += a
                        difference += abs(a - b)
                        repeats += abs(b - c)
                    }
                }
                XCTAssertGreaterThan(ink, 10000)
                XCTAssertEqual(repeats, 0)
                let relative = Double(difference) / Double(max(ink, 1))
                print("ATLAS_SYMBOL backing=\(resolution) pixel_error=\(relative)")
                XCTAssertLessThan(relative, 0.05, "Check vertical orientation and exact backing scale")
            }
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
    let resources = AtlasResources()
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
                selected: selected, resources: resources)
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
