import Foundation
import StudyCore

/// Private outbox evidence is segregated from the Git object store. This
/// record encodes only fields that changed within the requested personal
/// scope. Neither a source baseline nor trash, bookmarks or UI history can
/// become an accidental upload payload. Deletions use explicit key sets.
struct LocalStudyRevision: Codable, Sendable {
    var entries: [UUID: ProgressEntry] = [:]
    var reviewEvents: [VaultReviewEvent]?
    var removedEntries = Set<UUID>()
    var boards: [UUID: Data] = [:]
    var removedBoards = Set<UUID>()
    var copies: [BoardCopy] = []
    var removedCopies = Set<UUID>()
    var times = [String: Date]()
    var removedTimes = Set<String>()
    /// The attachment occupying each edited time key at the instant the
    /// journal was committed. Nil is reserved for older queue payloads.
    var timeOwners: [String: UUID]?
    var positions = [UUID: ReadingPosition]()
    var removedPositions = Set<UUID>()

    mutating func captureTimeOwners(in current: CloudAssets) throws {
        guard times.keys.contains(where: { $0.hasPrefix("asset:") }) else { return }
        let known = try current.byKey()
        var owners = [String: UUID]()
        for key in times.keys where key.hasPrefix("asset:") {
            owners[key] = known[key]?.id
        }
        timeOwners = owners
    }

    init(before: Personal, after: Personal, scope: PersonalScope) {
        if scope.progress {
            let added = after.reviewEvents.values.filter { before.reviewEvents[$0.id] == nil }
            if !added.isEmpty { reviewEvents = added.sorted { $0.id.uuidString < $1.id.uuidString } }
            entries = after.entries.filter { before.entries[$0.key] != $0.value }
            removedEntries = Set(before.entries.keys).subtracting(after.entries.keys)
        }
        if scope.boards {
            boards = after.boards.filter { before.boards[$0.key] != $0.value }
            removedBoards = Set(before.boards.keys).subtracting(after.boards.keys)
            let old = Set(before.boardCopies.map(\.id))
            copies = after.boardCopies.filter { !old.contains($0.id) }
            removedCopies = old.subtracting(after.boardCopies.map(\.id))
        }
        if scope.times {
            let previous = before.eventTimes ?? [:]
            let current = after.eventTimes ?? [:]
            times = current.filter { previous[$0.key] != $0.value }
            removedTimes = Set(previous.keys).subtracting(current.keys)
        }
        if scope.reading {
            positions = after.positions.filter { before.positions[$0.key] != $0.value }
            removedPositions = Set(before.positions.keys).subtracting(after.positions.keys)
        }
    }
}

extension CloudFiles {
    private func revisionName(_ digest: String) throws -> String {
        guard GitBlobHash.valid(digest, length: 64) else { throw CloudTransportError.invalidObject }
        return "Cloud/PrivateRevisions/\(digest)"
    }

    func storePrivateRevision(_ data: Data, digest: String) throws {
        let name = try revisionName(digest)
        if try FileTree.value(name, root: home) != data {
            try FileTree.write(data, path: name, root: home)
        }
    }

    func privateRevision(_ digest: String) throws -> Data {
        guard let data = try FileTree.value(revisionName(digest), root: home), Digest.of(data) == digest else {
            throw ContentError("学习记录", "待传修改的原件无法核对。请保留本机资料并检查磁盘。")
        }
        return data
    }

    /// Run under write.lock after commit. Only exact, acknowledged payloads
    /// are eligible, even if several revisions shared the same content.
    func removePrivateRevisions(_ items: [CloudMutation], keeping: [CloudMutation]) throws {
        let remaining = Set(keeping.flatMap(\.entries).compactMap(\.privateRevision))
        let settled = Set(items.flatMap(\.entries).compactMap(\.privateRevision)).subtracting(remaining)
        for digest in settled {
            let name = try revisionName(digest)
            guard let data = try FileTree.value(name, root: home), Digest.of(data) == digest else { continue }
            try FileTree.write(nil, path: name, root: home)
        }
    }
}
