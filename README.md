# ReviewPlan

当前协作分支为 **0.2.0 开发版**，尚未发布。查看[本版变更](Docs/ReleaseNotes-0.2.0.txt)和[备份与恢复](Docs/Backup.md)。[0.1.2 的验收记录](Docs/Acceptance-0.1.2/README.md)仅用于追溯。

在 Mac 上阅读、整理和推演学习资料。课程是普通文件，个人学习记录单独存放。已有资料不需要登录或联网。项目只交付 Apple Silicon（arm64）版本，系统要求为 macOS 27 或更高版本，使用 SwiftUI、AppKit、TextKit、Core Text/Core Graphics、PDFKit 和 Image I/O，无外部 Swift 依赖。

![0.1 系列 macOS 27 运行截图，搜索 tram 并在对应词条上查看个人备注](Docs/Screenshots/Workspace-search.png)

[GitHub 同步与附件操作](Docs/Sync/README.md) · [历史同步验收（1.0 Build 6）](Docs/Sync/acceptance/ACCEPTANCE_MATRIX.csv) · [世界树与超级时间线](Docs/Atlas.md) · [资料视图验收](Docs/AtlasAcceptance.md) · [AI 资料编辑指南](Docs/ContentEditing.md) · [内容规范](Docs/Format.md)

[0.2.0 使用指南](Docs/Guide-0.2.0.md) · [数学](Docs/Math.md) · [英语](Docs/English.md) · [课程与学业](Docs/Academics.md) · [课堂资料和模型](Docs/Classroom.md) · [私人学习记录格式](Docs/LearningFormat.md)

## 学习工作区

[下载源码后可用的完整演练资料](Examples/Learning/README.md)包含函数讲义、数学英语、课堂字幕、课程表、评分明细与学校成绩单。

进入资料库后，从边栏或「学习」菜单切换。⌘5 打开数学，⌘6 打开英语，⌘7 打开课程与学业，⌘8 打开课堂资料。用 ⇧⌘O 查找资料和私人记录，⌘2 打开复习中心，⌘1 返回原课次。正文上点按右键可直接在工作区使用选中内容。

私人工作区、整理结果和录音只存放在本机各自的资料库里。换机请使用完整私人备份。无需登录或配置模型即可学习。可选的模型设置支持本机 LM Studio 和兼容接口，发送到外部服务前会显示本次实际请求。

## 在 Mac 上运行

**已发布版本**　下载 [ReviewPlan 0.1.1 正式版](https://github.com/airanluo-dot/ReviewPlan/releases/tag/v0.1.1) 的 DMG。打开 DMG，将左侧 ReviewPlan 拖到右侧「应用程序」文件夹。复制完成后推出镜像，从「应用程序」启动 ReviewPlan。0.1.0 可从应用内更新。使用旧编号版本的用户请手动安装一次。

![访达拖动安装](Docs/Screenshots/Installer.png)

**[软件更新](Docs/SoftwareUpdate.md)**　在「ReviewPlan → 设置 → 软件更新」选择更新渠道。默认的「正式版」只接收正式版本。「Beta 版」同时接收正式版和测试版，按版本号选最新的版本。下方可管理「自动检查」「后台下载」「闲时安装」。默认开启前两项。有新版时，点「立即更新」即可保存当前资料、安装并重新打开应用。可选的「闲时安装」只在应用退到后台满 5 分钟、没有编辑或传输任务时执行。

**从旧版升级**　请先核验完整私人备份，保存并退出旧应用。0.2.0 的口语录音需要新增麦克风权限，0.1.x 安装服务会拒绝新增权限的包，首次跨版本请手动替换应用。此前的应用文件名有空格，访达可能同时保留两个应用。启动新版并确认资料后，可移走旧的应用文件。保留原有的资料目录、应用容器及钥匙串项目。

应用使用本机临时签名，未使用 Developer ID 或公证。系统安全策略可能阻止直接打开下载的应用。此时可使用下面的源码构建方式，请保留系统安全保护。

**从访达构建**　完整解压源码后，双击「构建并打开 ReviewPlan.command」。需要带 macOS 27 SDK 的完整 Xcode 27。已验证的应用 ZIP 保存在 dist 下的新目录。详见[本地构建与签名](Docs/LocalBuild.md)。

**开发调试**　使用 Apple Silicon Mac、macOS 27 和 Xcode 27（建议稳定版 27.2）。首次使用先启动一次 Xcode 并安装所需组件。完整检出本分支或解压源码包后，在项目根执行

~~~sh
./script/build_and_run.sh --verify
~~~

也可以打开 **ReviewPlan.xcodeproj**，选择共享方案 **ReviewPlan** 和 **My Mac**，按 ⌘R。应用使用本机临时签名，适合本地构建测试。默认调试配置仅用于开发。学习真实资料时请使用 Release。完整应用使用 Xcode 工程。SwiftPM 提供核心库、资料校验工具、性能基准和测试。

- **试用示例** 会在独立资料库中复制固定的虚构示例。通过「文件 → 我的资料库」切回个人库。
- **导入资料** 复制文件或受管资料包。在空库先导入 [Examples/Starter](Examples/Starter)，选择「雅思 → 日常作息 → 词汇」，选中 commute，按 ⌘K 标记掌握、⇧⌘M 写备注。再导入 [Examples/v2](Examples/v2)，核对改名和移动，选择「应用更新」。搜索 tram，原备注应跟随 commute。新增 weekday 不继承旧进度。
- **打开资料库** 直接在选择的目录学习和编辑。若用于课件仓库，选择它的 content 目录。未标记的散件可在待整理中预览并导入为有身份的副本。先保留原始资料和私人备份，避免把程序目录当作资料根。
- **⌘F** 全局搜索。**⌥⌘B** 切换阅读和画布。**⌥⌘E** 编辑课程 Markdown。**⌥⌘F** 专注或恢复分栏。**⌘R** 手动重新扫描。多选后可批量改名、移动和移入回收站。画布的鼠标、触控板和键盘操作见 [画布说明](Docs/Canvas.md)。
- **GitHub 与同步**　按 ⌥⌘G，点「登录 GitHub」，在系统浏览器输入设备码。首次使用时请为 [ReviewPlan](https://github.com/apps/reviewplan) 选择授权仓库，再回到应用选择资料库与分支。新连接默认定期检查，按 ⇧⌘R 可立即同步。无需服务器和域名。原有认证与事件服务保留在「高级设置」中。[登录与同步说明](Docs/Sync/DeviceLogin.md)
- **[今日复习](Docs/Review.md)**　从「学习」菜单按课程、单元查看到期与逾期内容，打开历史或跳回原文。英语词条先回忆、再揭示、再评分。个人反馈不代表考试正确率。「设置 → 复习与提醒」可选择开启本机提醒。
- **同步概览**　核对云端版本和队列，检查离线可用性后再携带资料出行。普通前台编辑停下约 15 秒后安排同步，持续编辑约每分钟安排一次。服务器限流和重试退避优先。完全退出后不会继续轮询。
- **下载管理**　按 ⌥⌘J 查看任务、暂停、继续和设置并发及总速度。打开附件时按需下载，也可以保持离线。已在用、未确认或有修改的原件不能作为缓存移除。
- **检查资料更新**　原有[只读来源](Docs/GitHub.md)只在明确操作时访问 GitHub。旧来源的令牌仅用于该来源，和双向同步登录分开。导入只读资料后，如果目标本机库已连接同步，用户确认应用的改动会进入该目标库的待传队列。

资料包是可以直接选择的文件夹。日常只更新资料，不需要重建应用、手动维护索引或使用命令行。

## 按目录或时间浏览整个资料库

按 **⌘3** 打开世界树。资料库位于根部，按真实目录分枝。点击小箭头折叠或展开，双击文件夹只看该分支。双击文件可阅读正文或预览附件。捏合、滚轮和 ⌘ 加减可以缩放。大库缩远时用数字汇总，点击数字可放大查看。

![世界树在 macOS 27 上按课程、单元、课次和附件展开](Docs/Screenshots/World-tree.png)

按 **⌘4** 打开超级时间线。捏合、垂直拖动中轴或拖动下方滑块，连续改变时间间距。拥挤时，文件向左右分枝。间隔足够时，标签会靠近日期。点击顺序按钮切换新旧方向。按住 ⌘ 捏合或滚动可单独缩放整个画面。要保持位置，先选中文件再拉伸，或从该文件上开始捏合。

![20 份测试资料按时间展开，中间 12 份同刻，侧枝保留各自身份](Docs/Screenshots/Timeline-dense.png)

- 在两个视图间切换时可保留同一个文件。⌘F 查找，⌘0 适合窗口，⌘1 返回学习。详见[操作与缩放范围](Docs/Atlas.md)。
- 日期优先使用个人指定时间，然后依次为文档时间、课次时间、可核实的文件修改时间。云端未提供时间的文件仍在世界树内显示，可从「时间待补」选择实际日期。点击下栏日期可以设置或清除个人时间。散件可先导入副本，保留原件。
- [户外观察的两个版本](Examples/Chronology)展示跨时区同刻、秒级间隔、课次改名和教师订正。先导入 v1，再导入 v2，无需重建索引。

## 资料所有权和恢复

选择外部目录时，只有受管课程内容、附件和元数据写到那里。默认个人资料库、示例和每个外部库的私人记录分开保存在 App 沙盒的 Application Support/Review plan/Libraries 下。不要删除容器来排查问题。更新前请使用「文件 → 完整私人备份」。

| 操作 | 包含 | 用途 |
| --- | --- | --- |
| 导出课次 PDF | 当前课次正文、原生公式与附件名称，不含原件、私人记录或画布 | 可在 iPhone 和 iPad 离线阅读。分享前核对正文及文件名，副本不会双向同步 |
| 分享资料包 | 已纳入管理的课程、模块、相对附件及其中的原件 | 作为开放文件夹分享。分享前自行审核附件和正文中的私人信息 |
| 完整私人备份 | 上述内容、散件、收藏、掌握、备注、个人指定时间、原文件时间、阅读位置、画布、回收站、更新基线、学习工作区和私人原件 | 本地恢复与迁移。可用口令加密。存入受保护的位置，不进入 Git |
| 查看恢复点 | 受影响文件的操作前版本和冲突时的传入版本 | 本机核对或撤销，遇到后续修改会拒绝覆盖 |

在「设置 → 备份与恢复」配置自动备份、保留数量和加密，或在不替换资料库的情况下验证备份。恢复时选择加密备份文件或整个 .reviewbackup 文件夹，先查看课次数量和私人记录范围，再确认。现有受管资料会替换，恢复前状态保存在本地恢复点。备份不含钥匙串凭据、临时授权、可重建索引或历史恢复点。

## 只让 AI 更新资料

把下面一段以及获准编辑的资料目录交给下一位 AI。不要给它私人备份、凭据或完整 App 容器。

> 先读 AGENTS.md、content/AGENTS.md、Docs/ContentEditing.md 和 Docs/Format.md。只编辑授权的课程资料文件，保留原件、所有延续条目的 UUID、已有时间声明及未知字段，注明来源与疑点。遇到身份不明、冲突或未知结构先停止自动合并。在项目根用 swift run review-plan validate --strict 加资料根路径校验，报告变动与结果，不改源码或个人数据。

可直接对照[资料编辑全流程](Docs/ContentEditing.md)、[格式规范](Docs/Format.md)、[公式子集](Docs/Math.md)和[独立编辑演练](Examples/Editorial)。源码仓库仅使用虚构示例。改动 content 不会被打进可执行文件，随 App 构建的是单独审核的 Examples/Starter。

## 测试与审查

~~~sh
swift test
swift run review-plan validate --strict content Examples/Starter Examples/v2 Examples/Editorial/v1 Examples/Editorial/v2 Examples/Chronology/v1 Examples/Chronology/v2 Examples/Learning/Course
swift run -c release review-bench 1000 20
swift run -c release review-bench learning 10000 30000
swift run -c release review-bench classroom 6000
REVIEW_PLAN_MATH_BENCHMARK=1 swift test -c release --filter PlotPerformanceTests
./script/verify_mac.sh
./script/test_sync_components.sh
./script/test_sync_crash.sh
./script/test_sync_events.sh
./script/test_sync_disk.sh
./script/test_sync_ui.sh
~~~

[同步验收说明](Docs/Sync/Verification.md)列出服务、传输、性能、故障注入与真实授权联调的独立运行条件。

完整原生 UI 测试需要已解锁的 Mac。Linux 核心验证需 Swift 6、OpenSSL 和 zlib 开发头文件，用于摘要、备份和 DOCX 读取。Apple 平台使用系统 CryptoKit、CommonCrypto 和 Compression。构建应用不需要 OpenSSL、脚本渲染器或第三方服务。

- [Apple 设计研究](Docs/AppleResearch.md) · [数据架构与恢复策略](Docs/Architecture.md)
- [世界树和时间线验收](Docs/AtlasAcceptance.md) · [首版工作台验收记录](Docs/Acceptance.md) · [时间来源](Docs/TimelineDates.md)
