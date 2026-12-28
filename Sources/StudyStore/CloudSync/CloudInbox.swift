import Foundation
import StudyCore

/// A raw arrival may itself be a Git LFS pointer. Read headers from verified
/// objects only. The pointer's Git length and its original's length serve
/// different limits and are never interchangeable.
private enum InboxObject {
    case git(URL)
    case lfs(LFSPointer)

    var originalLength: Int64? {
        if case .lfs(let pointer) = self { return pointer.size }
        return nil
    }
}

extension CloudReader {
    private func resolveInbox(_ version: VaultBlob, binding: CloudBinding) async throws -> InboxObject {
        guard version.size > 0, version.size <= budget.maxBlobBytes else { throw CloudTransportError.capacity }
        guard version.size <= binding.options.transferLimit else { throw SyncIssue.transferBudget(version.size) }
        try await ensure(version)
        let url = try objects.url(version)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 64) ?? Data()
        guard header.starts(with: "version https://git-lfs.github.com/spec/".utf8) else { return .git(url) }
        guard version.size < 1024 else { throw CloudTransportError.invalidPointer }
        let pointer = try LFSPointer(data: objects.read(version))
        guard pointer.size > 0, pointer.size <= binding.options.lfsObjectLimit,
            binding.manifest.assetMode == "git-lfs-hybrid"
        else { throw CloudTransportError.invalidPointer }
        return .lfs(pointer)
    }

    /// Until the signed bytes have passed both checks they never become the
    /// reusable, named private object. A failed run can safely start over.
    func fetchOriginal(
        _ pointer: LFSPointer, path: String, binding: CloudBinding,
        destination: URL? = nil
    ) async throws -> DiskFile {
        guard pointer.size > 0, pointer.size <= binding.options.lfsObjectLimit else {
            throw CloudTransportError.capacity
        }
        guard pointer.size <= binding.options.transferLimit else { throw SyncIssue.transferBudget(pointer.size) }
        let target = try destination ?? objects.original(pointer.oid, create: true)
        if !FileManager.default.fileExists(atPath: target.path) {
            try objects.checkSpace(pointer.size)
            let staging = try objects.temporary()
            defer { try? FileManager.default.removeItem(at: staging) }
            try await AcceleratedDownload.$scope.withValue(binding.id) {
                try await lfsOperation(uploading: false) {
                    try await transport.downloadLFS(
                        repository, branch: binding.key.branch, pointer: pointer, to: staging)
                }
            }
            let candidate = try DiskFile(staging, expected: pointer.oid)
            guard candidate.size == pointer.size else { throw CloudTransportError.invalidObject }
            try candidate.validateAttachment(path: path)
            try Task.checkCancellation()
            do {
                try FileManager.default.moveItem(at: staging, to: target)
            } catch {
                guard destination == nil, FileManager.default.fileExists(atPath: target.path) else { throw error }
            }
        }
        let original = try DiskFile(target, expected: pointer.oid)
        guard original.size == pointer.size else { throw CloudTransportError.invalidObject }
        try original.validateAttachment(path: path)
        return original
    }

    func previewArrival(_ path: String, version: VaultBlob, binding: CloudBinding) async throws
        -> CloudVersionPreview
    {
        let ext = (path as NSString).pathExtension.lowercased()
        let prefix = "Cloud/Previews/\(binding.id)/Inbox"
        let output = try FileTree.target(prefix + "/\(UUID())." + ext, root: objects.home, create: true)
        let origin = try await resolveInbox(version, binding: binding)
        let count = origin.originalLength ?? version.size
        guard count <= binding.options.cacheLimit else { throw CloudTransportError.disk }
        try objects.checkSpace(count)
        switch origin {
        case .git(let url):
            let file = try DiskFile(url)
            guard file.size == version.size, try GitBlobHash.oid(file: url) == version.oid else {
                throw CloudTransportError.invalidObject
            }
            try file.validateAttachment(path: path)
            try file.copy(to: output)
        case .lfs(let pointer):
            _ = try await fetchOriginal(pointer, path: path, binding: binding, destination: output)
        }
        return try CloudVersionPreview(url: output, name: (path as NSString).lastPathComponent)
    }

    /// A missing Markdown sibling must be reported before moving the arrival.
    /// Only a locally selected path in this exact Git tree is a dependency.
    /// No link is opened or resolved against the user's local file system.
    func checkInboxReferences(_ selected: [String: VaultBlob], binding: CloudBinding) async throws {
        var versions = [VaultBlob: InboxObject]()
        let texts = selected.filter { path, blob in
            ["md", "txt"].contains((path as NSString).pathExtension.lowercased())
                && blob.size <= budget.maxTextBytes
        }
        let visible = Set(texts.values)
        var transfer = visible.reduce(Int64(0)) { $0 + $1.size }
        guard transfer <= binding.options.transferLimit else { throw SyncIssue.transferBudget(transfer) }
        var charged = Set<String>()
        for version in visible {
            try Task.checkCancellation()
            let source = try await resolveInbox(version, binding: binding)
            versions[version] = source
            guard case .lfs(let pointer) = source, pointer.size <= budget.maxTextBytes,
                charged.insert(pointer.oid).inserted
            else { continue }
            transfer += pointer.size
            guard transfer <= binding.options.transferLimit else { throw SyncIssue.transferBudget(transfer) }
        }
        for (path, version) in texts {
            try Task.checkCancellation()
            guard let source = versions[version] else { throw SyncIssue.changed }
            let bytes: Data
            switch source {
            case .git: bytes = try objects.readChecked(version, limit: budget.maxTextBytes)
            case .lfs(let pointer):
                guard pointer.size <= budget.maxTextBytes else { continue }
                let file = try await fetchOriginal(pointer, path: path, binding: binding)
                bytes = try FileTree.readFile(file.url, limit: Int(pointer.size))
                guard Digest.of(bytes) == pointer.oid else { throw CloudTransportError.invalidObject }
            }
            guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
                throw ContentError(path, "需要 UTF-8 文本。")
            }
            let folder = (path as NSString).deletingLastPathComponent
            for range in try Markdown.localTargets(in: text) {
                guard var link = (text as NSString).substring(with: range).removingPercentEncoding else {
                    throw ContentError(path, "无法识别本地附件路径。")
                }
                if link.hasPrefix("./") { link.removeFirst(2) }
                try ContentPath.validate(link)
                let target = folder + "/" + link
                guard target != path, selected[target] != nil else {
                    throw ContentError(path, "请一起选中引用的原件“\(link)”，再领取。")
                }
            }
        }
    }
}

extension CloudCoordinator {
    public func previewInbox(path: String, version: VaultBlob) async throws -> CloudVersionPreview {
        let binding = try active()
        do {
            try ContentPath.validate(path)
            guard let checkpoint = try files.checkpoint(binding), path.hasPrefix(binding.manifest.inboxRoot + "/"),
                ContentPath.attachmentTypes.contains((path as NSString).pathExtension.lowercased()),
                try reader(binding).objects.snapshot(checkpoint.confirmed).files[path] == version
            else { throw SyncIssue.stalePreview }
            let loader = reader(binding, repo: try await verified(binding.repository))
            let preview = try await DownloadPurpose.$current.withValue(.inbox) {
                try await loader.previewArrival(path, version: version, binding: binding)
            }
            _ = try active(binding)
            guard try files.binding()?.confirmedCommit == checkpoint.commit else { throw SyncIssue.stalePreview }
            return preview
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }

    func validateInboxSelection(_ selected: [String: VaultBlob], binding: CloudBinding) async throws {
        do {
            guard let checkpoint = try files.checkpoint(binding) else { throw SyncIssue.stalePreview }
            let current = try reader(binding).objects.snapshot(checkpoint.confirmed)
            for (path, ref) in selected {
                try ContentPath.validate(path)
                guard path.hasPrefix(binding.manifest.inboxRoot + "/"), current.files[path] == ref,
                    ContentPath.attachmentTypes.contains((path as NSString).pathExtension.lowercased())
                else {
                    throw SyncIssue.stalePreview
                }
            }
            let repo = try await verified(binding.repository)
            try binding.check(repo, forWriting: true)
            let loader = reader(binding, repo: repo)
            try await DownloadPurpose.$current.withValue(.inbox) {
                try await loader.checkInboxReferences(selected, binding: binding)
            }
            _ = try active(binding)
        } catch {
            try retainRestriction(error, for: binding)
            throw error
        }
    }
}
