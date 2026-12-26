# Review plan 的 Mac 设计依据

2026-12-26 查阅 Apple 在线 HIG、开发文档、WWDC 逐字稿及用户手册。访问时，Apple 中文手册的[访达](https://support.apple.com/zh-cn/guide/mac-help/mchle9f0a1b2/mac)、[备忘录](https://support.apple.com/zh-cn/guide/notes/not18ab658ed/mac)、[无边记](https://support.apple.com/zh-cn/guide/freeform/move-items-frfm220e044a/mac)和[预览](https://support.apple.com/zh-cn/guide/preview/welcome/mac)标示 macOS 27，[图书](https://support.apple.com/zh-cn/guide/books/welcome/mac)标示 macOS Tahoe 26。链接会随 Apple 更新。

本地研究环境为 Debian 13，Linux x86_64。先读官方文档，再在 macOS 27 的 Apple Silicon 虚拟机运行原生应用。以下分别记录文档结论、产品取舍和实际观察。手册版本只表示文档范围。虚拟机没有实体触控板。

## 从一次学习出发

以 [v1 示例](../content) 为起点。首次导入后，在展开的侧栏点「雅思」→ 中栏「日常生活」分组中的「日常作息」→ 正文「词汇」。在 macOS 27 展开分栏时已用 XCUITest 逐次点击核实，共 3 次，不计首次导入。读到 *commute*，标记掌握并写个人备注。切至「课堂笔记」订正正文，再回到该词。退出后离线重开，确认仍在该词且备注未写入 Markdown。用[第二版](../Examples/v2)重排词条后，再搜索 *tram*，应到修订后的例句，掌握状态仍属于 *commute*，新增的 *weekday* 独立。

## 五条可复核的参考路径

| 原生 App 与官方操作 | Review plan 的设计取舍与原因 | 在 Mac 上对照复核 |
| --- | --- | --- |
| **访达**。在[列表或分栏](https://support.apple.com/zh-cn/guide/mac-help/mchle9f0a1b2/mac)中用 [⌘ 点选或 ⇧ 连选](https://support.apple.com/guide/mac-help/select-items-mchlp1378/mac)，按[空格速览、Esc 关闭](https://support.apple.com/zh-cn/guide/mac-help/mchlgtd_prev01/mac)。[Return 重命名单项，快捷菜单处理多项](https://support.apple.com/guide/mac-help/rename-files-folders-and-disks-on-mac-mchlp1144/mac)。 | 保留层级线索和多选，省去逐文件夹下钻。外部文件拖入按复制处理，保护原件。库内归档明确目标，菜单也能移动。 | 在临时副本拖入两份散件，预览、改名、移动并撤销。核对原件与当前选择，输入文字时空格应正常输入。 |
| **备忘录**。[列表选中打开正文](https://support.apple.com/guide/notes/view-your-notes-apd8b73d28be/mac)，[搜索结果带所在文件夹](https://support.apple.com/zh-cn/guide/notes/not18ab658ed/mac)，[附件可定位所属笔记](https://support.apple.com/zh-cn/guide/notes/view-attachments-apd9953dabf9/mac)。 | 搜索结果给出所属课次和命中片段，选中定位内容块。保留列表和正文的联系，避免每次命中另开窗口。 | 搜「通勤」和公式源码。结果刷新不夺走中文输入焦点。打开附件再返回，核对所选块。 |
| **无边记**。[空格拖动、双指平移、捏合或 ⌘ 加减缩放、Tab 遍历](https://support.apple.com/guide/freeform/keyboard-shortcuts-and-gestures-frfm46c25187e/mac)。选中多项后可[对齐和分布](https://support.apple.com/zh-cn/guide/freeform/align-items-frfma75f5f63/mac)，[文本框](https://support.apple.com/guide/freeform/add-text-frfm8d145c1b/mac)可直接编辑。 | 大画布以选区为操作对象，保留键盘路径。布局属于个人，拖入例题时引用正文，避免课程修订后出现两套答案。 | 加入三块，框选、移动、对齐、撤销。编辑中文后缩远再定位选区。检查编辑时方向键移动插入点，离开编辑后再操作对象。 |
| **预览**。[缩略图、连续滚动、前往页面、缩放与隐藏侧栏](https://support.apple.com/guide/preview/view-pdfs-and-images-prvw11470/mac)让人对照原页。 | 用 [PDFView](https://developer.apple.com/documentation/pdfkit/pdfview) 与 [PDFThumbnailView](https://developer.apple.com/documentation/pdfkit/pdfthumbnailview) 评估阅读路径。原件只读，个人批注另存，避免覆盖讲义。 | 打开「复数根」中「定义」的两页讲义，点第 2 页缩略图，放大并确认页码、标题 *Check your answer*。缩窄窗口、关闭预览后核对笔记位置及原件字节。 |
| **图书**。从[继续阅读、指向顶部查看控件、跳转后返回](https://support.apple.com/guide/books/read-books-ibks5f526382/mac)，可[改变宽度与间距](https://support.apple.com/guide/books/change-a-books-appearance-ibks8923126d/mac)。 | 保持舒适行宽和两侧留白，允许收起辅助栏。阅读位置优先，省去统计首页与仅悬停可见的必要操作。 | 用长中文和长公式在最窄宽度、平铺和全屏阅读。用菜单恢复分栏，重开后核对当前段落。 |

## 运行系统应用的复核记录

2026-12-26，[独立观察步骤的运行记录](https://github.com/airanluo-dot/Review-plan/actions/runs/51889200084) 中，NativeReferenceTests 通过。该次整体工作流另有开发中的失败，不能用此链接证明应用已通过验收。观察机器为 Apple M2 Pro (Virtual)、macOS 27.0.1、Xcode 27.2，虚拟显示器为 1024 × 768，1×，用 XCUITest 合成键鼠事件。脚本仅对 GitHub 托管的临时 Mac 开放，常规本地测试不触碰个人应用。样例是虚构的两页复数讲义及一个 TXT 文件。

| 应用 | 实际操作和看到的结果 | 对 Review plan 的影响 |
| --- | --- | --- |
| 访达 | 选择 Complex roots.pdf，⌘2 转列表，蓝色整行仍指向同一 PDF。空格弹出快速查看，左侧正文、右侧两页缩略图；Esc 返回 | 切换浏览方式保留选中项。使用系统强调色表示选择，提供空格路径。不会为了查看附件而打开第二个内容库 |
| 预览 | 打开同一 PDF。第 1 页在左侧缩略图中高亮。执行 ⌥⌘2 和 Page Down 后标题显示 Page 2 of 2，左侧高亮和正文同步移至第 2 页 | PDFKit 阅读采用左侧缩略图、可编辑页码和缩放工具。返回课程时保留阅读块。实际检查了 Review plan 的第 2 页截图 |
| 备忘录 | 首次进入显示欢迎页。继续后看到了 On My Mac 范围、列表和正文的三栏，以及请求启用 iCloud 的提示。未打开系统设置、未登录 | 采用范围、课次、内容三栏。不要求用户为了本地学习先配置账户。Notes 正文搜索行为仍依据用户手册 |
| 图书 | 欢迎页后方可见书库侧栏和首页。未进入账户设置或商店，未实际翻阅电子书 | 长文边距和隐藏辅助栏来自文档与产品推断，已另在 Review plan 的专注模式检查实际截图 |
| 无边记 | 启动后没有 XCUITest 能访问的窗口，新建尝试也未获得窗口 | 操作习惯依据官方手册。对照本应用真实手势事件测试、缩放、框选、撤销和截图。不声称对无边记画布做过实机对照 |

## 由文档推导的实现约束

- **窗口与命令**。[macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)、[侧栏](https://developer.apple.com/design/human-interface-guidelines/sidebars)和[分栏](https://developer.apple.com/design/human-interface-guidelines/split-views)建议减少嵌套、维持选中关系，并提供多种恢复隐藏栏的方法。采用 [NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview)，窗口独立保存选择。[工具栏](https://developer.apple.com/design/human-interface-guidelines/toolbars)动作也应有菜单入口。[FocusedValues](https://developer.apple.com/documentation/swiftui/focusedvalues) 路由当前窗口命令，文本操作尊重第一响应者。两窗交替撤销时，另一窗不应被误操作。
- **搜索与拖放**。[WWDC26 搜索设计](https://developer.apple.com/videos/play/wwdc2026/292/) 2:52、10:30 建议跨栏搜索置于工具栏末端，默认范围宽，无结果时明确反馈。[HIG 拖放](https://developer.apple.com/design/human-interface-guidelines/drag-and-drop)强调多项、可撤销和替代操作。画布采用 macOS 约定，只借鉴 tldraw 的简洁与就地操作。
- **排版与恢复**。[WWDC26 TextKit](https://developer.apple.com/videos/play/wwdc2026/370/) 3:09 与 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) 支持沿用系统文本处理。[输入法组合期间](https://developer.apple.com/documentation/appkit/nstextinputclient/hasmarkedtext%28%29)避免回填文本或提交半成品。[滚动布局](https://developer.apple.com/videos/play/wwdc2026/321/) 1:24、17:40 说明延迟布局的屏外高度是估值。因此优先恢复块 ID，避免只记录绝对像素。[AppKit](https://developer.apple.com/videos/play/wwdc2026/289/) 8:57 提醒窗口恢复只需重建界面，文档与个人数据各自持久化。
- **材质与辅助功能**。[HIG 材质](https://developer.apple.com/design/human-interface-guidelines/materials)与 [WWDC25 SwiftUI](https://developer.apple.com/videos/play/wwdc2025/323/) 7:49 支持让系统导航、工具栏随 SDK 演进。正文和画布使用系统语义色，无额外玻璃层。按[辅助功能指南](https://developer.apple.com/design/human-interface-guidelines/accessibility)在明暗外观下逐项切换「提高对比度」「减少透明度」「减少动态效果」。按[连续阅读](https://developer.apple.com/videos/play/wwdc2026/219/) 3:45 和[自定义控件](https://developer.apple.com/videos/play/wwdc2026/220/) 1:02 的原则，用 VoiceOver 检查跨段朗读、公式可读替代文本、附件名称、画布选区和可用操作。新 SDK 示例不直接作为最低系统的 API 保证，兼容策略见[架构](Architecture.md)。

## macOS 27 与 Liquid Glass 专项复核

2026-12-26 根据用户补充，最终基准为 **macOS 27、Apple Silicon**。早期 15 和 26 测试只用于定位历史问题。最终构建、架构、系统与界面证据以[验收记录](Acceptance.md)为准。

| 官方证据 | 工程中的选择 | 检查方法 |
| --- | --- | --- |
| [WWDC26 · What’s new in SwiftUI](https://developer.apple.com/videos/play/wwdc2026/269/) 2:12 说明新外观与系统的 Liquid Glass 色调调节联动。6:15 介绍工具栏溢出与优先级 | 系统 NavigationSplitView、工具栏和面板提供导航层。阅读与画布切换、备注作为常用组，库管理另放一组。用 ToolbarSpacer 分隔。保持系统边缘效果 | 缩至最小宽度与放大，检查标题、折叠栏、溢出和焦点。调节系统色调并与原生窗口对比 |
| [Apple · Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) 和 [HIG · Materials](https://developer.apple.com/design/human-interface-guidelines/materials) 明确材质的层级与用途 | 首屏主要操作用系统 glassProminent，次要操作用 glass。进度浮层的取消控件使用 regular。保留系统 sheet 和侧栏材质，不叠加仿制背景。正文、例题、PDF、画布节点属于内容层，使用系统语义色，不覆盖玻璃 | 深浅模式、增强对比度、降低透明度分别测试文字对比和选区。滚动时检查导航边缘的分离度 |
| [HIG · Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)、[WWDC26 · Design intuitive search experiences](https://developer.apple.com/videos/play/wwdc2026/292/) | 全局 searchable 直接附在分栏容器，采用 toolbar 放置及 searchFocused。删除先前的手工灰色胶囊、清除图标与仿制输入框。系统提供焦点与取消行为 | 在搜索框用中文输入、⌘F、Return 和清除，观察全局结果与正文块。窄窗仍应能使用键盘搜索 |
| [WWDC26 · Principles of great design](https://developer.apple.com/videos/play/wwdc2026/250/) 1:52、6:04 和 [HIG · App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons) | 选用熟悉的文件、收藏和撤销行为。应用图标按 [Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer) 的分层方式，使用五份自有矢量形状，分别表达纸页、书签、文字和掌握标记。由系统生成高光和阴影 | 在 Finder、Dock、首次启动和深浅色检查清晰度。协作时不从系统 App 提取素材 |

## 资料图谱与连续输入

- [NSView 的 displayLink](https://developer.apple.com/documentation/appkit/nsview/displaylink%28target%3Aselector%3A%29) 的回调跟随视图所在的显示器，隐藏时可能暂停。每个窗口只在处理输入或过渡时使用显示同步回调。窗口被遮挡时提交剩余输入并停止回调。触控板捏合和滑块直接改变视口，离散命令采用可中断的短过渡。
- [CGLayer](https://developer.apple.com/documentation/coregraphics/cglayer) 提供面向当前图形上下文的重复绘制。图谱只在本帧复用同一系统符号、颜色、目标尺寸和显示密度下的结果。放大后从系统符号重新绘制。层的分辨率不匹配时直接绘制原符号。
- 世界树与超级时间线共用标准工具栏、搜索栏、系统菜单和焦点。Liquid Glass 留在系统导航及控制层。文件名、颜色、轴线和日期属于平面内容层，避免大批半透明卡片相叠。分组数量、符号与路径配合使用，颜色不承担唯一的区分任务。
