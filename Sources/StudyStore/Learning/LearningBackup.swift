import Foundation
import StudyCore

struct LearningBackup: Sendable {
    let archive: LearningArchive
    let originals: [String: DiskFile]

    init(_ current: Snapshot, journal: Journal) throws {
        guard current.learningIssue == nil else { throw LearningArchive.invalid }
        var media = [String: DiskFile]()
        for entry in current.learning.media {
            try Task.checkCancellation()
            guard let file = try journal.diskFile(entry.path) else { throw LearningArchive.invalid }
            try entry.verify(file)
            media[entry.path] = file
        }
        self.archive = current.learningArchive
        self.originals = media
    }

    func append(to inventory: inout BackupInventory) throws {
        try inventory.files.merge(archive.files) { _, _ in throw LearningArchive.invalid }
        try inventory.streams.merge(originals) { _, _ in throw LearningArchive.invalid }
    }

    init?(reading inventory: inout BackupInventory) throws {
        let files = inventory.files.filter { $0.key.hasPrefix(LearningArchive.directory) }
        let media = inventory.streams.filter { $0.key.hasPrefix(LearningArchive.directory) }
        guard !files.isEmpty || !media.isEmpty else { return nil }
        let incoming = try LearningArchive.decode(files)
        guard incoming.records.media.count == media.count else { throw LearningArchive.invalid }
        for item in incoming.records.media {
            guard let file = media[item.path] else { throw LearningArchive.invalid }
            try item.verify(file)
        }
        for key in files.keys { inventory.files[key] = nil }
        for key in media.keys { inventory.streams[key] = nil }
        archive = incoming
        originals = media
    }

    func restore(replacing current: Snapshot, journal: Journal, into copy: inout WorkingCopy) throws {
        let previous = try Self(current, journal: journal)
        try copy.extraBefore.merge(previous.archive.files) { _, _ in throw LearningArchive.invalid }
        try copy.extraAfter.merge(archive.files) { _, _ in throw LearningArchive.invalid }
        for path in Set(previous.originals.keys).union(originals.keys) {
            let old = previous.originals[path]
            let new = originals[path]
            if let old, old.sha256 == new?.sha256, old.stamp.moment == copy.times[path] {
                copy.times[path] = nil
            } else {
                copy.streamPatches[path] = StreamPatch(before: old, after: new)
            }
        }
    }
}

extension RestorePlan {
    public var includesLearning: Bool { incomingLearning != nil }
    public var keepsCurrentLearning: Bool { !includesLearning && !priorLearningFiles.isEmpty }
    public var learningDetail: String? {
        guard let records = incomingLearning?.archive.records else { return nil }
        return [
            "\(records.academics.courses.count) 门课程", "\(records.english.words.count) 个词条",
            "\(records.math.problems.count) 道数学题", "\(records.classroom.documents.count) 份课堂资料",
            "\(records.cards.count) 张私人卡片", "\(records.media.count) 份私人原件",
        ].joined(separator: "、")
    }
}
