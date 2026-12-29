#if os(macOS)
import SwiftUI

enum BoardSheet: Identifiable {
    case detail(UUID), relink(UUID), help

    var id: String {
        switch self {
        case let .detail(id): return "detail-\(id)"
        case let .relink(id): return "relink-\(id)"
        case .help: return "help"
        }
    }
}

enum BoardAction: Hashable {
    case palette, note, open, remove, copy, all, zoomIn, zoomOut, actual, fit, center
    case arrange(CanvasArrangement), grow, shrink, help

    var title: String {
        switch self {
        case .palette: return "显示课次内容"
        case .note: return "新建个人推演"
        case .open: return "打开所选对象"
        case .remove: return "从画布移除"
        case .copy: return "拷贝原文"
        case .all: return "选择所有画布对象"
        case .zoomIn: return "放大画布"
        case .zoomOut: return "缩小画布"
        case .actual: return "实际大小"
        case .fit: return "适合窗口"
        case .center: return "回到所选对象"
        case .grow: return "增大对象"
        case .shrink: return "缩小对象"
        case .help: return "画布操作说明"
        case let .arrange(kind): return kind.rawValue
        }
    }

    func title(showingPalette: Bool) -> String {
        self == .palette && showingPalette ? "隐藏课次内容" : title
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .zoomIn: return KeyboardShortcut("+", modifiers: .command)
        case .zoomOut: return KeyboardShortcut("-", modifiers: .command)
        case .fit: return KeyboardShortcut("0", modifiers: [.command, .option])
        case .center: return KeyboardShortcut("9", modifiers: [.command, .option])
        default: return nil
        }
    }
}

/// Attach to the WindowGroup alongside the app's commands. Menu state follows
/// only the board exposed by the active scene.
@MainActor
public struct StudyBoardCommands: Commands {
    @FocusedObject private var session: BoardSession?
    public init() {}

    public var body: some Commands {
        CommandMenu("画布") {
            BoardMenu(session: session, includeKeys: session != nil)
        }
    }
}

@MainActor
struct BoardMenu: View {
    let session: BoardSession?
    var includeKeys = false

    var body: some View {
        group([.palette, .note, .open, .copy, .all])
        Divider()
        group([.zoomIn, .zoomOut, .actual, .fit, .center])
        Divider()
        Menu("排列与对齐") {
            group([.arrange(.row), .arrange(.column), .arrange(.grid)])
            Divider()
            group([.arrange(.left), .arrange(.centerX), .arrange(.right)])
            group([.arrange(.top), .arrange(.centerY), .arrange(.bottom)])
            Divider()
            group([.arrange(.horizontal), .arrange(.vertical)])
            Divider()
            group([.arrange(.front), .arrange(.back)])
        }
        .disabled(session?.canPerform(.arrange(.front)) != true)
        group([.grow, .shrink, .remove])
        Divider()
        group([.help])
    }

    private func group(_ actions: [BoardAction]) -> some View {
        ForEach(actions, id: \.self) { action in
            let button = Button(action.title(showingPalette: session?.showsPalette == true)) { session?.perform(action) }
                .disabled(session?.canPerform(action) != true)
            if includeKeys, let key = action.shortcut { button.keyboardShortcut(key) } else { button }
        }
    }
}
#endif
