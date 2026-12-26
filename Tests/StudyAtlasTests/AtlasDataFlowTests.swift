import Foundation
import StudyAtlas
import StudyCore
import StudyStore
import XCTest

final class AtlasDataFlowTests: XCTestCase {
    func testIndependentRevisionRetainsDatesAndIdentityAcrossBothViews() async throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Chronology")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let content = temp.appendingPathComponent("content")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = Library(root: content, home: temp.appendingPathComponent("private"))
        let before = try await library.apply(library.check(folder: package.appendingPathComponent("v1")))
        let tree = try AtlasTree(catalog: before.catalog)
        let files = tree.files
        let leaf = try XCTUnwrap(tree.matches("黄叶经过桥墩").first)
        let grass = try XCTUnwrap(tree.matches("岸边的草茎").first)
        let rock = try XCTUnwrap(tree.matches("黄叶停留").first)
        let raw = try XCTUnwrap(tree.matches("原始转录.txt").first)
        let lesson = try XCTUnwrap(before.catalog.lessons.first)
        XCTAssertEqual(tree.id(lesson: lesson.id, module: nil), tree.matches("晨间观测").first)
        XCTAssertEqual(tree.id(lesson: nil, module: tree.nodes[rock]?.moduleID), rock)
        XCTAssertEqual(tree.nodes[raw]?.fileExtension, "txt")
        XCTAssertEqual(tree.nodes[leaf]?.fileExtension, "md")
        XCTAssertEqual(files.count, 4)
        func stamp(_ key: String, _ graph: AtlasTree, _ source: Snapshot) throws -> FileTime {
            let path = try XCTUnwrap(graph.nodes[key]?.path)
            return try XCTUnwrap(source.fileTimes[path])
        }
        let a = try stamp(leaf, tree, before)
        let b = try stamp(grass, tree, before)
        let c = try stamp(rock, tree, before)
        let original = try stamp(raw, tree, before)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.source, .document)
        XCTAssertEqual(original.source, .lesson)
        XCTAssertEqual(a.date.timeIntervalSince(original.date), 298)
        XCTAssertEqual(c.date.timeIntervalSince(a.date), 5)
        let oldPath = try XCTUnwrap(tree.nodes[rock]?.path)
        let rawPath = try XCTUnwrap(tree.nodes[raw]?.path)
        let transcript = try Data(contentsOf: content.appendingPathComponent(rawPath))
        let personal = a.date.addingTimeInterval(600)
        _ = try await library.setEventTime(path: oldPath, expected: c, to: personal)
        let plan = try await library.check(folder: package.appendingPathComponent("v2"))
        XCTAssertTrue(plan.conflicts.isEmpty)
        let after = try await library.apply(plan)
        let newTree = try AtlasTree(catalog: after.catalog)
        XCTAssertEqual(
            after.catalog.identities.keys.sorted(by: { $0.uuidString < $1.uuidString }),
            before.catalog.identities.keys.sorted(by: { $0.uuidString < $1.uuidString }))
        XCTAssertEqual(newTree.files.count, 5)
        XCTAssertTrue(Set(files).isSubset(of: Set(newTree.files)))
        let newPath = try XCTUnwrap(newTree.nodes[rock]?.path)
        XCTAssertNotEqual(newPath, oldPath)
        XCTAssertEqual(newTree.chain(to: rock), tree.chain(to: rock))
        let newRaw = try XCTUnwrap(newTree.nodes[raw]?.path)
        XCTAssertEqual(try Data(contentsOf: content.appendingPathComponent(newRaw)), transcript)
        let current = try stamp(rock, newTree, after)
        XCTAssertEqual(current, FileTime(date: personal, source: .personal))
        let reset = try await library.setEventTime(path: newPath, expected: current, to: nil)
        let series = Chronology(
            events: try newTree.files.map { key in
                .init(id: key, date: try stamp(key, newTree, reset).date)
            })
        let layout = series.layout(height: 301, expansion: 2.25, reversed: false, anchor: a.date)
        XCTAssertEqual(layout.placement(for: leaf)?.axisY, 0)
        XCTAssertEqual(layout.placement(for: grass)?.axisY, 0)
        XCTAssertEqual(try XCTUnwrap(layout.placement(for: rock)).axisY, 3 * exp2(2.25), accuracy: 0.00001)
        let same = try await library.check(folder: package.appendingPathComponent("v2"))
        XCTAssertTrue(same.isCurrent)
    }
}
