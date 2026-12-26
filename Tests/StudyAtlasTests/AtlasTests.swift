import Foundation
import StudyCore
import StudyStore
import XCTest

@testable import StudyAtlas

final class AtlasTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }
    private func sample(_ name: String = "Starter") throws -> AtlasTree {
        try AtlasTree(catalog: Catalog(files: FileTree.read(repository.appendingPathComponent("Examples/" + name))))
    }

    func testEveryFileHasExactlyOneTraceablePath() throws {
        let tree = try sample()
        XCTAssertEqual(tree.order.count, tree.nodes.count)
        XCTAssertEqual(tree.files.count, 7)
        XCTAssertEqual(tree.nodes[AtlasTree.root]?.fileCount, 7)
        XCTAssertFalse(tree.files.contains { tree.nodes[$0]?.path.hasSuffix("review.json") == true })
        for id in tree.files {
            let trail = tree.chain(to: id)
            let path = try XCTUnwrap(tree.nodes[id]?.path)
            XCTAssertEqual(trail.first, AtlasTree.root)
            XCTAssertEqual(trail.last, id)
            XCTAssertEqual(trail.count, path.components(separatedBy: "/").count + 1)
            XCTAssertEqual(tree.byPath[path], id)
            XCTAssertEqual(trail.compactMap { tree.nodes[$0]?.filename }.dropFirst().joined(separator: "/"), path)
        }
    }

    func testMovementPreservesIDsIncludingNestedAttachment() throws {
        let original = try sample()
        let updated = try sample("v2")
        XCTAssertEqual(Set(original.files), Set(updated.files))
        XCTAssertEqual(updated.files.count, 7)
        let word = try XCTUnwrap(original.matches("词汇").first)
        let file = try XCTUnwrap(original.matches("讲义.pdf").first)
        XCTAssertEqual(updated.matches("词汇").first, word)
        XCTAssertNotEqual(original.chain(to: file), updated.chain(to: file))
        XCTAssertEqual(updated.nodes[file]?.title, "讲义.pdf")
        XCTAssertEqual(updated.nodes[file]?.lessonID, original.nodes[file]?.lessonID)
    }

    func testNestedLooseFoldersAndAssetDirectories() throws {
        var files = try FileTree.read(repository.appendingPathComponent("Examples/Starter"))
        files["数学/复数/复数根/附件/图/来源/记录.txt"] = Data("raw".utf8)
        let tree = try AtlasTree(catalog: Catalog(files: files), loose: ["待处理/本周/笔记.md", "课堂.txt", "AGENTS.md"])
        XCTAssertEqual(tree.files.count, 10)
        XCTAssertEqual(tree.nodes[AtlasTree.root]?.fileCount, 10)
        XCTAssertNil(tree.byPath["AGENTS.md"])
        for (name, count) in [("记录.txt", 8), ("笔记.md", 4), ("课堂.txt", 2)] {
            let id = try XCTUnwrap(tree.matches(name).first)
            XCTAssertEqual(tree.chain(to: id).count, count)
        }
        XCTAssertThrowsError(try AtlasTree(catalog: Catalog(files: [:]), loose: ["../oops.md"]))
    }

    func testLayoutDoesNotOverlapAndFoldingIsReversible() throws {
        let tree = try sample()
        let open = try Canopy(tree: tree)
        XCTAssertEqual(open.placements.count, tree.nodes.count)
        for (i, item) in open.placements.enumerated() {
            for other in open.placements.dropFirst(i + 1) { XCTAssertFalse(item.frame.intersects(other.frame)) }
            if let parent = item.parent { XCTAssertLessThan(item.center.y, parent.y) }
        }
        let id = try XCTUnwrap(tree.matches("复数根").first)
        let folded = try Canopy(tree: tree, folded: [id])
        XCTAssertEqual(folded.placements.count, tree.order.count - tree.subtree(id).count + 1)
        XCTAssertEqual(folded.placement(for: id)?.folded, true)
        XCTAssertEqual(try Canopy(tree: tree).placements, open.placements)
        let scoped = try Canopy(tree: tree, root: id)
        XCTAssertEqual(scoped.placements.first?.center, .zero)
        XCTAssertEqual(scoped.placements.map(\.id), tree.subtree(id))
        XCTAssertEqual(try Canopy(tree: tree, root: "missing").root, AtlasTree.root)
    }

    func testContinuousZoomAndRebasing() {
        let size = CGSize(width: 825, height: 550)
        var camera = AtlasCamera()
        camera.focus(on: CGPoint(x: 120, y: -905))
        let fixed = CGPoint(x: 167.37, y: 124.5)
        let mark = camera.world(fixed, size: size)
        for _ in 0..<1500 {
            camera.zoom(by: 0.003, at: fixed, size: size)
            XCTAssertEqual(camera.project(mark, size: size).x, fixed.x, accuracy: 0.00001)
            XCTAssertEqual(camera.project(mark, size: size).y, fixed.y, accuracy: 0.00001)
        }
        for _ in 0..<1500 { camera.zoom(by: -0.003, at: fixed, size: size) }
        XCTAssertEqual(camera.scale, 1, accuracy: 1e-9)
        camera.focus(on: mark)
        for _ in 0..<400 { camera.zoom(by: 0.9, at: CGPoint(x: size.width / 2, y: size.height / 2), size: size) }
        camera.pan(CGSize(width: 3.5, height: -4.5))
        XCTAssertEqual(camera.project(mark, size: size).x, size.width / 2 + 3.5, accuracy: 1e-9)
        XCTAssertTrue(camera.isValid)
        let old = camera
        camera.zoom(by: .nan, at: .zero, size: size)
        XCTAssertEqual(camera, old)
    }

    func testLargeTreeKeepsAllBranchesAndCulls() throws {
        let tree = try AtlasTree(
            catalog: Catalog(files: [:]), loose: (0..<10000).map { "资料/\($0 / 50)/课堂\($0).txt" })
        let layout = try Canopy(tree: tree)
        XCTAssertEqual(tree.files.count, 10000)
        XCTAssertEqual(layout.placements.count, 10202)
        XCTAssertEqual(Set(layout.visible(in: layout.bounds)).count, layout.placements.count)
        let sample = CGRect(x: -245, y: -375, width: 550, height: 155)
        let visible = Set(layout.visible(in: sample))
        XCTAssertLessThan(visible.count, 300)
        for (i, p) in layout.placements.enumerated() where sample.intersects(p.frame) {
            XCTAssertTrue(visible.contains(i))
        }
        let counts = layout.visible(in: layout.bounds, minimumDistance: layout.bounds.width / 512)
        XCTAssertLessThan(counts.count, 1500)
    }

    func testWideFolderBranchesStayInFreeCorridor() throws {
        let tree = try AtlasTree(catalog: Catalog(files: [:]), loose: (0..<300).map { "本周/\($0).txt" })
        let layout = try Canopy(tree: tree)
        for item in layout.placements where item.depth > 0 {
            let branch = try XCTUnwrap(item.branch)
            let parent = try XCTUnwrap(tree.nodes[item.id]?.parent.flatMap { layout.placement(for: $0) })
            XCTAssertEqual(branch.a.y, parent.frame.minY)
            if let stem = item.stem {
                let twig = try XCTUnwrap(item.twig)
                XCTAssertEqual(branch.d, stem.base)
                XCTAssertEqual(twig.a.x, stem.base.x)
                XCTAssertGreaterThanOrEqual(twig.a.y, stem.top.y)
                XCTAssertLessThanOrEqual(twig.a.y, stem.base.y)
                XCTAssertEqual(abs(twig.d.x - item.center.x), item.frame.width / 2, accuracy: 0.0001)
                XCTAssertEqual(twig.d.y, item.center.y)
                let stalk = CGRect(
                    x: stem.base.x - 0.5, y: stem.top.y, width: 1, height: max(1, stem.base.y - stem.top.y))
                let sprout = CGRect(
                    x: min(twig.a.x, twig.d.x), y: twig.d.y,
                    width: abs(twig.d.x - twig.a.x), height: twig.a.y - twig.d.y)
                XCTAssertFalse(layout.placements.contains { $0.frame.intersects(stalk) })
                XCTAssertFalse(layout.placements.contains { $0.id != item.id && $0.frame.intersects(sprout) })
            } else {
                XCTAssertEqual(
                    branch.d.y, item.depth == 1 ? max(item.frame.maxY, item.center.y + 20) : item.frame.maxY)
            }
            // A cubic stays in the convex hull of its control points. The
            // complete corridor must be clear even for the most distant files.
            let corridor = CGRect(
                x: min(branch.a.x, branch.d.x) - 0.5, y: branch.d.y + 0.01,
                width: abs(branch.d.x - branch.a.x) + 1, height: branch.a.y - branch.d.y - 0.02)
            XCTAssertTrue(corridor.contains(branch.b))
            XCTAssertTrue(corridor.contains(branch.c))
            XCTAssertFalse(layout.placements.contains { $0.frame.intersects(corridor) })
        }
    }

    func testWideFolderCoalescesDistantStrokesOnly() throws {
        let size = CGSize(width: 940, height: 550)
        let bounds = CGRect(origin: .zero, size: size)
        let tree = try AtlasTree(catalog: Catalog(files: [:]), loose: (0..<10000).map { "\($0).txt" })
        let layout = try Canopy(tree: tree)
        var camera = AtlasCamera()
        camera.focus(on: CGPoint(x: 0, y: -28), scale: 2)
        func project(_ p: CGPoint) -> CGPoint { camera.project(p, size: size) }
        var bins = CanopyStrokeBins(in: bounds)
        var drawn = 0
        for placement in layout.placements {
            guard let arm = placement.branch else { continue }
            let screen = AtlasCurve(project(arm.a), project(arm.b), project(arm.c), project(arm.d))
            if bins.accept(screen, layer: placement.depth) { drawn += 1 }
        }
        XCTAssertGreaterThan(drawn, 4)
        XCTAssertLessThan(drawn, 400)
        XCTAssertEqual(layout.placements.count, 10001)
        camera.focus(on: .zero, scale: 16)
        bins = CanopyStrokeBins(in: bounds)
        for placement in layout.placements {
            guard let arm = placement.branch else { continue }
            let screen = AtlasCurve(project(arm.a), project(arm.b), project(arm.c), project(arm.d))
            XCTAssertFalse(bins.accept(screen, layer: placement.depth))
        }
    }

    func testLeafColumnsGiveSpaceWithoutChangingAncestry() throws {
        for count in [8, 9, 15, 20, 31, 80, 155] {
            let names = (0..<count).map { i in "资料/第 \(i) 次课堂笔记与记录.txt" }
            let paths = names + ["原稿/手写笔记.txt", "单独文件.txt", "另一个目录/课件/记录.txt"]
            let tree = try AtlasTree(catalog: Catalog(files: [:]), loose: paths)
            let layout = try Canopy(tree: tree)
            XCTAssertEqual(layout.placements.count, tree.nodes.count)
            XCTAssertEqual(layout.placements.map(\.id), tree.order)
            let folder = try XCTUnwrap(tree.byPath["资料"])
            let children = layout.placements.filter { tree.nodes[$0.id]?.parent == folder }
            XCTAssertEqual(children.count, count)
            XCTAssertGreaterThan(Set(children.map { $0.center.y }).count, 1)
            for child in children {
                XCTAssertNotNil(child.stem)
                XCTAssertEqual(child.depth, 2)
                XCTAssertEqual(child.parent, layout.placement(for: folder)?.center)
                XCTAssertTrue(layout.visible(in: child.frame).contains(try XCTUnwrap(layout.index(for: child.id))))
            }
            for (i, item) in layout.placements.enumerated() {
                XCTAssertFalse(layout.placements.dropFirst(i + 1).contains { $0.frame.intersects(item.frame) })
            }
            let folded = try Canopy(tree: tree, folded: [folder])
            XCTAssertEqual(folded.placements.count, tree.nodes.count - count)
        }
    }

    func testMixedFirstRowClearsTallerCourseEdges() throws {
        var files = [String: Data]()
        for i in 0..<1000 { files["科目\(i)/review.json"] = try Header().encoded() }
        let tree = try AtlasTree(catalog: Catalog(files: files), loose: ["练习.txt"])
        let layout = try Canopy(tree: tree)
        let id = try XCTUnwrap(tree.byPath["练习.txt"])
        let leaf = try XCTUnwrap(layout.placement(for: id))
        let tip = try XCTUnwrap(leaf.branch?.d)
        XCTAssertEqual(tip.y, leaf.center.y + 20)
        XCTAssertTrue(layout.placements.filter { $0.depth == 1 }.allSatisfy { $0.frame.maxY <= tip.y })
    }
}
