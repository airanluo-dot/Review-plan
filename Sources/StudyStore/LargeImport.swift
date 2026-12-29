import Foundation
import StudyCore

/// Keep the user's exact selection alive until a preview is dismissed or
/// applied. In particular, no relative Markdown link can open another scope.
final class ImportSelection: Sendable {
    #if os(macOS)
    private let scoped: [URL]
    #endif

    init(_ urls: [URL]) {
        #if os(macOS)
        scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        #endif
    }

    deinit {
        #if os(macOS)
        for url in scoped { url.stopAccessingSecurityScopedResource() }
        #endif
    }
}

struct ImportBatch {
    var files = Files()
    var streams = [String: DiskFile]()
    var times = FileMoments()

    static func isOriginal(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count >= 5 && parts[3] == "附件"
    }

    /// For a selected subtree the attachment directory can be at depth 1…4.
    /// Keep structured Markdown within the normal parser budget.
    static func stream(_ path: String, size: Int, importing: Bool, archive: Bool) -> Bool {
        if archive, LearningMedia.validPath(path) { return true }
        guard size > DiskFile.threshold else { return false }
        let parts = path.split(separator: "/")
        if archive {
            if parts.first == "content", isOriginal(String(path.dropFirst(8))) { return true }
            if parts.starts(with: ["private", "trash"]), parts.count > 3 {
                return isOriginal(parts.dropFirst(3).joined(separator: "/"))
            }
            return false
        }
        if isOriginal(path) { return true }
        guard importing else { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        guard ContentPath.attachmentTypes.contains(ext) else { return false }
        if ["md", "txt"].contains(ext), !parts.contains("附件") { return size > ContentPath.maxText }
        return true
    }

    /// Validate collisions before loose files get different destination UUIDs.
    /// Prefixes are compared too, so a file cannot double as a directory.
    func validate() throws {
        try ContentPath.validateFiles(files)
        guard !streams.isEmpty else { return }
        guard files.count + streams.count <= ContentPath.maxFiles else { throw CloudTransportError.capacity }
        var nodes = [String: (path: String, file: Bool)]()
        for path in Array(files.keys) + Array(streams.keys) {
            try Task.checkCancellation()
            try ContentPath.validate(path)
            var prefix = ""
            for part in path.split(separator: "/") {
                prefix += (prefix.isEmpty ? "" : "/") + part
                let key = ContentPath.key(prefix)
                let last = prefix.utf8.count == path.utf8.count
                if let previous = nodes[key] {
                    guard !last, !previous.file, previous.path.utf8.elementsEqual(prefix.utf8) else {
                        throw ContentError(path, "导入资料路径重名或文件夹名称冲突。请先核对原件。")
                    }
                } else {
                    nodes[key] = (prefix, last)
                }
            }
        }
    }
}

/// The legacy in-memory source API can also supply a medium-size original.
/// Normalize these to the same streamed journal path as Finder imports. The
/// temporary file belongs to this plan only and is never an import source.
final class ImportStaging: Sendable {
    let originals: [String: DiskFile]

    init(_ files: inout Files, home: URL) throws {
        var completed = [String: DiskFile]()
        do {
            for (path, bytes) in files where bytes.count > DiskFile.threshold && ImportBatch.isOriginal(path) {
                try Task.checkCancellation()
                try Catalog.validateAttachment(bytes, at: path)
                let leaf = "ImportStaging/\(UUID().uuidString.lowercased())"
                let url = try FileTree.target(leaf, root: home, create: true)
                try bytes.write(to: url, options: .withoutOverwriting)
                do {
                    completed[path] = try DiskFile(url, expected: Digest.of(bytes))
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
                files[path] = nil
            }
        } catch {
            Self.remove(completed)
            throw error
        }
        originals = completed
    }

    private static func remove(_ files: [String: DiskFile]) {
        for file in files.values where (try? Stamp.inspect(file.url)) == file.stamp {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    deinit { Self.remove(originals) }
}

extension DiskFile {
    /// Selecting a large file may make it an opaque original, but an
    /// oversized pre-existing module must never be silently re-identified.
    func validateLooseOriginal(path: String) throws {
        if path.lowercased().hasSuffix(".md") {
            enum Probe: Error { case complete }
            do {
                try GitBlobHash.read(
                    url, header: { _ in },
                    consume: { data in
                        guard !data.starts(with: "<!-- module ".utf8), !data.starts(with: "<!-- block ".utf8) else {
                            throw ContentError(path, "文档超过正文解析上限。原件未修改，请核对模块和内容块身份。")
                        }
                        throw Probe.complete
                    })
            } catch Probe.complete {}
        }
        guard try Stamp.inspect(url) == stamp else { throw CloudTransportError.invalidObject }
    }
}
