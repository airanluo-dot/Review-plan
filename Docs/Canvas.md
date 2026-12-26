# 自由画布

## 设计依据（2026-12-26）

查阅 [无边记快捷键与手势](https://support.apple.com/guide/freeform/keyboard-shortcuts-and-gestures-frfm46c25187e/mac)、[移动](https://support.apple.com/zh-cn/guide/freeform/move-items-frfm220e044a/mac)、[对齐](https://support.apple.com/zh-cn/guide/freeform/align-items-frfma75f5f63/mac)、[HIG 手势](https://developer.apple.com/design/human-interface-guidelines/gestures)、[键盘](https://developer.apple.com/design/human-interface-guidelines/keyboards) 和 [辅助功能](https://developer.apple.com/design/human-interface-guidelines/accessibility)。手册提供空格拖动、双指平移、捏合与 ⌘⌥ 加滚轮缩放、Tab 遍历、参考线、排列和分布。调研来自公开文档。Linux 工作区没有 Mac 桌面，后续在 Apple Silicon CI 运行原生测试并人工检查其截图。

设计采用空格平移、以指针为锚的缩放、框选、多选、方向键微调与可见参考线。菜单和工具提供不依赖拖动的替代路径。每课一张私人画布，引用当前课次的块。暂不引入跨库引用或公共协同编辑，避免共享资料包夹带个人推演。私人文本就地编辑，课程块从资料编辑器更改。两者外观和命令明确区分。

## 开发边界

- StudyBoard 是 SwiftUI 入口。每个课次实例以课次 ID 定界。上层持有私人 CanvasLayout 和与阅读器共享的块选择。场景注册 StudyBoardCommands()，不安装全局按键监听器。
- [NSViewRepresentable](https://developer.apple.com/documentation/swiftui/nsviewrepresentable) 仅桥接局部指针、滚轮、触控板、键盘、拖放及编辑焦点。[magnify](https://developer.apple.com/documentation/appkit/nsresponder/magnify(with:))、[scrollWheel](https://developer.apple.com/documentation/appkit/nsresponder/scrollwheel(with:)) 与 [scrollingDeltaX](https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltax) 提供连续变化值。用 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) 处理输入法和文本撤销，[UndoManager](https://developer.apple.com/documentation/foundation/undomanager/registerundo(withtarget:handler:)) 处理布局动作。
- 私人布局按 UUID 引用原文，保存视口、对象顺序与矩形、私人文本及主动移除的引用。资料缺失时保留空位与 ID，不按标题绑定替代品。引用重连必须明确选择。未知格式拒绝覆盖。内容块更新不改个人布局，导出学习资料时不包含布局。
- 世界坐标和屏幕坐标分离。以空间网格索引筛选视口与框选候选，精确相交检查保留画布顺序。缩小时仅显示概览，按需生成本地图片及 PDF 缩略图。大附件使用 [Image I/O](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)) 或 Core Graphics 创建有限大小的图像。

## 用户路径

在「复数根」选择例题，再切换「画布」。首次根据实际内容区宽度排列，已有布局保持原来的顺序和位置。展开左上角「课次内容」，查找并拖入某一步。也可点按该项定位，或从同一课次的另一个阅读窗口拖入。拖入已有块会移动原来的引用。选择「新建个人推演」直接输入推导，支持 Markdown 和公式源码。完成输入后显示排版结果。

| 操作 | 指针与键盘 |
| --- | --- |
| 平移、缩放 | 空格拖动、中键拖动或双指滚动。捏合或 ⌘⌥ 滚轮以指针为中心缩放。⌘+ 和 ⌘− 以视口中心缩放。 |
| 找回内容 | ⌘⌥0 适合窗口，⌘⌥9 回到所选对象。使用 Tab 和 ⇧Tab 遍历，⌥Tab 扩展选择。Esc 清空选择，随后 Tab 可离开画布。 |
| 选择和移动 | 框选、⇧ 点选、⌘ 点选及 ⌘A。方向键微调 1 点，⇧ 加方向键调整 10 点。无选择时方向键平移。拖动时按 ⌥ 绕过吸附。 |
| 排列 | 右键或「画布」菜单可对齐六种边缘和中心、等距分布、横排、纵排、网格排列和调整前后顺序。拖动单选项右下角调整大小，菜单也可增减尺寸。 |
| 打开、复制、编辑 | 回车或双击打开课程原文、附件、缺失引用或个人文本。⌘C 拷贝原文。编辑时 ⌘ 回车或「完成」保存。修改课程原文请用「编辑课程内容」。 |
| 移除与撤销 | Delete 移除课程引用，不删除课程。移除非空个人推演需确认。⌘Z 撤销，⇧⌘Z 重做。拖动一次只产生一次撤销。输入中的撤销由系统文本编辑器处理。 |

## 存储与恢复

画布 JSON v1 位于个人存储，每个课次 UUID 对应一个布局。顶层记录 version、viewport、nodes、hiddenIDs 和可选的 selectedNoteID。冷启动时恢复选中的私人推演及其视口，旧布局没有该字段仍能读取。手势内合并视口保存，手势结束、适合窗口和失焦时立即写回。引用对象只保存块 ID 和矩形，个人对象另有 privateText 字段。隐藏 ID 防止用户主动移除的引用在下次扫描时复现。标题、正文、附件路径和文件修订号只从当次资料快照取得。重复 UUID、未知字段或版本、非有限坐标、越界矩形会阻止自动覆盖。撤销记录只保存改变的对象和必要的顺序信息，不随备份迁移。

- 原文临时缺失会留下对应位置。用原 UUID 恢复内容后自动找回。确定改用另一项时，双击空位选择替代项。此操作只调整画布，旧的学习进度保持独立。
- 空白、多选、私人推演和失效引用不作为课程编辑命令的目标。切回阅读会保留最近一次有效的课程锚点。
- 附件只读取已批准的本地路径，核查根目录、符号链接和普通文件类型后再查缓存。画布使用 768 像素缩略图和最多 2560 像素的分页面板。缓存限额 32 MiB，路径、修订、页码和尺寸共同决定缓存键。需要选择 PDF 文字时从阅读界面打开原讲义。

## 验证

```sh
swift test --filter StudyCanvasTests
swift test -c release --filter StudyCanvasTests
# 在 Mac 开启原生截图和密集画布计时
REVIEW_PLAN_EVIDENCE="$PWD/.build/board-evidence" swift test --filter StudyCanvasTests
```

几何测试覆盖四象限、逆向框选、命中层级、参考线、手势取消、缩放锚点、可见区域裁剪与全量扫描一致性、身份更新、重连及往返保存。原生测试额外覆盖 AppKit 事件、系统撤销重做、两窗口状态隔离、模拟组合输入、图片缩略图、符号链接替换和 PDF 分页。模拟输入只验证系统标记文本不会被提前保存。实机中文输入、VoiceOver 朗读、触控板惯性和显示器帧率仍需人工检查。

[切换目标前的画布回归记录](https://github.com/airanluo-dot/Review-plan/actions/runs/51884576467) 使用 macOS 26.7.3、arm64、Xcode 26.6。此记录仅供追溯。当前交付按 macOS 27、Apple Silicon 与 Xcode 27 验收。已查看浅色、深色、350pt 窄窗与实际 App 的画布截图。修复选中手柄偏移、工具栏透明、浅色画布过暗和窄窗选中内容裁切。性能测试采用 10,000 项、900×600pt、1×、5 次预热加 30 次采样的 AppKit 离屏合成，包含布局与位图复制。记录的进程峰值含同一测试进程之前运行的用例。真实交互请在 Mac 用 Instruments 同时观察帧间隔、主线程和内存。
