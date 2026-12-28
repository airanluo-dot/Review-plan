import Foundation
import StudyCore
import Testing

@testable import StudyStore

private extension MemoryRemote {
    func incomingPointer(_ path: String, original: Data) throws {
        let digest = Digest.of(original)
        lfs[digest] = original
        edit(path, try LFSPointer(oid: digest, size: Int64(original.count)).data)
    }
}

@Suite struct CloudInboxIntegrityTests {
    @Test(arguments: [false, true])
    func previewOwnsOneTemporaryCopyAndRetainsExternalEdits(_ lfs: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let name = "inbox/导入/下一篇.txt"
        let bytes = Data(String(repeating: "完整的原始字节\n", count: 370).utf8)
        if lfs { try await hub.incomingPointer(name, original: bytes) } else { await hub.edit(name, bytes) }
        try await lab.connect()
        let ref = try #require(try await lab.store.cloudSummary().inbox[name])
        let head = await hub.current
        var first: CloudVersionPreview? = try await lab.coordinator.previewInbox(path: name, version: ref)
        let initial = try #require(first?.url)
        #expect(first?.name == "下一篇.txt")
        #expect(try Data(contentsOf: initial) == bytes)
        var second: CloudVersionPreview? = try await lab.coordinator.previewInbox(path: name, version: ref)
        let other = try #require(second?.url)
        #expect(other != initial)
        first = nil
        #expect(!FileManager.default.fileExists(atPath: initial.path))
        #expect(try Data(contentsOf: other) == bytes)
        let external = Data("外部编辑器保留的版本".utf8)
        try external.write(to: other, options: .atomic)
        second = nil
        #expect(try Data(contentsOf: other) == external)
        #expect(await hub.current == head)
        #expect(await hub.accepted == 0)
    }

    @Test(arguments: [false, true])
    func markdownDependenciesAreCheckedBeforeAnIntakeExists(_ lfs: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let document = "inbox/课后/本周.md"
        let attachment = "inbox/课后/补充 1.txt"
        let bytes = Data(
            """
            课堂原文 [补充](./补充%201.txt)
            \u{0060}[示例](不存在的文件.txt)\u{0060}
            [教学链接](https://example.invalid/course)
            """.utf8)
        if lfs { try await hub.incomingPointer(document, original: bytes) } else { await hub.edit(document, bytes) }
        await hub.edit(attachment, Data("例题讲解".utf8))
        try await lab.connect()
        let status = try await lab.store.cloudSummary()
        let ref = try #require(status.inbox[document])
        let previous = await hub.current
        await #expect(throws: ContentError.self) { try await lab.coordinator.claim([document: ref]) }
        #expect(await hub.current == previous)
        #expect(try await !lab.store.cloudSummary().pendingOperation)
        #expect(try await lab.store.cloudSummary().inbox.count == 2)
        let accepted = try await lab.coordinator.claim(status.inbox, expectedHead: previous)
        let claim = try #require(accepted.claims.first)
        #expect(claim.sourceEntries.count == 2)
        #expect(claim.sourceEntries.first { $0.originalPath == document }?.byteLength == ref.size)
        let result = try await lab.coordinator.promote(
            claim, to: .newCourse(course: "课程", unit: "练习", lesson: "课后"))
        #expect(result.inbox.isEmpty && result.claims.isEmpty)
        #expect(result.assets.count == 2)
        let original = try #require(result.assets.first { $0.path.hasSuffix(".md") })
        #expect(original.isLFS == lfs)
        let path = try await lab.coordinator.hydrate(original.id)
        #expect(try Data(contentsOf: path) == bytes)
        #expect(await hub.accepted == 2)
    }

    @Test(arguments: [
        "../../private.txt", "%2E%2E/private.txt", "/etc/example.txt",
        "file:///tmp/other.txt", "https:%2F%2Fexample.invalid", "sub/../private.txt",
    ])
    func invalidLocalDestinationsCannotBeClaimed(_ link: String) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let path = "inbox/链接.md"
        let data = Data("[未声明的本地资源](\(link))".utf8)
        await hub.edit(path, data)
        try await lab.connect()
        let selected = try await lab.store.cloudSummary().inbox
        await #expect(throws: (any Error).self) { try await lab.coordinator.claim(selected) }
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
        #expect(try await !lab.store.cloudSummary().pendingOperation)
        #expect(await hub.visible()[path] == data)
        #expect(await hub.accepted == 0)
    }

    @Test func damagedAndOverBudgetLFSDownloadsNeverBecomeReusable() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let bytes = Data(String(repeating: "test-data", count: 1024).utf8)
        let path = "inbox/data.txt"
        try await hub.incomingPointer(path, original: bytes)
        try await lab.connect(options: .init(transferLimit: 2048))
        let status = try await lab.store.cloudSummary()
        let version = try #require(status.inbox[path])
        await #expect(throws: SyncIssue.transferBudget(Int64(bytes.count))) {
            try await lab.coordinator.previewInbox(path: path, version: version)
        }
        try await lab.store.updateSyncOptions(.init())
        await hub.corrupt(true)
        await #expect(throws: CloudTransportError.invalidObject) { try await lab.coordinator.claim(status.inbox) }
        #expect(try await !lab.store.cloudSummary().pendingOperation)
        let depot = DiskVaultObjects(home: lab.home, namespace: try #require(status.binding?.id))
        #expect(try !FileManager.default.fileExists(atPath: depot.original(Digest.of(bytes)).path))
        await hub.corrupt(false)
        let claim = try #require(try await lab.coordinator.claim(status.inbox).claims.first)
        let finished = try await lab.coordinator.promote(
            claim, to: .newCourse(course: "课内", unit: "材料", lesson: "文档"))
        #expect(finished.phase == .synced && finished.claims.isEmpty)
        #expect(await hub.accepted == 2)
    }
}
