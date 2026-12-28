import Foundation
import StudyStore

extension Session {
    func onlinePaths(in lessons: Set<UUID>) -> [String] {
        guard let snapshot else { return [] }
        return snapshot.catalog.lessons.filter { lessons.contains($0.id) }
            .flatMap(\.attachments).filter(snapshot.onlineAttachments.contains)
    }

    func materialize(
        _ paths: [String], with existing: CloudCoordinator? = nil,
        protectingAll: Bool = false, protectingLessons: Set<UUID> = []
    ) async throws {
        guard !paths.isEmpty else { return }
        guard let cloud, let library else { throw SyncIssue.unbound }
        let owner = cloud.downloadOwner
        let coordinator = try existing ?? cloud.coordinator()
        let selected = Set(paths)
        let value = try await cloud.withDependentTransfer(owner: owner) {
            let status = try await library.cloudSummary()
            guard owner.bindingID == status.binding?.id else { throw SyncIssue.changed }
            let targets = status.assets.filter { selected.contains($0.path) }
            guard targets.count == selected.count else { throw SyncIssue.stalePreview }
            let keep = Set(
                status.assets.filter { protectingAll || protectingLessons.contains($0.lessonID) }.map(\.id))
            let requested = targets.filter { !$0.isLocal }.map(\.id)
            _ = try await coordinator.hydrateOriginals(requested, protecting: keep)
            return try await library.scan()
        }
        guard self.cloud === cloud, self.library === library, owner == cloud.downloadOwner else {
            throw CancellationError()
        }
        let remaining = selected.intersection(value.onlineAttachments)
        guard remaining.isEmpty else { throw SyncIssue.waitingForDownload(Array(remaining)) }
        accept(value, register: false)
        await cloud.refresh()
    }
}
