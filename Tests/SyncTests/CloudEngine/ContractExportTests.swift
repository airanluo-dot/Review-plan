import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ContractExportTests {
    @Test func generatedWireExampleRoundTripsAllEnabledCategories() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub), peer = try Lab(hub)
        var empty = try emptyVault()
        empty["inbox/网页讲义.txt"] = Data("来自收件箱的合成文本".utf8)
        await hub.setup(empty)
        let lesson = try await lab.seed("协议校验"), other = try await lab.seed("随后恢复")
        let module = lesson.modules[0], block = module.blocks[0]
        try await lab.edit(lesson, "用于格式互操作验证的合成正文。")
        let urls = try [128, 8192].map { size -> URL in
            let file = lab.home.deletingLastPathComponent().appendingPathComponent("原件-\(size).txt")
            try Data(repeating: 65, count: size).write(to: file)
            return file
        }
        _ = try await lab.store.attach(urls, lesson: lesson.id)
        let note = UUID()
        let board = try JSONSerialization.data(
            withJSONObject: [
                "version": 1, "hiddenIDs": [],
                "nodes": [
                    ["id": block.id.uuidString, "frame": [[10, 15], [340, 222]]],
                    ["id": note.uuidString, "privateText": "合成便签", "frame": [[12, 26], [380, 222]]],
                ],
                "viewport": ["translation": [995, 923], "scale": 1.0],
                "selectedNoteID": note.uuidString,
            ] as [String: Any], options: [.sortedKeys])
        _ = try await lab.store.saveBoard(lesson.id, expected: nil, value: board)
        var entry = ProgressEntry()
        entry.mastery = .learning
        entry.favorite = true
        entry.note = "合成的个人备注"
        _ = try await lab.store.record(block.id, expected: .init(), value: entry)
        let step = VaultReviewEvent(
            subjectID: block.id, role: "block",
            date: Date(timeIntervalSinceReferenceDate: 800_035_212.1234), result: .easy)
        try await lab.store.recordReview(step)
        _ = try await lab.store.remember(
            .init(
                lesson: lesson.id, module: module.id,
                block: block.id, anchor: block.id, fraction: 0.375))
        let before = try await lab.store.scan()
        let date = Date(timeIntervalSinceReferenceDate: 791_294_671.124)
        _ = try await lab.store.setEventTime(
            path: module.path, expected: try #require(before.fileTimes[module.path]), to: date)
        let options = SyncOptions(personal: .init(reading: true), gitThreshold: 1024)
        try await lab.connect(options: options)
        let raw = try await lab.store.cloudSummary().inbox
        let claim = try #require(try await lab.coordinator.claim(raw).claims.first)
        let claimed = await hub.visible()
        _ = try await lab.coordinator.promote(claim, to: .lesson(lesson.id))
        let removed = try await lab.store.trash([other.id])
        _ = try await lab.coordinator.synchronize()
        _ = try await lab.store.recoverTrash(try #require(removed.personal.trash.first?.id))
        _ = try await lab.coordinator.synchronize()
        let remote = await hub.visible()
        let categories = Set(
            remote.keys.compactMap { path -> String? in
                let nodes = path.split(separator: "/")
                guard nodes.count == 3, nodes[0] == "state" else { return nil }
                return String(nodes[1])
            })
        #expect(categories == ["entries", "boards", "positions", "time-overrides", "review-events"])
        #expect(remote.keys.contains { $0.hasPrefix("sync/tombstones/") })
        #expect(remote.keys.contains { $0.hasPrefix("sync/restores/") })
        #expect(remote.keys.contains { $0.hasPrefix("sync/file-times/") })
        #expect(remote.keys.contains { $0.hasPrefix("sync/intake/") })
        #expect(remote.keys.allSatisfy { !$0.hasPrefix("inbox/") })
        try await peer.connect(options: options)
        let arrived = try await peer.store.scan()
        #expect(arrived.personal.entry(block.id) == entry)
        #expect(arrived.personal.reviewEvents == [step.id: step])
        #expect(try VaultBoard(local: #require(arrived.personal.boards[lesson.id])) == VaultBoard(local: board))
        #expect(arrived.personal.eventTimes?["module:\(module.id)"] == date)
        #expect(arrived.personal.positions.isEmpty)
        let author = try #require(try await lab.store.cloudSummary().binding?.deviceID)
        #expect(try await peer.store.cloudReadingPositions()[author]?[lesson.id]?.fraction == 0.375)
        #expect(try await peer.store.cloudSummary().assets.contains { $0.isLFS })
        if let root = ProcessInfo.processInfo.environment["REVIEWPLAN_WIRE_EVIDENCE"] {
            let folder = URL(fileURLWithPath: root).standardizedFileURL
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                folder.deletingLastPathComponent().lastPathComponent == "WireContracts",
                folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == ".build"
            else {
                throw CloudTransportError.unsafeRoute
            }
            try FileTree.directory(folder)
            let report = ["claimed": claimed, "published": remote, "originals": await hub.lfs]
            try JSONEncoder().encode(report).write(
                to: folder.appendingPathComponent("records.json"),
                options: .withoutOverwriting)
        }
        print("NATIVE_WIRE categories=\(categories.count) files=\(remote.count) peers=2 applied=true")
    }
}
