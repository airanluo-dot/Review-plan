import Foundation
import StudyCore
import StudyStore

struct LibraryLocation: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case example, own, external }
    let kind: Kind
    let id: String
    let bookmark: Data?
    private let name: String?
    private let directoryID: String?
    private let managedFolder: String?

    private init(
        kind: Kind, id: String, bookmark: Data?, name: String? = nil,
        directoryID: String? = nil, managedFolder: String? = nil
    ) {
        self.kind = kind
        self.id = id
        self.bookmark = bookmark
        self.name = name
        self.directoryID = directoryID
        self.managedFolder = managedFolder
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        kind = try fields.decode(Kind.self, forKey: .kind)
        id = try fields.decode(String.self, forKey: .id)
        bookmark = try fields.decodeIfPresent(Data.self, forKey: .bookmark)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        directoryID = try fields.decodeIfPresent(String.self, forKey: .directoryID)
        managedFolder = try fields.decodeIfPresent(String.self, forKey: .managedFolder)
        guard
            (kind == .example && id == "Example")
                || (kind != .example && (id == "Personal" || UUID(uuidString: id) != nil)),
            (kind == .external) == (bookmark != nil), bookmark?.isEmpty != true
        else { throw SyncIssue.incompleteMigration }
        if let managedFolder {
            guard kind == .own, managedFolder.hasPrefix("Content-"),
                UUID(uuidString: String(managedFolder.dropFirst(8))) != nil
            else { throw SyncIssue.incompleteMigration }
        }
    }

    private static let primary = Self(kind: .own, id: "Personal", bookmark: nil)
    static var personal: Self { (try? (registered(primary.id) ?? primary).current()) ?? primary }
    static let example = Self(kind: .example, id: "Example", bookmark: nil)
    static var profile: String {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["REVIEW_PLAN_TEST_PROFILE"],
            let uuid = UUID(uuidString: raw)
        {
            return "Tests-\(uuid)"
        }
        #endif
        return "Libraries"
    }

    private static var key: String { "ReviewPlan." + profile }
    private static var registry: String { key + ".library." }

    // Keep the old "Review plan" container name and every previous private ID.
    private static var libraries: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Review plan").appendingPathComponent(profile)
    }
    private var base: URL { Self.libraries.appendingPathComponent(id, isDirectory: true) }
    var privateDirectory: URL { base.appendingPathComponent("Private", isDirectory: true) }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        if id == "Personal" { return "我的资料库" }
        if kind == .example { return "示例资料库" }
        if kind == .external { return "外部资料库 · \(id.prefix(6))" }
        return "本机资料库 · \(id.prefix(6))"
    }

    func sameLocation(as other: Self) -> Bool {
        id == other.id && kind == other.kind && directoryID == other.directoryID
    }

    static func newManaged() -> Self { newManaged(named: "") }

    static func newManaged(named title: String) -> Self {
        let value = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        return Self(kind: .own, id: UUID().uuidString, bookmark: nil, name: value.isEmpty ? nil : value)
    }

    private static func registered(_ id: String) -> Self? {
        guard let data = UserDefaults.standard.data(forKey: registry + id),
            let item = try? JSONDecoder().decode(Self.self, from: data), item.id == id
        else { return nil }
        return item
    }

    static var last: Self? {
        guard let data = UserDefaults.standard.data(forKey: key),
            let item = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        let saved = registered(item.id) ?? item
        return (try? saved.current()) ?? saved
    }

    /// Register one record per library so two windows saving different roots
    /// never overwrite an array of their peers. Also recover legacy bookmarks.
    static var saved: [Self] {
        let defaults = UserDefaults.standard
        var byID = [primary.id: personal]
        let old = defaults.dictionary(forKey: key + ".external") as? [String: Data] ?? [:]
        let signatures = defaults.dictionary(forKey: key + ".directories") as? [String: String] ?? [:]
        for (id, bookmark) in old where UUID(uuidString: id) != nil && !bookmark.isEmpty {
            byID[id] = Self(
                kind: .external, id: id, bookmark: bookmark,
                directoryID: signatures.first { $0.value == id }?.key)
        }
        if let latest = last, latest.kind != .example { byID[latest.id] = latest }
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(registry) {
            guard let item = registered(String(name.dropFirst(registry.count))), item.kind != .example else {
                continue
            }
            byID[item.id] = item
        }
        return byID.values.map { (try? $0.current()) ?? $0 }.sorted {
            if $0.id == "Personal" || $1.id == "Personal" { return $0.id == "Personal" && $0.id != $1.id }
            if $0.displayName == $1.displayName { return $0.id < $1.id }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    /// The relocation receipt wins over a stale menu, stale UserDefaults or
    /// a process that stopped immediately after switching authority.
    private func current() throws -> Self {
        guard let data = try CloudRelocation.committed(in: privateDirectory) else { return self }
        let moved = try JSONDecoder().decode(Self.self, from: data)
        guard moved.id == id, moved.directoryID != nil, moved.kind != .example else {
            throw SyncIssue.incompleteMigration
        }
        // A more recent, explicitly renewed bookmark for this exact directory.
        if directoryID == moved.directoryID && kind == moved.kind { return self }
        return moved
    }

    private static func resolve(_ bookmark: Data, stale: inout Bool) throws -> URL {
        try URL(
            resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private static func scope(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func disjoint(_ a: URL, _ b: URL) throws {
        let x = ContentPath.key(a.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        let y = ContentPath.key(b.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
        guard !x.hasPrefix(y), !y.hasPrefix(x) else {
            throw ContentError("", "资料库不能与已有资料库或私人记录目录互相包含。")
        }
    }

    private static func checkExternal(_ url: URL, excluding id: String? = nil) throws {
        try disjoint(url, libraries)
        for location in saved where location.id != id {
            if let other = try? location.resolvedURL() { try disjoint(url, other) }
        }
    }

    /// Inspect only registered bookmarks, with UI and mounting disabled.
    /// A closed external library is still a managed destination.
    static func checkDownloadFolder(_ folder: URL) throws {
        let locations = saved
        let roots = locations.compactMap { try? $0.resolvedURL() }
        try DownloadLocationPolicy.check(folder, outside: roots + [libraries])
        let registered = Set(locations.compactMap(\.directoryID))
        guard !registered.isEmpty else { return }
        var ancestor = folder.standardizedFileURL.resolvingSymlinksInPath()
        while ancestor.path != "/" && !ancestor.path.isEmpty {
            if let identity = try? CloudRelocation.directoryID(ancestor), registered.contains(identity) {
                throw DownloadJobError.protectedFolder
            }
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            ancestor = parent
        }
    }

    static func external(_ url: URL) throws -> Self {
        let signature = try CloudRelocation.directoryID(url)
        for item in saved {
            if item.directoryID == signature {
                if item.kind == .own { return item }
                return try item.reauthorized(url)
            }
            // Only installations predating directory fingerprints use the
            // bookmark's resolved directory as proof, never a pathname alone.
            if item.directoryID == nil, let prior = try? item.resolvedURL(),
                (try? CloudRelocation.directoryID(prior)) == signature
            {
                if item.kind == .own { return item }
                return try item.reauthorized(url)
            }
        }
        try checkExternal(url)
        return Self(
            kind: .external, id: UUID().uuidString, bookmark: try scope(url),
            name: url.lastPathComponent, directoryID: signature)
    }

    func reauthorized(_ url: URL) throws -> Self {
        let previous = try current()
        let actual = try CloudRelocation.directoryID(url)
        let expected =
            previous.directoryID ?? (try? previous.resolvedURL()).flatMap { try? CloudRelocation.directoryID($0) }
        guard previous.kind == .external, actual == expected else {
            throw ContentError("", "所选目录与原资料库身份不符。请重新选择原目录，或将新目录作为独立资料库打开。")
        }
        try Self.checkExternal(url, excluding: id)
        return Self(
            kind: .external, id: id, bookmark: try Self.scope(url), name: previous.name ?? url.lastPathComponent,
            directoryID: actual)
    }

    func persist(root: URL) throws {
        let signature = try CloudRelocation.directoryID(root)
        let active = try current()
        guard active.directoryID == nil || active.directoryID == signature else {
            throw SyncIssue.incompleteMigration
        }
        let item = Self(
            kind: kind, id: id, bookmark: bookmark,
            name: name ?? (kind == .external ? root.lastPathComponent : nil),
            directoryID: signature, managedFolder: managedFolder)
        let data = try JSONEncoder().encode(item)
        let defaults = UserDefaults.standard
        if kind != .example {
            try CloudRelocation.register(data, root: root, home: privateDirectory, expected: signature)
            defaults.set(data, forKey: Self.registry + id)
        }
        // Keep existing installations able to recover their authorized paths.
        var known = defaults.dictionary(forKey: Self.key + ".external") as? [String: Data] ?? [:]
        var bindings = defaults.dictionary(forKey: Self.key + ".directories") as? [String: String] ?? [:]
        bindings = bindings.filter { $0.value != id }
        known[id] = bookmark
        if bookmark != nil { bindings[signature] = id }
        defaults.set(known, forKey: Self.key + ".external")
        defaults.set(bindings, forKey: Self.key + ".directories")
        defaults.set(data, forKey: Self.key)
    }

    private func resolvedURL() throws -> URL {
        if let bookmark {
            var stale = false
            return try Self.resolve(bookmark, stale: &stale)
        }
        return base.appendingPathComponent(managedFolder ?? "Content", isDirectory: true)
    }

    func open() throws -> Access {
        let chosen = try current()
        if let bookmark = chosen.bookmark {
            var stale = false
            let url: URL
            do { url = try Self.resolve(bookmark, stale: &stale) } catch {
                throw Self.lostAccess(chosen.displayName)
            }
            guard url.startAccessingSecurityScopedResource() else { throw Self.lostAccess(chosen.displayName) }
            do {
                let signature = try CloudRelocation.directoryID(url)
                guard chosen.directoryID == nil || chosen.directoryID == signature else {
                    throw Self.lostAccess(chosen.displayName)
                }
                let refreshed = Self(
                    kind: .external, id: id, bookmark: stale ? try Self.scope(url) : bookmark,
                    name: chosen.name ?? url.lastPathComponent, directoryID: signature)
                return Access(location: refreshed, root: url, home: privateDirectory, scoped: true)
            } catch {
                url.stopAccessingSecurityScopedResource()
                throw Self.lostAccess(chosen.displayName)
            }
        }
        let root = try chosen.resolvedURL()
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            guard chosen.directoryID == nil, !fm.fileExists(atPath: privateDirectory.path) else {
                throw ContentError(chosen.displayName, "未找到原资料目录，已保留私人记录和待传修改。请先恢复原位置。")
            }
            try fm.createDirectory(
                at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let signature = try CloudRelocation.directoryID(root)
        guard chosen.directoryID == nil || signature == chosen.directoryID else {
            throw SyncIssue.incompleteMigration
        }
        let verified = Self(
            kind: chosen.kind, id: id, bookmark: nil, name: chosen.name,
            directoryID: signature, managedFolder: chosen.managedFolder)
        return Access(location: verified, root: root, home: privateDirectory, scoped: false)
    }

    private static func lostAccess(_ title: String) -> ContentError {
        ContentError(title, "资料库授权已失效或磁盘未连接。请连接磁盘并重新选择原目录。本机记录和待同步修改已保留。")
    }

    struct Move: Codable, Sendable {
        let id: String
        let folder: String
        let parentBookmark: Data?
    }

    func planMove(to parent: URL?) throws -> Move {
        let folder = parent == nil ? "Content-\(UUID())" : "ReviewPlan \(UUID().uuidString.prefix(8))"
        if let parent {
            let target = parent.appendingPathComponent(folder, isDirectory: true)
            try Self.checkExternal(target)
            return Move(id: id, folder: folder, parentBookmark: try Self.scope(parent))
        }
        return Move(id: id, folder: folder, parentBookmark: nil)
    }

    func parent(for plan: Move) throws -> URL {
        guard plan.id == id, !plan.folder.contains("/") else { throw SyncIssue.incompleteMigration }
        try ContentPath.validate(plan.folder)
        if let bookmark = plan.parentBookmark {
            var stale = false
            return try Self.resolve(bookmark, stale: &stale)
        }
        guard plan.folder.hasPrefix("Content-"), UUID(uuidString: String(plan.folder.dropFirst(8))) != nil else {
            throw SyncIssue.incompleteMigration
        }
        return base
    }

    func relocate(
        _ library: Library, plan: Move, pending: PendingLibraryMove?,
        progress: @Sendable (Int, Int) -> Void
    ) async throws -> LibraryLocation {
        guard library.home.standardizedFileURL.path == privateDirectory.standardizedFileURL.path,
            kind != .example, pending == nil || pending?.folder == plan.folder
        else { throw SyncIssue.incompleteMigration }
        let parent = try parent(for: plan)
        let scoped = plan.parentBookmark != nil
        if scoped, !parent.startAccessingSecurityScopedResource() { throw Self.lostAccess(displayName) }
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        let destination = parent.appendingPathComponent(plan.folder, isDirectory: true)
        if scoped { try Self.checkExternal(destination, excluding: id) }
        let request = try pending?.request ?? JSONEncoder().encode(plan)
        let data = try await library.relocate(
            to: destination, request: request, resuming: pending?.id,
            descriptor: { target in
                let signature = try CloudRelocation.directoryID(target)
                let ticket = scoped ? try Self.scope(target) : nil
                if let ticket {
                    // Verify the renewed scope *before* making it authoritative.
                    var stale = false
                    let checked = try Self.resolve(ticket, stale: &stale)
                    guard checked.startAccessingSecurityScopedResource() else { throw Self.lostAccess(displayName) }
                    defer { checked.stopAccessingSecurityScopedResource() }
                    guard try CloudRelocation.directoryID(checked) == signature else {
                        throw SyncIssue.incompleteMigration
                    }
                }
                let next = Self(
                    kind: scoped ? .external : .own, id: id, bookmark: ticket,
                    name: displayName, directoryID: signature, managedFolder: scoped ? nil : plan.folder)
                return try JSONEncoder().encode(next)
            }, progress: progress)
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

final class Access {
    var location: LibraryLocation
    let library: Library
    let scoped: Bool
    init(location: LibraryLocation, root: URL, home: URL, scoped: Bool) {
        self.location = location
        self.library = Library(root: root, home: home)
        self.scoped = scoped
    }
    deinit { if scoped { library.root.stopAccessingSecurityScopedResource() } }
}

/// Directory presenters invalidate snapshots only. Reading and committing stay in StudyStore.
final class LibraryObserver: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    let changed: @Sendable () -> Void

    init(root: URL, changed: @escaping @Sendable () -> Void) {
        presentedItemURL = root
        self.changed = changed
        presentedItemOperationQueue = OperationQueue()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        super.init()
    }

    func presentedItemDidChange() { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        changed()
    }
}

extension Notification.Name {
    static let libraryDidCommit = Notification.Name("ReviewPlan.libraryDidCommit")
}
