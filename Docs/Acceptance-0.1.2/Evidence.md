# 0.1.2 验收证据与复跑入口

验收按[本版 61 行](qa/acceptance.csv)的“要求环境”列判定。表中“证据路径”相对 CSV 所在的目录解析。每个有外部依赖的用例都保留原编号和原操作要求。[历史对照](qa/legacy.csv)只追溯规则。以下为合成数据或公开项目的代码检查，不包含真实课堂资料、设备码或密钥。

## 对应交付包的验证

- [最终 DMG 与 ZIP 工作流](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52475679745)构建自 `a0ab343`。其后只提交验收材料，不改变产品代码。最终包的 [SHA-256](evidence/SHA256SUMS.txt) 与[原生签名、分页和安装记录](evidence/mac-a0ab343.txt)可相互核对。
- [完整 Mac 回归](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52451066120)基于 `c5b6f41`，通过后按改动范围追加了连接界面、备份保护、升级数据延续和 PDF 的定向验收。没有把多次运行的测试数相加。早期失败及对应修正保留在后面的记录中。
- [最终原生组件](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52475648038)在 `10c17e3` 上实测。该提交至最终安装包之间只调整了打包器、检查和 CI 验证步骤，主程序与核心源文件完全一致。

## 本机记录

| 证据 | 对应用例与解释 |
| --- | --- |
| [Swift 测试名和耗时](evidence/swift.txt) | D1、D2、D3、D5、O1 对应 CloudConnectionRecoveryTests、ScopeTransitionTests、CloudDiscoveryTests。D4、O6 对应 ReviewEventTests、ReviewStudyTests。O5 对应 BackupAutomationTests 与旧格式回归。O7 对应 MathSyntaxTests、MathTypesetterTests 和 ReadingTests。仅编译进入 Linux 的测试计入本机统计。 |
| [调度与原件测量](evidence/measurements.txt) | O2 至 O4。虚拟时钟模拟 7 次编辑。调用次数由 MemoryRemote 记录，不能折算为 GitHub 账单或物理网络时延。2 GiB 流式夹具只检查本地字节、限额、指针和去重。 |
| [进程中断检查](evidence/recovery.txt) | 集成中的 Linux 副本。SIGKILL 覆盖提交前后、回滚、下载、逐出、确认、复习、交叉编辑及迁移。两个写入竞态分别检查独立块都能写入和同块只接受一个版本。没有做物理断电试验。 |
| [服务及协议检查](evidence/contracts.txt) | O9。Node 24.24.0 在隔离目录运行本地 HTTPS、事件、重放和授权回归。Swift 生成的两组快照交给 Python 校验器检查 7 份模式、OpenAPI、样例与反例。 |
| [打包与校验](evidence/build.txt) | D6、O8、O10。三组 Xcode 配置与 plist、更新版本、授权白名单、合成 Mach-O 头、通知文件、拒绝公证后不装订。Linux 优化构建只生成 CLI 和基准工具。 |

本机完整 Release 回归对应 99e532a，合计 547 项。4c15c3b 细化了图谱搜索与画布专注菜单、缩放边界，并修正手动将 LFS 转为普通 Git 时的跨存储去重。之前的 Debug 和定向测试没有重复计数。

在模拟网络尚未应答时连续保存 60 次 100 KB 正文，开启 `REVIEWPLAN_CHECK_LATENCY=1` 的 Release 首轮 P95 为 331.96 毫秒，未达到仓库 100 毫秒门槛。减少无标记行的重复处理，保留原 UTF-16 边界，较长的原正文沿用有前置核对的增量提交。没有取消事务、摘要或落盘校验。在 99e532a 同样使用普通工作盘复测，P95 为 65.99 毫秒。详见原始毫秒样本。这里测量的是本机保存，不是联网提交。

### 大库检索与延迟复核

[实测样本](evidence/index-release.txt)保留两轮相同生成器、相同查询序列的数据。两次测量均在 Linux 云环境进行，机器负载可能不同，不能据此推断 Mac 的绝对帧率或响应时间。

| 10,000 个课次、150,000 个内容块 | 每次检索时转换 | 复用有上限的折叠文本 |
| --- | ---: | ---: |
| 首次扫描 | 14.91 秒 | 20.84 秒 |
| 搜索中位数 | 9,710 毫秒 | 131 毫秒 |
| 搜索 P95 | 12,688 毫秒 | 169 毫秒 |
| 峰值常驻内存 | 353 MiB | 411 MiB |
| 单模块正文更新后重新解析与重建索引数 | 1 / 1 | 1 / 1 |

1b51c4a 的 Release 复核中，237 项 XCTest 均通过，311 项 Swift Testing 中只有额外开启的 `saveWhileNetworkIsWaiting` 延迟门槛未通过。该轮 P95 为 110.08 毫秒。保留相同构建、相同门槛独立复测三轮，分别为 73.57、62.09 和 74.83 毫秒。四轮合计 240 次，P95 为 79.59 毫秒，最大 234.45 毫秒，6 次超过 100 毫秒。单轮存在波动，未以合并统计覆盖超标记录。

## 诊断与修正

- 单个仓库首次返回 502 时，已有传输层会自动重试并成功。改用单库 404 验证错误隔离和用户发起的单项重试，另外保留全局认证、分页和限流失败场景。
- Linux 的排他安装先创建目标硬链接，原来要等 writer 销毁才移除临时名。保持 writer 存活时，正常文件会被判断为多链接对象。改为文件身份复核后立即移除临时名。原测试 `onlyUnownedNonRecoverableCacheCanBeReclaimed` 与链接保护断言均保留。
- 首次导出协议夹具时路径不满足保护条件，拒绝写入。改用 `.build/WireContracts/<UUID>`，不放宽目录保护。
- 真正无分支仓库缺少可作为 CAS 条件的父提交。初次 Contents 请求不带覆盖用的 SHA，前后复核授权、分支、清单与根提交。若第三方抢先写入了其他文件，GitHub 可能已将清单附在其提交之后。客户端会停止连接，保留远端现场供核对。

## 原生检查

[首次验证](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52441121378) 对应 fcef488，GitHub 多次未能分配托管运行器，在任何步骤执行前取消。[主验证重试](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52443451248) 对应 4c15c3b。[首次附加检查](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52442179323) 同样未分配到运行器。[原生附加重试](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52447365316) 对应 99e532a。只使用公开仓库标准 xcode-27 运行器。以实际完成的步骤和产物作为证据。队列、语法解析、测试框架编译和历史截图都不算运行通过。

本次 4c15c3b 的原生 UI 步骤成功，以下是运行器上传的合成资料截图。截图只用于核对所示状态，不能替代交互断言或人工辅助功能检查。

[设置分组](evidence/settings.png) · [窄窗阅读](evidence/reading-narrow.png) · [备份恢复预览](evidence/restore-preview.png) · [浅色公式](evidence/math-light.png) · [深色公式](evidence/math-dark.png) · [窄窗公式横向滚动](evidence/math-narrow-end.png)

- D2 至 D5、O1、O3 在 `CloudWorkspaceTests`、`NativeSyncTests` 和 `ReviewPresentationTests` 运行。按表中“条件与操作”逐项核对，尤其是两账号、失效预览和未确认原件。
- O2 在 `CloudConcurrencyTests` 中检查手动退出、取消、重开和两个本机窗口的模拟远端。另测等待超过 45 秒、低电量、系统终止，保留队列并记录每次调度的时间。
- O5 用隔离库读取旧备份、错过一天后补做，模拟保留第 8 份失败。另行锁定测试钥匙串验证加密失败不降级。在第二台设备仅持口令恢复，核对 UUID、数据摘要和未绑定状态，参见[备份说明](../Backup.md)。
- O6 至 O8 在 `StudyFlowTests`、`AtlasFlowTests`、`MathNativeTests` 和 `ReadingPDFTests` 中检查。手工复核系统通知开关、跨天、更改时区、中文输入法、分屏、VoiceOver、深浅外观和减少透明度。向隔离设备传送分享包和 PDF 核对正文、分页与私人内容排除情况。
- D6 与 O10 检查主应用和安装服务、解包前后版本及权限。按[更新说明](../SoftwareUpdate.md)在隔离目录执行前台、Beta、手动、闲时和失败回退，不替换正在使用的应用。Developer ID、更新清单私钥和 Apple 公证配置是独立条件。

## 真实联调的证据边界

当前没有专用于本次验收的账户、私库写入许可、真实 LFS 预算、第二台实体 Mac 或自定义事件服务。访问公开代码仓库不代表获准操作任何学习资料库。按[沙盒指南](../Sync/Sandbox.md)使用授权合成库，分别依照 CSV 原操作复跑。模拟成绩不转写为真实环境通过。

- AUTH、VAULT、PRIVACY、O1-2 和 O9-1 从真实设备登录到安装授权、仓库发现、受控建库、令牌续期与撤权。授权范围外不得探测。可见性试验只用获准的专用库。
- SYNC、MERGE、INBOX 和 O9-2 从相同的初始版本开两个隔离库，在表中对应写入点注入响应丢失或竞争，保留提交、批次和回执关联，禁止强制更新或修改分支保护。
- ASSET 和 PERF-03 先核对套餐及预算，按表验证 Git、LFS、下载、断点、转换和唯一身份。EVENT-04 需要独立配置的 Webhook 回调与自定义事件服务，事件到达后重新核对权限和远端版本。
- PERF-04 以相同小文本和网络在两台对时的 Mac 上对照 0.1.1 与 0.1.2。前台停笔和持续编辑各采样 10 轮，记录保存、首次调度、提交确认、另一端可见四个时刻和请求、失败、重试数。分别报告成功数、中位数和最慢值，后台、省电、冲突、断网、限流另列。当前真实双机样本为 0。

## 菜单和 PDF 的实测截图

[原生复测 c5b6f41](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52451066120) 对应用测试包。菜单截图来自当前菜单对象，未截取桌面。测试包使用隔离名称 ReviewPlan Tests，正式构建产品名仍为 ReviewPlan。

| 当前状态 | 实际看到的操作 |
| --- | --- |
| [应用菜单](evidence/32-menu-update.png) | “检查软件更新”不带省略号 |
| [欢迎页无选区](evidence/01-menu-no-selection.png) | 学习菜单固定项均在原位置并置灰 |
| [阅读已收藏块](evidence/02-menu-favorite.png) | “取消收藏”“切换到画布”“专注阅读”。“新建课程…”“重命名课次…”保留省略号，“移入回收站”不带省略号 |
| [画布](evidence/42-menu-board.png) | “专注画布”“切换到阅读”，文字缩放置灰并让出共享按键 |
| [折叠的世界树分支](evidence/82-menu-folded.png) | “展开所选分支”，时间轴命令留在原位并置灰 |

[英语复习](evidence/08-review-vocabulary.png)截图显示两词三次，拍摄时还没点击手动掌握。重复事件和手动掌握数由 ReviewStudyTests 另行核对。

首轮 PDFKit 回读缺少两个预期片段。修正后使用 TextKit 提供换行和基线，普通文字由 Core Text 输出，附带公式的行保留原生矢量绘制。在 PDFKit 中核对了 130 行中文及页末文字。逐页检查了[第 1 页和分段公式](evidence/reading-pdf-1.png)、[第 2 页](evidence/reading-pdf-2.png)、[第 3 页](evidence/reading-pdf-3.png)、[第 4 页和附件清单](evidence/reading-pdf-4.png)。这不是移动端双向同步功能。

## 原生运行与故障证据

| 基线和记录 | 直接观察 |
| --- | --- |
| [4c15c3b](evidence/mac-4c15c3b.txt) | Release、权限、启动、窗口命令和原生复习流程通过。PDF 回读首次失败，后续修正。 |
| [99e532a](evidence/mac-99e532a.txt) | 123 个中断点与两组写入竞争通过。APFS 的 4 种 ENOSPC 注入恢复成功。FSEvents、书签、离线退出重开、冲突与收件箱通过。0.1.1 到 0.1.2 前台更新、模拟拒绝启动回退、手动、Beta 和 5 分钟闲时流程均成功。虚拟机没有产生中文输入法标记，IME 实际操作跳过，TextKit 模拟组合通过。 |
| [c5b6f41](evidence/mac-c5b6f41.txt) | macOS 27.0.1、Xcode 27.2、Apple M1 虚拟机。核心步骤和固定提交的公开示例检查通过。Swift Testing 报告覆盖 439 项，真实 GitHub 沙盒按默认保护跳过。原生 UI 执行 29 项，通过 28 项，另一个需非 CI 联网授权的外链下载用例跳过。主包和内嵌服务均为 0.1.2，arm64。压缩前、解包后通过检查并实际启动。 |
| [f523c59](evidence/mac-f523c59.txt) | [复测](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52454571762)中，选库、禁用私人状态的分支、预览返回、暂停恢复、公开确认 3 项原生交互测试全部通过。钥匙串不可交互错误注入通过。虚拟机 Vision 读取不可靠，另有一个附件场景检测到数据变化，分别保留诊断记录。 |
| [CLI 与 LFS](evidence/attachments.txt) | 144,834,560 字节的合成文件可读。残缺 UTF-8、空字节、符号链接和原件丢失均被拒绝，文件字节、身份和日期未改变。离线 Git LFS 3.6.1 对合成原件生成的标准指针与两份快照逐字节吻合。 |

在双窗口、两个隔离目录和模拟传输的一次验证中，保存到界面结束等待约 17.14 秒，另一窗口显示约 56.36 秒。该结果不代表真实网络提交回执，不计入双 Mac 性能样本。

组件验证优先用系统 Vision。仅在 GitHub 托管的合成界面测试中，系统识别不可用时使用哈希固定的 RapidOCR 和 ONNX Runtime 在运行器上直接读取测试 PNG。截图不发送给在线识别服务。GitHub 工作流会保留合成截图 7 天，应用、安装包和更新包均不包含识别器或 Python 环境。原生组件与选库复测可分别用 `./script/test_sync_components.sh`、`./script/verify_mac.sh probes panels` 运行。

## 安装包

[756c7c7 的安装演练](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52464078600)使用标准 Apple Silicon 运行器。构建、拖动到隔离的 Applications 文件夹和[首次启动](evidence/launch.png)均使用测试副本。可查看[安装窗口](evidence/installer.png)和[文件摘要](evidence/SHA256SUMS.txt)。主程序和安装服务分别为 `io.github.airanluo-dot.ReviewPlan` 和 `io.github.airanluo-dot.ReviewPlan.UpdateInstaller`，两者版本均为 0.1.2、最低系统 27.0、单架构 arm64。

安装包使用本机临时签名。没有发布凭据时不会生成能被正式更新器接受的签名清单。此处 ZIP 是已核对的应用副本，非正式更新推送。本次没有创建发布标签、Release、Developer ID 签名或公证记录。

## 同步界面记录

[范围内尚无私人变更](evidence/scope-empty.png) · [收缩共享范围时的队列和历史提醒](evidence/scope-exclusions.png) · [只读库中的复习记录](evidence/review-readonly.png) · [额度不足时保留待传原件](evidence/quota-assets.png)

首次选库测试点击下方开关时进入了预览。预览按钮现已放在独立底栏。选中仓库后，表单会定位到当前分支。f523c59 已在同一 Mac 窗口尺寸验证了重新点选、刷新和切换清单策略。组件截图来自合成测试目录。原生窗口文字识别与真实鼠标、键盘交互分开记载。

[756c7c7 演练日志](evidence/mac-756c7c7.txt)记录了安装后身份检查和真实 45 秒等待超时的退出测试。手动、Beta、闲时三种流程均在更新并重开后再次读取外部书签、目录身份、正文与私人记录、偏好、确认基线和仅存的一笔待传编号。闲时更新等待 300.98 秒。使用当前代码与两种版本元数据构建独立测试宿主，模拟服务及真实安装交换均限定在本次新建的沙盒，未替换用户安装。[脚本说明](../SoftwareUpdate.md)

## 界面与分享复核

[75ac502 原生取证](evidence/mac-75ac502.txt)先解决托管机器的图像识别与测试数据竞争问题。保留的失败来自行内公式两侧的中文提取。文本和矢量公式分开绘制后，[c9516df 的原生组件验证](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52474411101)共 23 项全部通过，详见[测试名、识别途径和耗时](evidence/mac-c9516df.txt)。

- 先在发送端写完阅读位置，再构造传输中的不可变版本。接收端展示[已校验 2/3](evidence/offline-2.png)和[完整 3/3](evidence/offline-3.png)。断网、缺件时拒绝完整导出。分享包中的三份字节逐一核对，未携带个人备注或改变原待传队列。
- [复习前](evidence/review-new.png) · [已确认](evidence/review-saved.png) · [离线](evidence/review-offline.png) · [暂停](evidence/review-paused.png) · [断开](evidence/review-disconnected.png) · [需授权](evidence/review-authorization.png) · [只读](evidence/review-readonly.png) · [失败](evidence/review-failure.png)。只有对应事件有依据时才显示确认。
- [行内公式与附件清单](evidence/mixed-pdf.png)来自隔离的 Mac PDFKit 回读。静态副本没有自动同步能力。未进行真实 iPhone 或 iPad 硬件试读，不以此声明移动端兼容性认证。
- [本地打包器的 10 项检查](evidence/packaging.txt)包括不接受未获公证的结果、映像检查失败后只推出本次挂载，以及工程与包版本一致性。这些检查不是公证记录。


[10c17e3 最后一次组件检查](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52475648038)在原生窗口上核对 23 个场景，全部通过。[记录](evidence/mac-10c17e3.txt)中列出每个合成界面的识别方式。分享模块会把自动生成、无法在静态副本中点击的链接转换成文末清单的编号，保留自定义正文。已检查编号、公式前后中文、附件名、公开文件内容、私人记录排除和导出前后队列。
