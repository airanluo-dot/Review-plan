import AppKit
import CoreML
import Foundation
import QuartzCore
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
    private var capturedLabels = [String: String]()
    private var capturedHosts = [String: NSView]()
    private var transparentCaptures = Set<String>()
    private static var didPrepareHostedWindow = false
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
        capturedHosts.removeAll()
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
        let env = ProcessInfo.processInfo.environment
        let hosted = env["GITHUB_ACTIONS"] == "true" && env["RUNNER_ENVIRONMENT"] == "github-hosted"
        if hosted {
            // Initialize a first presentation cycle before measuring a
            // synthetic view. The real target remains independently drawn
            // and checked; this warm-up is not a substitute for its pixels.
            if !Self.didPrepareHostedWindow {
                Self.didPrepareHostedWindow = true
                let warmup = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                    styleMask: [.titled], backing: .buffered, defer: false)
                warmup.isReleasedWhenClosed = false
                defer { warmup.orderOut(nil); warmup.close() }
                warmup.contentView = NSHostingView(rootView: Text("ReviewPlan native test"))
                warmup.orderFrontRegardless()
                warmup.display()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(400))
            }
        }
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
        // Isolated CI needs a presentation cycle for SwiftUI tasks that load
        // attachments, bookmarks and conflict previews. Keep local runs hidden.
        if hosted { window.orderFrontRegardless() }
        defer { if hosted { window.orderOut(nil) } }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(hosted ? 850 : 170))
        host.layoutSubtreeIfNeeded()
        if hosted {
            window.displayIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        if !hosted { #expect(!window.isVisible) }
        #expect(host.bounds.width == CGFloat(width) && host.bounds.height == CGFloat(height))
        try capture(host, title: title)
        return host
    }

    func capture(_ host: NSView, title: String) throws {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw SyncIssue.changed }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let pixels = rep.bitmapData,
            UnsafeBufferPointer(start: pixels, count: rep.bytesPerRow * rep.pixelsHigh).allSatisfy({ $0 == 0 })
        {
            transparentCaptures.insert(title)
            print("NATIVE_RENDER \(title) emptyBacking=true")
        } else {
            transparentCaptures.remove(title)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else { throw SyncIssue.changed }
        try png.write(to: evidence.appendingPathComponent(title + ".png"), options: .atomic)
        // Record only live, on-screen bounds within this synthetic host. No
        // accessibility permission for any other process is needed.
        var seen = Set<ObjectIdentifier>()
        var labels = [String]()
        let frame = host.window?.convertToScreen(host.convert(host.bounds, to: nil)) ?? .zero
        func visit(_ node: Any) {
            guard let view = node as? NSAccessibilityProtocol,
                seen.insert(ObjectIdentifier(view)).inserted
            else { return }
            if view.accessibilityFrame().intersects(frame) {
                if let name = view.accessibilityLabel() { labels.append(name) }
                if let title = view.accessibilityTitle() { labels.append(title) }
                if let value = view.accessibilityValue() as? String { labels.append(value) }
            }
            for child in view.accessibilityChildren() ?? [] { visit(child) }
        }
        visit(host)
        capturedLabels[title] = labels.joined(separator: " ")
        capturedHosts[title] = host
    }

    /// Prefer the rendered pixels. Hosted Apple Silicon VMs may advertise an
    /// unavailable Vision accelerator. Select supported CPUs explicitly and,
    /// if recognition cannot run, use actual offline pixels on hosted CI
    /// or accessible text from this host on a local Mac.
    func text(_ name: String) async throws -> String {
        do {
            return try await readText(name)
        } catch {
            try Task.checkCancellation()
            // A cold hosted window can produce an empty first backing
            // capture. Re-present and recapture the actual native view
            // once. A second blank image still fails the assertion.
            guard HostedPixelReader.available, transparentCaptures.contains(name),
                let host = capturedHosts[name],
                let window = host.window else { throw error }
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            window.display()
            try await Task.sleep(for: .milliseconds(1200))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            try capture(host, title: name)
            print("NATIVE_RENDER \(name) recaptured=true")
            return try await readText(name)
        }
    }

    func hasTransparentCapture(_ name: String) -> Bool { transparentCaptures.contains(name) }

    private func readText(_ name: String) async throws -> String {
        let url = evidence.appendingPathComponent(name + ".png")
        let output: String
        do {
            output = try await Task.detached(priority: .utility) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = false
                for (stage, devices) in try request.supportedComputeStageDevices {
                    for case .cpu(let cpu) in devices {
                        request.setComputeDevice(.cpu(cpu), for: stage)
                        break
                    }
                }
                let handler = VNImageRequestHandler(url: url)
                try handler.perform([request])
                let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                guard !labels.isEmpty else { throw SyncIssue.changed }
                return labels.joined(separator: " ")
            }.value
            print("NATIVE_RENDER \(name) vision=cpu")
        } catch {
            try Task.checkCancellation()
            if HostedPixelReader.available {
                output = try await Task.detached(priority: .utility) {
                    try HostedPixelReader.read(url)
                }.value
                print("NATIVE_RENDER \(name) vision=unavailable offlinePixels=true")
            } else {
                guard let accessible = capturedLabels[name], !accessible.isEmpty else { throw error }
                output = accessible
                print("NATIVE_RENDER \(name) vision=unavailable accessibility=local")
            }
        }
        return output.components(separatedBy: .whitespacesAndNewlines).joined()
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

/// A test-only reader of actual synthetic PNG pixels. The helper is never
/// linked into the application and cannot operate on an arbitrary file.
enum HostedPixelReader {
    static var available: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["REVIEWPLAN_PANEL_PYTHON"] != nil && env["REVIEWPLAN_SOURCE_ROOT"] != nil
            && env["GITHUB_ACTIONS"] == "true" && env["RUNNER_ENVIRONMENT"] == "github-hosted"
    }

    static func read(_ url: URL) throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard available, let reader = environment["REVIEWPLAN_PANEL_PYTHON"],
            let source = environment["REVIEWPLAN_SOURCE_ROOT"] else { throw SyncIssue.unbound }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: reader)
        let script = URL(fileURLWithPath: source).appendingPathComponent(
            "script/native_checks/read_panel.py")
        process.arguments = ["-I", "-B", script.path, url.path]
        let allowed = ["HOME", "PATH", "TMPDIR", "GITHUB_ACTIONS", "RUNNER_ENVIRONMENT",
                       "REVIEW_PLAN_TEST_PROFILE", "REVIEWPLAN_COMPONENT_EVIDENCE"]
        process.environment = environment.filter { allowed.contains($0.key) }
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let result = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !result.isEmpty else { throw SyncIssue.changed }
        return String(decoding: result, as: UTF8.self)
    }
}
