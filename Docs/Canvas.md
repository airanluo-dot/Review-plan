# 自由画布

## 设计依据（2026-12-26）

查阅 [无边记快捷键与手势](https://support.apple.com/guide/freeform/keyboard-shortcuts-and-gestures-frfm46c25187e/mac)、[移动](https://support.apple.com/zh-cn/guide/freeform/frfm220e044a/mac)、[对齐](https://support.apple.com/zh-cn/guide/freeform/frfma75f5f63/mac)、[HIG 手势](https://developer.apple.com/design/human-interface-guidelines/gestures)、[键盘](https://developer.apple.com/design/human-interface-guidelines/keyboards) 和 [辅助功能](https://developer.apple.com/design/human-interface-guidelines/accessibility)。手册提供空格拖动、双指平移、捏合与 ⌘⌥ 加滚轮缩放、Tab 遍历、参考线、排列和分布。当前环境为 Linux，无 macOS 实机观察。

设计采用空格平移、以指针为锚的缩放、框选、多选、方向键微调与可见参考线。菜单和工具提供不依赖拖动的替代路径。每课一张私人画布，引用当前课次的块。暂不引入跨库引用或公共协同编辑，避免共享资料包夹带个人推演。私人文本就地编辑，课程块从资料编辑器更改。两者外观和命令明确区分。

## 开发边界

- StudyBoard 是 SwiftUI 入口。每个课次实例以课次 ID 定界。上层持有私人 CanvasLayout 和与阅读器共享的块选择。场景注册 StudyBoardCommands()，不安装全局按键监听器。
- [NSViewRepresentable](https://developer.apple.com/documentation/swiftui/nsviewrepresentable) 仅桥接局部指针、滚轮、触控板、键盘、拖放及编辑焦点。[magnify](https://developer.apple.com/documentation/appkit/nsresponder/magnify(with:))、[scrollWheel](https://developer.apple.com/documentation/appkit/nsresponder/scrollwheel(with:)) 与 [scrollingDeltaX](https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltax) 提供连续变化值。用 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) 处理输入法和文本撤销，[UndoManager](https://developer.apple.com/documentation/foundation/undomanager/registerundo(withtarget:handler:)) 处理布局动作。
- 私人布局按 UUID 引用原文，保存视口、对象顺序与矩形、私人文本及主动移除的引用。资料缺失时保留空位与 ID，不按标题绑定替代品。引用重连必须明确选择。未知格式拒绝覆盖。内容块更新不改个人布局，导出学习资料时不包含布局。
- 世界坐标和屏幕坐标分离。以空间网格索引筛选视口与框选候选，精确相交检查保留画布顺序。缩小时仅显示概览，按需生成本地图片及 PDF 缩略图。大附件使用 [Image I/O](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)) 或 Core Graphics 创建有限大小的图像。
