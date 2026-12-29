import AppKit
import StudyCore
import StudyStore
import SwiftUI

extension Session {
    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "打开资料库"
        panel.message = "选择资料根目录，或新建一个空文件夹。私人进度会单独保存在这台 Mac 上。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { open(try .external(url)) } catch { self.error = error.localizedDescription }
    }

    func chooseFiles(attachment: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = !attachment
        panel.canChooseFiles = true
        panel.prompt = attachment ? "添加到课次" : "检查资料"
        panel.message = attachment ? "原件会复制到此课次的附件目录。" : "选择资料文件或资料包文件夹。未归类的文件会放入待整理。"
        if panel.runModal() == .OK {
            if !attachment, Self.prefersPrivateImport(panel.urls) {
                startClassroomImport(panel.urls)
            } else {
                importFiles(panel.urls, attachment: attachment)
            }
        }
    }

    func importFiles(_ urls: [URL], attachment: Bool = false, revealAtlasCopy: Bool = false) {
        guard !urls.isEmpty else { return }
        perform(attachment ? "添加附件" : "校验资料") {
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { for url in scoped { url.stopAccessingSecurityScopedResource() } }
            if self.library == nil || (self.sample && !attachment) { try await self.switchTo(.personal) }
            guard let library = self.library else { return }
            if attachment, let id = self.lesson?.id {
                let previous = Set(self.lesson?.modules.map(\.id) ?? [])
                let value = try await library.attach(urls, lesson: id)
                self.accept(value)
                if let attached = self.lesson?.modules.first(where: {
                    !previous.contains($0.id) && $0.header.kind == "attachment"
                }) {
                    self.selectModule(attached.id)
                }
            } else {
                let plan = try await library.check(urls: urls)
                self.activeAtlas?.requestedCopy = revealAtlasCopy ? plan.id : nil
                self.panel = .update(plan)
            }
        }
    }

    func confirm(_ plan: UpdatePlan, choices: [String: Resolution]) {
        panel = nil
        guard let library else { return }
        perform("应用更新") {
            guard await self.flush() else { throw ContentError("", "请先保存当前更改") }
            let value = try await library.apply(plan, choices: choices)
            let key = self.activeAtlas?.target(for: plan, after: value)
            self.accept(value, revealAtlasID: key)
            if self.lesson == nil { self.scope = plan.source.hasPrefix("local:") ? .inbox : .all }
            if !plan.initialLessons.isEmpty {
                self.notice = "已导入 \(plan.initialLessons.count) 个课次。"
            } else {
                self.notice = plan.isCurrent ? "资料已是最新版本" : "资料更新完成 · 已保留恢复点"
            }
            if let issue = value.warnings.first {
                self.notice = [self.notice, issue].compactMap { $0 }.joined(separator: " ")
            }
            self.offersHistory = value.point != nil
        }
    }

    func export(full: Bool) {
        guard let library else { return }
        // Select a parent directory so the sandbox authorizes atomic sibling staging.
        let save = NSOpenPanel()
        save.canChooseFiles = false
        save.canChooseDirectories = true
        save.canCreateDirectories = true
        save.prompt = "选取存放位置"
        save.message =
            full
            ? "将在这个文件夹里新建私人备份。包含个人备注、学习记录、画布、私人工作区和录音，请使用受保护的位置。"
            : "将分享 \(catalog?.lessons.count ?? 0) 个课次及其原件，不含散件和个人记录。正文和原件本身可能含私人信息，请先核对。此副本不支持双向同步。"
        let encrypt = NSButton(checkboxWithTitle: "使用口令加密这份备份", target: nil, action: nil)
        if full {
            if let id = access?.location.id {
                let center = BackupCenter.shared
                encrypt.state =
                    center.settings[id]?.encrypted == true || center.unreadable.contains(id) ? .on : .off
            }
            encrypt.sizeToFit()
            save.accessoryView = encrypt
            save.isAccessoryViewDisclosed = true
        }
        guard save.runModal() == .OK, let parent = save.url else { return }
        let protection: BackupProtection
        let encrypted = full && encrypt.state == .on
        if encrypted {
            guard let password = BackupPanel.password(creating: true) else { return }
            protection = .password(password)
        } else {
            protection = .unencrypted
        }
        let suffix = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let folder = full ? "ReviewPlan 私人备份 \(suffix).reviewbackup" : "ReviewPlan 资料包 \(suffix)"
        let destination = parent.appendingPathComponent(folder, isDirectory: !encrypted)
        perform(full ? "备份个人资料" : "导出资料包") {
            let scoped = parent.startAccessingSecurityScopedResource()
            defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
            if full { try BackupFolder.check(parent) }
            guard self.library === library, await self.flush() else { throw ContentError("", "有未保存的编辑，已停止导出") }
            let inventory = try await library.offlineInventory()
            let current = try await library.scan()
            let removed = full ? current.personal.pendingTrashDownloads : []
            let needed = Set(inventory.missing).union(current.onlineAttachments).sorted()
            let all = needed + removed.map { "回收站 · " + $0.originalPath }
            if !all.isEmpty {
                let alert = NSAlert()
                let blocked = !inventory.unavailable.isEmpty
                alert.messageText = blocked ? "原件缺失或内容已变化，已停止导出" : "导出需要先下载 \(all.count) 份原件"
                let paths = all.prefix(6).joined(separator: "\n")
                alert.informativeText =
                    paths + (all.count > 6 ? "\n另有 \(all.count - 6) 份原件。" : "")
                    + (blocked ? "\n请先在“附件与空间”中核对原件。" : "\n下载不完整时会停止导出。")
                alert.addButton(withTitle: blocked ? "好" : "下载并继续")
                if !blocked { alert.addButton(withTitle: "取消") }
                guard alert.runModal() == .alertFirstButtonReturn, !blocked else { return }
                if !needed.isEmpty { try await self.materialize(needed, protectingAll: true) }
                if !removed.isEmpty { try await self.materializeRemoved(Set(removed.map(\.id))) }
                let checked = try await library.offlineInventory()
                guard checked.missing.isEmpty else { throw SyncIssue.waitingForDownload(checked.missing) }
            }
            if full {
                try await library.exportBackup(
                    to: destination, protection: protection, validateBoard: BackupPanel.validateBoard)
            } else {
                try await library.export(to: destination, includePersonal: false)
            }
            self.notice = "已导出到 \(destination.path)"
        }
    }

    func previewRestore() {
        guard !classroom.hasUnfinishedWork else {
            error = "请先完成或取消课堂资料中的编辑与整理，再恢复私人备份。"
            return
        }
        guard let selection = BackupPanel.choose() else { return }
        perform("检查私人备份") {
            if self.library == nil || self.sample { try await self.switchTo(.personal) }
            guard let library = self.library, await self.flush() else { return }
            let plan = try await library.previewRestore(from: selection.url, password: selection.password)
            try await Task.detached {
                for value in plan.boardData { try BackupPanel.validateBoard(value) }
            }.value
            self.panel = .restore(plan)
        }
    }

    func restore(_ plan: RestorePlan) {
        panel = nil
        guard let library else { return }
        perform("恢复资料") {
            let value = try await library.restore(plan)
            self.boardSessions.removeAll()
            self.resetLearningSession()
            self.query = ""
            self.accept(value)
            self.scope = .all
            self.select([])
            if let last = value.personal.last { self.select([last.lesson]) }
            self.notice = "备份已恢复，可在恢复点中撤销。"
            self.offersHistory = true
        }
    }

    func showHistory() {
        guard let library else { return }
        perform("读取恢复点") { self.panel = .history(try await library.history()) }
    }

    func resolve(_ path: String) -> URL? {
        guard let root = library?.root, let lesson,
            lesson.attachments.contains(path) || snapshot?.loose.contains(path) == true
        else { return nil }
        guard snapshot?.onlineAttachments.contains(path) != true else { return nil }
        return root.appendingPathComponent(path)
    }

    func showAttachment(_ path: String) {
        guard let root = library?.root,
            catalog?.lessons.contains(where: { $0.attachments.contains(path) }) == true
                || snapshot?.loose.contains(path) == true
        else {
            error = "附件已移动或不在本课次，请重新扫描。"
            return
        }
        let needsDownload = snapshot?.onlineAttachments.contains(path) == true
        perform(needsDownload ? "下载并核对原件" : "检查附件") {
            if needsDownload { try await self.materialize([path]) }
            let lock = try await self.library?.leaseOriginal(path: path)
            let url = try await Task.detached {
                let link = root.appendingPathComponent(path)
                guard
                    link.resolvingSymlinksInPath().path
                        == root.resolvingSymlinksInPath().appendingPathComponent(path).path,
                    try link.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else {
                    throw ContentError(path, "附件已变更，请重新扫描")
                }
                return link
            }.value
            self.panel = .preview(url, lock)
        }
    }

    func link(_ raw: String, in module: StudyModule) {
        if let path = try? ContentPath.relativeAttachment(raw, module: module.path) {
            showAttachment(path)
        } else if let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        } else {
            error = "无法打开此链接。请检查相对路径。"
        }
    }

    func submitName(_ action: NameAction, text: String, kind: String) {
        panel = nil
        guard let library else { return }
        perform(action.title) {
            switch action {
            case .rename(let ids, _):
                self.accept(try await library.rename(ids, to: text))
            case .create(let item, _):
                let id = UUID()
                var request = item
                if case .module(let lesson, _) = item { request = .module(lesson: lesson, kind: kind) }
                let next = try await library.create(request, title: text, id: id)
                self.accept(next)
                self.query = ""
                switch item {
                case .course: self.setScope(.course(id))
                case .unit(let target): self.setScope(.course(target))
                case .lesson:
                    if let selected = next.catalog.lessons.first(where: { $0.id == id }) {
                        self.scope = selected.isInbox ? .inbox : .course(selected.course.id)
                    }
                    self.select([id])
                case .module: self.selectModule(id)
                case .block: self.showBlock(id); self.scrollRequest = UUID()
                }
            }
        }
    }

    func askTrash(_ ids: Set<UUID>) {
        if !ids.isEmpty { panel = .confirmTrash(ids) }
    }

    func move(_ ids: Set<UUID>, to unit: Folder) {
        guard let library else { return }
        perform("移动课次") {
            let updated = try await library.move(ids, to: unit.id)
            self.accept(updated)
            if let moved = updated.catalog.lessons.first(where: { ids.contains($0.id) }) {
                self.scope = moved.isInbox ? .inbox : .course(moved.course.id)
                self.select(ids)
            }
        }
    }

    func renameSelection() {
        let ids = filtered.filter { selection.contains($0.id) }.map(\.id)
        if !ids.isEmpty { panel = .name(.rename(ids, lesson?.title ?? "课次")) }
    }

    func hideColumns() {
        guard lesson != nil || isFocused else { return }
        isFocused.toggle()
        if !isFocused { columns = .all }
        scrollRequest = UUID()
    }
}
