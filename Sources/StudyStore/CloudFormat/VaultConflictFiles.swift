import Foundation
import StudyCore

/// Version handles for each additional file in the same indivisible dependency
/// group. No body is copied into either the conflict list or the checkpoint.
public struct VaultConflictFile: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let basePath: String?
    public let localPath: String?
    public let remotePath: String?
    public let base: VaultBlob?
    public let local: VaultBlob?
    public let remote: VaultBlob?
    public let originals: [String: VaultConflictOriginal]?

    public var path: String { localPath ?? remotePath ?? basePath ?? "资料" }
}

extension VaultConflict {
    public var primaryFile: VaultConflictFile {
        .init(
            id: id, basePath: basePath, localPath: localPath, remotePath: remotePath,
            base: base, local: local, remote: remote, originals: originals)
    }

    public func file(_ id: String?) -> VaultConflictFile? {
        guard let id, id != self.id else { return primaryFile }
        return relatedFiles?.first(where: { $0.id == id })
    }
}

extension VaultGroup {
    func versions(
        id: String, base: VaultSide?, local: VaultSide, remote: VaultSide, b: String?, l: String?, r: String?
    ) -> VaultConflictFile {
        var originals = [String: VaultConflictOriginal]()
        for (key, side, path) in [(VaultVersionSide.base, base, b), (.local, local, l), (.remote, remote, r)] {
            guard let side, let path, let asset = side.index.assetIDs[path],
                let value = side.index.attachments[asset], let entity = side.index.entities[asset],
                let lesson = entity.parentId
            else { continue }
            originals[key.rawValue] = .init(lessonID: lesson, path: path, blob: entity.blob, asset: value)
        }
        return .init(
            id: id, basePath: b, localPath: l, remotePath: r,
            base: b.flatMap { base?.snapshot.files[$0] }, local: l.flatMap { local.snapshot.files[$0] },
            remote: r.flatMap { remote.snapshot.files[$0] }, originals: originals.isEmpty ? nil : originals)
    }

    func related(
        to main: VaultConflictFile, base: VaultSide?, local: VaultSide, remote: VaultSide
    ) -> [VaultConflictFile] {
        var output = [VaultConflictFile]()
        let primary = Set([main.basePath, main.localPath, main.remotePath].compactMap { $0 })
        func include(id: String, before: String?, left: String?, right: String?) {
            let paths = [before, left, right].compactMap { $0 }
            guard !paths.isEmpty, !paths.contains(where: primary.contains) else { return }
            let origin = left.flatMap { local.snapshot.files[$0] }
            let server = right.flatMap { remote.snapshot.files[$0] }
            guard left != right || origin != server else { return }
            output.append(versions(id: id, base: base, local: local, remote: remote, b: before, l: left, r: right))
        }
        for id in ids {
            let l = local.index.entities[id], r = remote.index.entities[id], b = base?.index.entities[id]
            guard (l ?? r ?? b)?.kind != "block" else { continue }
            include(id: id.vaultString, before: b?.path, left: l?.path, right: r?.path)
        }
        for path in state {
            include(
                id: "state-" + Digest.of(Data(path.utf8)),
                before: base?.snapshot.files[path] != nil ? path : nil,
                left: local.snapshot.files[path] != nil ? path : nil,
                right: remote.snapshot.files[path] != nil ? path : nil)
        }
        return output.sorted { $0.path == $1.path ? $0.id < $1.id : $0.path < $1.path }
    }
}

extension Library {
    public func compareConflict(_ conflict: VaultConflict, fileID: String?) throws -> CloudComparison {
        guard let fileID, fileID != conflict.id else { return try compareConflict(conflict) }
        return try journal.locked {
            guard let binding = try cloud.binding(), let checkpoint = try cloud.checkpoint(binding),
                try checkpoint.conflicts.contains(conflict)
                    || cloud.get([VaultConflict].self, CloudPaths.preserved)?.contains(conflict) == true,
                let file = conflict.file(fileID)
            else { throw SyncIssue.stalePreview }
            let objects = DiskVaultObjects(home: home, namespace: binding.id)
            func display(_ blob: VaultBlob?, path: String?) throws -> String {
                guard let blob else { return "此版本没有该项" }
                return try objects.describe(blob, path: path ?? "资料")
            }
            return try .init(
                base: display(file.base, path: file.basePath), local: display(file.local, path: file.localPath),
                remote: display(file.remote, path: file.remotePath))
        }
    }
}
