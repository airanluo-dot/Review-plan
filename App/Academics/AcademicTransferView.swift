import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import UniformTypeIdentifiers

struct AcademicTransferMenu: View {
    let context: AcademicContext

    var body: some View {
        Menu {
            Section("导入并预览") {
                ForEach(AcademicTransfer.allCases, id: \.self) { option in
                    Button("导入" + option.label + "…") { prepare(option) }
                }
            }
            Section("导出私人副本") {
                ForEach(AcademicTransfer.allCases, id: \.self) { option in
                    Button("导出" + option.label + "…") { export(option) }
                }
                if let school = context.school, let term = context.term {
                    Button("本学期成绩单 CSV…") {
                        let record = context.record
                        context.exportPrivate("本学期成绩单", extension: "csv") {
                            AcademicTranscript(record: record, school: school, termID: term.id)
                                .csv(school: school, term: term)
                        }
                    }
                }
                Button("日历文件 ICS…") {
                    let record = context.record
                    context.exportPrivate("学习日历", extension: "ics") {
                        try AcademicCalendar(record: record).iCalendar(at: .now)
                    }
                }
            }
        } label: {
            Label("学业导入与导出", systemImage: "square.and.arrow.up.on.square").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().help("导入课程表、成绩单或完整学业 JSON，也可导出私人副本")
        .accessibilityIdentifier("academics.transfer")
    }

    private func prepare(_ option: AcademicTransfer) {
        let panel = NSOpenPanel()
        panel.prompt = "检查数据"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = option == .archive ? [.json] : [.commaSeparatedText]
        let fallback = context.course
        if option == .archive {
            panel.message = "选择 ReviewPlan 的学业 JSON。将核对全部关联，未经确认不会添加。"
        } else {
            let hint = fallback.map { "空白 courseID 会归入「\($0.title)」。" } ?? "请提供本库中的 courseID。"
            panel.message = "选择 UTF-8 CSV。可先导出同类表格获取列名。\(hint)空白 id 会创建新记录。"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let existing = context.record
        context.session.perform("核对导入数据") {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            let worker = Task.detached(priority: .userInitiated) {
                let limit = option == .archive ? ContentPath.maxFile : 16 * 1024 * 1024
                let bytes = try FileTree.readFile(url, limit: limit)
                return try option.preview(bytes, into: existing, fallbackCourseID: fallback?.id)
            }
            let preview = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            context.present(.incoming(preview))
        }
    }

    private func export(_ option: AcademicTransfer) {
        let record = context.record
        context.exportPrivate(option.label, extension: option.fileExtension) { try option.export(record) }
    }
}

extension AcademicContext {
    func exportPrivate(_ title: String, extension ext: String, produce: @escaping @Sendable () throws -> Data) {
        guard let library = session.library else { return }
        let panel = NSOpenPanel()
        panel.prompt = "保存私人副本"
        panel.message = "将在所选文件夹新建「\(title)」明文副本。请使用受保护的本机目录，避开云盘与资料库。"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let name = "ReviewPlan \(title) \(stamp).\(ext)"
        session.perform("导出私人副本") {
            let granted = folder.startAccessingSecurityScopedResource()
            defer { if granted { folder.stopAccessingSecurityScopedResource() } }
            try BackupFolder.check(folder)
            let destination = try PrivateStudyExport(folder: folder, excluding: [library.root, library.home])
            let worker = Task.detached(priority: .userInitiated) {
                try destination.write(produce(), name: name)
            }
            let file = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}

struct AcademicImportView: View {
    let context: AcademicContext
    let result: AcademicImport

    var body: some View {
        AcademicForm(context: context, title: "核对学业数据",
            confirm: result.added == 0 ? "完成" : "确认导入", save: apply) {
            Section("合并预览") {
                LabeledContent("新增", value: "\(result.added) 项")
                LabeledContent("完全相同，跳过", value: "\(result.unchanged) 项")
                if result.newConflicts > 0 {
                    Label("新增 \(result.newConflicts) 项时间冲突，导入后请在日历核对。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if result.generated > 0 {
                    Label("有 \(result.generated) 项缺少 id。重复导入会产生独立记录，请核对是否已导入过。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("只会添加新记录，保留所有已有成绩。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !result.sample.isEmpty {
                Section("前 \(result.sample.count) 项") {
                    ForEach(result.sample.indices, id: \.self) { index in
                        Text(result.sample[index]).lineLimit(2)
                    }
                }
            }
        }
    }

    private func apply() throws {
        try context.commit("导入学业数据", change: { try result.apply(to: &$0) })
    }
}
