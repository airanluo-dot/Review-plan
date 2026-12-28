import Foundation
import StudyCore

/// The first window may construct its URL before the private directory
/// exists. Foundation's URL equality can then differ by a trailing slash or
/// directory hint. Compare the two real directories after the journal lock,
/// ignoring directory timestamps (creating a child changes them).
struct LibraryScope: Sendable, Equatable {
    private struct Directory: Sendable, Equatable {
        let device: UInt64
        let inode: UInt64

        init(_ url: URL) throws {
            let metadata = try Stamp.inspect(url, allowingDirectory: true)
            guard metadata.isDirectory else { throw ContentError(url.lastPathComponent, "需要资料库目录") }
            device = metadata.device
            inode = metadata.inode
        }
    }
    private let content: Directory
    private let records: Directory
    init(root: URL, home: URL) throws {
        content = try Directory(root)
        records = try Directory(home)
    }
}

/// A resolved instant and its provenance. Display equality ignores the hidden
/// file stamp, but committing a change must compare that stamp as well.
public struct FileTime: Sendable, Equatable {
    public enum Source: String, Sendable { case personal, document, lesson, file }

    public let date: Date
    public let source: Source
    public var canOverride: Bool { token?.identity != nil }
    var fileMoment: FileMoment? { token?.stamp.moment }

    fileprivate struct Token: Equatable, Sendable {
        let scope: LibraryScope
        let path: String
        let identity: String?
        let role: UUID?
        let stamp: Stamp
        let lessonTime: String?
        var remoteVersion: VaultBlob?
    }
    fileprivate let token: Token?

    /// For synthetic previews. Only values issued by the library can authorize an edit.
    public init(date: Date, source: Source) {
        self.date = date
        self.source = source
        token = nil
    }

    fileprivate init(date: Date, source: Source, token: Token) {
        self.date = date
        self.source = source
        self.token = token
    }

    static func authored(
        _ stamp: Stamp, path: String, scope: LibraryScope, module: StudyModule,
        lesson: Lesson
    ) -> FileTime {
        let token = Token(
            scope: scope, path: path, identity: "module:\(module.id)", role: module.id, stamp: stamp,
            lessonTime: lesson.folder.header.eventTime)
        return FileTime(date: stamp.moment.date, source: .file, token: token)
    }

    func replacingStamp(_ stamp: Stamp) -> FileTime? {
        guard let old = token else { return nil }
        let current = Token(
            scope: old.scope, path: old.path, identity: old.identity, role: old.role,
            stamp: stamp, lessonTime: old.lessonTime, remoteVersion: old.remoteVersion)
        return FileTime(date: source == .file ? stamp.moment.date : date, source: source, token: current)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.date == rhs.date && lhs.source == rhs.source
    }
}

extension Library {
    func resolveTimes(
        catalog: Catalog, tree: Tree, loose: [String], personal: Personal, scope: LibraryScope
    ) throws -> [String: FileTime] {
        var result = [String: FileTime]()
        let paths = Dictionary(uniqueKeysWithValues: catalog.filesByIdentity.map { ($0.value, $0.key) })

        func insert(_ path: String, lesson: Lesson?, inherited: Date?, module: StudyModule? = nil) throws {
            let stamp: Stamp
            if let actual = tree.stamps[path] {
                stamp = actual
            } else if let item = tree.virtual[path] {
                // Versioned metadata supplies the original time. Never use the
                // moment the manifest happened to arrive on this computer.
                let declared = paths[path].flatMap { personal.eventTimes?[$0] } ?? inherited
                guard let instant = item.moment ?? declared.map(FileMoment.init(date:)) else { return }
                stamp = Stamp(
                    size: Int(item.size), modifiedSeconds: instant.seconds, modifiedNanos: instant.nanos,
                    changeSeconds: 0, changeNanos: 0, device: 0, inode: 0, isDirectory: false)
            } else {
                throw ContentError(path, "无法确认文件时间，请重新扫描")
            }
            let identity = paths[path]
            let token = FileTime.Token(
                scope: scope, path: path, identity: identity,
                role: module?.id ?? lesson?.id, stamp: stamp, lessonTime: lesson?.folder.header.eventTime,
                remoteVersion: tree.virtual[path]?.blob)
            let declaredDate = module.flatMap { catalog.declaredTimes[$0.id] }
            if let identity, let user = personal.eventTimes?[identity] {
                result[path] = FileTime(date: user, source: .personal, token: token)
            } else if let declaredDate {
                result[path] = FileTime(date: declaredDate, source: .document, token: token)
            } else if let inherited {
                result[path] = FileTime(date: inherited, source: .lesson, token: token)
            } else if !tree.unknownOriginalTimes.contains(path) {
                result[path] = FileTime(date: stamp.moment.date, source: .file, token: token)
            }
        }
        for lesson in catalog.lessons {
            try Task.checkCancellation()
            let inherited = catalog.declaredTimes[lesson.id]
            for module in lesson.modules {
                try insert(module.path, lesson: lesson, inherited: inherited, module: module)
            }
            for path in lesson.attachments { try insert(path, lesson: lesson, inherited: inherited) }
        }
        for path in loose { try insert(path, lesson: nil, inherited: nil) }
        return result
    }

    /// A personal date never changes a document, its raw header, attachment bytes or its modification time.
    /// The same CAS check protects both assigning a time and reverting to automatic time.
    public func setEventTime(path: String, expected: FileTime, to date: Date?) throws -> Snapshot {
        if let date, !EventClock.valid(date) { throw ContentError(path, "日期超出支持范围") }
        return try mutate(date == nil ? "恢复资料时间" : "指定个人时间", privateOnly: true) { current, copy in
            guard let live = current.fileTimes[path], live == expected,
                let token = live.token, let prior = expected.token
            else {
                throw ContentError(path, "所选资料或日期已变化。已保留当前设置，请刷新后重试。")
            }
            guard token.scope == prior.scope else {
                throw ContentError(path, "资料库或个人记录目录已更换。已保留当前设置，请重新打开资料。")
            }
            guard token == prior, token.path.utf8.elementsEqual(path.utf8),
                token.path.utf8.elementsEqual(prior.path.utf8)
            else {
                throw ContentError(path, "所选资料或日期已变化。请重新核对文件版本与路径。")
            }
            guard let identity = token.identity, let role = token.role else {
                throw ContentError(path, "请先将散件导入资料库，再指定个人时间")
            }
            guard copy.personal.eventTimes?[identity] != date else { return }
            try copy.personal.observe(role, as: current.catalog.roles[role])
            if copy.personal.eventTimes == nil { copy.personal.eventTimes = [:] }
            copy.personal.eventTimes?[identity] = date
            if copy.personal.eventTimes?.isEmpty == true { copy.personal.eventTimes = nil }
        }
    }
}
