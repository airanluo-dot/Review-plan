import Foundation
import StudyCore
import XCTest

@testable import StudyAtlas

final class CanopyFoldTests: XCTestCase {
    private let size = CGSize(width: 1024, height: 528)

    private func tree(count: Int = 100) throws -> AtlasTree {
        try AtlasTree(
            catalog: Catalog(files: [:]),
            loose: (0..<count).map { "单元 \($0/25)/复习笔记 \($0).txt" }
                + ["讲义/本周/要点.txt", "课后/明天/例题.txt", "零散材料.txt"])
    }

    func testEveryIntermediateFoldAndUnfoldHasDisjointLabelsAndConnectedStems() throws {
        let source = try tree()
        let folder = try XCTUnwrap(source.byPath["单元 1"])
        let compact = try Canopy(tree: source, folded: [folder])
        let expanded = try Canopy(tree: source)
        let opening = try XCTUnwrap(CanopyFold(from: compact, to: expanded))
        let closing = try XCTUnwrap(CanopyFold(from: expanded, to: compact))
        XCTAssertEqual(opening.frame(at: 0).layout.placements, compact.placements)
        XCTAssertEqual(opening.frame(at: 1).layout.placements, expanded.placements)
        for i in 0...80 {
            let phase = CGFloat(i) / 80
            let f = opening.frame(at: phase)
            let inverse = closing.frame(at: 1 - phase)
            let all = f.layout.placements.indices.map(f.placement)
            for (i, p) in all.enumerated() {
                let mirror = inverse.placement(at: i)
                XCTAssertEqual(p.id, mirror.id)
                XCTAssertEqual(p.center.x, mirror.center.x, accuracy: 1e-8)
                XCTAssertEqual(f.opacity(at: i), inverse.opacity(at: i), accuracy: 1e-8)
                if let parent = source.nodes[p.id]?.parent {
                    let index = try XCTUnwrap(f.layout.index(for: parent))
                    XCTAssertEqual(p.parent, all[index].center)
                }
                if let stem = p.stem, let twig = p.twig {
                    XCTAssertEqual(twig.a.x, stem.base.x)
                    XCTAssertEqual(p.branch?.d, stem.base)
                    XCTAssertLessThanOrEqual(twig.a.y, stem.base.y)
                    XCTAssertGreaterThanOrEqual(twig.a.y, stem.top.y)
                }
                if let other = all.dropFirst(i + 1).first(where: { p.frame.intersects($0.frame) }) {
                    return XCTFail("\(p.id) meets \(other.id) at \(phase)")
                }
                if compact.index(for: p.id) == nil {
                    XCTAssertEqual(f.cameraProgress, 1)
                    XCTAssertEqual(p, expanded.placement(for: p.id))
                } else {
                    XCTAssertEqual(f.opacity(at: i), 1)
                }
            }
            let clip = CGRect(x: -220, y: -480, width: 410, height: 400)
            let visible = Set(f.visible(in: clip))
            XCTAssertTrue(all.indices.filter { all[$0].frame.intersects(clip) }.allSatisfy(visible.contains))
        }
    }

    func testPackingIncludesAllMarkersThroughTheDisclosureThreshold() throws {
        let source = try tree(count: 1600)
        let compact = try Canopy(
            tree: source,
            folded: Set(
                source.order.filter {
                    source.nodes[$0]?.title.hasPrefix("单元") == true
                }))
        let expanded = try Canopy(tree: source)
        var a = AtlasCamera(), b = AtlasCamera()
        a.fitTree(compact.bounds, size: size)
        b.fitTree(expanded.bounds, size: size)
        let change = try XCTUnwrap(CanopyFold(from: compact, to: expanded))
        for step in 0...32 {
            let frame = change.frame(at: CGFloat(step) / 32)
            let lens = a.interpolating(to: b, progress: frame.cameraProgress)
            XCTAssertTrue(lens.isValid)
            var density = AtlasDensity(camera: lens, size: size)
            var expected = Set<String>()
            for i in frame.layout.placements.indices {
                let p = frame.placement(at: i)
                let alpha = frame.opacity(at: i)
                density.add(p.id, at: p.center, ordinal: p.ordinal, tier: p.priority, disclosure: alpha)
                if alpha > 0.5 && CGRect(origin: .zero, size: size).contains(lens.project(p.center, size: size)) {
                    expected.insert(p.id)
                }
            }
            let groups = density.groups
            let actual = groups.flatMap(\.ids)
            XCTAssertEqual(Set(actual).count, actual.count)
            for (i, one) in groups.enumerated() {
                XCTAssertFalse(groups.dropFirst(i + 1).contains { $0.frame.intersects(one.frame) })
            }
            XCTAssertTrue(expected.isSubset(of: Set(actual)))
        }
        XCTAssertEqual(a.interpolating(to: b, progress: 0), a)
        XCTAssertEqual(a.interpolating(to: b, progress: 1), b)
    }

    func testFoldsRequireASharedRootAndCompatibleFileOrder() throws {
        let data = try tree()
        let all = try Canopy(tree: data)
        let branch = try XCTUnwrap(data.byPath["单元 1"])
        let other = try Canopy(tree: data, root: branch)
        let subset = try Canopy(tree: data, folded: [branch])
        let unrelated = try Canopy(tree: AtlasTree(catalog: Catalog(files: [:]), loose: ["别处.txt"]))
        XCTAssertNil(CanopyFold(from: all, to: all))
        XCTAssertNil(CanopyFold(from: all, to: other))
        XCTAssertNil(CanopyFold(from: subset, to: unrelated))
        for item in subset.placements {
            XCTAssertEqual(item.ordinal, all.placement(for: item.id)?.ordinal)
        }
    }
}
