import AppKit
import Foundation
import StudyAtlas
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func remoteOnlyMaterialsRemainAvailableInTheTreeAndCanBeDated() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_SOURCE_ROOT"]))
        let sample = try FileTree.read(root.appendingPathComponent("Docs/Sync/examples/vault"))
        let server = CloudFixture.remote
        await server.connectivity(true)
        await server.hidden(false)
        await server.tweak()
        await server.setup(sample)
        try await host.bind()
        let snapshot = try #require(host.session.snapshot)
        let first = try AtlasProjection(
            snapshot: snapshot, cached: nil, root: AtlasTree.root, folded: [], revealID: nil)
        #expect(first.undated.count == 2 && first.timeline.events.isEmpty)
        let file = try #require(
            first.undated.first { id in
                guard let path = first.tree.nodes[id]?.path else { return false }
                return snapshot.onlineAttachments.contains(path)
            })
        let node = try #require(first.tree.nodes[file])
        #expect(first.canopy.placement(for: file) != nil)
        let model = AtlasSession(owner: host.session, location: try #require(host.session.access?.location))
        _ = try await host.render(
            UndatedFiles(model: model, projection: first),
            width: 520, height: 365, title: "undated")
        let labels = try await host.text("undated")
        #expect(labels.contains("时间待补"))
        #expect(labels.contains("同步测试文档") && labels.contains("示例原件"))
        let chosen = Date(timeIntervalSince1970: 1_687_557_000)
        let edited = try await host.library.assignMissingTime(
            path: node.path, generation: snapshot.generation, to: chosen)
        let current = try AtlasProjection(
            snapshot: edited, cached: first, root: AtlasTree.root, folded: [], revealID: nil)
        #expect(current.undated.count == 1 && current.timeline.events.count == 1)
        #expect(current.times[file]?.date == chosen)
        #expect(current.canopy.placement(for: file) != nil)
        #expect(edited.onlineAttachments == snapshot.onlineAttachments)
        print("NATIVE_UNDATED visible=2 chronologyBefore=0 assigned=1 chronologyAfter=1 originalUnhydrated=true")
    }
}
