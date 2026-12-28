import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing
import Vision

@testable import ReviewPlanPresentation

@MainActor
final class PresentationHost {
    let session: Session
    let library: Library
    let model: CloudModel
    let root: URL
    private var windows = [NSWindow]()
    private let evidence: URL

    init() throws {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["REVIEWPLAN_COMPONENT_ROOT"],
            let out = env["REVIEWPLAN_COMPONENT_EVIDENCE"], LibraryLocation.profile.hasPrefix("Tests-"),
            CloudFixture.mode == "connect"
        else { throw SyncIssue.unbound }
        let parent = URL(fileURLWithPath: directory)
        guard parent.lastPathComponent == "Fixtures",
            parent.deletingLastPathComponent().lastPathComponent == "NativeChecks"
        else { throw SyncIssue.unbound }
        root = parent.appendingPathComponent(UUID().uuidString)
        evidence = URL(fileURLWithPath: out)
        let content = root.appendingPathComponent("Content")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        let location = LibraryLocation.newManaged(named: "程序设计 · 练习课")
        let access = Access(
            location: location, root: content, home: root.appendingPathComponent("Private"), scoped: false)
        library = access.library
        session = Session()
        session.access = access
        model = CloudModel(access: access)
        session.cloud = model
    }

    func finish() {
        model.shutdown()
        for window in windows {
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        try? FileManager.default.removeItem(at: root)
    }

    func bind() async throws {
        let service = CloudFixture.service(library)
        let preview = try await service.preview(MemoryRemote.repo, branch: "main", options: .init())
        try await service.connect(preview)
        _ = try await service.synchronize()
        try await refresh()
    }

    func refresh() async throws {
        let value = try await library.scan()
        session.accept(value, register: false)
        await model.refresh()
    }

    func render<V: View>(_ view: V, width: Int, height: Int, dark: Bool = false, title: String) async throws
        -> NSView
    {
        _ = NSApplication.shared
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(
            rootView:
                view
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.accessibilityEnabled, true)
                .environment(\.controlActiveState, .key)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .environment(\.colorScheme, dark ? .dark : .light))
        host.sizingOptions = []
        host.frame = rect
        window.contentView = host
        windows.append(window)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(170))
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        #expect(host.bounds.width == CGFloat(width) && host.bounds.height == CGFloat(height))
        try capture(host, title: title)
        return host
    }

    func capture(_ host: NSView, title: String) throws {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw SyncIssue.changed }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw SyncIssue.changed }
        try png.write(to: evidence.appendingPathComponent(title + ".png"), options: .atomic)
    }

    /// An unpresented SwiftUI host may expose no AX children. Verify
    /// *rendered* labels using the on-device Vision framework. Actual AX
    /// navigation and keyboard commands are exercised by the XCUITest suite.
    func text(_ name: String) async throws -> String {
        let url = evidence.appendingPathComponent(name + ".png")
        return try await Task.detached(priority: .utility) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(url: url)
            try handler.perform([request])
            let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let output = labels.joined(separator: " ")
            print("NATIVE_RENDER \(name) labels=\(labels.count) \(output.prefix(470))")
            return output.components(separatedBy: .whitespacesAndNewlines).joined()
        }.value
    }

    func nativeViews<T: NSView>(_ kind: T.Type, in root: NSView) -> [T] {
        var found = [T]()
        if let node = root as? T { found.append(node) }
        for child in root.subviews { found.append(contentsOf: nativeViews(kind, in: child)) }
        return found
    }
}

extension PresentationHost {
    @discardableResult
    func seed(automatic: Bool = false) async throws -> Lesson {
        let server = CloudFixture.remote
        await server.tweak()
        await server.connectivity(true)
        await server.hidden(false)
        await server.rejectLFS(false)
        await server.setup([VaultManifest.path: try VaultManifest(displayName: "程序设计").encoded()])
        let course = UUID(), unit = UUID(), lesson = UUID()
        _ = try await library.create(.course, title: "程序设计", id: course)
        _ = try await library.create(.unit(course: course), title: "基础语法", id: unit)
        let made = try await library.create(.lesson(unit: unit), title: "数组与排序", id: lesson)
        let doc = try #require(made.catalog.lessons.first?.modules.first)
        _ = try await library.edit(module: doc.id, block: doc.blocks[0].id, expected: "", text: "今天学习排序。")
        let service = CloudFixture.service(library)
        let plan = try await service.preview(
            MemoryRemote.repo, branch: "main",
            options: .init(automatic: automatic, events: false, gitThreshold: 1024))
        try await service.connect(plan)
        _ = try await service.synchronize()
        try await refresh()
        session.select([lesson])
        return try #require(session.lesson)
    }

    func companionWindow() async throws -> Session {
        let other = Session()
        let selected = try #require(session.access)
        let access = Access(location: selected.location, root: library.root, home: library.home, scoped: false)
        other.access = access
        other.cloud = model
        other.accept(try await access.library.scan(), register: false)
        other.select(session.selection)
        return other
    }

    func waitFor(_ condition: @MainActor () -> Bool) async throws {
        let timeout = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < timeout else { throw SyncIssue.busy }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
