import Foundation
import StudyCore

extension PersonalScope {
    func includes(_ category: String) -> Bool {
        switch category {
        case "review-events", "entries": progress
        case "boards": boards
        case "positions": reading
        case "time-overrides": times
        default: false
        }
    }

    func excludesFields(previously old: Self) -> Bool {
        (old.progress && !progress) || (old.boards && !boards)
            || (old.times && !times) || (old.reading && !reading)
    }
}

extension LocalStudyRevision {
    func excludesChanges(in scope: PersonalScope) -> Bool {
        (!scope.progress && (!entries.isEmpty || !removedEntries.isEmpty || reviewEvents?.isEmpty == false))
            || (!scope.boards
                && (!boards.isEmpty || !removedBoards.isEmpty || !copies.isEmpty || !removedCopies.isEmpty))
            || (!scope.times && (!times.isEmpty || !removedTimes.isEmpty))
            || (!scope.reading && (!positions.isEmpty || !removedPositions.isEmpty))
    }
}

extension CloudCapture {
    func excludedPendingChanges(previous: CloudBinding?, files: CloudFiles) throws -> Int {
        guard let previous, binding.personal.excludesFields(previously: previous.personal) else { return 0 }
        let prefix = previous.manifest.stateRoot + "/"
        var count = 0
        for change in queue {
            let affected = try change.entries.contains { item in
                if let ref = item.privateRevision {
                    let revision = try JSONDecoder().decode(
                        LocalStudyRevision.self, from: files.privateRevision(ref))
                    return revision.excludesChanges(in: binding.personal)
                }
                if item.path == Journal.state { return true }
                guard change.kind == .migration, item.path.hasPrefix(prefix),
                    let category = item.path.dropFirst(prefix.count).split(separator: "/").first
                else { return false }
                return !binding.personal.includes(String(category))
            }
            if affected { count += 1 }
        }
        return count
    }
}

extension CloudCheckpoint {
    /// Only categories whose sharing policy changed need a fresh comparison.
    /// Keep the common content baseline, deletions, intake receipts, asset
    /// identities and unchanged private categories. Never mutate confirmed.
    func adjustingScope(
        from prior: PersonalScope, to next: PersonalScope, reader: CloudReader
    ) throws -> CloudCheckpoint {
        guard prior != next else { return self }
        func changed(_ category: String) -> Bool { prior.includes(category) != next.includes(category) }
        func adjusted(_ source: VaultBlob) throws -> VaultBlob {
            var snapshot = try reader.objects.snapshot(source)
            let index = try reader.format.validate(snapshot)
            let prefix = index.manifest.stateRoot + "/"
            for path in index.statePaths.keys {
                guard let category = path.dropFirst(prefix.count).split(separator: "/").first,
                    changed(String(category))
                else { continue }
                snapshot.files[path] = nil
            }
            // Reintroduce these immutable operation records from the pinned
            // remote. Keeping only one side of a delete/restore pair would
            // accidentally turn an opt-in into a restore or a deletion.
            for (id, path) in index.operationPaths {
                guard let subject = index.tombstones[id]?.subject ?? index.restores[id]?.subject else {
                    throw CloudTransportError.invalidObject
                }
                let category = subject.kind == "review-event" ? "review-events" : subject.scope
                if let category, changed(category) { snapshot.files[path] = nil }
            }
            _ = try reader.format.validate(snapshot)
            return try reader.objects.save(snapshot)
        }
        var updated = self
        updated.base = try adjusted(base)
        updated.working = try working == base ? updated.base : adjusted(working)
        updated.appliedProfile = nil
        return updated
    }
}

extension CloudCoordinator {
    func continuingCheckpoint(
        _ previous: CloudBinding?, proposed: CloudBinding, remote: PinnedVault,
        reader: CloudReader
    ) async throws -> CloudCheckpoint? {
        guard let previous, let point = try files.checkpoint(previous) else { return nil }
        guard previous.key == proposed.key,
            previous.manifest.roots.map({ Data($0.utf8) }) == proposed.manifest.roots.map({ Data($0.utf8) }),
            previous.manifest.personalStatePolicy == proposed.manifest.personalStatePolicy,
            previous.manifest.assetMode == proposed.manifest.assetMode
        else { return nil }
        if point.commit != remote.head.oid {
            guard
                try await transport.isAncestor(
                    proposed.repository, ancestor: point.commit,
                    descendant: remote.head.oid)
            else { return nil }
        }
        // The previous, unfiltered snapshot remains the authority for
        // immutable operations, including data no longer selected for sharing.
        let prior = try reader.objects.snapshot(point.confirmed)
        try reader.format.requireImmutable(
            reader.format.validate(prior), snapshot: remote.snapshot, current: remote.index)
        return try point.adjustingScope(from: previous.personal, to: proposed.personal, reader: reader)
    }
}
