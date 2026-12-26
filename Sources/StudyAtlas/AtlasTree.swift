import Foundation
import StudyCore

/// A selection refers to the same entity in both projections, never a drawing position.
public struct AtlasNode: Identifiable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case library, course, unit, lesson, directory, module, attachment, loose
        public var isFile: Bool {
            switch self {
            case .module, .attachment, .loose: return true
            default: return false
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let path: String
    public let parent: String?
    public let lessonID: UUID?
    public let moduleID: UUID?
    public internal(set) var children = [String]()
    public internal(set) var fileCount = 0
    public internal(set) var palette = 0
    internal var ordinal = 0
    public var isFile: Bool { kind.isFile }
    public var filename: String { (path as NSString).lastPathComponent }
    public var fileExtension: String { (path as NSString).pathExtension.lowercased() }
}

public struct AtlasTree: Sendable {
    public static let root = "library"
    public static func moduleKey(_ id: UUID) -> String { "module:\(id)" }
    public let nodes: [String: AtlasNode]
    public let order: [String]
    public let files: [String]
    public let byPath: [String: String]
    private let lessonNodes: [UUID: String]
    private let moduleNodes: [UUID: String]

    public init(catalog: Catalog, loose: [String] = []) throws {
        var build = Builder()
        try build.insert(.library, id: Self.root, title: "资料库", path: "", parent: nil)
        for course in catalog.courses {
            try build.insert(
                .course, id: "course:\(course.id)", title: course.title, path: course.path, parent: Self.root)
        }
        for unit in catalog.units {
            let parent = try build.parent(of: unit.path)
            try build.insert(.unit, id: "unit:\(unit.id)", title: unit.title, path: unit.path, parent: parent)
        }
        for lesson in catalog.lessons {
            try Task.checkCancellation()
            let lessonKey = "lesson:\(lesson.id)"
            try build.insert(
                .lesson, id: lessonKey, title: lesson.title, path: lesson.path,
                parent: "unit:\(lesson.unit.id)", lesson: lesson.id)
            build.lessons[lesson.id] = lessonKey
            for module in lesson.modules {
                let key = Self.moduleKey(module.id)
                try build.insert(
                    .module, id: key, title: module.title, path: module.path, parent: lessonKey,
                    lesson: lesson.id, module: module.id)
                build.modules[module.id] = key
            }
            for path in lesson.attachments {
                try build.linkFile(path, within: lesson)
            }
        }
        for path in loose.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            try Task.checkCancellation()
            try ContentPath.validate(path)
            guard !path.components(separatedBy: "/").contains(where: ContentPath.ignored) else { continue }
            try build.linkFile(path, within: nil)
        }
        var sequence = [String]()
        var leaves = [String]()
        // Reserving distinct adjacent hues helps differentiate similar course names.
        for (index, child) in (build.nodes[Self.root]?.children ?? []).sorted().enumerated() {
            build.nodes[child]?.palette = index % 6
        }
        var pending = [Self.root]
        while let key = pending.popLast(), let node = build.nodes[key] {
            build.nodes[key]?.ordinal = sequence.count
            sequence.append(key)
            if node.isFile { leaves.append(key) }
            for child in node.children.reversed() {
                if key != Self.root { build.nodes[child]?.palette = node.palette }
                pending.append(child)
            }
        }
        for key in sequence.reversed() {
            if let node = build.nodes[key], let parent = node.parent {
                build.nodes[parent]?.fileCount += node.fileCount
            }
        }
        self.nodes = build.nodes
        self.order = sequence
        self.files = leaves
        self.byPath = build.paths
        self.lessonNodes = build.lessons
        self.moduleNodes = build.modules
    }

    public func id(lesson: UUID?, module: UUID?) -> String? {
        if let module, let id = moduleNodes[module] { return id }
        return lesson.flatMap { lessonNodes[$0] }
    }

    public func chain(to id: String) -> [String] {
        var path = [String]()
        var next = nodes[id]
        while let node = next {
            path.append(node.id)
            next = node.parent.flatMap { nodes[$0] }
        }
        return path.reversed()
    }

    public func subtree(_ root: String) -> [String] {
        if root == Self.root { return order }
        var pending = [root]
        var result = [String]()
        while let key = pending.popLast(), let node = nodes[key] {
            result.append(key)
            pending.append(contentsOf: node.children.reversed())
        }
        return result
    }

    public func matches(
        _ query: String, in scope: String = Self.root, filesOnly: Bool = false,
        contentHits: Set<UUID> = []
    ) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var exact = [String]()
        var result = [String]()
        for id in subtree(scope) {
            if Task.isCancelled { return [] }
            guard let node = nodes[id], !filesOnly || node.isFile else { continue }
            if node.title.localizedCaseInsensitiveCompare(term) == .orderedSame
                || node.filename.localizedCaseInsensitiveCompare(term) == .orderedSame
            {
                exact.append(id)
            } else if node.title.localizedStandardContains(term) || node.filename.localizedStandardContains(term)
                || node.moduleID.map(contentHits.contains) == true
                || (filesOnly && node.path.localizedStandardContains(term))
            {
                result.append(id)
            }
        }
        return exact + result
    }
}

private struct Builder {
    var paths = [String: String]()
    var nodes = [String: AtlasNode]()
    var lessons = [UUID: String]()
    var modules = [UUID: String]()

    func parent(of path: String) throws -> String {
        let parent = (path as NSString).deletingLastPathComponent
        guard let id = paths[parent] else { throw ContentError(path, "文件夹已变动，请重新扫描。") }
        return id
    }

    mutating func insert(
        _ kind: AtlasNode.Kind, id: String, title: String, path: String, parent: String?,
        lesson: UUID? = nil, module: UUID? = nil
    ) throws {
        guard nodes[id] == nil && paths[path] == nil else { throw ContentError(path, "视图中出现重复的资料身份。") }
        if let parent {
            guard nodes[parent]?.isFile == false else { throw ContentError(path, "父目录无效。") }
            nodes[parent]?.children.append(id)
        }
        nodes[id] = AtlasNode(
            id: id, kind: kind, title: title, path: path, parent: parent,
            lessonID: lesson, moduleID: module, fileCount: kind.isFile ? 1 : 0)
        paths[path] = id
    }

    mutating func linkFile(_ path: String, within lesson: Lesson?) throws {
        let base = lesson.map { $0.path + "/" } ?? ""
        guard path.hasPrefix(base) else { throw ContentError(path, "文件不属于当前分支。") }
        let relative = String(path.dropFirst(base.count))
        let parts = relative.components(separatedBy: "/")
        var parent = lesson.map { "lesson:\($0.id)" } ?? AtlasTree.root
        var prefix = ""
        let namespace = lesson.map { "asset:\($0.id)/" } ?? "loose:"
        for component in parts.dropLast() {
            prefix += prefix.isEmpty ? component : "/" + component
            let location = base + prefix
            if let existing = paths[location] {
                parent = existing
            } else {
                let id = "dir:" + namespace + prefix
                try insert(.directory, id: id, title: component, path: location, parent: parent, lesson: lesson?.id)
                parent = id
            }
        }
        try insert(
            lesson == nil ? .loose : .attachment, id: namespace + relative,
            title: (path as NSString).lastPathComponent, path: path, parent: parent, lesson: lesson?.id)
    }
}
