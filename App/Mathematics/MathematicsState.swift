import Foundation
import Observation
import StudyCore
import StudyMath
import StudyStore

enum MathematicsPage: String, CaseIterable {
    case formula = "公式与计算"
    case graph = "函数图"
    case bank = "题库"
    case mistakes = "错题本"
    case practice = "练习与考试"
}

/// Row IDs are scoped to a single TextField session. Saved graph identity is
/// the sheet UUID. Public Markdown contains expressions, not private record IDs.
struct MathCurveRow: Identifiable, Equatable {
    let id = UUID()
    var curve: GraphCurve {
        didSet {
            if !curve.source.utf8.elementsEqual(oldValue.source.utf8) {
                let input = curve.source
                expression = Result { try RealExpression(input) }
            }
        }
    }
    private(set) var expression: Result<RealExpression, Error>

    init(curve: GraphCurve) {
        self.curve = curve
        expression = Result { try RealExpression(curve.source) }
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.curve == b.curve }
}

struct MathGraphDraft: Equatable {
    var rows: [MathCurveRow]
    var window: GraphWindow
    var parameters: [String: Double]

    static let initial = FunctionPlot(
        curves: [
            GraphCurve("a*x^2", style: CurveStyle(color: .blue)),
            GraphCurve("x+2", style: CurveStyle(color: .orange, stroke: .dash)),
        ], parameters: ["a": 1])

    init(_ plot: FunctionPlot = initial) {
        rows = plot.curves.map { MathCurveRow(curve: $0) }
        window = plot.window
        parameters = plot.parameters
    }

    var unfinishedSettings: MathGraphSettings {
        let curves = rows.map { row in
            let style = row.curve.style
            return MathGraphSettings.Row(
                text: row.curve.source, color: style.color.rawValue, stroke: style.stroke.rawValue,
                thickness: style.thickness, visible: style.visible)
        }
        return MathGraphSettings(
            rows: curves, window: [window.minX, window.maxX, window.minY, window.maxY],
            parameters: parameters)
    }

    var plot: FunctionPlot { FunctionPlot(window: window, curves: rows.map(\.curve), parameters: parameters) }

    var names: [String] {
        let keys = rows.flatMap { (try? $0.expression.get().parameters) ?? [] }
        return Set(keys).sorted()
    }

    mutating func add(_ expression: String) {
        guard rows.count < FunctionPlot.limit else { return }
        let used = Set(rows.map(\.curve.style.color))
        let next = CurveColor.allCases.first { !used.contains($0) } ?? .blue
        let style: CurveStroke = [.solid, .dash, .dot][rows.count % 3]
        rows.append(.init(curve: .init(expression, style: .init(color: next, stroke: style))))
        refreshParameters()
    }

    mutating func refreshParameters() {
        for name in names where parameters[name] == nil { parameters[name] = 1 }
    }

    func source(includingHidden: Bool) throws -> String {
        try plot.source(includingHidden: includingHidden)
    }
}

@MainActor @Observable
final class MathPaperAttempt {
    var saved: MathPaper
    var draft: MathPaper
    private(set) var activeSince: Date?
    var dirty: Bool { saved != draft }

    func begin(at date: Date = Date()) {
        if activeSince == nil && draft.canAnswer(at: date) { activeSince = date }
    }

    func pause(at date: Date = Date()) {
        guard let activeSince else { return }
        draft.recordStudy(from: activeSince, to: date)
        self.activeSince = nil
    }

    init(_ paper: MathPaper) {
        saved = paper
        draft = paper
    }
}

@MainActor @Observable
final class MathematicsState {
    var page = MathematicsPage.formula
    var formula = ""
    var formulaBlock: UUID?
    private(set) var savedFormula: MathSheet?
    private var cleanSource = ""
    private var cleanFormulaBlock: UUID?

    var graph = MathGraphDraft()
    var graphBlock: UUID?
    private(set) var savedGraph: MathSheet?
    private var cleanPlot = MathGraphDraft.initial
    private var cleanGraphBlock: UUID?

    var selectedProblem: UUID?
    var selectedMistake: UUID?
    var selectedPaper: UUID?
    var attempt: MathPaperAttempt?
    var composing = false
    var modalDraft: Data?
    @ObservationIgnored private var writer: Task<Bool, Never>?

    var formulaChanged: Bool {
        !formula.utf8.elementsEqual(cleanSource.utf8) || (!formula.isEmpty && formulaBlock != cleanFormulaBlock)
    }
    var graphChanged: Bool { graph.plot != cleanPlot || graphBlock != cleanGraphBlock }
    var isFlushing: Bool { writer != nil }
    var hasUnsavedChanges: Bool {
        composing || modalDraft != nil || formulaChanged || graphChanged || attempt?.dirty == true
            || attempt?.activeSince != nil
    }

    var recoveryFiles: [(String, Data)] {
        var files = [(String, Data)]()
        if formulaChanged { files.append(("数学公式.txt", Data(formula.utf8))) }
        if graphChanged {
            if let text = try? graph.source(includingHidden: true) {
                files.append(("函数图.txt", Data(text.utf8)))
            } else if let json = try? JSONEncoder().encode(graph.unfinishedSettings) {
                files.append(("未完成函数图.json", json))
            } else {
                files.append(("函数源码.txt", Data(graph.unfinishedSettings.source.utf8)))
            }
        }
        if let attempt, attempt.dirty, let data = try? JSONEncoder().encode(attempt.draft) {
            files.append(("数学试卷.json", data))
        }
        if let modalDraft { files.append(("数学编辑草稿.json", modalDraft)) }
        return files
    }

    func resetFormula(_ source: String = "", block: UUID? = nil, saved: MathSheet? = nil) {
        formula = source
        cleanSource = source
        cleanFormulaBlock = block
        savedFormula = saved
        formulaBlock = block
        page = .formula
    }

    func resetGraph(_ plot: FunctionPlot = MathGraphDraft.initial, block: UUID? = nil, saved: MathSheet? = nil) {
        graph = MathGraphDraft(plot)
        cleanPlot = plot
        cleanGraphBlock = block
        savedGraph = saved
        graphBlock = block
        page = .graph
    }

    func reveal(_ sheet: MathSheet) throws {
        if let draft = sheet.unfinishedGraph {
            try draft.validate(source: sheet.source)
            let w = draft.window
            guard let window = GraphWindow(minX: w[0], maxX: w[1], minY: w[2], maxY: w[3]) else {
                throw ContentError("数学", "函数图范围超出本版本支持的精度。")
            }
            let curves = try draft.rows.map { row -> GraphCurve in
                guard let color = CurveColor(rawValue: row.color), let stroke = CurveStroke(rawValue: row.stroke)
                else {
                    throw ContentError("数学", "函数图包含新样式，原记录已保留。")
                }
                return GraphCurve(
                    row.text,
                    style: CurveStyle(
                        color: color, stroke: stroke, thickness: row.thickness,
                        visible: row.visible))
            }
            resetGraph(
                FunctionPlot(window: window, curves: curves, parameters: draft.parameters),
                block: sheet.sourceBlockID, saved: sheet)
        } else if let plot = try? FunctionPlot(source: sheet.source) {
            resetGraph(plot, block: sheet.sourceBlockID, saved: sheet)
        } else {
            resetFormula(sheet.source, block: sheet.sourceBlockID, saved: sheet)
        }
    }

    func resetAfterDeletion(_ sheet: MathSheet) {
        if savedFormula?.id == sheet.id { savedFormula = nil }
        if savedGraph?.id == sheet.id { savedGraph = nil }
    }

    private func formulaSheet(_ title: String, replacing saved: MathSheet?) -> MathSheet {
        MathSheet(id: saved?.id ?? UUID(), title: title, source: formula, sourceBlockID: formulaBlock)
    }

    private func plotSheet(_ title: String, replacing saved: MathSheet?) throws -> MathSheet {
        let id = saved?.id ?? UUID()
        if let markup = try? graph.source(includingHidden: true) {
            return MathSheet(id: id, title: title, source: markup, sourceBlockID: graphBlock)
        }
        let settings = graph.unfinishedSettings
        var sheet = MathSheet(id: id, title: title, source: settings.source, sourceBlockID: graphBlock)
        sheet.unfinishedGraph = settings
        try settings.validate(source: sheet.source)
        return sheet
    }

    func save(_ section: MathematicsPage, title: String, asCopy: Bool, session: Session, done: @escaping () -> Void)
    {
        let original = asCopy ? nil : (section == .graph ? savedGraph : savedFormula)
        let candidate: MathSheet
        do {
            candidate =
                section == .graph
                ? try plotSheet(title, replacing: original) : formulaSheet(title, replacing: original)
        } catch { session.error = error.localizedDescription; return }
        let captured = graph.plot
        session.updateLearning(
            "保存数学笔记",
            { records in
                try records.math.store(candidate, replacing: original, in: \.sheets)
            },
            onSaved: {
                if section == .graph {
                    self.savedGraph = candidate; self.cleanPlot = captured
                    self.cleanGraphBlock = candidate.sourceBlockID
                } else {
                    self.savedFormula = candidate; self.cleanSource = candidate.source
                    self.cleanFormulaBlock = candidate.sourceBlockID
                }
                done()
            })
    }

    /// App deactivation, switch, close and installer handoff all share this path.
    /// Check the value that was opened even if a new snapshot has arrived since.
    func flush(_ session: Session) async -> Bool {
        if let writer { return await writer.value }
        attempt?.pause()
        if !composing && formulaChanged && formula.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Clearing the composer starts a fresh scratch field. A persisted
            // sheet can be deleted only through the notebook confirmation.
            cleanSource = formula
            cleanFormulaBlock = formulaBlock
            savedFormula = nil
        }
        guard hasUnsavedChanges else { return true }
        guard !composing, modalDraft == nil else {
            session.notice = "请先完成数学编辑窗口中的输入，或取消本次修改。"
            return false
        }
        guard let base = session.snapshot, let library = session.library else { return false }
        let work = Task { () -> Bool in
            defer { self.writer = nil }
            do {
                var value = base.learning
                var formulaCopy: MathSheet?
                var graphCopy: MathSheet?
                let draft = attempt?.draft
                let old = attempt?.saved
                let capturedPlot = graph.plot
                if formulaChanged {
                    guard !formula.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ContentError("数学", "当前公式已清空。请选择新建或恢复已保存的原式。")
                    }
                    let copy = formulaSheet(savedFormula?.title ?? "公式草稿", replacing: savedFormula)
                    try value.math.store(copy, replacing: savedFormula, in: \.sheets)
                    formulaCopy = copy
                }
                if graphChanged {
                    let copy = try plotSheet(savedGraph?.title ?? "函数图草稿", replacing: savedGraph)
                    try value.math.store(copy, replacing: savedGraph, in: \.sheets)
                    graphCopy = copy
                }
                if let draft, draft != old {
                    try value.math.savePaper(draft, replacing: old)
                }
                let saved = try await library.saveLearning(value, from: base, title: "保存数学草稿")
                guard session.library === library else { return false }
                session.acceptLearning(saved)
                if let formulaCopy {
                    savedFormula = formulaCopy; cleanSource = formulaCopy.source;
                    cleanFormulaBlock = formulaCopy.sourceBlockID
                }
                if let graphCopy {
                    savedGraph = graphCopy; cleanPlot = capturedPlot; cleanGraphBlock = graphCopy.sourceBlockID
                }
                if let draft, draft != old, attempt?.saved == old { attempt?.saved = draft }
                return !hasUnsavedChanges
            } catch {
                session.notice = "数学草稿尚未保存。\(error.localizedDescription)"
                return false
            }
        }
        writer = work
        return await work.value
    }
}
