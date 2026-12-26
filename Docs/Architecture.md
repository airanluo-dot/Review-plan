# Review plan 的学习路径与技术决策

2026-12-26，实施前决策。先核对 Apple 在线 HIG 的 [macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)、[分栏](https://developer.apple.com/design/human-interface-guidelines/split-views)、[侧栏](https://developer.apple.com/design/human-interface-guidelines/sidebars)、[工具栏](https://developer.apple.com/design/human-interface-guidelines/toolbars)、[辅助功能](https://developer.apple.com/design/human-interface-guidelines/accessibility)，以及 WWDC25 [323](https://developer.apple.com/videos/play/wwdc2025/323/)、WWDC26 [搜索](https://developer.apple.com/videos/play/wwdc2026/292/)、[AppKit](https://developer.apple.com/videos/play/wwdc2026/289/)、[TextKit](https://developer.apple.com/videos/play/wwdc2026/370/)、[滚动](https://developer.apple.com/videos/play/wwdc2026/321/)。五款原生应用的证据及待复核项见 [Apple 研究](AppleResearch.md)。以下是设计决策，不是实机观察。

## 先走完一条路径

首次导入、打开已有目录或试用隔离的示例 → 点课程 → 点分组里的课次 → 选模块。阅读时选中词条，记个人备注，切到画布继续推演，重新打开按课次、模块、内容块 UUID 或视口返回。搜索直接列出带上下文的命中，跳转同一个选择对象。启动无统计面板。三栏分别是范围、按单元分组的课次、正文或画布。辅助栏可收起，窄窗优先留下正文。原生工具栏承担常用动作，复杂操作跟随选择，文件操作有菜单替代。阅读层使用语义前景色和系统字体，玻璃由系统导航控件决定。滚动用块锚点，避免把懒加载估算的像素坐标当永久位置。

macOS 14+，Xcode 16+ / Swift 6 工具链，使用所选 Xcode 的 macOS SDK、标准架构（包括 arm64）。以 14 的 Observation、分栏、焦点和滚动能力为基准。26/27 SDK 的系统控件自适应设计，专有新 API 需同时检查编译器与运行时。每个 WindowGroup 场景保有独立选择、焦点、草稿及命令目标。NSTextView 负责中文输入、选择和撤销，PDFKit 和 Image I/O 本地预览。无网页运行时和第三方渲染依赖。

## 数据流与边界

- StudyCore 定义文件语法、身份与校验，输出不可变目录快照和块级检索。App、CLI 和测试共享。只用 Foundation 值类型，解析层不写磁盘。
- StudyStore 负责资料库读写、差异、个人状态、恢复点和备份。按库串行，写入以读时版本为前提，提交前再验磁盘。文件系统外部变更在打开、前台、监听稳定后和手动扫描时读取。冲突保留草稿与磁盘版。公共内容、私人状态、可抛弃索引分开，绝不从标题或相似度猜测身份。
- StudyMath 独立解析和排版，渲染层只依赖系统字体度量与绘制。StudyCanvas 保存按 UUID 关联的布局、视口和私人文本，输入来自当前快照，绝不复制课程正文为第二权威来源。
- App 只组合快照、用户意图和原生控件。GitHub 用主动请求、固定提交、受限路径、钥匙串。远端下载和本地导入走相同暂存校验。禁止静默覆盖，双改或删除/编辑必须显式决策。无网络也能完成学习。
- 资料文件规范独立演进，先解码旧版到内存，再验证，写前留恢复点。未知版本不降级写出。私人记录独立版本化，删除内容不级联删除学习记录。缓存随时可重建。崩溃恢复优先，未完成事务在下一次写入前处理。
