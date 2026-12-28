import Foundation

/// The v0 compatibility profile has UUID-bearing headers and the same block
/// syntax. Only normalize staging copies. An opened external tree is read as-is.
public enum ContentMigration {
    public static func normalized(
        _ original: [String: Data], catalog: Catalog, logicalAttachments: Set<String> = []
    ) throws -> ([String: Data], Catalog) {
        guard !catalog.readOnly else { throw ContentError("", "资料版本过新，无法安全导入。请升级后重试。") }
        var result = original
        var changed = false
        let folders = catalog.courses + catalog.units + catalog.lessons.map(\.folder)
        for folder in folders where folder.header.version == 0 {
            try Task.checkCancellation()
            let path = folder.path + "/" + ContentPath.metadata
            guard let data = original[path] else { throw ContentError(path, "升级前的元数据已丢失") }
            result[path] = try MetadataEdit.setting(data, upgrade: true)
            changed = true
        }
        for lesson in catalog.lessons {
            for module in lesson.modules where module.header.version == 0 {
                try Task.checkCancellation()
                result[module.path] = try MetadataEdit.update(module, upgrade: true)
                changed = true
            }
        }
        guard changed else { return (original, catalog) }
        let next = try Catalog(files: result, previous: catalog, logicalAttachments: logicalAttachments)
        guard next.identities == catalog.identities, next.roles == catalog.roles else {
            throw ContentError("", "格式升级改变了身份，已取消升级并保留原件")
        }
        return (result, next)
    }
}
