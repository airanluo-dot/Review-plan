import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct PrivateLearningTests {
    @Test func reconnectBypassesOnlyConnectionLossAndNeverAServerDeadline() {
        var s = CloudSchedule()
        let t = Date(timeIntervalSinceReferenceDate: 810_000_000)
        for _ in 0..<8 { s.finished(time: t, failed: true, offline: true) }
        let online = t.addingTimeInterval(3)
        s.receive(.foreground, time: online)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == t.addingTimeInterval(640))
        s.receive(.online, time: online)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == online)
        let deadline = t.addingTimeInterval(1000)
        #expect(s.next(lowPower: false, active: true, serverDeadline: deadline) == deadline)
        s.started(time: online)
        s.finished(time: online, failed: true)
        s.receive(.online, time: online)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == online.addingTimeInterval(5))
    }

    @Test(arguments: [true, false])
    func privateWorkspaceNeverBecomesASyncMutationEvenWithProgressAndBoardsEnabled(publicRepository: Bool)
        async throws
    {
        let hub = MemoryRemote()
        let lab = try Lab(hub)
        await hub.setup(try emptyVault())
        if publicRepository { await hub.tweak(visibility: "public") }
        let lesson = try await lab.seed()
        let block = try #require(lesson.blocks.first?.id)
        try await lab.connect(publicAllowed: publicRepository)
        let baseline = await hub.visible()
        let current = try await lab.store.scan()
        var records = current.learning
        let marker = "SYNTHETIC_CLASSROOM_LOCAL_ONLY"
        let document = ClassroomDocument(
            title: marker, kind: .notes, passages: [.init(text: marker)], sourceBlockID: block)
        records.classroom.documents = [document]
        try records.addCard(prompt: marker, answer: marker, sourceBlockID: block)
        try records.cards[0].review(.again)
        try records.english.addWord("fictional", meaning: marker, sourceBlockID: block)
        let next = try await lab.store.saveLearning(records, from: current, title: "学习记录")
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        let point = try #require(next.point)
        let undo = try await lab.store.previewUndo(point)
        #expect(!undo.willQueue && !undo.personalWillQueue && undo.updatesLearning)
        let after = try await lab.reopen().synchronize()
        #expect(after.pending.isEmpty)
        #expect(await hub.visible() == baseline)
        try await lab.edit(lab.current(), "练习材料的公开修改")
        try await lab.coordinator.synchronize()
        let remote = await hub.visible()
        #expect(remote != baseline)
        #expect(remote.allSatisfy { !$0.key.contains("/learning/") && !$0.value.contains(Data(marker.utf8)) })
        let fresh = Library(root: lab.root, home: lab.home)
        #expect(try await fresh.scan().learning == records)
    }
}
