# Review plan

在 Mac 上阅读、整理和推演学习资料。课程是普通文件，个人学习记录单独存放。已有资料不需要登录或联网。项目只交付 Apple Silicon（arm64）版本，系统要求为 macOS 27 或更高版本，使用 SwiftUI、AppKit、TextKit、Core Text/Core Graphics、PDFKit 和 Image I/O，无外部 Swift 依赖。

![macOS 27 运行截图，搜索 tram 并在对应词条上查看个人备注](Docs/Screenshots/Search.png)

[查看验收结果与截图](Docs/Acceptance.md) · [AI 资料编辑指南](Docs/ContentEditing.md) · [内容规范](Docs/Format.md)

## 在 Mac 上运行

**直接试用**　从交付的压缩包中解压 Review plan.app，在访达中打开。也可从私有仓库 [Actions](https://github.com/airanluo-dot/Review-plan/actions) 最近成功的 macOS verification 运行获取 Review-plan-macOS27-arm64。GitHub 下载的外层压缩包中另有应用 ZIP，构建产物保留 7 天。这是仅供测试的本地签名应用，未做 Developer ID 签名和公证。如果系统不允许打开下载版本，请使用下面的本地构建方式。

**从源码构建**　使用 Apple Silicon Mac、macOS 27 和 Xcode 27（建议稳定版 27.2）。首次使用先启动一次 Xcode 并安装所需组件。完整检出本分支或解压源码包后，在项目根执行

~~~sh
./script/build_and_run.sh --verify
~~~

也可以打开 **ReviewPlan.xcodeproj**，选择共享方案 **ReviewPlan** 和 **My Mac**，按 ⌘R。应用使用本机临时签名，适合本地构建测试。SwiftPM 提供核心库、内容工具和测试，直接打开 Package.swift 只会看到这些目标。

- **试用示例** 会在独立资料库中复制固定的虚构示例。通过「文件 → 我的资料库」切回个人库。
- **导入资料** 复制文件或受管资料包。在空库先导入 [Examples/Starter](Examples/Starter)，选择「雅思 → 日常作息 → 词汇」，选中 commute，按 ⌘K 标记掌握、⇧⌘M 写备注。再导入 [Examples/v2](Examples/v2)，核对改名和移动，选择「应用更新」。搜索 tram，原备注应跟随 commute。新增 weekday 不继承旧进度。
- **打开资料库** 直接在选择的目录学习和编辑。若用于课件仓库，选择它的 content 目录。未标记的散件可在待整理中预览并导入为有身份的副本。先保留原始资料和私人备份，避免把程序目录当作资料根。
- **⌘F** 全局搜索。**⌥⌘B** 切换阅读和画布。**⌥⌘E** 编辑课程 Markdown。**⌥⌘F** 专注或恢复分栏。**⌘R** 手动重新扫描。多选后可批量改名、移动和移入回收站。画布的鼠标、触控板和键盘操作见 [画布说明](Docs/Canvas.md)。
- **检查更新** 只在用户触发时访问 GitHub，支持私有仓库。见 [GitHub 来源与钥匙串](Docs/GitHub.md)。Token 只填在专用输入框，切勿粘贴到仓库地址、备注或文件中。

资料包是可以直接选择的文件夹。日常只更新资料，不需要重建应用、手动维护索引或使用命令行。

## 资料所有权和恢复

选择外部目录时，只有受管课程内容、附件和元数据写到那里。默认个人资料库、示例和每个外部库的私人记录分开保存在 App 沙盒的 Application Support/Review plan/Libraries 下。不要删除容器来排查问题。更新前请使用「文件 → 完整私人备份」。

| 操作 | 包含 | 用途 |
| --- | --- | --- |
| 分享资料包 | 已纳入管理的课程、模块、相对附件及其中的原件 | 作为开放文件夹分享。分享前自行审核附件和正文中的私人信息 |
| 完整私人备份 | 上述内容、散件、收藏、掌握、备注、阅读位置、画布、回收站和更新基线 | 本地恢复与迁移。备份为未加密目录，存入受保护的位置，不进入 Git |
| 查看恢复点 | 受影响文件的操作前版本和冲突时的传入版本 | 本机核对或撤销，遇到后续修改会拒绝覆盖 |

恢复时选择整个 .reviewbackup 文件夹，先查看课次数量和私人记录范围，再确认。现有受管资料会替换，恢复前状态保存在本地恢复点。备份不含钥匙串凭据、临时授权、可重建索引或历史恢复点。

## 只让 AI 更新资料

把下面一段以及获准编辑的资料目录交给下一位 AI。不要给它私人备份、凭据或完整 App 容器。

> 先读 AGENTS.md、content/AGENTS.md、Docs/ContentEditing.md 和 Docs/Format.md。只编辑授权的课程资料文件，保留原件、所有延续条目的 UUID 及未知字段，注明来源与疑点。遇到身份不明、冲突或未知结构先停止自动合并。在项目根用 swift run review-plan validate --strict 加资料根路径校验，报告变动与结果，不改源码或个人数据。

可直接对照[资料编辑全流程](Docs/ContentEditing.md)、[格式规范](Docs/Format.md)、[公式子集](Docs/Math.md)和[独立编辑演练](Examples/Editorial)。源码仓库仅使用虚构示例。改动 content 不会被打进可执行文件，随 App 构建的是单独审核的 Examples/Starter。

## 测试与审查

~~~sh
swift test
swift run review-plan validate --strict content Examples/Starter Examples/v2
swift run -c release review-bench 1000 20
./script/verify_mac.sh
~~~

最后一项需要可运行 UI 测试的 Mac。Linux 验证需 Swift 6 及 OpenSSL 开发头文件，仅用于 Linux 下的摘要计算。Apple 平台使用系统 CryptoKit。构建应用不需要 OpenSSL、脚本渲染器或第三方服务。

- [Apple 设计研究](Docs/AppleResearch.md) · [数据架构与恢复策略](Docs/Architecture.md)
- [测试结果、设备与未验证项目](Docs/Acceptance.md)
