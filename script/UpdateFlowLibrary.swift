// Compiled only into the disposable UpdateProbe sandbox with MemoryRemote.
// The second launch reads the persisted binding directly, without a transport.
import Foundation
import StudyCore
import StudyStore

struct UpdateFlowLibrary: Codable, Equatable {
    private let libraryID: String
    private let lesson: UUID
    private let module: UUID
    private let block: UUID
    private let binding: CloudBinding
    private let mutations: [UUID]
    private let learningRevision: UUID
    private let card: UUID
    private let media: UUID
    private static let key = "ReviewPlan.UpdateProbe.Expected"
    private static let note = "Synthetic private note"
    private static let edited = "Synthetic pending edit"

    private static func fixtureRoot() throws -> URL {
        let prefix = "io.github.airanluo-dot.ReviewPlan.UpdateProbe"
        guard let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix(prefix),
            identifier.dropFirst(prefix.count).count == 32,
            identifier.dropFirst(prefix.count).allSatisfy({ $0.isHexDigit }),
            URL.applicationSupportDirectory.pathComponents.contains(identifier)
        else { throw SyncIssue.protected }
        return URL.applicationSupportDirectory.appendingPathComponent(identifier, isDirectory: true)
    }

    static func prepare() async throws {
        let root = try fixtureRoot()
        guard LibraryLocation.last == nil, !FileManager.default.fileExists(atPath: root.path) else {
            throw SyncIssue.protected
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = try LibraryLocation.external(root)
        let access = try location.open()
        defer { withExtendedLifetime(access) {} }
        try location.persist(root: root)
        let library = access.library
        let hub = MemoryRemote()
        await hub.setup([VaultManifest.path: try VaultManifest(displayName: "升级演练").encoded()])
        let course = UUID(), unit = UUID(), lesson = UUID()
        _ = try await library.create(.course, title: "测试课程", id: course)
        _ = try await library.create(.unit(course: course), title: "测试单元", id: unit)
        let initial = try await library.create(.lesson(unit: unit), title: "测试课次", id: lesson)
        guard let doc = initial.catalog.lessons.first?.modules.first, let block = doc.blocks.first else {
            throw SyncIssue.changed
        }
        let service = CloudCoordinator(
            library: library, transport: hub, userID: MemoryRemote.repo.userID,
            credentialContext: "isolated-update-probe")
        let options = SyncOptions(automatic: false, events: false, personal: .none, keepOffline: true)
        let preview = try await service.preview(MemoryRemote.repo, branch: "main", options: options)
        try await service.connect(preview)
        _ = try await service.synchronize()
        var progress = ProgressEntry()
        progress.note = note
        _ = try await library.record(block.id, expected: .init(), value: progress)
        let before = try await library.edit(module: doc.id, block: block.id, expected: block.text, text: edited)
        var records = before.learning
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Synthetic attachment".utf8).write(to: source, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: source) }
        let original = try LearningMediaImport.prepare(source)
        let document = ClassroomDocument(
            title: "Synthetic classroom", kind: .notes, passages: [.init(text: "Synthetic attachment")],
            mediaID: original.media.id, sourceBlockID: block.id, lessonID: lesson, courseID: course)
        records.media.append(original.media)
        records.classroom.documents.append(document)
        let card = try records.addCard(
            prompt: "1 + 1", answer: "2", sourceBlockID: block.id,
            relatedArea: .classroom, relatedID: document.id)
        try records.cards[0].review(.good)
        try records.english.addWord("synthetic", sourceBlockID: block.id)
        try records.math.addProblem(prompt: "1 + 1", answer: "2", explanation: "Synthetic")
        records.academics.schools.append(.init(title: "Synthetic school"))
        let staged = try await library.saveLearning(records, from: before, title: "合成升级记录", adding: [original])
        guard let revision = staged.learningRevision else { throw SyncIssue.changed }
        let state = try await library.cloudSummary()
        guard let binding = state.binding, binding.confirmedCommit != nil, state.pending.count == 1,
            binding.options == options
        else { throw SyncIssue.changed }
        let receipt = Self(
            libraryID: location.id, lesson: lesson, module: doc.id, block: block.id,
            binding: binding, mutations: state.pending.map(\.id),
            learningRevision: revision, card: card, media: original.media.id)
        UserDefaults.standard.set(try JSONEncoder().encode(receipt), forKey: key)
    }

    static func verify() async throws {
        let root = try fixtureRoot()
        guard let bytes = UserDefaults.standard.data(forKey: key), let location = LibraryLocation.last,
            location.kind == .external, location.bookmark != nil
        else { throw SyncIssue.unbound }
        let receipt = try JSONDecoder().decode(Self.self, from: bytes)
        guard receipt.libraryID == location.id else { throw SyncIssue.changed }
        let access = try location.open()
        defer { withExtendedLifetime(access) {} }
        guard try CloudRelocation.directoryID(root) == CloudRelocation.directoryID(access.library.root) else {
            throw SyncIssue.changed
        }
        let saved = try await access.library.scan()
        let state = try await access.library.cloudSummary()
        guard let lesson = saved.catalog.lessons.first, let doc = lesson.modules.first,
            let block = doc.blocks.first, lesson.id == receipt.lesson, doc.id == receipt.module,
            block.id == receipt.block, block.text == edited, saved.personal.entry(block.id).note == note,
            saved.learningIssue == nil, saved.learningRevision == receipt.learningRevision,
            let card = saved.learning.cards.first, card.id == receipt.card, card.sourceBlockID == block.id,
            card.reviews.count == 1, card.reviews.first?.result == .good,
            let classroom = saved.learning.classroom.documents.first, classroom.id == card.relatedID,
            classroom.sourceBlockID == block.id, classroom.mediaID == receipt.media,
            saved.learning.english.words.count == 1, saved.learning.math.problems.count == 1,
            saved.learning.academics.schools.count == 1,
            state.pending.map(\.id) == receipt.mutations, state.binding == receipt.binding
        else { throw SyncIssue.changed }
        let url = try await access.library.learningMediaURL(receipt.media, from: saved)
        guard try Data(contentsOf: url) == Data("Synthetic attachment".utf8) else { throw SyncIssue.changed }
    }
}
