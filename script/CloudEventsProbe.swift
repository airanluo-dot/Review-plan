import Foundation
import StudyCore

@testable import StudyStore

private enum Failure: Error { case scope, monitor, staleWork, delayed(String), incorrectData(String) }

@MainActor
private final class EventEvidence {
    private(set) var saves = 0
    private(set) var errors = 0
    private(set) var unchanged = 0

    func update(_ result: Result<Bool, Error>) {
        switch result {
        case .success(true): saves += 1
        case .success(false): unchanged += 1
        case .failure: errors += 1
        }
    }

    func until(_ description: String, _ test: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !test() {
            guard ContinuousClock.now < deadline else { throw Failure.delayed(description) }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func untilSave(_ count: Int) async throws {
        try await until("stable revision \(count)") { saves == count }
    }
}

@main enum CloudEventsProbe {
    @MainActor
    static func main() async {
        do { try await run() } catch { print("FSEVENTS failed: \(error)"); exit(1) }
    }

    @MainActor
    private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 2 else { throw Failure.scope }
        let parent = URL(fileURLWithPath: args[1], isDirectory: true)
        guard parent.lastPathComponent == "CloudEventsProbe",
            parent.deletingLastPathComponent().lastPathComponent == ".build"
        else { throw Failure.scope }
        try FileTree.directory(parent)
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = folder.appendingPathComponent("Content")
        let home = folder.appendingPathComponent("Private")
        try FileTree.ensure(root)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = Library(root: root, home: home)
        let hub = MemoryRemote()
        await hub.setup([VaultManifest.path: try VaultManifest(displayName: "本地事件实验").encoded()])
        let service = CloudCoordinator(
            library: client, transport: hub, userID: 71, credentialContext: "events-local")
        let course = UUID(), unit = UUID(), lesson = UUID()
        try await client.create(.course, title: "课程", id: course)
        try await client.create(.unit(course: course), title: "单元", id: unit)
        let initial = try await client.create(.lesson(unit: unit), title: "课次", id: lesson)
        guard let document = initial.catalog.lessons.first?.modules.first,
            let block = document.blocks.first
        else { throw Failure.scope }
        let preview = try await service.preview(
            MemoryRemote.repo, branch: "main", options: .init(gitThreshold: 1024))
        try await service.connect(preview)
        _ = try await service.synchronize()
        let file = root.appendingPathComponent(document.path)
        let key = "content/" + document.path
        let evidence = EventEvidence()
        guard let monitor = CloudDirectoryMonitor(library: client, completion: evidence.update) else {
            throw Failure.monitor
        }
        defer { monitor.stop() }

        for value in 0..<20 {
            let text = try document.replacing(block.id, with: "external-\(value)").source
            try Data(text.utf8).write(to: file, options: .atomic)
            try await Task.sleep(for: .milliseconds(25))
        }
        try await evidence.untilSave(1)
        let first = try await client.cloudSummary()
        guard first.pending.count == 1, first.pending.first?.kind == .external,
            try await client.scan().catalog.lessons.first?.blocks.first?.text == "external-19"
        else { throw Failure.incorrectData("burst") }
        print("FSEVENTS atomic-writes=20 coalesced=1 stable=external-19")

        // The same OS notification should still be observed with the
        // publisher lease held. Do not clear the newer revision with the old.
        await hub.before {
            let next = try document.replacing(block.id, with: "external-during-publish").source
            try Data(next.utf8).write(to: file, options: .atomic)
            try await evidence.untilSave(2)
        }
        let state = try await service.synchronize()
        let committed = await hub.visible()
        guard state.pending.count == 1, state.pending.first?.revision != first.pending.first?.revision,
            state.binding?.lastSync == first.binding?.lastSync,
            String(decoding: committed[key] ?? Data(), as: UTF8.self).contains("external-19")
        else { throw Failure.staleWork }
        let settled = try await service.synchronize()
        guard settled.pending.isEmpty,
            try await client.scan().catalog.lessons.first?.blocks.first?.text
                == "external-during-publish",
            await hub.visible()[key] == (try FileTree.readFile(file))
        else { throw Failure.incorrectData("rebase") }
        print("FSEVENTS during-publish=1 newer-pending=1 next-publish=confirmed")

        let previous = await hub.current
        let aside = folder.appendingPathComponent("moved-copy.md")
        try FileManager.default.moveItem(at: file, to: aside)
        try await evidence.until("missing version") { evidence.errors > 0 }
        guard try await client.cloudSummary().pending.isEmpty, await hub.current == previous else {
            throw Failure.incorrectData("absence published")
        }
        let initialUnchanged = evidence.unchanged
        try FileManager.default.moveItem(at: aside, to: file)
        try await evidence.until("restored") { evidence.unchanged > initialUnchanged }
        guard try await client.cloudSummary().pending.isEmpty, await hub.current == previous else {
            throw Failure.incorrectData("return published")
        }
        print("FSEVENTS temporary-absence=detected deleted-on-server=0 return-generated-revisions=0")

        let directory = file.deletingLastPathComponent().appendingPathComponent("附件")
        try FileTree.ensure(directory)
        let attachment = directory.appendingPathComponent("外部文件.txt")
        let raw = Data(String(repeating: "外部内容\n", count: 2048).utf8)
        try raw.write(to: attachment)
        try await evidence.untilSave(3)
        let added = try await client.cloudSummary()
        guard let entry = added.assets.first, entry.isLFS, !entry.canEvict,
            entry.size == raw.count, added.pending.first?.entries.first?.entities.contains(entry.id) == true
        else { throw Failure.incorrectData("attachment outbox") }
        let installed = try await service.synchronize()
        guard installed.assets.first?.id == entry.id, await hub.lfsUploads == 1 else {
            throw Failure.incorrectData("attachment publication")
        }
        print("FSEVENTS external-attachment=1 identified-before-network=true lfs=verified")

        monitor.suspend()
        let latest = try document.replacing(block.id, with: "during-suspension")
        try Data(latest.source.utf8).write(to: file, options: .atomic)
        try await Task.sleep(for: .milliseconds(1600))
        guard evidence.saves == 3, try await client.cloudSummary().pending.isEmpty else {
            throw Failure.incorrectData("suspension")
        }
        monitor.resume()
        try await evidence.untilSave(4)
        guard try await service.synchronize().phase == .synced,
            await hub.visible()[key] == (try FileTree.readFile(file))
        else { throw Failure.incorrectData("resume") }
        print(
            "FSEVENTS simulated-suspend-resume=confirmed physical-sleep=false saves=\(evidence.saves) errors=\(evidence.errors)"
        )
    }
}
