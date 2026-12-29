import Foundation
import StudyCore

/// An immutable view of a checked inverse. No preimage bytes, credentials,
/// personal text, or private bookkeeping paths escape into the UI.
public struct UndoPlan: Identifiable, Sendable {
    public struct File: Identifiable, Sendable {
        public enum Action: Sendable { case add, replace, remove, changeTime }
        public let action: Action
        public let path: String
        public let referenceOnly: Bool
        public let id: String
    }

    public struct Destination: Equatable, Sendable {
        public let repository: String
        public let branch: String
        public let automatic: Bool
        public let paused: Bool
        public let disconnected: Bool
        public let writable: Bool
        public let isPublic: Bool
        private let owner: UUID
        private let key: CloudKey
        private let installation: Int64
        private let scope: PersonalScope

        init(_ binding: CloudBinding) {
            repository = binding.repository.fullName
            branch = binding.key.branch
            automatic = binding.options.automatic
            paused = binding.paused
            disconnected = binding.disconnected
            writable = binding.repository.canWrite
            isPublic = !binding.repository.isPrivate
            owner = binding.id
            key = binding.key
            installation = binding.repository.installationID
            scope = binding.personal
        }
    }

    public var id: UUID { point.id }
    public let point: RestorePoint
    public let files: [File]
    public let destination: Destination?
    public let willQueue: Bool
    public let personalWillQueue: Bool
    public let progressCount: Int
    public let boardCount: Int
    public let timeCount: Int
    public let positionCount: Int
    public let updatesTrash: Bool
    public let updatesLocalState: Bool
    public let updatesLearning: Bool
    public let retainedReviewCount: Int
    private let libraryScope: LibraryScope
    private let fingerprint: String

    init(
        scope: LibraryScope, point: RestorePoint, transaction: Transaction, manifest: Data,
        binding: CloudBinding?, current: Personal, proposed: Personal
    ) {
        self.point = point
        libraryScope = scope
        fingerprint = Digest.of(manifest)
        destination = binding.map(Destination.init)
        var changes = [File]()
        var touched = Set<String>()
        var publishesContent = false
        var touchesTrash = false
        for item in transaction.changes {
            if item.path.hasPrefix("private/trash/") { touchesTrash = true }
            let managed = item.path.hasPrefix("content/")
            guard managed || item.path.hasPrefix("loose/") else { continue }
            let name = String(item.path.dropFirst(managed ? 8 : 6))
            if managed {
                touched.insert(name)
                publishesContent = true
            }
            let action: File.Action
            if item.isTimeOnly {
                action = .changeTime
            } else if item.before == nil {
                action = .remove
            } else if item.after == nil {
                action = .add
            } else {
                action = .replace
            }
            changes.append(.init(action: action, path: name, referenceOnly: false, id: item.path))
        }
        // Online-only originals have no file-system preimage. A logical
        // deletion or rename still changes what other devices can access.
        for delta in transaction.originals ?? [] {
            let old = delta.before?.path
            let new = delta.after?.path
            if let new, !touched.contains(new) {
                changes.append(
                    .init(
                        action: new == old ? .replace : .remove, path: new,
                        referenceOnly: true, id: "after/" + delta.id.uuidString))
                publishesContent = true
            }
            if let old, old != new, !touched.contains(old) {
                changes.append(
                    .init(action: .add, path: old, referenceOnly: true, id: "before/" + delta.id.uuidString))
                publishesContent = true
            }
        }
        files = changes.sorted { $0.path == $1.path ? $0.id < $1.id : $0.path < $1.path }
        func changed<Key: Hashable, Value: Equatable>(_ a: [Key: Value], _ b: [Key: Value]) -> Set<Key> {
            Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
        }
        progressCount = changed(current.entries, proposed.entries).count
        boardCount =
            changed(current.boards, proposed.boards).union(
                changed(
                    Dictionary(grouping: current.boardCopies, by: \.lesson),
                    Dictionary(grouping: proposed.boardCopies, by: \.lesson))
            ).count
        timeCount =
            changed(current.eventTimes ?? [:], proposed.eventTimes ?? [:]).count
            + changed(current.detachedAttachmentTimes ?? [:], proposed.detachedAttachmentTimes ?? [:]).count
        positionCount = changed(current.positions, proposed.positions).count
        updatesTrash = touchesTrash || current.trash != proposed.trash
        updatesLearning = transaction.changes.contains { LearningArchive.validPath($0.path) }
        updatesLocalState =
            current.sources != proposed.sources || current.imports != proposed.imports
            || current.recent != proposed.recent || current.localExtensions != proposed.localExtensions
        retainedReviewCount = current.reviewEvents.count
        personalWillQueue = !current.portableChanges(to: proposed, scope: binding?.personal ?? .none).isEmpty
        willQueue = binding != nil && (publishesContent || personalWillQueue)
    }

    func check(scope: LibraryScope, manifest: Data, binding: CloudBinding?) throws {
        guard libraryScope == scope, Digest.of(manifest) == fingerprint,
            destination == binding.map(Destination.init)
        else {
            throw ContentError("恢复点", "资料库、同步范围或恢复记录已变化，请重新查看影响后再撤销。")
        }
    }
}
