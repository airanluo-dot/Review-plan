import Foundation
import StudyCore
import StudyStore

struct LibraryLocation: Codable, Equatable {
    enum Kind: String, Codable { case example, own, external }
    let kind: Kind
    let id: String
    let bookmark: Data?

    static let personal = Self(kind: .own, id: "Personal", bookmark: nil)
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
    static var last: Self? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    /// Directory identity for explicit reauthorization. A reused pathname alone
    /// cannot transfer a previous library's private profile to a replacement.
    private static func fingerprint(_ url: URL) -> String? {
        guard let volume = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let file = attrs[.systemFileNumber] as? NSNumber
        else { return nil }
        return Digest.of(Data((volume + "/" + file.stringValue).utf8))
    }

    static func external(_ url: URL) throws -> Self {
        let data = try url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        let known = UserDefaults.standard.dictionary(forKey: key + ".external") as? [String: Data] ?? [:]
        let fingerprint = Self.fingerprint(url)
        let bindings = UserDefaults.standard.dictionary(forKey: key + ".directories") as? [String: String] ?? [:]
        if let fingerprint, let match = bindings[fingerprint], known[match] != nil {
            return LibraryLocation(kind: .external, id: match, bookmark: data)
        }
        var identity = UUID().uuidString
        for (id, bookmark) in known {
            if fingerprint != nil && bindings.values.contains(id) { continue }
            var stale = false
            if let prior = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                relativeTo: nil, bookmarkDataIsStale: &stale),
                prior.standardizedFileURL.path == url.standardizedFileURL.path
            {
                identity = id
                break
            }
        }
        return LibraryLocation(kind: .external, id: identity, bookmark: data)
    }

    func persist(root: URL) throws {
        if let bookmark {
            var known = UserDefaults.standard.dictionary(forKey: Self.key + ".external") as? [String: Data] ?? [:]
            if let signature = Self.fingerprint(root) {
                var bindings =
                    UserDefaults.standard.dictionary(forKey: Self.key + ".directories") as? [String: String] ?? [:]
                bindings[signature] = id
                UserDefaults.standard.set(bindings, forKey: Self.key + ".directories")
            }
            known[id] = bookmark
            UserDefaults.standard.set(known, forKey: Self.key + ".external")
        }
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    func open() throws -> Access {
        let fm = FileManager.default
        // Pre-rename storage key. Changing it would orphan bookmarks,
        // the user's local library and the personal profiles of external roots.
        let base = try fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appendingPathComponent("Review plan").appendingPathComponent(Self.profile).appendingPathComponent(id)
        let home = base.appendingPathComponent("Private")
        if let bookmark {
            var stale = false
            let url = try URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else {
                throw ContentError(url.lastPathComponent, "资料库授权已失效。请重新选择原目录，私人记录保留在本机。")
            }
            let access = Access(location: self, root: url, home: home, scoped: true)
            if stale {
                access.location = Self(
                    kind: kind, id: id,
                    bookmark: try url.bookmarkData(
                        options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            }
            return access
        }
        let root = base.appendingPathComponent("Content")
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return Access(location: self, root: root, home: home, scoped: false)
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
