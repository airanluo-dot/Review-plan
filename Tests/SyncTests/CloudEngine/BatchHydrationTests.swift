import Foundation
import StudyCore
import Testing

@testable import StudyStore

private actor HydrationRecorder {
    private(set) var requested = [String]()
    private(set) var active = 0
    private(set) var peak = 0

    func fetch(_ oid: String, duration: Duration, failure: String? = nil) async throws {
        requested.append(oid)
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if oid == failure { throw CloudTransportError.lfsUnavailable }
        try await Task.sleep(for: duration)
    }
}

@Suite struct BatchHydrationTests {
    private func pair(
        values: [Int], lfs: Bool = true
    ) async throws -> (MemoryRemote, Lab, [CloudAsset], [String: Data]) {
        let hub = MemoryRemote(), sender = try Lab(hub), receiver = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await sender.seed()
        var originals = [String: Data]()
        let urls = try values.enumerated().map { index, value -> URL in
            let name = String(format: "材料-%03d.txt", index)
            let url = sender.home.deletingLastPathComponent().appendingPathComponent(name)
            let bytes = Data(repeating: UInt8(65 + value % 25), count: 3_001 + value)
            try bytes.write(to: url)
            originals[name] = bytes
            return url
        }
        _ = try await sender.store.attach(urls, lesson: lesson.id)
        let options = SyncOptions(gitThreshold: lfs ? 1024 : 1 << 20)
        try await sender.connect(options: options)
        try await receiver.connect(options: options)
        let status = try await receiver.store.cloudSummary()
        #expect(status.assets.count == values.count)
        #expect(status.assets.allSatisfy { $0.availability == .remoteOnly && $0.isLFS == lfs })
        return (hub, receiver, status.assets, originals)
    }

    @Test(arguments: [false, true])
    func repeatedBytesAreOneTransferAndDistinctVerifiedFiles(_ lfs: Bool) async throws {
        let (hub, receiver, items, originals) = try await pair(values: Array(0..<16) + [0, 2, 12, 1], lfs: lfs)
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .milliseconds(45)) }
        let initial = try await receiver.store.history()
        let result = try await receiver.coordinator.hydrateOriginals(items.map(\.id) + items.prefix(2).map(\.id))
        #expect(await record.peak == 3)
        #expect(await record.requested.count == 16)
        #expect(Set(await record.requested).count == 16)
        #expect(result.count == 20)
        var inodes = Set<UInt64>()
        for item in items {
            let url = try #require(result[item.id])
            #expect(try Data(contentsOf: url) == originals[url.lastPathComponent])
            #expect(try inodes.insert(Stamp.inspect(url).inode).inserted)
        }
        let ready = try await receiver.store.cloudSummary()
        #expect(ready.assets.allSatisfy { $0.canEvict && $0.isLocal && $0.transfer == nil })
        #expect(ready.cacheSize == items.reduce(0, { $0 + $1.size }))
        #expect(ready.pending.isEmpty)
        #expect(try await receiver.store.history() == initial)
        #expect(try receiver.coordinator.files.bytes(CloudPaths.hydration) == nil)
        let usage = try #require(try await receiver.store.syncStorage())
        #expect(usage.staging == 0)
        _ = try await receiver.reopen().hydrateOriginals(items.map(\.id))
        #expect(await record.requested.count == 16)
        _ = try await receiver.coordinator.synchronize()
        #expect(await hub.accepted == 1)
        print(
            "BATCH_HYDRATION lfs=\(lfs) destinations=\(result.count) transfers=\(await record.requested.count) peak=\(await record.peak) remainingBytes=\(usage.staging)"
        )
    }

    @Test func oneFailureKeepsReadySiblingsAndRetriesOnlyFailedVersion() async throws {
        let (hub, receiver, items, _) = try await pair(values: [0, 1, 2, 3, 1])
        let blocked = items[1].attachment.contentHash.hex
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .milliseconds(4), failure: blocked) }
        await #expect(throws: CloudTransportError.lfsUnavailable) {
            try await receiver.coordinator.hydrateOriginals(items.map(\.id))
        }
        let state = try await receiver.reopen().library.cloudSummary()
        #expect(state.phase == .blocked && state.failedCount == 2)
        #expect(state.assets.filter(\.isLocal).count == 3)
        #expect(state.assets.allSatisfy { $0.transfer == nil })
        #expect(state.pending.isEmpty)
        await hub.observeDownloads { try await record.fetch($0, duration: .zero) }
        let all = try await receiver.reopen().hydrateOriginals(items.map(\.id))
        #expect(all.count == 5)
        #expect(await record.requested.count == 5)
        #expect(await record.requested.last == blocked)
        #expect(try await receiver.store.cloudSummary().phase == .synced)
        #expect(try receiver.coordinator.files.bytes(CloudPaths.hydration) == nil)
        #expect(await hub.accepted == 1)
    }

    @Test func cacheAndTransferPreflightPreventChurnAndPreserveExportInputs() async throws {
        let (hub, receiver, items, _) = try await pair(values: [0, 1, 2, 3])
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .zero) }
        let limited = SyncOptions(cacheLimit: 6_005, transferLimit: 20_000, gitThreshold: 1024)
        try await receiver.store.updateSyncOptions(limited)
        let first = try await receiver.coordinator.hydrate(items[0].id)
        let next = Array(items.dropFirst().prefix(2).map(\.id))
        await #expect(throws: CloudTransportError.disk) {
            try await receiver.coordinator.hydrateOriginals(next, protecting: [items[0].id])
        }
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(await record.requested.count == 1)
        var budget = limited
        budget.transferLimit = 4096
        try await receiver.store.updateSyncOptions(budget)
        await #expect(throws: SyncIssue.transferBudget(6005)) {
            try await receiver.coordinator.hydrateOriginals(next)
        }
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(await record.requested.count == 1)
        try await receiver.store.updateSyncOptions(limited)
        let completed = try await receiver.coordinator.hydrateOriginals(next)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(completed.count == 2)
        #expect(try await receiver.store.cloudSummary().cacheSize == 6_005)
        #expect(try await receiver.coordinator.synchronize().pending.isEmpty)
        #expect(await hub.accepted == 1)
    }

    @Test func cancellingActiveBatchFreesLeaseDoesNotBlockEditorAndCanResume() async throws {
        let (hub, receiver, items, _) = try await pair(values: Array(0..<8))
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .seconds(15)) }
        let operation = Task { try await receiver.coordinator.hydrateOriginals(items.map(\.id)) }
        let timeout = ContinuousClock.now.advanced(by: .seconds(5))
        while await record.active < 3, ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await record.active == 3)
        await #expect(throws: SyncIssue.busy) { try await receiver.reopen().synchronize() }
        try await receiver.edit(receiver.current(), "下载时写的内容")
        let start = ContinuousClock.now
        operation.cancel()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(await record.active == 0)
        let paused = try await receiver.store.cloudSummary()
        #expect(paused.assets.allSatisfy { $0.transfer == nil && !$0.isLocal })
        #expect(paused.pending.count == 1)
        await hub.observeDownloads(nil)
        let restart = receiver.reopen()
        let files = try await restart.hydrateOriginals(items.map(\.id))
        #expect(files.count == items.count)
        #expect(try await restart.synchronize().pending.isEmpty)
        #expect(try await receiver.current().blocks.first?.text == "下载时写的内容")
        #expect(await hub.accepted == 2)
    }

    @Test func neverOverwriteAnExternalOriginalThatArrivesMidDownload() async throws {
        let (hub, receiver, items, _) = try await pair(values: [0])
        let item = items[0]
        let target = receiver.root.appendingPathComponent(item.path)
        let external = Data("本机外部写入".utf8)
        await hub.observeDownloads { _ in
            try FileTree.ensure(target.deletingLastPathComponent())
            try external.write(to: target, options: .withoutOverwriting)
        }
        await #expect(throws: SyncIssue.changed) { try await receiver.coordinator.hydrate(item.id) }
        #expect(try Data(contentsOf: target) == external)
        let status = try await receiver.store.cloudSummary()
        #expect(status.assets.first?.canEvict == false)
        _ = try await receiver.store.clearVerifiedCache()
        #expect(try Data(contentsOf: target) == external)
        await hub.observeDownloads(nil)
        await #expect(throws: SyncIssue.protected) { try await receiver.coordinator.hydrate(item.id) }
        #expect(try Data(contentsOf: target) == external)
        #expect(await hub.accepted == 1)
    }
}

extension BatchHydrationTests {
    @Test func cancellingOneDownloaderJobNeverCancelsUnrelatedObjects() async throws {
        let (hub, receiver, items, originals) = try await pair(values: [0, 1, 2, 3, 4])
        let target = items[1], canceledOID = target.attachment.contentHash.hex
        await hub.observeDownloads { oid in
            if oid == canceledOID { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(16))
        }
        await #expect(throws: CancellationError.self) {
            try await receiver.coordinator.hydrateOriginals(items.map(\.id))
        }
        let state = try await receiver.reopen().library.cloudSummary()
        #expect(state.failedCount == 1 && state.assets.filter(\.isLocal).count == 4)
        for asset in state.assets {
            let url = receiver.root.appendingPathComponent(asset.path)
            if asset.id == target.id {
                #expect(!FileManager.default.fileExists(atPath: url.path))
                #expect(asset.transfer == nil && asset.availability == .failed)
            } else {
                #expect(try Data(contentsOf: url) == originals[url.lastPathComponent])
            }
        }
        await hub.observeDownloads(nil)
        _ = try await receiver.coordinator.hydrate(target.id)
        #expect(try await receiver.store.cloudSummary().phase == .synced)
        #expect(try receiver.coordinator.files.bytes(CloudPaths.hydration) == nil)
    }

    @Test func loweringLimitAfterFirstPullBlocksBytesAtEveryOriginalEntrance() async throws {
        let (hub, receiver, items, _) = try await pair(values: [2])
        let target = items[0]
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .zero) }
        let options = SyncOptions(gitThreshold: 1024, lfsObjectLimit: 2000)
        try await receiver.store.updateSyncOptions(options)
        await #expect(throws: SyncIssue.originalLimit(target.size)) {
            try await receiver.coordinator.hydrate(target.id)
        }
        let binding = try receiver.coordinator.active()
        let direct = receiver.coordinator.reader(binding)
        let destination = receiver.home.appendingPathComponent("should-not-appear")
        await #expect(throws: SyncIssue.originalLimit(target.size)) {
            try await direct.downloadOriginal(target, branch: binding.key.branch, to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(await record.requested.isEmpty)
        #expect(try await receiver.store.cloudSummary().assets.first?.availability == .remoteOnly)
        try await receiver.store.updateSyncOptions(.init(gitThreshold: 1024))
        _ = try await receiver.coordinator.hydrate(target.id)
        #expect(await record.requested.count == 1)
    }
}

extension BatchHydrationTests {
    @Test(arguments: [true, false])
    func abandonedOwnerResumesExactStageOnlyAfterProcessLeaseIsFree(_ legacy: Bool) async throws {
        let (hub, lab, items, originals) = try await pair(values: [8])
        let item = try #require(items.first)
        let files = lab.coordinator.files
        let binding = try #require(try files.binding())
        var table = try files.assets()
        let ticket = HydrationTicket(
            key: binding.key, asset: item.id, blob: item.blob,
            digest: item.attachment.contentHash.hex, id: UUID())
        let ledger = HydrationLedger(tickets: [item.id: ticket])
        if legacy {
            try files.put(ticket, CloudPaths.hydration)
        } else {
            try files.put(ledger, CloudPaths.hydration)
        }
        table.items[item.id]?.availability = .downloading
        table.items[item.id]?.transfer = ticket.id
        try files.put(table, CloudPaths.assets)
        let depot = DiskVaultObjects(home: lab.home, namespace: binding.id)
        let stage = try depot.temporary(ticket.id)
        let bytes = try #require(originals[(item.path as NSString).lastPathComponent])
        try bytes.write(to: stage)
        let before = try #require(try files.bytes(CloudPaths.hydration))
        let reader = Library(root: lab.root, home: lab.home)
        do {
            let other = try CloudLease(lab.home)
            defer { withExtendedLifetime(other) {} }
            let during = try await reader.cloudSummary()
            #expect(during.phase == .downloading)
            #expect(during.assets.first?.transferIsActive == true)
            await #expect(throws: SyncIssue.busy) { try await reader.clearVerifiedCache() }
            #expect(try files.assets() == table)
        }
        let retry = try await reader.cloudSummary()
        #expect(retry.phase == .blocked && retry.failedCount == 1)
        #expect(retry.assets.first?.transferIsActive == false)
        #expect(retry.assets.first?.error?.contains("中断") == true)
        #expect(try files.bytes(CloudPaths.hydration) == before)
        let record = HydrationRecorder()
        await hub.observeDownloads { try await record.fetch($0, duration: .zero) }
        let output = try await lab.reopen().hydrate(item.id)
        #expect(await record.requested.isEmpty)
        #expect(try Data(contentsOf: output) == bytes)
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try files.bytes(CloudPaths.hydration) == nil)
        #expect(try await reader.cloudSummary().phase == .synced)
    }

    @Test func retainedTicketProtectsTheSharedVersionButNotUnrelatedGarbage() async throws {
        let (_, lab, items, originals) = try await pair(values: [4, 4])
        let files = lab.coordinator.files
        let binding = try #require(try files.binding())
        let stageID = UUID()
        let depot = DiskVaultObjects(home: lab.home, namespace: binding.id)
        let stage = try depot.temporary(stageID)
        let bytes = try #require(originals[(items[0].path as NSString).lastPathComponent])
        try bytes.write(to: stage)
        let old = try depot.store(Data("unused-blob".utf8))
        let oldPath = try depot.url(old)
        for url in [stage, oldPath] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-172_800)],
                ofItemAtPath: url.path)
        }
        var ledger = HydrationLedger()
        for item in items {
            ledger.tickets[item.id] = .init(
                key: binding.key, asset: item.id, blob: item.blob,
                digest: item.attachment.contentHash.hex, id: stageID)
        }
        let otherID = UUID()
        ledger.tickets[otherID] = .init(
            key: binding.key, asset: otherID, blob: items[0].blob,
            digest: items[0].attachment.contentHash.hex, id: stageID)
        try files.put(ledger, CloudPaths.hydration)
        let saved = try await lab.store.clearVerifiedCache()
        #expect(saved == old.size)
        #expect(!FileManager.default.fileExists(atPath: oldPath.path))
        #expect(try Data(contentsOf: stage) == bytes)
        let retained = try HydrationLedger.load(files, binding: binding)
        #expect(Set(retained.tickets.keys) == Set(items.map(\.id)))
        #expect(retained.retired == nil)
        let output = try await lab.reopen().hydrateOriginals(items.map(\.id))
        #expect(output.count == 2)
        #expect(try files.bytes(CloudPaths.hydration) == nil)
    }

    @Test func staleStageCleanupOnlyRemovesVerifiedSingleLinkAndExpiredBytes() async throws {
        let (_, lab, items, originals) = try await pair(values: [4])
        let files = lab.coordinator.files
        let binding = try #require(try files.binding())
        let depot = DiskVaultObjects(home: lab.home, namespace: binding.id)
        let bytes = try #require(originals[(items[0].path as NSString).lastPathComponent])
        let target = lab.home.deletingLastPathComponent().appendingPathComponent("outside")
        try bytes.write(to: target)
        var ledger = HydrationLedger()
        var paths = [URL]()
        for index in 0..<6 {
            let id = UUID(), stageID = UUID(), file = try depot.temporary(stageID)
            paths.append(file)
            ledger.tickets[id] = .init(
                key: binding.key, asset: id, blob: items[0].blob,
                digest: items[0].attachment.contentHash.hex, id: stageID)
            switch index {
            case 0, 1: try bytes.write(to: file)
            case 2: try Data("wrong version".utf8).write(to: file)
            case 3: try FileManager.default.linkItem(at: target, to: file)
            case 4: try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
            default: continue
            }
            if index != 1 && index != 4 {
                try FileManager.default.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(-172_800)],
                    ofItemAtPath: file.path)
            }
        }
        try files.put(ledger, CloudPaths.hydration)
        let released = try await lab.store.clearVerifiedCache()
        #expect(released == bytes.count)
        #expect(!FileManager.default.fileExists(atPath: paths[0].path))
        for index in [1, 2, 3, 4] { #expect(FileManager.default.fileExists(atPath: paths[index].path)) }
        #expect(try Data(contentsOf: target) == bytes)
        let retained = try HydrationLedger.load(files, binding: binding)
        #expect(retained.tickets.isEmpty && retained.retired?.count == 4)
        #expect(try await lab.store.clearVerifiedCache() == 0)
        #expect(try await lab.store.cloudSummary().pending.isEmpty)
    }
}

extension BatchHydrationTests {
    @Test func offlineCountRequiresRealBytesAndNeverRepairsByOverwriting() async throws {
        let (_, receiver, items, _) = try await pair(values: [1, 2, 3])
        _ = try await receiver.coordinator.hydrate(items[0].id)
        try await receiver.store.pinOriginal(items[1].id, pinned: true)
        let original = try await receiver.coordinator.hydrate(items[1].id)
        let partial = try await receiver.store.offlineInventory()
        #expect(partial.available == 2 && partial.total == 3)
        #expect(partial.cloudOnly == [items[2].path])
        #expect(partial.requiredBytes == items[2].size)
        _ = try await receiver.coordinator.hydrate(items[2].id)
        #expect(try await receiver.store.offlineInventory().available == 3)
        let pointer = try LFSPointer(oid: items[1].attachment.contentHash.hex, size: items[1].size)
        try pointer.data.write(to: original, options: .atomic)
        let invalid = try await receiver.store.offlineInventory()
        #expect(invalid.unavailable == [items[1].path])
        #expect(try Data(contentsOf: original) == pointer.data)
        #expect(try await receiver.store.cloudSummary().pending.isEmpty)
    }

    @Test func estimateFollowsThresholdAndDeduplicatesWithoutMergingIdentities() throws {
        let options = SyncOptions(gitThreshold: 128)
        let lesson = UUID()
        let items = try [127, 128, 129, 129, 128].enumerated().map { index, length in
            try CloudAsset.localVersion(
                lesson: lesson, path: "A/B/C/附件/\(index).txt",
                data: Data(repeating: 65, count: length), stream: nil, options: options, moment: nil)
        }
        #expect(items.map(\.isLFS) == [false, false, true, true, false])
        #expect(Set(items.map(\.id)).count == 5)
        let estimate = OriginalUploadEstimate(items)
        #expect(estimate.gitBytes == 255 + items[2].blob.size)
        #expect(estimate.lfsBytes == 129)
        var known = items
        known[2].confirmed = true
        #expect(OriginalUploadEstimate(known).lfsBytes == 0)
        known[2].conversion = "git"
        let sameGitBytes = try CloudAsset.localVersion(
            lesson: lesson, path: "A/B/C/附件/另一个文件.txt", data: Data(repeating: 65, count: 129),
            stream: nil, options: .init(), moment: nil)
        let converted = OriginalUploadEstimate([known[2], sameGitBytes])
        #expect(converted.gitBytes == 129 && converted.lfsBytes == 0)
    }
}
