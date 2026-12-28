import Foundation

extension GitHubCloud {
    /// An unknown fast-path result may already have descendants. Search only
    /// the pinned head's history. A message alone, or the absence of a marker
    /// on a truncated page, never acknowledges a batch or permits replay.
    public func findPublished(
        _ repo: GitHubVaultRepository, before: String, head: String, changes: [CloudChange], batchID: UUID
    ) async throws -> String? {
        try Self.requireOID(before)
        try Self.requireOID(head)
        try Self.validateChanges(changes)
        // A lost response followed by an external rewind is indistinguishable
        // from a request that was never accepted. Keep its durable intent.
        guard head != before else { throw CloudTransportError.historyUnknown }
        let current = try await checked(repo)
        var seen = Set<String>()
        var parents = [String: [String]]()
        var cursor = head
        var linear = true
        for page in 1...20 {
            let commits = try await pinnedHistory(current, oid: head, page: page)
            for item in commits {
                guard seen.insert(item.oid).inserted, parents.updateValue(item.parents, forKey: item.oid) == nil
                else {
                    throw CloudTransportError.historyUnknown
                }
                if item.message.trimmingCharacters(in: .newlines) == Self.message(batchID) {
                    guard item.parents == [before], item.oid != before,
                        try await isAncestor(current, ancestor: item.oid, descendant: head)
                    else { throw CloudTransportError.historyUnknown }
                    let confirmed = try await commit(current, oid: item.oid)
                    guard confirmed.parents == item.parents, confirmed.tree == item.tree,
                        confirmed.message.trimmingCharacters(in: .newlines) == Self.message(batchID)
                    else { throw CloudTransportError.historyUnknown }
                    try await verifyTree(current, parent: before, child: confirmed.tree, changes: changes)
                    return item.oid
                }
            }
            // Only a complete, contiguous single-parent path is sufficient to
            // prove that a concurrent fast-forward did not include this batch.
            while linear, let links = parents[cursor] {
                guard links.count == 1, links[0] != cursor else { linear = false; break }
                parents.removeValue(forKey: cursor)
                cursor = links[0]
                if cursor == before { return nil }
            }
            if commits.count < 100 { break }
        }
        throw CloudTransportError.historyUnknown
    }

    private struct TreeObject: Equatable {
        let oid: String
        let mode: String
    }

    /// Include unmanaged paths, file modes, additions and deletions. Use raw
    /// UTF-8 keys because Git distinguishes canonically equivalent spellings.
    private func verifyTree(
        _ repo: GitHubVaultRepository, parent: String, child: String, changes: [CloudChange]
    ) async throws {
        let base = try await commit(repo, oid: parent)
        var expected = [Data: TreeObject]()
        for file in try await tree(repo, oid: base.tree) {
            let previous = expected.updateValue(
                TreeObject(oid: file.oid, mode: file.mode), forKey: Data(file.path.utf8))
            guard previous == nil else { throw CloudTransportError.incompleteTree }
        }
        for change in changes {
            let path = Data(change.path.utf8)
            if let oid = change.oid {
                expected[path] = TreeObject(oid: oid, mode: "100644")
            } else {
                guard expected.removeValue(forKey: path) != nil else { throw CloudTransportError.historyUnknown }
            }
        }
        for file in try await tree(repo, oid: child) {
            guard expected.removeValue(forKey: Data(file.path.utf8)) == TreeObject(oid: file.oid, mode: file.mode)
            else {
                throw CloudTransportError.historyUnknown
            }
        }
        guard expected.isEmpty else { throw CloudTransportError.historyUnknown }
    }
}
