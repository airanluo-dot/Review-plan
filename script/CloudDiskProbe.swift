import Darwin
import Foundation
import StudyCore

@testable import StudyStore

private enum PressureFailure: Error {
    case invalidScope, unexpectedSave, missingFailure(String), badRollback(String), hiddenRemainder, wrongObject
}

/// The Python parent generated this exact APFS volume. In addition to its
/// UUID nonce, verify the device and the upper capacity bound on the writable
/// file descriptor before allocating anything. A test never fills the Mac.
private final class Pressure: @unchecked Sendable {
    let volume: URL
    let device: dev_t
    private let path: URL
    private let lock = NSLock()
    private(set) var failure: Int32?
    private(set) var written = 0

    init(_ volume: URL, nonce: String) throws {
        let parent = volume.deletingLastPathComponent()
        guard UUID(uuidString: nonce)?.uuidString == nonce, volume.lastPathComponent == "TestVolume",
            parent.lastPathComponent == "DiskPressure-" + nonce,
            parent.deletingLastPathComponent().lastPathComponent == ".build",
            try FileTree.value("test-owner", root: volume) == Data(nonce.utf8)
        else {
            throw PressureFailure.invalidScope
        }
        var disk = stat(), base = stat()
        guard lstat(volume.path, &disk) == 0, lstat(parent.path, &base) == 0,
            (disk.st_mode & S_IFMT) == S_IFDIR, disk.st_dev != base.st_dev
        else { throw PressureFailure.invalidScope }
        self.volume = volume
        device = disk.st_dev
        path = volume.appendingPathComponent("pressure-" + UUID().uuidString)
    }

    func fill() {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return }
        let fd = open(path.path, O_NOFOLLOW | O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY, 0o600)
        guard fd >= 0 else { failure = errno; return }
        defer { close(fd) }
        var info = stat(), fs = statfs()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_nlink == 1,
            fstatfs(fd, &fs) == 0, fs.f_bsize != 0,
            fs.f_blocks <= UInt64(134_217_728 / fs.f_bsize)
        else {
            failure = EINVAL
            return
        }
        var buffer = [UInt8](repeating: 0, count: 256 << 10)
        buffer.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        for step in [256 << 10, 16 << 10, 4096] {
            while written <= 134_217_728 - step {
                let result = buffer.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, step) }
                guard result > 0 else { failure = errno; break }
                written += result
            }
        }
        _ = fsync(fd)
    }

    func release() throws {
        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }
}

extension Library {
    fileprivate func bodyAndNote() throws {
        _ = try mutate("磁盘空间测试") { state, copy in
            guard let doc = state.catalog.lessons.first?.modules.first, let block = doc.blocks.first else {
                throw PressureFailure.wrongObject
            }
            let text = String(repeating: "after-body", count: 120_000)
            copy.files[doc.path] = try Data(doc.replacing(block.id, with: text).source.utf8)
            var next = ProgressEntry()
            next.note = String(repeating: "after-note", count: 120_000)
            copy.personal.entries[doc.id] = next
        }
    }
}

@main enum CloudDiskProbe {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 3 else { throw PressureFailure.invalidScope }
            let volume = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let nonce = CommandLine.arguments[2]
            _ = try Pressure(volume, nonce: nonce)
            for point in ["preparing", "install-0", "install-3"] {
                try await local(point, volume: volume, nonce: nonce)
            }
            try await original(volume: volume, nonce: nonce)
        } catch {
            print("DISK_PRESSURE failed: \(error)")
            exit(1)
        }
    }

    private static func connect(_ library: Library, _ hub: MemoryRemote) async throws -> CloudCoordinator {
        let cloud = CloudCoordinator(library: library, transport: hub, userID: 71, credentialContext: "disk-test")
        let plan = try await cloud.preview(MemoryRemote.repo, branch: "main", options: .init(gitThreshold: 1024))
        try await cloud.connect(plan)
        try await cloud.synchronize()
        return cloud
    }

    private static func seed(_ library: Library) async throws -> Lesson {
        let course = UUID(), unit = UUID(), lesson = UUID()
        try FileTree.ensure(library.root)
        try await library.create(.course, title: "临时课程", id: course)
        try await library.create(.unit(course: course), title: "单元", id: unit)
        let result = try await library.create(.lesson(unit: unit), title: "第一课", id: lesson)
        guard let item = result.catalog.lessons.first else { throw PressureFailure.wrongObject }
        return item
    }

    private static func local(_ point: String, volume: URL, nonce: String) async throws {
        let pressure = try Pressure(volume, nonce: nonce)
        let folder = volume.appendingPathComponent(UUID().uuidString)
        defer { try? pressure.release(); try? FileManager.default.removeItem(at: folder) }
        let library = Library(
            root: folder.appendingPathComponent("Content"), home: folder.appendingPathComponent("Private"))
        let item = try await seed(library)
        let doc = item.modules[0], block = doc.blocks[0]
        let initial = String(repeating: "before-body", count: 110_000)
        _ = try await library.edit(module: doc.id, block: block.id, expected: block.text, text: initial)
        let hub = MemoryRemote()
        await hub.setup([VaultManifest.path: try VaultManifest(displayName: "空间验证").encoded()])
        let service = try await connect(library, hub)
        let prior = try await library.cloudSummary()
        let committed = await hub.current
        let file = library.root.appendingPathComponent(doc.path)
        let before = try GitBlobHash.sha256(file: file)
        var errorCode: Int?
        do {
            try await Journal.$boundary.withValue({ name in if name == point { pressure.fill() } }) {
                try await library.bodyAndNote()
            }
        } catch { errorCode = (error as NSError).code }
        try pressure.release()
        guard errorCode != nil, pressure.failure == ENOSPC else { throw PressureFailure.missingFailure(point) }
        let fresh = Library(root: library.root, home: library.home)
        let recovered = try await fresh.scan(rebuild: true)
        let pending = try await fresh.cloudSummary()
        guard recovered.catalog.lessons.first?.blocks.first?.text == initial,
            recovered.personal.entry(doc.id).note.isEmpty,
            try GitBlobHash.sha256(file: file) == before, pending.binding == prior.binding,
            pending.pending.isEmpty, !pending.pendingBatch, await hub.current == committed
        else {
            throw PressureFailure.badRollback(point)
        }
        if let dir = FileManager.default.enumerator(atPath: library.root.path) {
            while let name = dir.nextObject() as? String {
                if name.contains(".review-write-") { throw PressureFailure.hiddenRemainder }
            }
        }
        _ = try await fresh.edit(module: doc.id, block: block.id, expected: initial, text: "重试成功")
        guard try await service.synchronize().phase == .synced, await hub.accepted == 2 else {
            throw PressureFailure.badRollback("retry")
        }
        print(
            "DISK_PRESSURE point=\(point) errno=ENOSPC bytes=\(pressure.written) code=\(errorCode ?? -1) old-content=true old-queue=true retry=ok"
        )
    }

    private static func original(volume: URL, nonce: String) async throws {
        let pressure = try Pressure(volume, nonce: nonce)
        let folder = volume.appendingPathComponent(UUID().uuidString)
        defer { try? pressure.release(); try? FileManager.default.removeItem(at: folder) }
        let source = Library(
            root: folder.appendingPathComponent("Writer"), home: folder.appendingPathComponent("WriterPrivate"))
        let lesson = try await seed(source)
        let url = folder.appendingPathComponent("受控原件.txt")
        let data = Data(repeating: 65, count: (2 << 20) + 1)
        try data.write(to: url)
        _ = try await source.attach([url], lesson: lesson.id)
        let hub = MemoryRemote()
        await hub.setup([VaultManifest.path: try VaultManifest(displayName: "空间验证").encoded()])
        _ = try await connect(source, hub)
        let library = Library(
            root: folder.appendingPathComponent("Reader"), home: folder.appendingPathComponent("ReaderPrivate"))
        try FileTree.ensure(library.root)
        let service = try await connect(library, hub)
        guard let asset = try await library.cloudSummary().assets.first else { throw PressureFailure.wrongObject }
        await hub.observeDownloads { _ in pressure.fill() }
        var errorCode: Int?
        do { _ = try await service.hydrate(asset.id) } catch { errorCode = (error as NSError).code }
        try pressure.release()
        await hub.observeDownloads(nil)
        guard errorCode != nil, pressure.failure == ENOSPC else {
            throw PressureFailure.missingFailure("download")
        }
        let reopened = Library(root: library.root, home: library.home)
        let state = try await reopened.cloudSummary()
        guard state.pending.isEmpty,
            !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(asset.path).path),
            !state.assets.contains(where: \.isLocal), try FileTree.readFile(url) == data
        else {
            throw PressureFailure.wrongObject
        }
        let resumed = CloudCoordinator(
            library: reopened, transport: hub, userID: 71, credentialContext: "disk-test")
        let output = try await resumed.hydrate(asset.id)
        guard try GitBlobHash.sha256(file: output) == Digest.of(data),
            try await resumed.synchronize().phase == .synced, await hub.accepted == 1
        else {
            throw PressureFailure.wrongObject
        }
        print(
            "DISK_PRESSURE point=LFS-stage errno=ENOSPC bytes=\(pressure.written) code=\(errorCode ?? -1) incomplete-destination=false source-preserved=true retry=verified"
        )
    }
}
