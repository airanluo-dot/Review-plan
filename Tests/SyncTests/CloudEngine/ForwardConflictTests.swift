import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ForwardConflictTests {
    @Test(arguments: [false, true], [false, true])
    func alreadyPublishedFirstRevisionNeverReentersTheQueueWhenLateEditOverlaps(
        _ fast: Bool, _ loseReply: Bool
    ) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub, fast: fast)
        await hub.setup(try emptyVault())
        let initial = try await lab.seed()
        let module = try #require(initial.modules.first)
        try await lab.store.create(.block(module: module.id), title: "old-second")
        try await lab.connect()
        let lesson = try await lab.current()
        try await lab.edit(lesson, "L1 sent before activity")
        let first = try #require(try await lab.store.cloudSummary().pending.first)
        let path = "content/" + module.path
        try await hub.editBlock(path, from: "old-second", to: "M changed by peer")
        await hub.before {
            try await lab.edit(lab.current(), "L2 authored while publishing", index: 1)
        }
        if loseReply {
            await hub.after { throw CloudTransportError.network }
            await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
            let inFlight = try await lab.store.cloudSummary()
            #expect(inFlight.pending.count == 2 && inFlight.pendingBatch)
        }
        let after = try await lab.reopen(fast: fast).synchronize()
        let conflict = try #require(after.conflicts.first)
        let accepted = await hub.current
        #expect(after.phase == .conflict && !after.pendingBatch)
        #expect(after.binding?.confirmedCommit == accepted)
        #expect(after.pending.map(\.revision) == [first.revision + 1])
        #expect(after.pending.allSatisfy { $0.id != first.id })
        #expect(
            try await lab.current().blocks.map(\.text) == [
                "L1 sent before activity", "L2 authored while publishing",
            ])
        let saved = try await lab.store.compareConflict(conflict)
        #expect(saved.local.contains("L2 authored while publishing"))
        #expect(saved.remote.contains("M changed by peer"))
        let remote = try #require(await hub.visible()[path])
        let body = String(decoding: remote, as: UTF8.self)
        #expect(body.contains("L1 sent before activity") && body.contains("M changed by peer"))
        for _ in 0..<3 {
            let retry = try await lab.reopen(fast: fast).synchronize()
            #expect(retry.conflicts.map(\.id) == [conflict.id])
            #expect(retry.pending.map(\.revision) == [first.revision + 1])
            #expect(await hub.current == accepted)
            #expect(try await lab.current().blocks[1].text == "L2 authored while publishing")
        }
        try await lab.store.chooseConflict(conflict, choice: .local)
        let final = try await lab.reopen(fast: fast).synchronize()
        #expect(final.phase == .synced && final.pending.isEmpty && final.conflicts.isEmpty)
        #expect(await hub.accepted == 3)
        #expect(try await hub.locate(try #require(final.binding?.confirmedCommit)).parents == [accepted])
        let published = String(decoding: try #require(await hub.visible()[path]), as: UTF8.self)
        #expect(published.contains("L2 authored while publishing"))
        let retained = try #require(try await lab.store.retainedConflicts().first)
        #expect(try await lab.store.compareConflict(retained).remote.contains("M changed by peer"))
    }
}

extension ForwardConflictTests {
    @Test func independentStudyProgressIsAcknowledgedWhileOneLessonRemainsConflicted() async throws {
        let hub = MemoryRemote(), a = try Lab(hub), b = try Lab(hub)
        await hub.setup(try emptyVault())
        let disputed = try await a.seed("争议课次"), independent = try await a.seed("独立课次")
        try await a.connect()
        try await b.connect()
        var left = ProgressEntry(), right = ProgressEntry(), mine = ProgressEntry()
        left.note = "同一处本机修改"
        right.note = "同一处另一端修改"
        mine.mastery = .mastered
        _ = try await a.store.record(disputed.id, expected: .init(), value: left)
        let blocked = try #require(try await a.store.cloudSummary().pending.first)
        _ = try await a.store.record(independent.id, expected: .init(), value: mine)
        let step = VaultReviewEvent(subjectID: independent.blocks[0].id, role: "block", date: .now, result: .easy)
        _ = try await a.store.recordReview(step)
        _ = try await b.store.record(disputed.id, expected: .init(), value: right)
        _ = try await b.coordinator.synchronize()
        let result = try await a.coordinator.synchronize()
        #expect(result.phase == .conflict)
        let conflict = try #require(result.conflicts.first)
        #expect(result.pending.map(\.id) == [blocked.id])
        let synced = try await b.coordinator.synchronize()
        #expect(synced.phase == .synced)
        let visible = try await b.store.scan().personal
        #expect(visible.entry(independent.id) == mine)
        #expect(visible.entry(disputed.id) == right)
        #expect(visible.reviewEvents == [step.id: step])
        let replay = try await a.reopen().synchronize()
        #expect(replay.pending.map(\.id) == [blocked.id])
        #expect(replay.conflicts.first?.id == conflict.id)
        #expect(await hub.accepted == 3)
        try await a.store.chooseConflict(conflict, choice: .remote)
        #expect(try await a.coordinator.synchronize().phase == .synced)
        #expect(try await a.store.scan().personal.entry(disputed.id) == right)
        #expect(try await a.store.scan().personal.reviewEvents == [step.id: step])
    }
}
