// Linked into the local subprocess probe only. The simulated server's state
// is serialized independently from each generated client before SIGKILL. No
// command can operate outside a fresh, UUID-named fixture.
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import StudyCore

@testable import StudyStore

final class BoundaryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let stop: String
    private var recorded = [String]()
    private var transaction = -1

    init(stop: String) { self.stop = stop }

    var labels: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        if name == "objects-ready" { transaction += 1 }
        let label = name.hasPrefix("mapping-") ? "\(name)-\(recorded.count)" : "\(transaction):\(name)"
        recorded.append(label)
        guard name == stop || label == stop else { return }
        guard kill(getpid(), SIGKILL) == 0 else { _exit(99) }
        // _exit can race delivery of the requested signal on another core.
        _ = pause()
    }
}

enum SyncCrashScenario: String, CaseIterable { case confirmation, overlap, review, download, eviction, migration }

private struct RemoteFixture: Codable {
    let current: String
    let objects: [String: Data]
    let revisions: [String: CloudCommit]
    let listings: [String: [String: VaultBlob]]
    let originals: [String: Data]
}

extension MemoryRemote {
    fileprivate func encodePeer() throws -> Data {
        try JSONEncoder().encode(
            RemoteFixture(
                current: current, objects: objects,
                revisions: revisions, listings: listings, originals: lfs))
    }

    fileprivate func openPeer(_ data: Data) throws {
        let peer = try JSONDecoder().decode(RemoteFixture.self, from: data)
        current = peer.current
        objects = peer.objects
        revisions = peer.revisions
        listings = peer.listings
        lfs = peer.originals
    }
}

private enum ProbeFailure: Error {
    case corruptFixture, lostRevision, wrongFile, partialControlState, duplicateWrite
}

struct SyncCrashFixture {
    let folder: URL
    let scenario: SyncCrashScenario
    var root: URL { folder.appendingPathComponent("Content") }
    var home: URL { folder.appendingPathComponent("Private") }
    var peer: URL { folder.appendingPathComponent("peer.json") }
    var store: Library { Library(root: root, home: home) }
    var options: SyncOptions { .init(gitThreshold: 1024) }
    var original: Data { Data(String(repeating: "合成原件。ABC\n", count: 1200).utf8) }

    init(_ folder: URL, _ scenario: SyncCrashScenario) throws {
        guard UUID(uuidString: folder.lastPathComponent) != nil,
            folder.deletingLastPathComponent().lastPathComponent == "CloudCrashProbe"
        else { throw ProbeFailure.corruptFixture }
        self.folder = folder
        self.scenario = scenario
    }

    func clone() throws -> Self {
        let url = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: folder, to: url)
        return try Self(url, scenario)
    }

    private func remote() async throws -> MemoryRemote {
        let server = MemoryRemote()
        try await server.openPeer(FileTree.readFile(peer))
        return server
    }

    private func coordinator(_ library: Library, _ server: MemoryRemote) -> CloudCoordinator {
        CloudCoordinator(library: library, transport: server, userID: 71, credentialContext: "sync-crash-fixture")
    }

    private func connect(_ service: CloudCoordinator) async throws {
        let plan = try await service.preview(MemoryRemote.repo, branch: "main", options: options)
        try await service.connect(plan)
    }

    private func event(_ block: UUID) -> VaultReviewEvent {
        .init(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000551")!,
            subjectID: block, role: "block", date: Date(timeIntervalSinceReferenceDate: 700_212_221),
            result: .good)
    }

    private func seed(_ library: Library) async throws -> StudyModule {
        let course = UUID(), unit = UUID(), lesson = UUID()
        try await library.create(.course, title: "合成资料", id: course)
        try await library.create(.unit(course: course), title: "单元", id: unit)
        let value = try await library.create(.lesson(unit: unit), title: "课次", id: lesson)
        guard let doc = value.catalog.lessons.first?.modules.first else { throw ProbeFailure.corruptFixture }
        try await library.create(.block(module: doc.id), title: "initial-remote-block")
        if [.eviction, .download, .migration].contains(scenario) {
            let input = folder.appendingPathComponent("原件.txt")
            try original.write(to: input, options: .withoutOverwriting)
            _ = try await library.attach([input], lesson: lesson)
        }
        return doc
    }

    func prepare() async throws {
        let server = MemoryRemote()
        await server.setup([VaultManifest.path: try VaultManifest(displayName: "受控恢复测试").encoded()])
        try FileTree.ensure(root)
        let target = store
        let service = coordinator(target, server)
        if [.confirmation, .overlap, .review, .migration].contains(scenario) {
            let doc = try await seed(target)
            var progress = ProgressEntry()
            progress.note = "迁移前的合成私人备注"
            _ = try await target.record(doc.id, expected: .init(), value: progress)
            if scenario == .migration {
                try await prepareOldProfile(target, document: doc)
            }
            if scenario == .review {
                try await connect(service)
                try await service.synchronize()
            }
            if scenario == .confirmation || scenario == .overlap {
                try await connect(service)
                try await service.synchronize()
                let block = doc.blocks[0]
                guard let second = try await target.scan().catalog.lessons.first?.blocks.last else {
                    throw ProbeFailure.corruptFixture
                }
                _ = try await target.edit(module: doc.id, block: block.id, expected: block.text, text: "L1")
                try await server.editBlock("content/" + doc.path, from: "initial-remote-block", to: "M")
                await server.before {
                    let late = scenario == .overlap ? second : block
                    _ = try await target.edit(
                        module: doc.id, block: late.id,
                        expected: scenario == .overlap ? second.text : "L1", text: "L2")
                }
                await server.after { throw CloudTransportError.network }
                do { try await service.synchronize(); throw ProbeFailure.corruptFixture } catch CloudTransportError
                    .network
                {}
                let pending = try await target.cloudSummary()
                guard pending.pending.count == 2, pending.pendingBatch,
                    pending.binding?.confirmedCommit != (await server.current)
                else { throw ProbeFailure.corruptFixture }
            }
        } else {
            let other = Library(
                root: folder.appendingPathComponent("Writer"),
                home: folder.appendingPathComponent("WriterPrivate"))
            try FileTree.ensure(other.root)
            _ = try await seed(other)
            let sender = coordinator(other, server)
            try await connect(sender)
            _ = try await sender.synchronize()
            try await connect(service)
            let ready = try await service.synchronize()
            guard let asset = ready.assets.first, asset.isLFS, asset.availability == .remoteOnly else {
                throw ProbeFailure.corruptFixture
            }
            if scenario == .eviction { _ = try await service.hydrate(asset.id) }
        }
        try await server.encodePeer().write(to: peer, options: .withoutOverwriting)
    }

    func operate() async throws {
        let server = try await remote()
        let library = store
        let service = coordinator(library, server)
        switch scenario {
        case .confirmation, .overlap: _ = try await service.synchronize()
        case .review:
            guard let block = try await library.scan().catalog.lessons.first?.blocks.first?.id else {
                throw ProbeFailure.corruptFixture
            }
            _ = try await library.recordReview(event(block))
        case .migration:
            try await DiskVaultObjects.$writeBoundary.withValue({ Journal.boundary?("mapping-" + $0) }) {
                try await connect(service)
            }
        case .eviction, .download:
            guard let id = try await library.cloudSummary().assets.first?.id else {
                throw ProbeFailure.corruptFixture
            }
            if scenario == .eviction {
                try await library.evictOriginal(id)
            } else {
                _ = try await service.hydrate(id)
            }
        }
    }

    func validate(after label: String, committed: Bool) async throws {
        let server = try await remote()
        let library = store
        let service = coordinator(library, server)
        let snapshot = try await library.scan()
        let state = try await library.cloudSummary()
        for marker in ["pending", "journal-preparing-v1", "journal-finished-v1"] {
            guard !FileManager.default.fileExists(atPath: home.appendingPathComponent(marker).path)
            else { throw ProbeFailure.partialControlState }
        }
        guard let doc = snapshot.catalog.lessons.first?.modules.first(where: { $0.header.kind != "attachment" })
        else { throw ProbeFailure.corruptFixture }
        switch scenario {
        case .confirmation:
            let accepted = await server.current
            guard state.pending.count == (committed ? 1 : 2), state.pendingBatch == !committed,
                (state.binding?.confirmedCommit == accepted) == committed,
                doc.blocks.map(\.text) == ["L2", committed ? "M" : "initial-remote-block"]
            else { throw ProbeFailure.lostRevision }
            if !committed {
                let restored = try await service.synchronize()
                guard restored.pending.count == 1, restored.binding?.confirmedCommit == accepted,
                    await server.accepted == 0
                else { throw ProbeFailure.duplicateWrite }
            }
            let merged = try await library.scan()
            guard merged.catalog.lessons.first?.blocks.map(\.text) == ["L2", "M"] else {
                throw ProbeFailure.lostRevision
            }
            let clean = try await service.synchronize()
            let text = String(decoding: await server.visible()["content/" + doc.path] ?? Data(), as: UTF8.self)
            guard clean.pending.isEmpty, await server.accepted == 1, text.contains("L2"), text.contains("M")
            else { throw ProbeFailure.lostRevision }
        case .overlap:
            let accepted = await server.current
            guard state.pending.count == (committed ? 1 : 2), state.pendingBatch == !committed,
                (state.binding?.confirmedCommit == accepted) == committed,
                state.conflicts.count == (committed ? 1 : 0),
                doc.blocks.map(\.text) == ["L1", "L2"]
            else { throw ProbeFailure.lostRevision }
            guard let late = state.pending.last else { throw ProbeFailure.lostRevision }
            let retry = try await service.synchronize()
            guard retry.pending.map(\.id) == [late.id], !retry.pendingBatch,
                retry.binding?.confirmedCommit == accepted, await server.accepted == 0,
                let conflict = retry.conflicts.first, retry.conflicts.count == 1
            else { throw ProbeFailure.duplicateWrite }
            let versions = try await library.compareConflict(conflict)
            guard versions.local.contains("L2"), versions.remote.contains("M"),
                try await library.scan().catalog.lessons.first?.blocks.map(\.text) == ["L1", "L2"]
            else { throw ProbeFailure.lostRevision }
            try await library.chooseConflict(conflict, choice: .local)
            let clean = try await service.synchronize()
            let text = String(decoding: await server.visible()["content/" + doc.path] ?? Data(), as: UTF8.self)
            guard clean.phase == .synced, await server.accepted == 1,
                text.contains("L1"), text.contains("L2"),
                try await library.retainedConflicts().contains(conflict)
            else { throw ProbeFailure.duplicateWrite }
        case .review:
            guard let block = doc.blocks.first?.id else { throw ProbeFailure.corruptFixture }
            let item = event(block)
            guard snapshot.personal.reviewEvents.count == (committed ? 1 : 0),
                state.pending.count == (committed ? 1 : 0), !state.pendingBatch,
                snapshot.personal.entry(doc.id).note == "迁移前的合成私人备注"
            else { throw ProbeFailure.partialControlState }
            for _ in 0..<2 { _ = try await library.recordReview(item) }
            guard try await library.cloudSummary().pending.count == 1,
                try await library.scan().personal.reviewEvents == [item.id: item]
            else { throw ProbeFailure.duplicateWrite }
            let clean = try await service.synchronize()
            let timeline = await server.visible().filter { $0.key.hasPrefix("state/review-events/") }
            guard clean.phase == .synced, await server.accepted == 1, timeline.count == 1,
                let payload = timeline.values.first,
                try JSONDecoder().decode(VaultReviewEvent.self, from: payload) == item
            else { throw ProbeFailure.duplicateWrite }
        case .migration:
            guard (state.binding != nil) == committed, state.pending.count == (committed ? 1 : 0),
                snapshot.personal.entry(doc.id).note == "迁移前的合成私人备注"
            else {
                throw ProbeFailure.partialControlState
            }
            if !committed { try await connect(service) }
            try await verifyTwoMigrations(library, engine: service, server: server, old: snapshot, document: doc)
        case .download, .eviction:
            guard let asset = state.assets.first, state.pending.isEmpty, !state.pendingBatch else {
                throw ProbeFailure.partialControlState
            }
            let target = root.appendingPathComponent(asset.path)
            let shouldExist = scenario == .eviction ? !committed : committed
            guard asset.isLocal == shouldExist, FileManager.default.fileExists(atPath: target.path) == shouldExist,
                snapshot.onlineAttachments.contains(asset.path) != shouldExist
            else { throw ProbeFailure.wrongFile }
            if shouldExist, try FileTree.readFile(target) != original { throw ProbeFailure.wrongFile }
            if scenario == .download {
                if !committed { _ = try await service.hydrate(asset.id) }
                guard try FileTree.readFile(target) == original else { throw ProbeFailure.wrongFile }
            } else {
                if !committed { try await library.evictOriginal(asset.id) }
                guard !FileManager.default.fileExists(atPath: target.path) else { throw ProbeFailure.wrongFile }
            }
            let result = try await service.synchronize()
            guard result.phase == .synced, await server.accepted == 0 else { throw ProbeFailure.duplicateWrite }
            if let binding = result.binding {
                let staging = DiskVaultObjects(home: home, namespace: binding.id).directory.appendingPathComponent(
                    "Staging")
                let left = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
                guard !left.contains(where: { UUID(uuidString: $0) != nil }) else {
                    throw ProbeFailure.partialControlState
                }
            }
            let points = try await library.history()
            guard
                !points.contains(where: {
                    $0.rolledBack != true && ["准备下载原件", "安装已核对的原件", "释放已验证的下载副本"].contains($0.title)
                })
            else { throw ProbeFailure.partialControlState }
        }
    }
}

extension SyncCrashFixture {
    private var oldDate: Date { Date(timeIntervalSinceReferenceDate: 521_001_776.1234567) }
    private var other: Library {
        .init(
            root: folder.appendingPathComponent("SecondContent"),
            home: folder.appendingPathComponent("SecondPrivate"))
    }

    /// Both devices start from identical v1 files with a path-based override
    /// and no shared attachment registry. Local viewport and resume data must
    /// stay on each device even when the shared artwork is migrated.
    fileprivate func prepareOldProfile(_ library: Library, document: StudyModule) async throws {
        let start = try await library.scan()
        guard let lesson = start.catalog.lessons.first, let path = lesson.attachments.first,
            let time = start.fileTimes[path], let block = document.blocks.first
        else {
            throw ProbeFailure.corruptFixture
        }
        let note = UUID()
        let board = try JSONSerialization.data(
            withJSONObject: [
                "version": 1, "hiddenIDs": [],
                "nodes": [
                    ["id": block.id.uuidString, "frame": [[0, 0], [336, 216]]],
                    ["id": note.uuidString, "privateText": "迁移中的白板便签", "frame": [[15, 54], [336, 216]]],
                ],
                "viewport": ["translation": [622, 988], "scale": 1.0],
                "selectedNoteID": note.uuidString,
            ] as [String: Any], options: [.sortedKeys])
        _ = try await library.saveBoard(lesson.id, expected: nil, value: board)
        _ = try await library.remember(
            .init(
                lesson: lesson.id, module: document.id, block: block.id,
                canvas: false, anchor: block.id, fraction: 0.357))
        _ = try await library.setEventTime(path: path, expected: time, to: oldDate)
        var privateState = try await library.scan().personal
        privateState.sources["device-local-source"] = .init(revision: "do-not-publish", entries: [:])
        privateState.imports["device-local-receipt"] = [lesson.id]
        let payload = try privateState.encoded()
        try FileTree.write(payload, path: "personal.json", root: home)
        try FileManager.default.copyItem(at: root, to: other.root)
        try FileTree.ensure(other.home)
        try FileTree.write(payload, path: "personal.json", root: other.home)
        guard try await library.cloudSummary().assets.isEmpty,
            try await other.cloudSummary().assets.isEmpty
        else { throw ProbeFailure.corruptFixture }
    }

    fileprivate func verifyTwoMigrations(
        _ first: Library, engine: CloudCoordinator, server: MemoryRemote,
        old: Snapshot, document: StudyModule
    ) async throws {
        let second = other, alternate = coordinator(second, server)
        try await connect(alternate)
        guard let a = try await first.cloudSummary().assets.first,
            let b = try await second.cloudSummary().assets.first,
            a.id != b.id, a.attachment.contentHash == b.attachment.contentHash,
            let lesson = old.catalog.lessons.first, let previous = old.personal.boards[lesson.id]
        else { throw ProbeFailure.corruptFixture }
        let accepted = try await engine.synchronize()
        guard accepted.phase == .synced, let id = accepted.assets.first?.id, id == a.id
        else { throw ProbeFailure.partialControlState }
        for client in [alternate, engine, alternate] {
            let result = try await client.synchronize()
            guard result.phase == .synced, result.assets.map(\.id) == [id], result.pending.isEmpty,
                !result.pendingBatch
            else { throw ProbeFailure.duplicateWrite }
        }
        let files = await server.visible()
        let state = files.filter { $0.key.hasPrefix("state/") }
        let keys = state.keys.sorted()
        let joined = keys.compactMap { state[$0] }.map { String(decoding: $0, as: UTF8.self) }.joined()
        let disallowed = [
            "device-local-source", "do-not-publish", "device-local-receipt", "viewport",
            "selectedNoteID", "positions", "recent", "securityScopedBookmark",
        ]
        guard await server.accepted == 1, await server.lfsUploads == 1, keys.count == 3,
            keys.contains("state/entries/\(document.id.uuidString.lowercased()).json"),
            keys.contains("state/boards/\(lesson.id.uuidString.lowercased()).json"),
            keys.contains("state/time-overrides/\(id.uuidString.lowercased()).json"),
            disallowed.allSatisfy({ !joined.contains($0) }),
            joined.contains("迁移中的白板便签"), joined.contains("迁移前的合成私人备注")
        else { throw ProbeFailure.duplicateWrite }
        for client in [first, second] {
            let scan = try await client.scan()
            let personal = scan.personal
            guard let board = personal.boards[lesson.id],
                try VaultBoard(local: previous) == VaultBoard(local: board),
                personal.positions == old.personal.positions, personal.sources == old.personal.sources,
                personal.imports == old.personal.imports, personal.recent == old.personal.recent,
                personal.entry(document.id).note == "迁移前的合成私人备注",
                personal.eventTimes?[a.key] == oldDate,
                try FileTree.readFile(client.root.appendingPathComponent(a.path)) == original,
                let data = try JSONSerialization.jsonObject(with: board) as? [String: Any],
                let viewport = data["viewport"] as? [String: Any], viewport["translation"] as? [Int] == [622, 988],
                data["selectedNoteID"] != nil
            else { throw ProbeFailure.lostRevision }
        }
    }
}
