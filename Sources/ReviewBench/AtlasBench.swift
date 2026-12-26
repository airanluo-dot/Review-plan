import Foundation
import StudyAtlas
import StudyStore

enum AtlasBench {
    /// Measures model and visibility work. Excludes AppKit drawing, compositor
    /// latency and physical touch input. Never opens a user's library.
    static func run(snapshot: Snapshot) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        let tree = try AtlasTree(catalog: snapshot.catalog, loose: snapshot.loose)
        let canopy = try Canopy(tree: tree)
        let size = CGSize(width: 1100, height: 700)
        var camera = AtlasCamera()
        camera.fitTree(canopy.bounds, size: size)
        print(
            "BENCH atlas_tree_ms=\(ReviewBench.ms(start)) nodes=\(canopy.placements.count) files=\(tree.files.count)"
        )
        var frames = [Double]()
        var visible = 0
        var summaries = 0
        let pivot = CGPoint(x: size.width / 2, y: size.height / 2)
        for frame in 0..<100 {
            let start = DispatchTime.now().uptimeNanoseconds
            camera.zoom(by: frame < 50 ? 0.19 : -0.19, at: pivot, size: size)
            let items = canopy.visible(in: camera.visible(in: size, padding: 130))
            var density = AtlasDensity(camera: camera, size: size)
            var bins = CanopyStrokeBins(in: CGRect(origin: .zero, size: size))
            func screen(_ p: CGPoint) -> CGPoint { camera.project(p, size: size) }
            for i in items {
                let node = canopy.placements[i]
                if camera.scale < 0.56 { density.add(node.id, at: node.center) }
                if let branch = node.branch {
                    let curve = AtlasCurve(screen(branch.a), screen(branch.b), screen(branch.c), screen(branch.d))
                    if bins.accept(curve, layer: node.depth) { visible += 1 }
                }
            }
            summaries += density.layers.reduce(0) { $0 + $1.groups.count }
            frames.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        let costs = frames.sorted()
        print(
            String(
                format:
                    "BENCH atlas_tree_query_median_ms=%.3f atlas_tree_query_p95_ms=%.3f frames=%d branches=%d summaries=%d",
                costs[49], costs[94], costs.count, visible, summaries))

        for dense in [true, false] {
            let events = (0..<10000).map { i in
                Chronology.Event(
                    id: "event-\(i)",
                    date: Date(timeIntervalSince1970: 1_700_000_000 + (dense ? 0 : Double(i / 5) * 90.0)))
            }
            let series = Chronology(events: events)
            var view = TimeViewport()
            _ = view.fit(series, size: size)
            let selected = events[5000]
            var timings = [Double]()
            var checksum = 0
            for i in 0..<90 {
                let start = DispatchTime.now().uptimeNanoseconds
                view.stretch(to: Double(i < 45 ? i : 89 - i) * 0.28, near: selected.date, size: size, in: series)
                let frame = view.layout(in: series, size: size)
                let slice = frame.visible(
                    in: view.camera.visible(in: size, padding: 130),
                    minimumDistance: 4 / view.camera.scale, selected: selected.id)
                checksum += slice.placements.count + slice.pins.count + slice.segments.count
                timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            precondition(checksum > 0 && view.expansion == 0)
            timings.sort()
            print(
                String(
                    format:
                        "BENCH atlas_time_\(dense ? "coincident":"clustered")_median_ms=%.3f p95_ms=%.3f frames=%d events=%d items=%d",
                    timings[44], timings[85], timings.count, events.count, checksum))
        }
    }
}
