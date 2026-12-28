#if os(macOS) && REVIEWPLAN_RELOCATION_PROBE
import Foundation
import StudyCore
import StudyStore

/// Compiled together with App/Services/LibraryLocation.swift only for the
/// isolated Mac registry check in Docs/Sync/Locations.md. No app credentials.
@main struct NativeRelocationProbe {
    private static func verify(_ condition: Bool) throws {
        if !condition { throw ContentError("", "Unexpected location registration") }
    }

    static func main() async throws {
        let identifier = UUID()
        setenv("REVIEW_PLAN_TEST_PROFILE", identifier.uuidString, 1)
        let profile = "Tests-\(identifier)"
        guard LibraryLocation.profile == profile else { throw SyncIssue.protected }
        let fm = FileManager.default
        let support = try fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("Review plan").appendingPathComponent(profile)
        guard !fm.fileExists(atPath: directory.path) else { throw SyncIssue.protected }
        let key = "ReviewPlan." + profile
        let prefs = UserDefaults.standard
        let external = fm.temporaryDirectory.appendingPathComponent("ReviewPlan-External-\(identifier)")
        try fm.createDirectory(at: external, withIntermediateDirectories: false)
        defer {
            for name in prefs.dictionaryRepresentation().keys where name == key || name.hasPrefix(key + ".") {
                prefs.removeObject(forKey: name)
            }
            try? fm.removeItem(at: directory)
            try? fm.removeItem(at: external)
        }

        let old = try JSONDecoder().decode(
            LibraryLocation.self, from: Data(#"{"kind":"own","id":"Personal"}"#.utf8))
        try verify(old.privateDirectory.path == directory.appendingPathComponent("Personal/Private").path)
        let legacy = try old.open()
        _ = try await legacy.library.scan()
        try legacy.location.persist(root: legacy.library.root)
        try verify(LibraryLocation.saved.count == 1)
        let a = LibraryLocation.newManaged(named: "物理")
        let b = LibraryLocation.newManaged(named: "物理")
        try verify(a.id != b.id && a.privateDirectory != b.privateDirectory)
        let first = try a.open(), second = try b.open()
        for active in [first, second] {
            _ = try await active.library.scan()
            try active.location.persist(root: active.library.root)
        }
        try verify(LibraryLocation.saved.count == 3 && LibraryLocation.last?.id == b.id)
        try verify(try LibraryLocation.saved.first { $0.id == a.id }?.open().library.root == first.library.root)
        let internalPlan = try first.location.planMove(to: nil)
        let moved = try await first.location.relocate(
            first.library, plan: internalPlan, pending: nil, progress: { _, _ in })
        let fromOldMenu = try a.open()
        try verify(fromOldMenu.location.id == moved.id && fromOldMenu.library.root != first.library.root)
        try verify(fromOldMenu.library.home == first.library.home)
        try verify(
            try LibraryLocation.saved.first { $0.id == a.id }?.open().library.root == fromOldMenu.library.root)
        do { _ = try await first.library.scan(); throw SyncIssue.changed } catch SyncIssue.incompleteMigration {}
        _ = try await fromOldMenu.library.scan()
        try moved.persist(root: fromOldMenu.library.root)
        try verify(LibraryLocation.saved.count == 3 && LibraryLocation.last?.id == a.id)
        print("passed: legacy home, separate IDs, registry, stale menu, atomic move, original preserved")

        let testFolder = external.appendingPathComponent("课程")
        try fm.createDirectory(at: testFolder, withIntermediateDirectories: false)
        let selected = try LibraryLocation.external(testFolder)
        let access = try selected.open()
        _ = try await access.library.scan()
        try access.location.persist(root: access.library.root)
        try verify(try LibraryLocation.external(testFolder).id == selected.id)
        try verify(try LibraryLocation.last?.open().location.id == selected.id)
        let renamed = external.appendingPathComponent("改名后")
        try fm.moveItem(at: testFolder, to: renamed)
        let renewed = try selected.reauthorized(renamed)
        let reopened = try renewed.open()
        try verify(reopened.library.home == access.library.home)
        try reopened.location.persist(root: reopened.library.root)
        try fm.createDirectory(at: testFolder, withIntermediateDirectories: false)
        do { _ = try selected.reauthorized(testFolder); throw SyncIssue.changed } catch is ContentError {}
        try verify(try LibraryLocation.external(testFolder).id != selected.id)
        do { _ = try await access.library.scan(); throw SyncIssue.changed } catch SyncIssue.incompleteMigration {}
        _ = try await reopened.library.scan()
        try verify(
            try LibraryLocation.saved.first { $0.id == selected.id }?.open().library.root == reopened.library.root)
        print("passed: native security-scoped bookmark, renew by directory identity, replacement rejection")
        let inside = renamed.appendingPathComponent("单元")
        try fm.createDirectory(at: inside, withIntermediateDirectories: false)
        for path in [renamed, inside, reopened.library.home, second.library.root] {
            do {
                try LibraryLocation.checkDownloadFolder(path)
                throw SyncIssue.protected
            } catch DownloadJobError.protectedFolder {}
        }
        let independent = external.appendingPathComponent("改名后的下载")
        try fm.createDirectory(at: independent, withIntermediateDirectories: false)
        try LibraryLocation.checkDownloadFolder(independent)
        print(
            "passed: download destination rejects registered roots, nested folders and private data, permits sibling"
        )

        let outside = external.appendingPathComponent("目标")
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let destination = try second.location.planMove(to: outside)
        let movedExternal = try await second.location.relocate(
            second.library, plan: destination, pending: nil,
            progress: { _, _ in })
        let opened = try movedExternal.open()
        try verify(opened.scoped && opened.library.home == second.library.home)
        _ = try await opened.library.scan()
        try opened.location.persist(root: opened.library.root)
        try verify(try LibraryLocation.external(opened.library.root).id == second.location.id)
        let back = try opened.location.planMove(to: nil)
        let returned = try await opened.location.relocate(
            opened.library, plan: back, pending: nil, progress: { _, _ in })
        let local = try returned.open()
        try verify(!local.scoped && local.library.home == second.library.home)
        _ = try await local.library.scan()
        try local.location.persist(root: local.library.root)
        try verify(LibraryLocation.saved.count == 4)
        print("passed: managed -> external -> managed, one registered identity, native bookmark readback")
    }
}
#endif
