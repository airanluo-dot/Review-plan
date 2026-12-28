import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

@Suite(.serialized)
@MainActor
struct NativeSyncTests {
    @Test func renderLocalAndConnectedOverview() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await CloudFixture.install("connect")
        try await host.refresh()
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .status),
            width: 920, height: 615, title: "local")
        let local = try await host.text("local")
        #expect(local.contains("仅在本机") && local.contains("连接仓库"))
        try await host.bind()
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .status),
            width: 920, height: 615, dark: true, title: "connected")
        let connected = try await host.text("connected")
        #expect(connected.contains("已同步") && connected.contains("立即同步"))
        #expect(connected.contains("没有待传修改"))
        #expect(host.model.label == "已同步")
    }
}

extension NativeSyncTests {
    @Test func twoNativeWindowsKeepMarkedTextAndSeparateUndoDuringAnotherSave() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let companion = try await host.companionWindow()
        let second = try #require(companion.library)
        let doc = lesson.modules[0], block = doc.blocks[0]
        let firstDraft = Draft(
            title: doc.title, target: block.id, module: doc.id, text: block.text,
            library: host.library, session: host.session)
        let secondDraft = Draft(
            title: doc.title, target: block.id, module: doc.id, text: block.text,
            library: second, session: companion)
        host.session.panel = .edit(firstDraft)
        companion.panel = .edit(secondDraft)
        let first = try await host.render(
            WorkspacePanel(session: host.session, panel: .edit(firstDraft)),
            width: 650, height: 470, title: "editor-first")
        let other = try await host.render(
            WorkspacePanel(session: companion, panel: .edit(secondDraft)),
            width: 650, height: 470, dark: true, title: "editor-second")
        let left = try #require(
            host.nativeViews(NSTextView.self, in: first).first {
                $0.accessibilityIdentifier() == "native-editor"
            })
        let right = try #require(
            host.nativeViews(NSTextView.self, in: other).first {
                $0.accessibilityIdentifier() == "native-editor"
            })
        #expect(left.accessibilityLabel() == "课程 Markdown")
        #expect(right.accessibilityLabel() == "课程 Markdown")
        #expect(left.window !== right.window && left.undoManager !== right.undoManager)
        #expect(left.window?.firstResponder === left)
        #expect(right.window?.firstResponder === right)
        let end = NSRange(location: (block.text as NSString).length, length: 0)
        left.insertText(" 第一个窗口", replacementRange: end)
        left.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(40))
        #expect(firstDraft.dirty && !secondDraft.dirty)
        #expect(left.undoManager?.canUndo == true)
        left.undoManager?.undo()
        #expect(left.string == block.text)
        #expect(firstDraft.text == block.text && !firstDraft.dirty)
        #expect(left.undoManager?.canRedo == true)
        #expect(right.undoManager?.canUndo == false)
        left.undoManager?.redo()
        #expect(firstDraft.text == block.text + " 第一个窗口")
        right.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: end)
        #expect(right.hasMarkedText() && secondDraft.isComposing)
        #expect(secondDraft.text == block.text && !secondDraft.dirty)
        let selected = right.selectedRange()
        await firstDraft.flush()
        #expect(!firstDraft.dirty && firstDraft.problem == nil)
        let after = try await second.scan()
        secondDraft.observe(after)
        companion.accept(after, register: false)
        try await Task.sleep(for: .milliseconds(90))
        #expect(right.hasMarkedText() && right.string.hasSuffix("zhong"))
        #expect(right.selectedRange() == selected && right.window?.firstResponder === right)
        #expect(secondDraft.encounteredOtherEdit && secondDraft.isComposing)
        #expect(await secondDraft.compare() == nil)
        try host.capture(other, title: "editor-preserved")
        right.insertText("中文", replacementRange: right.markedRange())
        right.unmarkText()
        try await host.waitFor { !secondDraft.isComposing }
        #expect(secondDraft.text == block.text + "中文")
        await secondDraft.flush()
        let current = try await host.library.scan()
        #expect(current.catalog.lessons.first?.blocks.first?.text == firstDraft.text)
        let comparison = try #require(await secondDraft.compare())
        #expect(comparison.prior == block.text)
        #expect(comparison.incoming == firstDraft.text)
        #expect(comparison.draft == secondDraft.text)
        _ = try await host.render(
            DraftComparisonSheet(comparison: comparison, choose: { _ in }),
            width: 735, height: 390, title: "draft-comparison")
        await secondDraft.choose(comparison, mine: true)
        #expect(!secondDraft.encounteredOtherEdit && !secondDraft.dirty)
        #expect(try await host.library.scan().catalog.lessons.first?.blocks.first?.text == block.text + "中文")
        #expect(try await host.library.cloudSummary().pending.count == 2)
        _ = try await CloudFixture.service(host.library).synchronize()
        print("NATIVE_TWO_WINDOWS textKit=true marked-preserved=true separate-undo=true revisions=2")
    }

    @Test func suspendedModelRechecksChangedHeadOnWakeAndDoesNotRearmAfterShutdown() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let item = try await host.seed(automatic: true)
        let key = "content/" + item.modules[0].path
        let model = host.model
        let server = CloudFixture.remote
        model.suspendForSleep()
        let before = await server.authorizations
        try await server.editBlock(key, from: "今天学习排序。", to: "睡眠期间由另一端改动。")
        let next = await server.current
        model.signal(.event)
        model.synchronize()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await server.authorizations == before)
        #expect(model.binding?.confirmedCommit != next)
        model.wake()
        try await host.waitFor { !model.busy && model.binding?.confirmedCommit == next }
        #expect(try await host.library.scan().catalog.lessons.first?.blocks.first?.text == "睡眠期间由另一端改动。")
        model.shutdown()
        let final = await server.authorizations
        model.signal(.foreground)
        model.synchronize()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await server.authorizations == final)
        print("NATIVE_LIFECYCLE suspended-network=0 resume-verified=true shutdown-network=0 physicalSleep=false")
    }
}

extension NativeSyncTests {
    @Test func undoAndRedoPersistThroughSeparateAutosavesAndFreshOpen() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let doc = lesson.modules[0], block = doc.blocks[0]
        let draft = Draft(
            title: doc.title, target: block.id, module: doc.id, text: block.text,
            library: host.library, session: host.session)
        let root = try await host.render(
            WorkspacePanel(session: host.session, panel: .edit(draft)),
            width: 660, height: 460, title: "editor-autosave")
        let field = try #require(
            host.nativeViews(NSTextView.self, in: root).first {
                $0.accessibilityIdentifier() == "native-editor"
            })
        let command = try #require(field.undoManager)
        let end = NSRange(location: (block.text as NSString).length, length: 0)
        let suffix = "\n整理后的补充笔记。"
        field.insertText(suffix, replacementRange: end)
        field.breakUndoCoalescing()
        let updated = block.text + suffix
        for index in 1...3 {
            if index == 2 { command.undo() }
            if index == 3 { command.redo() }
            let expected = index == 2 ? block.text : updated
            #expect(field.string == expected && draft.text == expected)
            try await host.waitFor { !draft.saving && !draft.dirty }
            let independent = Library(root: host.library.root, home: host.library.home)
            let reopened = try await independent.scan(rebuild: true)
            #expect(reopened.catalog.lessons.first?.blocks.first?.text == expected)
            #expect(try await independent.cloudSummary().pending.count == index)
            #expect(draft.expected == expected)
        }
        _ = try await CloudFixture.service(host.library).synchronize()
        let stored = await CloudFixture.remote.visible()["content/" + doc.path]
        #expect(stored == (try Data(contentsOf: host.library.root.appendingPathComponent(doc.path))))
        print("NATIVE_AUTOSAVE edit=durable undo=durable redo=durable reopened=3")
    }
}

extension NativeSyncTests {
    @Test func visiblePendingOfflineConflictAndRecoveryStatesAtMinimumWidth() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let item = try await host.seed()
        let doc = item.modules[0], block = doc.blocks[0]
        let server = CloudFixture.remote
        let value = try await host.library.edit(
            module: doc.id, block: block.id, expected: block.text, text: "本机的笔记和解题步骤。")
        host.session.accept(value)
        await host.model.refresh()
        #expect(host.model.phase == .pending)
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .status),
            width: 820, height: 555, title: "pending")
        let pending = try await host.text("pending")
        #expect(pending.contains("已在本机保存") && pending.contains("等待上传"))
        await server.connectivity(false)
        host.model.synchronize()
        try await host.waitFor { !host.model.busy && host.model.problem != nil }
        #expect(host.model.phase == .offline)
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .status),
            width: 820, height: 555, dark: true, title: "offline")
        let offline = try await host.text("offline")
        #expect(offline.contains("网络已断开") && !offline.contains("已同步"))
        #expect(host.model.summary?.pending.count == 1)
        await server.connectivity(true)
        try await server.editBlock("content/" + doc.path, from: block.text, to: "另一台电脑的排序例题。")
        host.model.signal(.online)
        host.model.synchronize()
        try await host.waitFor { !host.model.busy && host.model.phase == .conflict }
        let conflict = try #require(host.model.summary?.conflicts.first)
        let view = try await host.render(
            CloudWorkspace(session: host.session, page: .conflicts),
            width: 820, height: 555, title: "conflicted")
        let displayed = try await host.text("conflicted")
        let alternatives = host.nativeViews(NSSegmentedControl.self, in: view).flatMap { control in
            (0..<control.segmentCount).compactMap { control.label(forSegment: $0) }
        }
        print("NATIVE_SEGMENTS \(alternatives)")
        #expect(displayed.contains("待处理") && displayed.contains("保留两份"))
        #expect(displayed.contains("本机版本") && displayed.contains("云端版本"))
        #expect(alternatives.contains(where: { $0.contains("保留副本") }))
        let compare = try await host.library.compareConflict(conflict)
        #expect(compare.local.contains("本机的笔记") && compare.remote.contains("另一台电脑"))
        try await host.library.chooseConflict(conflict, choice: .both)
        host.model.synchronize()
        try await host.waitFor { !host.model.busy && host.model.phase == .synced }
        #expect(try await host.library.scan().catalog.lessons.count == 2)
        #expect(try await host.library.retainedConflicts().contains(conflict))
        print("NATIVE_TRANSITIONS pending=1 offline=1 conflict=1 retained=1 result=2")
    }

    @Test func localLFSFailureShowsOriginalAndProvidesStorageAction() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let source = host.root.appendingPathComponent("课堂转录文本.txt")
        let raw = Data(String(repeating: "网络中断时在本机继续编辑。\n", count: 900).utf8)
        try raw.write(to: source)
        let changes = try await host.library.attach([source], lesson: lesson.id)
        host.session.accept(changes)
        await host.model.refresh()
        let pending = try #require(host.model.summary?.assets.first)
        #expect(pending.isLocal && pending.isLFS)
        await CloudFixture.remote.rejectLFS(true)
        host.model.synchronize()
        try await host.waitFor { !host.model.busy && host.model.problem != nil }
        await host.model.refresh()
        #expect(host.model.phase == .blocked)
        #expect(host.model.remedy == .assets)
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .status),
            width: 915, height: 610, title: "quota-status")
        _ = try await host.render(
            CloudWorkspace(session: host.session, page: .assets),
            width: 960, height: 775, dark: true, title: "quota-assets")
        let labels = try await host.text("quota-assets")
        #expect(labels.contains("额度") && labels.contains("原件待上传"))
        #expect(!labels.contains("已同步"))
        #expect(try Data(contentsOf: host.library.root.appendingPathComponent(pending.path)) == raw)
        #expect(try Data(contentsOf: source) == raw)
        await CloudFixture.remote.rejectLFS(false)
        host.model.synchronize()
        try await host.waitFor { !host.model.busy && host.model.phase == .synced }
        #expect(host.model.summary?.assets.first?.id == pending.id)
        #expect(host.model.summary?.failedCount == 0)
        #expect(try Data(contentsOf: source) == raw)
    }
}
