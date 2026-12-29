import Foundation
import StudyCore
import Testing

@testable import StudyStore

extension Library {
    func simulateFailure(_ index: Int?) { journal.failAfter = index }
    func prepareOnly(_ coordinator: CloudCoordinator) async throws -> CloudBatch? {
        let binding = try coordinator.active()
        let capture = try self.capture(binding)
        return try await coordinator.prepare(capture, loader: coordinator.reader(binding))
    }
}

@Suite struct CloudFaultTests {
    @Test(arguments: [0, 1, 2, 3])
    func crashAtEachSaveBoundary(_ cut: Int) async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let lab = try Lab(hub)
        let lesson = try await lab.seed()
        try await lab.connect()
        await lab.store.simulateFailure(cut)
        await #expect(throws: TestInterruption.self) { try await lab.edit(lesson, "unconfirmed") }
        let reopened = lab.reopen()
        let rolledBack = try await reopened.library.scan()
        #expect(rolledBack.catalog.lessons.first?.blocks.first?.text == lesson.blocks.first?.text)
        #expect(try await reopened.library.cloudSummary().pending.isEmpty)
        await lab.store.simulateFailure(nil)
        try await lab.edit(lesson, "confirmed")
        let durable = try await reopened.library.cloudSummary()
        #expect(durable.pending.count == 1)
        #expect(durable.pending[0].entries[0].entities.contains(lesson.modules[0].id))
        #expect(try await reopened.synchronize().pending.isEmpty)
    }

    @Test(arguments: [0, 1, 2, 3])
    func crashAtEachPersonalBoundary(_ cut: Int) async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let lab = try Lab(hub)
        let lesson = try await lab.seed()
        try await lab.connect()
        await lab.store.simulateFailure(cut)
        var note = ProgressEntry()
        note.note = "pending"
        let changed = note
        await #expect(throws: TestInterruption.self) {
            try await lab.store.record(lesson.id, expected: .init(), value: changed)
        }
        let reopened = lab.reopen()
        let rolledBack = try await reopened.library.scan()
        #expect(rolledBack.personal.entry(lesson.id).note.isEmpty)
        #expect(try await reopened.library.cloudSummary().pending.isEmpty)
        _ = try await reopened.library.record(lesson.id, expected: .init(), value: note)
        #expect(try await reopened.library.cloudSummary().pending.count == 1)
    }

    @Test func commitNotPublishedAndInterruptionDuringLocalConfirmation() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let lab = try Lab(hub)
        let lesson = try await lab.seed()
        try await lab.connect()
        let previous = await hub.current
        try await lab.edit(lesson, "staged")
        await hub.skipPublishOnce()
        await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
        #expect(await hub.current == previous)
        let before = try await lab.store.cloudSummary()
        #expect(before.pending.count == 1 && before.pendingBatch)
        let temporary = lab.reopen()
        let binding = try #require(before.binding)
        let batch = try #require(try temporary.files.batch(binding))
        #expect(batch.commit != nil)
        let sent = try await temporary.publish(batch, binding: binding, loader: temporary.reader(binding))
        #expect(await hub.current == sent.commit)
        let published = await hub.accepted
        for cut in 0...3 {
            await temporary.library.simulateFailure(cut)
            await #expect(throws: TestInterruption.self) {
                try await temporary.apply(sent, binding: binding, loader: temporary.reader(binding))
            }
            let after = try await lab.reopen().library.cloudSummary()
            #expect(after.pendingBatch)
            #expect(after.binding?.confirmedCommit == previous)
            #expect(after.pending.count == 1)
        }
        let final = try await lab.reopen().synchronize()
        #expect(final.phase == .synced)
        #expect(!final.pendingBatch && final.pending.isEmpty)
        #expect(await hub.accepted == published)
    }

    @Test func rollbackToAncestorStopsCASAndKeepsNewWork() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let earlier = await hub.current
        let lab = try Lab(hub)
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.edit(lesson, "edited")
        await hub.before { await hub.reset(to: earlier) }
        await #expect(throws: SyncIssue.historyRewritten) { try await lab.coordinator.synchronize() }
        #expect(await hub.current == earlier)
        #expect(await hub.rejected == 1)
        #expect(try await lab.store.cloudSummary().binding?.paused == true)
        #expect(try await lab.current().blocks.first?.text == "edited")
    }

    @Test func publicationWhileOtherWriterHoldsLeaseAndOfflineResume() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let a = try Lab(hub)
        let lesson = try await a.seed()
        try await a.connect()
        await hub.connectivity(false)
        try await a.edit(lesson, "offline")
        await #expect(throws: CloudTransportError.offline) { try await a.coordinator.synchronize() }
        #expect(try await a.reopen().library.cloudSummary().pending.count == 1)
        await hub.connectivity(true)
        await hub.before {
            await #expect(throws: SyncIssue.busy) { try await a.reopen().synchronize() }
        }
        #expect(try await a.coordinator.synchronize().pending.isEmpty)
        try await a.store.pauseCloud(true, disconnect: true)
        try await a.edit(a.current(), "disconnected edit")
        await #expect(throws: SyncIssue.paused) { try await a.reopen().synchronize() }
        try await a.coordinator.reconnect()
        #expect(try await a.coordinator.synchronize().pending.isEmpty)
    }

    @Test func stableExternalEditTemporaryRemovalAndCorruptResponse() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let a = try Lab(hub)
        let lesson = try await a.seed()
        try await a.edit(lesson, "starting point")
        try await a.connect()
        let module = lesson.modules[0]
        let file = a.root.appendingPathComponent(module.path)
        let before = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        await #expect(throws: SyncIssue.self) { try await a.coordinator.synchronize() }
        #expect(await hub.accepted == 1)
        try Data(
            String(decoding: before, as: UTF8.self).replacingOccurrences(of: "starting point", with: "external")
                .utf8
        )
        .write(to: file, options: .atomic)
        #expect(try await a.store.queueStableExternalChanges())
        #expect(try await !a.store.queueStableExternalChanges())
        try await a.coordinator.synchronize()
        #expect(try await a.current().blocks.first?.text == "external")
        let checkpoint = try await a.store.cloudSummary().binding?.confirmedCommit
        try await hub.editBlock("content/" + module.path, from: "external", to: "github change")
        await hub.corrupt(true)
        await #expect(throws: CloudTransportError.invalidObject) { try await a.coordinator.synchronize() }
        #expect(try await a.store.cloudSummary().binding?.confirmedCommit == checkpoint)
        #expect(try await a.current().blocks.first?.text == "external")
        await hub.corrupt(false)
        try await a.coordinator.synchronize()
        #expect(try await a.current().blocks.first?.text == "github change")
    }

    @Test func deletionOfflineReturnRestorationAndUnrelatedLesson() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        let a = try Lab(hub), b = try Lab(hub)
        let lesson = try await a.seed()
        let another = try await a.seed("另一课")
        try await a.connect()
        let published = await hub.current
        try await b.connect()
        try await a.edit(another, "independent work")
        _ = try await a.store.trash([lesson.id])
        try await a.coordinator.synchronize()
        let deletes = await hub.visible().keys.filter { $0.contains("tombstones/") }
        #expect(deletes.count == 3)
        try await b.coordinator.synchronize()
        #expect(try await b.store.scan().catalog.identities[lesson.id] == nil)
        let item = try await a.coordinator.previewHistory(published)
        let version = try #require(item.versions.first { $0.id == lesson.id })
        let delta = try await a.coordinator.compareHistory(item, version: version)
        #expect(delta.base.contains("restores/"))
        _ = try await a.coordinator.restore(item, version: version)
        let result = await hub.visible()
        #expect(result.keys.filter { $0.contains("restores/") }.count == 3)
        #expect(result.keys.filter { $0.contains("tombstones/") }.count == 3)
        #expect(await hub.current != published)
        try await b.coordinator.synchronize()
        let catalog = try await b.store.scan().catalog
        #expect(catalog.identities[lesson.id] != nil)
        #expect(catalog.lessons.first { $0.id == another.id }?.blocks.first?.text == "independent work")
    }

    @Test func lfsPrepareFailureConflictHydrateEvictProtectAndConvert() async throws {
        let hub = MemoryRemote()
        var setup = try emptyVault()
        setup[".gitattributes"] = Data("*.txt text\n".utf8)
        await hub.setup(setup)
        let a = try Lab(hub), b = try Lab(hub)
        let lesson = try await a.seed()
        let input = a.home.deletingLastPathComponent().appendingPathComponent("讲义.txt")
        let bytes = Data(String(repeating: "完整文字", count: 350).utf8)
        try bytes.write(to: input)
        let seeded = try await a.store.attach([input], lesson: lesson.id)
        let path = try #require(seeded.catalog.lessons.first?.attachments.first)
        let options = SyncOptions(gitThreshold: 1024)
        let preview = try await a.coordinator.preview(hub.repository, branch: "main", options: options)
        try await a.coordinator.connect(preview)
        await hub.rejectLFS(true)
        await #expect(throws: CloudTransportError.lfsQuota) { try await a.coordinator.synchronize() }
        #expect(await hub.accepted == 0)
        #expect(try Data(contentsOf: a.root.appendingPathComponent(path)) == bytes)
        await hub.rejectLFS(false)
        await hub.before { await hub.edit("inbox/新增.txt", Data("new".utf8)) }
        try await a.reopen().synchronize()
        let cloud = await hub.visible()
        let pointer = try LFSPointer(data: #require(cloud["content/" + path]))
        #expect(pointer.oid == Digest.of(bytes))
        #expect(await hub.lfsUploads == 1)
        #expect(await hub.rejected == 1)
        #expect(String(decoding: cloud[".gitattributes"] ?? Data(), as: UTF8.self).hasPrefix("*.txt text"))
        try await b.connect(options: options)
        let asset = try #require(try await b.store.cloudSummary().assets.first)
        #expect(asset.isLFS)
        await hub.corrupt(true)
        await #expect(throws: CloudTransportError.invalidObject) { try await b.coordinator.hydrate(asset.id) }
        #expect(!FileManager.default.fileExists(atPath: b.root.appendingPathComponent(path).path))
        await hub.corrupt(false)
        let file = try await b.coordinator.hydrate(asset.id)
        #expect(try Data(contentsOf: file) == bytes)
        try await b.store.evictOriginal(asset.id)
        #expect(try await b.store.scan().onlineAttachments.contains(path))
        #expect(try await b.store.cloudSummary().pending.isEmpty)
        try await b.coordinator.synchronize()
        #expect(await hub.accepted == 1)
        _ = try await b.coordinator.hydrate(asset.id)
        try await b.store.convertOriginal(asset.id, useLFS: false)
        try await b.coordinator.synchronize()
        #expect(await hub.visible()["content/" + path] == bytes)
        let renamed = try await b.store.renameOriginal(asset.id, to: "重新整理.txt")
        let newPath = try #require(renamed.catalog.lessons.first?.attachments.first)
        #expect(newPath.hasSuffix("重新整理.txt"))
        try await b.coordinator.synchronize()
        #expect(try await b.store.cloudSummary().assets.first?.id == asset.id)
        try Data("changed outside".utf8).write(to: b.root.appendingPathComponent(newPath), options: .atomic)
        await #expect(throws: SyncIssue.protected) { try await b.store.evictOriginal(asset.id) }
        #expect(try Data(contentsOf: b.root.appendingPathComponent(newPath)) == Data("changed outside".utf8))
    }

    @Test func rawOptionalPersonalScopeAndPublicMode() async throws {
        let hub = MemoryRemote()
        await hub.setup(try emptyVault())
        await hub.tweak(visibility: "public")
        let lab = try Lab(hub)
        let item = try await lab.seed()
        var note = ProgressEntry()
        note.note = "NEVER_UPLOAD"
        _ = try await lab.store.record(item.id, expected: .init(), value: note)
        let preview = try await lab.coordinator.preview(hub.repository, branch: "main", options: .init())
        #expect(preview.binding.personal == .none)
        await #expect(throws: SyncIssue.reviewRequired) { try await lab.coordinator.connect(preview) }
        try await lab.coordinator.connect(preview, confirmPublic: true)
        try await lab.coordinator.synchronize()
        let bytes = await hub.visible()
        #expect(bytes.keys.allSatisfy { !$0.hasPrefix("state/") })
        #expect(bytes.values.allSatisfy { !$0.contains(Data("NEVER_UPLOAD".utf8)) })
        #expect(try await lab.store.scan().personal.entry(item.id).note == note.note)
    }

    @Test func scheduleCoalescesAndRespectsServerDeadline() {
        let zero = Date(timeIntervalSince1970: 1_000_000)
        var s = CloudSchedule()
        s.receive(.launch, time: zero)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero)
        s.started(time: zero)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(60))
        #expect(s.next(lowPower: false, active: false, serverDeadline: nil) == zero.addingTimeInterval(240))
        s.receive(.edit, time: zero.addingTimeInterval(1))
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(16))
        for second in stride(from: 4.0, through: 100, by: 3) {
            s.receive(.edit, time: zero.addingTimeInterval(second))
        }
        #expect(s.next(lowPower: false, active: false, serverDeadline: nil) == zero.addingTimeInterval(121))
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(60))
        #expect(s.next(lowPower: true, active: true, serverDeadline: nil) == zero.addingTimeInterval(121))
        s.receive(.wake, time: zero.addingTimeInterval(101))
        #expect(
            s.next(lowPower: false, active: true, serverDeadline: zero.addingTimeInterval(360))
                == zero.addingTimeInterval(360))
        s.receive(.manual, time: zero.addingTimeInterval(101))
        #expect(
            s.next(lowPower: false, active: true, serverDeadline: zero.addingTimeInterval(360))
                == zero.addingTimeInterval(360))
        s.started(time: zero)
        s.finished(time: zero, failed: true)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(5))
        s.finished(time: zero, failed: true)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(10))
        s.finished(time: zero, failed: false)
        #expect(s.next(lowPower: true, active: true, serverDeadline: nil) == zero.addingTimeInterval(300))
        s.receive(.event, time: zero)
        #expect(s.next(lowPower: false, active: true, serverDeadline: nil) == zero.addingTimeInterval(2))
    }
}

extension CloudFaultTests {
    @Test func foregroundBurstProducesOnePublicationAndOneConditionalIdlePoll() async throws {
        let hub = MemoryRemote(), client = try Lab(hub)
        await hub.setup(try emptyVault())
        try await client.seed()
        try await client.connect()
        let zero = Date(timeIntervalSince1970: 1_000_000)
        var schedule = CloudSchedule()
        schedule.started(time: zero)
        let before = await hub.requests.count
        let accepted = await hub.accepted
        for second in stride(from: 1, through: 55, by: 9) {
            try await client.edit(client.current(), "编辑 \(second)")
            schedule.receive(.edit, time: zero.addingTimeInterval(Double(second)))
        }
        #expect(await hub.requests.count == before)
        let due = try #require(schedule.next(lowPower: false, active: true, serverDeadline: nil))
        #expect(due.timeIntervalSince(zero) == 60)
        schedule.started(time: due)
        let result = try await client.coordinator.synchronize()
        #expect(result.pending.isEmpty)
        #expect(await hub.accepted == accepted + 1)
        schedule.finished(time: due, failed: false)
        let published = await hub.requests.count
        let next = try #require(schedule.next(lowPower: false, active: true, serverDeadline: nil))
        #expect(next.timeIntervalSince(due) == 60)
        schedule.started(time: next)
        _ = try await client.coordinator.synchronize()
        let idle = await hub.requests.count
        #expect(idle - published == 1)
        #expect(await hub.accepted == accepted + 1)
        print("SCHEDULE virtualSeconds=60 edits=7 publishCalls=\(published - before) idleCalls=\(idle - published)")
    }
}
