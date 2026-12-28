import Foundation
import StudyCore

/// Only providers that can prove a stable, non-symlink file version may reuse
/// a previous parse. Each caller still checks the full logical tree and every
/// attachment dependency, even on a cache hit.
protocol VaultStampedObjects: VaultObjects {
    func inspectionStamp(_ blob: VaultBlob) throws -> Stamp
}

extension DiskVaultObjects: VaultStampedObjects {
    func inspectionStamp(_ blob: VaultBlob) throws -> Stamp {
        try Stamp.inspect(url(blob))
    }
}

struct VaultDocumentFacts: Sendable {
    let path: String
    let id: UUID
    let blockIDs: [UUID]
    let references: [String]

    init(_ document: StudyModule) {
        path = document.path
        id = document.id
        blockIDs = document.blocks.map(\.id)
        references = document.blocks.flatMap(\.attachments)
    }

    var weight: Int {
        256 + path.utf8.count + blockIDs.count * 16 + references.reduce(0) { $0 + $1.utf8.count + 32 }
    }
}

/// This cache contains identifiers and logical paths only. It is never part of
/// a checkpoint, queue, or export. Both the number and size of facts are capped.
private final class VaultInspectionCache: @unchecked Sendable {
    static let shared = VaultInspectionCache()
    private struct Entry {
        let stamp: Stamp
        let facts: VaultDocumentFacts
        let weight: Int
    }

    private let lock = NSLock()
    private var cache = [VaultBlob: Entry]()
    private var weight = 0
    private let limit = 32 << 20

    func lookup(_ ref: VaultBlob, path: String, version: Stamp) -> VaultDocumentFacts? {
        lock.withLock {
            guard let value = cache[ref], value.stamp == version, value.facts.path.utf8.elementsEqual(path.utf8)
            else {
                return nil
            }
            return value.facts
        }
    }

    func add(_ facts: VaultDocumentFacts, for ref: VaultBlob, version: Stamp) {
        let cost = facts.weight
        guard cost < limit else { return }
        lock.withLock {
            if let old = cache.removeValue(forKey: ref) { weight -= old.weight }
            if cache.count >= 65_536 || weight > limit - cost {
                cache.removeAll(keepingCapacity: true)
                weight = 0
            }
            cache[ref] = Entry(stamp: version, facts: facts, weight: cost)
            weight += cost
        }
    }
}

extension VaultFormat {
    func documentFacts(_ ref: VaultBlob, path: String) throws -> VaultDocumentFacts {
        try Task.checkCancellation()
        guard ref.size > 0, ref.size <= budget.maxTextBytes else { throw CloudTransportError.capacity }
        guard let backing = objects as? any VaultStampedObjects else {
            return try VaultDocumentFacts(readDocument(ref, path: path))
        }
        let version = try backing.inspectionStamp(ref)
        guard version.size == ref.size, !version.isDirectory else { throw CloudTransportError.invalidObject }
        let cache = VaultInspectionCache.shared
        if let facts = cache.lookup(ref, path: path, version: version) { return facts }
        let facts = try VaultDocumentFacts(readDocument(ref, path: path))
        guard try backing.inspectionStamp(ref) == version else { throw CloudTransportError.invalidObject }
        cache.add(facts, for: ref, version: version)
        return facts
    }
}
