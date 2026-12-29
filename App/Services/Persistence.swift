import Foundation
import Observation
import StudyCanvas
import StudyCore
import StudyStore

/// Serialize writes per draft, including edits made while a previous save is awaiting the store.
/// The original comparison value advances only on a successful write.
@MainActor @Observable
final class Draft: Identifiable {
    let id = UUID()
    let title: String
    let target: UUID
    let module: UUID?
    let library: Library
    private weak var session: Session?
    var text: String { didSet { schedule() } }
    var expected: String
    var lastSubmitted: String
    var saving = false
    var isComposing = false
    var encounteredOtherEdit = false
    var problem: String?
    var privateNote: Bool { module == nil }
    var dirty: Bool { !text.utf8.elementsEqual(lastSubmitted.utf8) }

    func markComposition(_ value: Bool) {
        guard isComposing != value else { return }
        isComposing = value
        #if DEBUG && REVIEWPLAN_SYNC_UI
        if value, let model = session?.cloud { CloudFixture.didBeginComposition(model) }
        #endif
        if value { debounce?.cancel() } else if dirty { schedule() }
    }

    func text(in snapshot: Snapshot) -> String? {
        if privateNote { return snapshot.personal.entry(target).note }
        guard let module, let path = snapshot.catalog.identities[module] else { return nil }
        return snapshot.catalog.lessons.lazy.flatMap(\.modules).first {
            $0.id == module && $0.path == path
        }?.blocks.first(where: { $0.id == self.target })?.text
    }

    func observe(_ snapshot: Snapshot) {
        guard !saving, text(in: snapshot)?.utf8.elementsEqual(expected.utf8) != true else { return }
        debounce?.cancel()
        encounteredOtherEdit = true
        problem = "其他位置的版本已更新。当前输入和撤销记录已保留，请对照后选择。"
    }

    func compare() async -> DraftComparison? {
        guard !isComposing, !saving else { return nil }
        do {
            let current = try await library.scan()
            guard let latest = text(in: current) else {
                problem = "原内容已移除。请先另存草稿，或在版本历史中恢复对应内容。"
                return nil
            }
            return DraftComparison(prior: expected, draft: text, incoming: latest)
        } catch { problem = error.localizedDescription; return nil }
    }

    func choose(_ comparison: DraftComparison, mine: Bool) async {
        guard !isComposing, !saving, text.utf8.elementsEqual(comparison.draft.utf8),
            expected.utf8.elementsEqual(comparison.prior.utf8)
        else {
            problem = "草稿又有变化，请重新核对。"
            return
        }
        do {
            let current = try await library.scan()
            guard text(in: current)?.utf8.elementsEqual(comparison.incoming.utf8) == true else {
                throw SyncIssue.stalePreview
            }
            session?.accept(current, register: false)
            expected = comparison.incoming
            lastSubmitted = comparison.incoming
            encounteredOtherEdit = false
            problem = nil
            if mine {
                await flush()
            } else {
                text = comparison.incoming
            }
        } catch { problem = error.localizedDescription }
    }
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?

    init(title: String, target: UUID, module: UUID?, text: String, library: Library, session: Session) {
        self.title = title
        self.target = target
        self.module = module
        self.text = text
        self.expected = text
        self.lastSubmitted = text
        self.library = library
        self.session = session
    }

    func schedule() {
        debounce?.cancel()
        guard problem == nil && !isComposing else { return }
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            await self?.flush()
        }
    }

    func flush() async {
        if let writer { await writer.value; return }
        guard dirty, !isComposing, !encounteredOtherEdit else { return }
        saving = true
        problem = nil
        let task = Task {
            while dirty && !isComposing && !encounteredOtherEdit {
                let proposed = text
                let prior = expected
                do {
                    if let module {
                        let value = try await library.edit(
                            module: module, block: target, expected: prior, text: proposed)
                        session?.accept(value, register: false)
                        let saved = value.catalog.lessons.lazy.flatMap(\.blocks).first { $0.id == self.target }?
                            .text
                        expected = saved ?? proposed
                    } else {
                        var entry = session?.personal.entry(target) ?? ProgressEntry()
                        entry.note = prior
                        var next = entry
                        next.note = proposed
                        let state = try await library.record(target, expected: entry, value: next)
                        session?.personal = state
                        expected = proposed
                    }
                    lastSubmitted = proposed
                    session?.announce()
                } catch {
                    problem = error.localizedDescription
                    if let latest = try? await library.scan(),
                        text(in: latest)?.utf8.elementsEqual(expected.utf8) != true
                    {
                        encounteredOtherEdit = true
                    }
                    break
                }
            }
            saving = false
            writer = nil
        }
        writer = task
        await task.value
    }
}

@MainActor @Observable
final class BoardDraft {
    let lesson: UUID
    let library: Library
    weak var session: Session?
    var layout: CanvasLayout
    var expected: Data?
    var problem: String?
    var dirty = false
    var unreadable = false
    @ObservationIgnored private var writer: Task<Void, Never>?

    init(id: UUID, data: Data?, library: Library, session: Session) {
        self.lesson = id
        self.expected = data
        self.library = library
        self.session = session
        do {
            layout = try data.map { try JSONDecoder().decode(CanvasLayout.self, from: $0) } ?? CanvasLayout()
        } catch {
            layout = CanvasLayout()
            unreadable = true
            problem = "画布格式无法读取。原布局已保留，请从备份恢复或升级应用。"
        }
    }

    func change(_ value: CanvasLayout) {
        guard !unreadable, value != layout else { return }
        layout = value
        dirty = true
        // BoardSession already coalesces trackpad updates. Persist completed
        // commands immediately, including a final fit just before termination.
        Task { await self.flush() }
    }

    func flush() async {
        if let writer { await writer.value; return }
        guard dirty, !unreadable else { return }
        let task = Task {
            while dirty {
                let candidate = layout
                do {
                    let data = try await Task.detached { try JSONEncoder().encode(candidate) }.value
                    let state = try await library.saveBoard(lesson, expected: expected, value: data)
                    let collision = state.boards[lesson] != data
                    expected = state.boards[lesson]
                    dirty = candidate != layout
                    if collision {
                        if session?.library === library {
                            session?.personal = state
                            session?.notice = "另一窗口已修改画布。当前推演作为独立副本保存，可从画布版本中找回。"
                            session?.announce()
                        }
                        if !dirty { reloadAfterConflict(state.boards[lesson]) } else { expected = data }
                        continue
                    }
                    problem = nil
                    if session?.library === library {
                        session?.personal = state
                        session?.announce()
                    }
                } catch {
                    problem = error.localizedDescription
                    session?.notice = problem
                    break
                }
            }
            writer = nil
        }
        writer = task
        await task.value
    }

    private func reloadAfterConflict(_ bytes: Data?) {
        expected = nil
        if bytes == nil { layout = CanvasLayout() }
        reload(bytes)
    }

    func exchange(_ copy: BoardCopy) {
        Task {
            await flush()
            guard !dirty, let session, session.library === library else { return }
            do {
                _ = try JSONDecoder().decode(CanvasLayout.self, from: copy.data)
                let state = try await library.exchangeBoard(copy, expected: expected)
                session.personal = state
                reload(state.boards[lesson])
                session.announce()
            } catch { session.error = error.localizedDescription }
        }
    }

    func reload(_ bytes: Data?) {
        guard !dirty, bytes != expected else { return }
        do {
            layout = try bytes.map { try JSONDecoder().decode(CanvasLayout.self, from: $0) } ?? CanvasLayout()
            expected = bytes
            unreadable = false
            problem = nil
        } catch {
            unreadable = true
            problem = "布局无法读取，原件已保留。"
        }
    }
}

extension Session {
    func boardDraft(for lesson: Lesson) -> BoardDraft? {
        guard let library else { return nil }
        if let board = boardSessions[lesson.id] { return board }
        let board = BoardDraft(id: lesson.id, data: personal.boards[lesson.id], library: library, session: self)
        boardSessions[lesson.id] = board
        return board
    }

    func remember() {
        guard let lesson, library != nil else { return }
        lastPosition = ReadingPosition(
            lesson: lesson.id, module: moduleID, block: blockID, canvas: mode == .board, anchor: anchor,
            fraction: anchorFraction)
        rememberTask?.cancel()
        rememberTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await self?.commitPosition()
        }
    }

    func commitPosition() async {
        guard let position = lastPosition, let library else { return }
        lastPosition = nil
        do {
            let updated = try await library.remember(position)
            if self.library === library {
                personal = updated
                if cloud?.binding?.personal.reading == true { cloud?.saved() }
            }
        } catch {
            if lastPosition == nil { lastPosition = position }
            notice = "阅读位置暂未保存。" + error.localizedDescription
        }
    }

    func flush() async -> Bool {
        guard englishEdits.isEmpty else {
            notice = "请先保存英语草稿或跟读录音，或取消本次编辑。"
            return false
        }
        guard await mathematics.flush(self) else { return false }
        atlas?.persist()
        if case .edit(let draft) = panel {
            await draft.flush()
            if draft.dirty || draft.isComposing { return false }
        }
        for board in Array(boardSessions.values) {
            await board.flush()
            if board.dirty {
                if panel == nil, let lesson = catalog?.lessons.first(where: { $0.id == board.lesson }) {
                    scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
                    select([lesson.id])
                    changeMode(.board)
                    notice = board.problem
                }
                return false
            }
        }
        await commitPosition()
        return lastPosition == nil
    }

    func edit(note: Bool) {
        guard let library, let block, let module, note || (writable && !module.header.isReadOnly) else { return }
        let text = note ? personal.entry(block.id).note : block.text
        panel = .edit(
            Draft(
                title: module.title, target: block.id, module: note ? nil : module.id,
                text: text, library: library, session: self))
    }

    func update(_ id: UUID, _ effect: (inout ProgressEntry) -> Void) {
        guard let library else { return }
        let expected = personal.entry(id)
        var next = expected
        effect(&next)
        let value = next
        Task {
            do {
                let state = try await library.record(id, expected: expected, value: value)
                guard self.library === library else { return }
                personal = state
                if scope == .favorites, let lesson, !filtered.contains(where: { $0.id == lesson.id }) {
                    select([])
                }
                announce()
            } catch { self.error = error.localizedDescription }
        }
    }
}
