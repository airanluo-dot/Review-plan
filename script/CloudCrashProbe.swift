// A subprocess probe, never part of ReviewPlan.app. The parent creates the
// only permitted roots and compares reopened contents against exact outcomes.
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import StudyCore

@testable import StudyStore

private enum ProbeError: Error { case invalid, unexpectedChild, mismatch(String) }

private func require(_ condition: @autoclosure () throws -> Bool, _ context: String) throws {
    if try !condition() { throw ProbeError.mismatch(context) }
}

private struct Dataset {
    let folder: URL
    let root: URL
    let home: URL
    let original: URL
    var library: Library { Library(root: root, home: home) }
    var files: CloudFiles { CloudFiles(home: home) }
    static let modulePath = "课程/单元/课次/笔记.md"
    static let key = "content/" + modulePath
    static let assetPath = "课程/单元/课次/附件/原始材料.txt"
    static let published = String(repeating: "a", count: 40)

    init(_ folder: URL) throws {
        guard UUID(uuidString: folder.lastPathComponent) != nil,
            folder.deletingLastPathComponent().lastPathComponent == "CloudCrashProbe"
        else { throw ProbeError.invalid }
        self.folder = folder
        root = folder.appendingPathComponent("Content")
        home = folder.appendingPathComponent("Private")
        original = folder.appendingPathComponent("原始材料.txt")
    }

    func prepare(stream: Bool) throws {
        try FileTree.ensure(root)
        try FileTree.ensure(home)
        let header = Header(title: "并发校验笔记", kind: "text")
        let module = try Markdown.make(header: header, blocks: (0..<10).map { (UUID(), "untouched-\($0)") })
        let content = [
            "课程/review.json": try Header().encoded(),
            "课程/单元/review.json": try Header().encoded(),
            "课程/单元/课次/review.json": try Header().encoded(),
            Self.modulePath: Data(module.utf8),
        ]
        try FileTree.writeNew(content, to: root)
        let repository = GitHubVaultRepository(
            id: 31, nodeID: "isolated", installationID: 23, userID: 19,
            owner: "fixture", name: "private", defaultBranch: "main", visibility: "private",
            canWrite: true, hashAlgorithm: "sha1")
        let binding = try CloudBinding(
            repository: repository, manifest: VaultManifest(displayName: "故障注入"),
            branch: "main", options: .init(gitThreshold: 1024), context: "isolated-test")
        try files.put(binding, CloudPaths.binding)
        try files.put(CloudAssets(), CloudPaths.assets)
        if stream {
            try Data(repeating: 75, count: (4 << 20) + 71).write(to: original, options: .withoutOverwriting)
        }
    }

    func change(_ kind: String, stop: String) async throws {
        guard let binding = try files.binding(), binding.credentialContext == "isolated-test",
            binding.key.userID == 19
        else { throw ProbeError.invalid }
        let store = library
        if kind != "rollback" { _ = try await store.scan() }
        if kind == "rollback" { _ = try await store.scan(); return }
        if kind == "mutate" {
            try await store.exerciseMutation()
        } else if kind == "stream" {
            guard let lesson = try await store.scan().catalog.lessons.first else { throw ProbeError.invalid }
            _ = try await store.attach([original], lesson: lesson.id)
        } else if let index = Int(kind), (0...9).contains(index) {
            guard let doc = try await store.scan().catalog.lessons.first?.modules.first else {
                throw ProbeError.invalid
            }
            let block = doc.blocks[index]
            do {
                _ = try await store.edit(
                    module: doc.id, block: block.id,
                    expected: "untouched-\(index)", text: "saved-\(index)-\(getpid())")
            } catch let error as ContentError where error.reason.contains("内容已在外部修改") {
                _exit(21)
            }
        } else {
            throw ProbeError.invalid
        }
    }

    func validate(_ kind: String, committed: Bool, name: String) async throws {
        let view = try await library.scan()
        guard let binding = try files.binding(), let lesson = view.catalog.lessons.first,
            let doc = lesson.modules.first(where: { $0.path == Self.modulePath })
        else { throw ProbeError.invalid }
        let pending = try files.mutations(binding)
        try require(pending.count == (committed ? 1 : 0), "\(name): outbox")
        try require(binding.sequence == (committed ? 1 : 0), "\(name): revision")
        try require(
            !FileManager.default.fileExists(atPath: home.appendingPathComponent("pending").path),
            "\(name): recovery")
        let points = try await library.history()
        try require(points.allSatisfy { committed || $0.rolledBack == true }, "uncommitted point exposed")
        for file in ["journal-preparing-v1", "journal-finished-v1"] {
            try require(
                !FileManager.default.fileExists(atPath: home.appendingPathComponent(file).path), "orphan marker")
        }
        if ["objects-ready", "preparing", "preimages-ready", "manifest-ready"].contains(name) {
            let history = home.appendingPathComponent("history")
            let children = (try? FileManager.default.contentsOfDirectory(atPath: history.path)) ?? []
            try require(children.isEmpty, "orphan stage or immutable images")
        }
        if kind == "mutate" {
            try require(doc.blocks[0].text == (committed ? "new draft" : "untouched-0"), "\(name): block")
            try require(view.personal.entry(doc.id).note == (committed ? "new note" : ""), "\(name): note")
            if committed {
                try require(pending[0].entries.count == 2, "\(name): group")
                let depot = DiskVaultObjects(home: home, namespace: binding.id)
                for entry in pending[0].entries {
                    if let digest = entry.privateRevision {
                        let data = try files.privateRevision(digest)
                        let revision = try JSONDecoder().decode(LocalStudyRevision.self, from: data)
                        try require(revision.entries[doc.id]?.note == "new note", "\(name): private delta")
                    } else {
                        guard let ref = entry.object else { throw ProbeError.invalid }
                        try require(try Digest.of(depot.read(ref)) == entry.after, "\(name): immutable bytes")
                    }
                }
            }
        } else {
            let table = try files.assets()
            try require(table.items.count == (committed ? 1 : 0), "\(name): registry")
            try require(lesson.attachments.count == (committed ? 1 : 0), "\(name): attachment")
            try require(FileManager.default.fileExists(atPath: original.path), "\(name): import source")
            if committed {
                let copy = root.appendingPathComponent(Self.assetPath)
                try require(
                    try GitBlobHash.sha256(file: original) == GitBlobHash.sha256(file: copy), "\(name): stream hash"
                )
                let row = try table.items.values.first ?? { throw ProbeError.invalid }()
                try require(
                    row.isLFS && row.availability == .locallyModified && !row.canEvict, "\(name): retention")
                let depot = DiskVaultObjects(home: home, namespace: binding.id)
                try require(
                    try GitBlobHash.sha256(file: depot.original(row.attachment.contentHash.hex))
                        == row.attachment.contentHash.hex, "\(name): pending upload bytes")
            }
        }
    }
}

extension Library {
    fileprivate func exerciseMutation() throws {
        _ = try mutate("同时保存正文和学习记录") { current, copy in
            guard let doc = current.catalog.lessons.first?.modules.first,
                let first = doc.blocks.first
            else { throw ProbeError.invalid }
            copy.files[doc.path] = try Data(doc.replacing(first.id, with: "new draft").source.utf8)
            var value = ProgressEntry()
            value.note = "new note"
            copy.personal.entries[doc.id] = value
        }
    }
}

@main enum CrashProbe {
    private static func process(_ root: URL, mode: String, stop: String) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [root.path, mode, stop]
        try child.run()
        return child
    }
    private static func terminateAt(_ fixture: Dataset, mode: String, boundary: String) throws {
        let child = try process(fixture.folder, mode: mode, stop: boundary)
        child.waitUntilExit()
        try require(
            child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
            "fixture failed to hit \(mode) \(boundary), termination \(child.terminationReason.rawValue)/\(child.terminationStatus)"
        )
    }

    private static func writers(in parent: URL, same: Bool) async throws {
        let fixture = try Dataset(parent.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        try fixture.prepare(stream: false)
        let writers = try (0..<10).map {
            try process(fixture.folder, mode: String(same ? 0 : $0), stop: "none")
        }
        for child in writers { child.waitUntilExit() }
        let successes = writers.filter { $0.terminationReason == .exit && $0.terminationStatus == 0 }.count
        let conflicts = writers.filter { $0.terminationReason == .exit && $0.terminationStatus == 21 }.count
        try require(successes == (same ? 1 : 10) && conflicts == (same ? 9 : 0), "unexpected conflict count")
        let contents = try await fixture.library.scan()
        guard let binding = try fixture.files.binding() else { throw ProbeError.invalid }
        let queue = try fixture.files.mutations(binding)
        let saved = contents.catalog.lessons[0].modules[0].blocks.filter { $0.text.hasPrefix("saved-") }.count
        try require(
            saved == successes && queue.count == saved && Set(queue.map(\.revision)).count == saved,
            "cross-process captured revision mismatch")
        print("PROCESS_LOCK sameBlock=\(same) writers=10 accepted=\(successes) stale=\(conflicts)")
    }

    static func main() async {
        do {
            let args = CommandLine.arguments
            if args.count == 4 {
                let fixture = try Dataset(URL(fileURLWithPath: args[1]))
                let scope = BoundaryRecorder(stop: args[3])
                try await Journal.$boundary.withValue({ scope.record($0) }) {
                    if let scenario = SyncCrashScenario(rawValue: args[2]) {
                        try await SyncCrashFixture(fixture.folder, scenario).operate()
                    } else {
                        try await fixture.change(args[2], stop: args[3])
                    }
                }
                return
            }
            guard args.count == 2 else { throw ProbeError.invalid }
            let parent = URL(fileURLWithPath: args[1], isDirectory: true)
            try FileTree.ensure(parent)
            var total = 0
            for mode in ["mutate", "stream"] {
                let count = mode == "mutate" ? 4 : 5
                let stages =
                    ["objects-ready", "preparing", "preimages-ready", "manifest-ready", "intent-ready"]
                    + (0..<count).map { "install-\($0)" } + ["writes-ready", "committed"]
                for point in stages {
                    let data = try Dataset(parent.appendingPathComponent(UUID().uuidString))
                    defer { try? FileManager.default.removeItem(at: data.folder) }
                    try data.prepare(stream: mode == "stream")
                    try terminateAt(data, mode: mode, boundary: point)
                    try await data.validate(mode, committed: point == "committed", name: point)
                    print("PROCESS_CRASH \(mode) \(point) recovered=\(point == "committed" ? "new" : "old")")
                    total += 1
                }
                let rollback =
                    (0..<4).map { "rollback-\($0)" }
                    + (mode == "stream" ? ["rollback-stream-0"] : []) + ["rolled-back"]
                for point in rollback {
                    let data = try Dataset(parent.appendingPathComponent(UUID().uuidString))
                    defer { try? FileManager.default.removeItem(at: data.folder) }
                    try data.prepare(stream: mode == "stream")
                    try terminateAt(data, mode: mode, boundary: "writes-ready")
                    try terminateAt(data, mode: "rollback", boundary: point)
                    try await data.validate(mode, committed: false, name: point)
                    print("PROCESS_CRASH \(mode) \(point) recovered=old")
                    total += 1
                }
            }
            for scenario in SyncCrashScenario.allCases {
                let source = try SyncCrashFixture(parent.appendingPathComponent(UUID().uuidString), scenario)
                defer { try? FileManager.default.removeItem(at: source.folder) }
                try await source.prepare()
                let probe = try source.clone()
                defer { try? FileManager.default.removeItem(at: probe.folder) }
                let trace = BoundaryRecorder(stop: "none")
                try await Journal.$boundary.withValue({ trace.record($0) }) {
                    try await probe.operate()
                }
                let labels = trace.labels
                try require(!labels.isEmpty && labels.last?.hasSuffix(":committed") == true, "no transaction")
                for label in labels {
                    let child = try source.clone()
                    defer { try? FileManager.default.removeItem(at: child.folder) }
                    let dataset = try Dataset(child.folder)
                    try terminateAt(dataset, mode: scenario.rawValue, boundary: label)
                    try await child.validate(after: label, committed: label == labels.last)
                    print("PROCESS_SYNC \(scenario.rawValue) \(label) consistent-and-retried")
                    total += 1
                }
            }
            for same in [false, true] { try await writers(in: parent, same: same) }
            print("PROCESS_SUMMARY \(total) abrupt termination scenarios plus two writer races passed")
        } catch {
            print("Crash probe failed: \(error)")
            exit(1)
        }
    }
}
