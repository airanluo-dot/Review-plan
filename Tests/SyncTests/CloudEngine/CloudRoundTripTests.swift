import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Test func emptyVaultCreationDiscoveryAndLostCreateResponse() async throws {
    let hub = MemoryRemote(), lab = try Lab(hub)
    await hub.loseCreation()
    await #expect(throws: CloudTransportError.creationUncertain) { try await lab.coordinator.create(name: "study") }
    let repository = try await lab.coordinator.create(name: "study")
    #expect(repository.isPrivate)
    #expect(await hub.accepted == 1)
    let result = try await lab.coordinator.discover()
    #expect(result.repositories.first?.eligible == true)
    let other = MemoryRemote(), another = try Lab(other)
    _ = try await another.coordinator.create(name: "study")
    let second = try await another.coordinator.discover()
    #expect(result.repositories.first?.manifest?.vaultId != second.repositories.first?.manifest?.vaultId)
    try await lab.connect()
    #expect(try await lab.store.cloudSummary().phase == .synced)
    #expect(await hub.accepted == 1)
}

@Test func newLibraryLocalUploadSecondMacRemoteOnlyAndCacheProtection() async throws {
    let hub = MemoryRemote()
    await hub.setup(try emptyVault())
    let a = try Lab(hub), b = try Lab(hub)
    let lesson = try await a.seed()
    try await a.edit(lesson, "one")
    let file = a.home.deletingLastPathComponent().appendingPathComponent("原件.txt")
    try Data("original".utf8).write(to: file)
    _ = try await a.store.attach([file], lesson: lesson.id)
    var note = ProgressEntry()
    note.favorite = true
    note.note = "私人备注"
    _ = try await a.store.record(lesson.id, expected: .init(), value: note)
    try await a.connect()
    let published = await hub.visible()
    #expect(published["README.md"] == Data("ignored".utf8))
    #expect(published.keys.contains { $0.hasPrefix("state/entries/") })
    #expect(try await a.store.cloudSummary().pending.isEmpty)
    try await b.connect()
    let value = try await b.store.scan()
    #expect(value.personal.entry(lesson.id).note == note.note)
    let online = try #require(try await b.store.cloudSummary().assets.first)
    #expect(online.availability == .remoteOnly)
    #expect(value.onlineAttachments.contains(online.path))
    #expect(!FileManager.default.fileExists(atPath: b.root.appendingPathComponent(online.path).path))
    let target = try await b.coordinator.hydrate(online.id)
    #expect(try Data(contentsOf: target) == Data(contentsOf: file))
    let lease = try await b.store.leaseOriginal(path: online.path)
    await #expect(throws: SyncIssue.protected) { try await b.store.evictOriginal(online.id) }
    withExtendedLifetime(lease) {}
    try await b.store.pinOriginal(online.id, pinned: true)
    await #expect(throws: SyncIssue.protected) { try await b.store.evictOriginal(online.id) }
    try await b.store.pinOriginal(online.id, pinned: false)
    let before = await hub.accepted
    try await b.coordinator.synchronize()
    #expect(await hub.accepted == before)
    #expect(try await b.store.cloudSummary().phase == .synced)
}

@Test func ongoingEditRebasesPublishedCandidateAndLeavesOnlyNewRevision() async throws {
    let hub = MemoryRemote()
    await hub.setup(try emptyVault())
    let lab = try Lab(hub)
    let lesson = try await lab.seed()
    let module = try #require(lesson.modules.first)
    try await lab.store.create(.block(module: module.id), title: "other")
    try await lab.connect()
    let path = "content/" + module.path
    let first = try await lab.current()
    try await lab.edit(first, "L1")
    try await hub.editBlock(path, from: "other", to: "remote")
    await hub.before {
        let value = try await lab.current()
        try await lab.edit(value, "L2")
    }
    let pending = try await lab.coordinator.synchronize()
    #expect(pending.pending.count == 1)
    #expect(try await lab.current().blocks.map(\.text) == ["L2", "remote"])
    let complete = try await lab.reopen().synchronize()
    #expect(complete.phase == .synced)
    let source = String(decoding: await hub.visible()[path] ?? Data(), as: UTF8.self)
    #expect(source.contains("L2"))
    #expect(source.contains("remote"))
}

@Test(arguments: [true, false]) func responseLossWithDescendantAndRestart(fast: Bool) async throws {
    let hub = MemoryRemote()
    await hub.setup(try emptyVault())
    let lab = try Lab(hub, fast: fast)
    _ = try await lab.seed()
    try await lab.connect()
    let lesson = try await lab.current()
    try await lab.edit(lesson, "checkpoint")
    let path = "content/" + lesson.modules[0].path
    await hub.after {
        try await hub.editBlock(path, from: "checkpoint", to: "later")
        let descendant = await hub.current
        await hub.failRead(await hub.listings[try await hub.locate(descendant).tree]?[path]?.oid)
        throw CloudTransportError.network
    }
    await #expect(throws: CloudTransportError.network) { try await lab.coordinator.synchronize() }
    #expect(try await lab.store.cloudSummary().pendingBatch)
    let c = try #require(await hub.updateSequence.last)
    let d = await hub.current
    #expect(c != d)
    await #expect(throws: CloudTransportError.offline) { try await lab.reopen(fast: fast).synchronize() }
    #expect(try await lab.store.cloudSummary().binding?.confirmedCommit == c)
    #expect(try await lab.current().blocks.first?.text == "checkpoint")
    await hub.failRead(nil)
    let result = try await lab.reopen(fast: fast).synchronize()
    #expect(result.binding?.confirmedCommit == d)
    #expect(try await lab.current().blocks.first?.text == "later")
    #expect(await hub.accepted == 2)
    #expect((await hub.fast > 0) == fast)
}

@Test func twoClientsDifferentEditsAndOverlapKeepOriginals() async throws {
    let hub = MemoryRemote()
    await hub.setup(try emptyVault())
    let a = try Lab(hub), b = try Lab(hub)
    try await a.seed()
    try await a.connect()
    try await b.connect()
    try await a.edit(a.current(), "from A")
    try await b.edit(b.current(), "from B")
    await hub.before { try await b.coordinator.synchronize() }
    let conflict = try await a.coordinator.synchronize()
    #expect(await hub.rejected == 1)
    let item = try #require(conflict.conflicts.first)
    #expect(try await a.current().blocks.first?.text == "from A")
    let originals = try await a.store.compareConflict(item)
    #expect(originals.local.contains("from A"))
    #expect(originals.remote.contains("from B"))
    #expect(try await a.reopen().synchronize().conflicts.first?.id == item.id)
    try await a.store.chooseConflict(item, choice: .both)
    let kept = try await a.coordinator.synchronize()
    #expect(kept.conflicts.isEmpty)
    #expect(try await a.store.scan().catalog.lessons.count == 2)
    try await b.coordinator.synchronize()
    let texts = try await b.store.scan().catalog.lessons.flatMap(\.blocks).map(\.text)
    #expect(Set(texts) == ["from A", "from B"])
}

@Test func visibilityChangeAndAccountSwitchFreezeOldQueue() async throws {
    let hub = MemoryRemote()
    await hub.setup(try emptyVault())
    let a = try Lab(hub)
    let lesson = try await a.seed()
    try await a.connect()
    var note = ProgressEntry()
    note.note = "PRIVATE_TEST"
    _ = try await a.store.record(lesson.id, expected: .init(), value: note)
    let wrong = CloudCoordinator(library: a.store, transport: hub, userID: 99, credentialContext: "test-scope")
    let count = await hub.authorizations
    await #expect(throws: CloudTransportError.identityChanged) { try await wrong.synchronize() }
    #expect(await hub.authorizations == count)
    await hub.tweak(visibility: "public")
    await #expect(throws: CloudTransportError.visibilityChanged) { try await a.coordinator.synchronize() }
    #expect(try await a.store.cloudSummary().binding?.paused == true)
    #expect(try await a.store.cloudSummary().pending.count == 1)
    #expect(!(await hub.visible().keys.contains { $0.hasPrefix("state/") }))
    #expect(try await a.store.scan().personal.entry(lesson.id) == note)
}

@Test func inboxReceiptsAreAtomicAndCanProcessTheSameBytesAgain() async throws {
    let hub = MemoryRemote()
    var initial = try emptyVault()
    let path = "inbox/未分类.txt", data = Data("raw text".utf8)
    initial[path] = data
    await hub.setup(initial)
    let a = try Lab(hub), b = try Lab(hub)
    try await a.connect()
    try await b.connect()
    let source = try await a.store.cloudSummary().inbox
    await hub.before { _ = try await b.coordinator.claim(source) }
    let winner = try await a.coordinator.claim(source)
    #expect(winner.claims.count == 1)
    let claim = try #require(winner.claims.first)
    #expect(winner.inbox.isEmpty)
    await hub.before {
        _ = try await b.coordinator.promote(claim, to: .newCourse(course: "胜出的课程", unit: "单元", lesson: "课次"))
    }
    _ = try await a.coordinator.promote(claim, to: .newCourse(course: "竞争", unit: "单元", lesson: "课次"))
    let catalog = try await a.store.scan().catalog
    #expect(catalog.courses.map(\.title) == ["胜出的课程"])
    #expect(catalog.lessons.count == 1)
    #expect(await hub.visible().keys.filter { $0.hasPrefix("sync/intake/") }.count == 1)
    await hub.edit(path, data)
    let later = try await a.coordinator.synchronize()
    let reclamed = try await a.coordinator.claim(later.inbox)
    #expect(reclamed.claims.first?.id != claim.id)
    #expect(await hub.rejected == 2)
}
