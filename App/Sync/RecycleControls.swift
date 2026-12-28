import StudyCore
import StudyStore
import SwiftUI

struct RecycleConfirmation: View {
    @Bindable var session: Session
    let ids: Set<UUID>

    private var affected: Set<UUID> {
        Set(
            (session.catalog?.lessons ?? []).filter {
                ids.contains($0.id) || ids.contains($0.unit.id) || ids.contains($0.course.id)
            }.map(\.id))
    }
    private var subject: String {
        guard ids.count == 1, let id = ids.first, let catalog = session.catalog else { return "\(ids.count) 个课次" }
        if let course = catalog.courses.first(where: { $0.id == id }) { return "课程「\(course.title)」" }
        if let unit = catalog.units.first(where: { $0.id == id }) { return "单元「\(unit.title)」" }
        if let document = catalog.lessons.lazy.flatMap(\.modules).first(where: { $0.id == id }) {
            return "模块「\(document.title)」"
        }
        return "所选课次"
    }
    private var isDocument: Bool {
        ids.count == 1 && ids.first.flatMap { session.catalog?.roles[$0] } == "module"
    }

    var body: some View {
        let lessons = affected
        let needed = session.onlinePaths(in: lessons)
        VStack(alignment: .leading, spacing: 15) {
            Text("将\(subject)移入回收站？").font(.title2.bold()).lineLimit(3)
            if isDocument {
                Text("只移除这个模块和其中的内容块。附件仍在原课次中，私人记录会保留。")
            } else {
                Text("涉及 \(lessons.count) 个课次。所选内容和附件会移到本机回收站，私人记录和画布会保留。")
            }
            if !needed.isEmpty {
                Text("将先下载 \(needed.count) 份原件，确保回收站可以完整恢复。").foregroundStyle(.secondary)
            }
            if session.cloud?.binding != nil {
                Text("下次同步会将移除记录发送到已连接的仓库。恢复会生成一条新修改。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("移入回收站", role: .destructive) {
                    session.panel = nil
                    session.change("移入回收站") { library in
                        if !needed.isEmpty { try await session.materialize(needed, protectingLessons: lessons) }
                        return try await library.trash(ids)
                    }
                }
            }
        }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 430)
    }
}

struct RecycleRow: View {
    @Bindable var session: Session
    let item: TrashEntry

    private var icon: String {
        switch item.kind {
        case .course: "books.vertical"
        case .unit: "folder"
        case .lesson: "book"
        case .module: "doc.text"
        case .attachment: "paperclip"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(item.title, systemImage: icon).font(.headline).lineLimit(2)
            HStack {
                Text(item.kind.title)
                Text(item.date, style: .date)
            }.font(.callout).foregroundStyle(.secondary)
            Text(item.originalPath).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .truncationMode(.middle).help(item.originalPath)
            if item.needsOriginal {
                Label("恢复时需要取回历史原件", systemImage: "icloud.and.arrow.down")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button(item.needsOriginal ? "下载并恢复" : "恢复") { restore() }
                if item.kind == .lesson || item.kind == .unit {
                    Menu("恢复到") {
                        let parents = item.kind == .lesson ? session.catalog?.units : session.catalog?.courses
                        ForEach(parents ?? []) { destination in
                            Button(destination.path) { restore(to: destination.id) }
                        }
                    }
                } else if item.hasReferences {
                    Button("仅恢复附件") { restore(references: false) }
                        .help("保留之后编辑的正文，不还原文档里的旧链接。")
                }
            }.disabled(!session.writable)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func restore(to target: UUID? = nil, references: Bool = true) {
        session.change("恢复" + item.kind.title) { library in
            if item.needsOriginal { try await session.materializeRemoved([item.id]) }
            return try await library.recoverTrash(item.id, to: target, restoreReferences: references)
        }
    }
}

extension Session {
    func materializeRemoved(_ ids: Set<UUID>) async throws {
        guard !ids.isEmpty else { return }
        guard let cloud, let library else { throw SyncIssue.unbound }
        let owner = cloud.downloadOwner
        let service = try cloud.coordinator()
        let snapshot = try await cloud.withDependentTransfer(owner: owner) {
            try await service.materializeTrash(ids)
            return try await library.scan()
        }
        guard self.cloud === cloud, self.library === library, owner == cloud.downloadOwner else {
            throw CancellationError()
        }
        guard !snapshot.personal.pendingTrashDownloads.contains(where: { ids.contains($0.id) }) else {
            throw SyncIssue.changed
        }
        accept(snapshot, register: false)
        await cloud.refresh()
    }
}
