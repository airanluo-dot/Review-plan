import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct RestoreScopeTests {
    @Test func retogglingFavoriteRestoresOnlyTheObservedPrivateRecord() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub), peer = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        var star = ProgressEntry()
        star.favorite = true
        for iteration in 1...3 {
            _ = try await lab.store.record(lesson.id, expected: .init(), value: star)
            _ = try await lab.coordinator.synchronize()
            if iteration == 1 { try await peer.connect() } else { _ = try await peer.coordinator.synchronize() }
            #expect(try await peer.store.scan().personal.entry(lesson.id) == star)
            let live = await hub.visible()
            #expect(live.keys.filter { $0.hasPrefix("sync/restores/personal-entry/") }.count == iteration - 1)
            _ = try await lab.store.record(lesson.id, expected: star, value: .init())
            _ = try await lab.coordinator.synchronize()
            _ = try await peer.coordinator.synchronize()
            let empty = await hub.visible()
            #expect(empty.keys.filter { $0.hasPrefix("sync/tombstones/personal-entry/") }.count == iteration)
            #expect(try await !peer.store.scan().personal.entry(lesson.id).favorite)
            #expect(try await lab.store.cloudSummary().pending.isEmpty)
        }
    }

    @Test func restoringOneLessonDoesNotAuthorizeAnExternalResurrectionElsewhere() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let a = try await lab.seed("要恢复"), b = try await lab.seed("未确认")
        try await lab.connect()
        let files = try FileTree.read(lab.root).filter { $0.key.hasPrefix(b.path + "/") }
        let removed = try await lab.store.trash([a.id, b.id])
        let token = try #require(removed.personal.trash.first { $0.subject == a.id }?.id)
        _ = try await lab.coordinator.synchronize()
        let deleted = await hub.current
        _ = try await lab.store.recoverTrash(token)
        // An old copy of B returns without an explicit restore selection.
        // The permission captured for A must never apply to it.
        try FileTree.writeNew(files, to: lab.root)
        _ = try await lab.store.queueStableExternalChanges()
        await #expect(throws: ContentError.self) { try await lab.reopen().synchronize() }
        #expect(await hub.current == deleted)
        #expect(try await !lab.store.cloudSummary().pending.isEmpty)
        #expect(try await lab.store.scan().catalog.identities[b.id] != nil)
        #expect(await hub.visible().keys.allSatisfy { !$0.hasPrefix("sync/restores/") })
    }

    @Test func userRestoresWhileTheirDeletionIsStillBeingPublished() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        let removed = try await lab.store.trash([lesson.id])
        let token = try #require(removed.personal.trash.first?.id)
        await hub.before { _ = try await lab.store.recoverTrash(token) }
        let step = try await lab.coordinator.synchronize()
        #expect(step.pending.count == 1)
        #expect(step.pending.first?.kind == .restore)
        #expect(try await lab.current().id == lesson.id)
        let first = await hub.visible()
        #expect(first.keys.filter { $0.hasPrefix("sync/tombstones/") }.count == 3)
        #expect(first.keys.allSatisfy { !$0.hasPrefix("sync/restores/") })
        let end = try await lab.reopen().synchronize()
        #expect(end.phase == .synced)
        let complete = await hub.visible()
        #expect(complete.keys.filter { $0.hasPrefix("sync/restores/") }.count == 3)
        #expect(complete["content/" + lesson.path + "/review.json"] != nil)
        #expect(await hub.accepted == 3)
    }
}

extension RestoreScopeTests {
    @Test(arguments: [false, true])
    func retimingAfterResetCreatesExactFieldRestore(_ attachment: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub), peer = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        let name = lab.home.deletingLastPathComponent().appendingPathComponent("原件.txt")
        try Data("档案".utf8).write(to: name)
        _ = try await lab.store.attach([name], lesson: lesson.id)
        try await lab.connect()
        try await peer.connect()
        let initial = try await lab.store.scan()
        let path =
            attachment ? try #require(initial.catalog.lessons.first?.attachments.first) : lesson.modules[0].path
        let id =
            attachment ? try #require(try await lab.store.cloudSummary().assets.first?.id) : lesson.modules[0].id
        let qualified = id.uuidString.lowercased()
        let original = try Data(contentsOf: lab.root.appendingPathComponent(path))
        let first = Date(timeIntervalSince1970: 1765700000)
        let final = first.addingTimeInterval(-7500)
        let revisions: [Date?] = [first, nil, final]
        for expected in revisions {
            let before = try await lab.store.scan()
            let value = try #require(before.fileTimes[path])
            _ = try await lab.store.setEventTime(path: path, expected: value, to: expected)
            let changed = try await lab.reopen().synchronize()
            #expect(changed.phase == .synced)
            _ = try await peer.coordinator.synchronize()
        }
        let remote = await hub.visible()
        #expect(remote.keys.filter { $0.hasPrefix("sync/restores/personal-entry/\(qualified)/") }.count == 1)
        #expect(remote.keys.filter { $0.hasPrefix("sync/tombstones/personal-entry/\(qualified)/") }.count == 1)
        #expect(remote["content/" + path] == original)
        let effective = try #require(try await peer.store.scan().fileTimes[path])
        #expect(effective.date == final)
    }
}
