import Foundation
import StudyCore

/// Reuse is limited to the exact immutable snapshot that completed the
/// history checks at a previous confirmed head. A legacy checkpoint or an
/// inconsistent marker needs a fresh verification, even on an ETag hit.
struct VerifiedHistory: Codable, Equatable, Sendable {
    let version: Int
    let key: CloudKey
    let commit: String
    let tree: String
    let reference: VaultBlob
}

extension CloudCheckpoint {
    var expectedHistory: VerifiedHistory {
        .init(version: 1, key: key, commit: commit, tree: tree, reference: confirmed)
    }
    var verifiedHistory: VaultBlob? { historyProof == expectedHistory ? confirmed : nil }
}

extension VaultIndex {
    /// The caller has proved the previous head is an ancestor of the head
    /// being inspected. For unchanged receipt and operation bytes, the exact
    /// same immutable witnesses remain ancestors by transitivity. A single
    /// new or changed assertion invalidates reuse for its whole source commit.
    func inheritedProofs(from prior: VaultSnapshot) throws -> Set<String> {
        var accepted = Set<String>()
        var invalidated = Set<String>()

        func exact(_ path: String?, _ ref: VaultBlob?) -> Bool {
            guard let path, let ref, let index = prior.files.index(forKey: path) else { return false }
            let row = prior.files[index]
            return row.key.utf8.elementsEqual(path.utf8) && row.value == ref
        }
        func operation(_ id: UUID) -> Bool { exact(operationPaths[id], operationBlobs[id]) }
        func consider(_ commit: String, _ matched: Bool) {
            if matched { accepted.insert(commit) } else { invalidated.insert(commit) }
        }

        for item in tombstones.values {
            try Task.checkCancellation()
            consider(item.baseCommit, operation(item.id))
        }
        for item in restores.values {
            try Task.checkCancellation()
            // Restores assert the *precise* earlier deletion, not just its ID.
            consider(item.baseCommit, operation(item.id) && operation(item.restoresDeletionId))
        }
        for records in [claims, receipts] {
            for item in records.values {
                try Task.checkCancellation()
                consider(item.sourceCommit, exact(intakePaths[item.id], intakeBlobs[item.id]))
            }
        }
        return accepted.subtracting(invalidated)
    }
}
