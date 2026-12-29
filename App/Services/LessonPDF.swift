import AppKit
import PDFKit
import StudyCore
import StudyMath
import StudyStore
import UniformTypeIdentifiers

extension Session {
    func exportLessonPDF() {
        guard let lesson, let library, ready, activeAtlas == nil else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = lesson.title.replacingOccurrences(of: "/", with: "-") + ".pdf"
        save.title = "导出课次 PDF"
        save.message = """
            “\(lesson.title)” · \(lesson.modules.count) 个模块，\(lesson.attachments.count) 个附件仅列文件名。
            不包含个人记录和画布。正文与文件名可能含私人信息，请检查后分享。
            可在 iPhone 和 iPad 阅读，此副本不会双向同步。
            """
        guard save.runModal() == .OK, let destination = save.url else { return }
        perform("导出课次 PDF") {
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            let path = ContentPath.key(destination.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
            for folder in [library.root, library.home] {
                let root = ContentPath.key(folder.standardizedFileURL.resolvingSymlinksInPath().path) + "/"
                guard !path.hasPrefix(root) else { throw ContentError("", "请在资料库以外保存 PDF。") }
            }
            let data = try Self.readingCopy(of: lesson)
            guard let document = PDFDocument(data: data), document.pageCount > 0 else {
                throw ContentError("", "PDF 未通过校验，未写入文件。")
            }
            try Task.checkCancellation()
            try data.write(to: destination, options: .atomic)
            self.notice = "已导出 \(document.pageCount) 页只读 PDF。"
        }
    }

    // A sharing projection receives no personal state, binding or credentials.
    static func readingCopy(of lesson: Lesson) throws -> Data {
        let sections = lesson.modules.map { module in
            ReadingPDF.Section(
                title: module.title,
                blocks: module.header.isReadOnly
                    ? [module.source] : module.blocks.map(\.text))
        }
        let names = lesson.attachments.map { ($0 as NSString).lastPathComponent }
        return try ReadingPDF.render(title: lesson.title, sections: sections, originals: names)
    }
}
