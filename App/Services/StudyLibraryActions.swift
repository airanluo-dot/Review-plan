import Foundation
import StudyCore
import StudyStore
import SwiftUI

extension Session {
    func updateLessons(_ ids: Set<UUID>, _ action: LessonProgressAction) {
        guard let library else { return }
        perform("保存所选课次的学习记录") {
            guard await self.flush(), let source = self.snapshot else { throw SyncIssue.changed }
            let next = try await library.updateLessons(ids, from: source, action: action, expected: self.personal)
            self.accept(next)
            if self.scope == .favorites {
                self.selection.formIntersection(self.filtered.map(\.id))
            }
        }
    }

    func keepSelectedOffline(_ lessonIDs: Set<UUID>) {
        let paths = onlinePaths(in: lessonIDs)
        guard !paths.isEmpty else { return }
        perform("下载 \(paths.count) 份原件") {
            try await self.materialize(paths, protectingLessons: lessonIDs)
            guard self.onlinePaths(in: lessonIDs).isEmpty else { throw SyncIssue.stalePreview }
            self.notice = "所选课次的原件已下载。需要长期离线时，请在「附件与空间」选择保持离线。"
        }
    }

    func importClassroomOriginal(_ path: String) {
        guard let library, let source = snapshot, !classroom.hasUnfinishedWork else {
            error = "请先完成或取消课堂资料中正在进行的操作。"
            return
        }
        perform("核对课堂原件") {
            if source.onlineAttachments.contains(path) { try await self.materialize([path]) }
            guard let current = self.snapshot, current.assetRevisions[path] == source.assetRevisions[path] else {
                throw SyncIssue.stalePreview
            }
            let file = try await library.classroomOriginal(path, from: current)
            let lesson = current.catalog.lessons.first { $0.attachments.contains(path) }
            self.showStudy(.classroom)
            self.classroom.importOriginal(file, lesson: lesson, session: self)
        }
    }
}

struct BatchLearningMenu: View {
    let session: Session
    let ids: Set<UUID>

    var body: some View {
        Menu("学习记录") {
            Button("收藏所选课次") { session.updateLessons(ids, .favorite(true)) }
            Button("取消收藏所选课次") { session.updateLessons(ids, .favorite(false)) }
            Menu("标记所选课次的全部内容") {
                ForEach(Mastery.allCases, id: \.self) { value in
                    Button(value.rawValue) { session.updateLessons(ids, .mastery(value)) }
                }
            }
            if session.cloud != nil {
                Divider()
                Button("下载所选课次的原件") { session.keepSelectedOffline(ids) }
                    .disabled(session.onlinePaths(in: ids).isEmpty)
            }
        }
    }
}
