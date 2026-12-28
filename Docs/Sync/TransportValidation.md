# 同步传输与下载器验收记录

2026 年 12 月 28 日，本机时区 UTC+8。环境为 Apple M5 Max、64 GiB、arm64、macOS 27.3（26C62）、Xcode 27.3（27C47）、Swift 6.4.4、Git 2.54.0、Git LFS 3.8.1。所有课程、文件内容及账号均为合成测试数据。公开联网检查只取免登录的测试资料。认证用例、原生 App 交互和模拟 GitHub 条件写入的证据分别列出。

## 结果口径

[传输及文件测试目录](../../Tests/SyncTests/CloudTransport) 含 85 个独立 Swift Testing 用例。离线用例分两批验证，先通过 56 个，后增加 13 个会话、限流和任务来源用例并通过。回环 TLS 和官方 Git LFS 另通过 14 个。真实公网直链和超大 TXT 先前已在各自条件下通过。最后一轮只用隔离环境，没有重新连接公网。Swift Testing 汇总行包含跳过用例，以下按单个用例的通过记录统计。所有日志文件名均相对于本机受忽略的 `.evidence/Sync/`。

| 运行方式 | 实际结果 | 证据 |
| --- | --- | --- |
| `./script/test_sync.sh CloudTransport` | 新增会话场景之前执行，56 过，16 项专用环境跳过，退出 0 | `transport-offline-reviewed.log`、`transport-offline-postformat.log` |
| `./script/test_sync.sh CloudTransport --filter "DownloadPurposeTests\|CloudSessionTests\|CloudCooldownTests"` | 6 个会话和预算竞态、3 个任务来源与恢复、4 个账号冷却持久化场景均通过，退出 0 | `transport-session-cooldown-merged.log` |
| 另启动两个独立 Swift 进程复查同一冷却记录 | 模拟另一个库在重启后发起请求，四条通路均遵守原截止，另账号与另配置不受影响 | `transport-cooldown-process.log`、`transport-cooldown-process-final.log` |
| `./script/test_cloud_transport.sh` | 新增多任务、单流续传、临时授权和跳转后，13 个回环 TLS 场景与 1 个官方 Git LFS 互操作全部通过 | `transport-tls-reviewed.log` |
| `./script/test_cloud_transport.sh --near-limit` | 13 个回环 TLS 场景，加 1 个官方 Git LFS 回传后原生重读场景，退出 0 | `transport-near-limit-multitask.log` |
| `./script/test_cloud_transport.sh --crash` | 每轮强制终止四个子进程，再启动独立进程抢占和恢复，两次复核均符合预期。下方数据取自首轮通过记录 | `transport-sigkill-final.log`、`transport-sigkill-reviewed.log` |
| `swift test --scratch-path .build/transport-post --filter "GitHubTests\|GitHubLibraryTests" --skip testKeychainOnAnIsolatedSource` | 旧只读更新及资料库 10 个离线回归通过，未读写钥匙串 | `transport-legacy-reviewed.log` |
| `./script/test_cloud_transport.sh` 连跑 3 次 | 每次都走 132 MiB 级 PUT、verify、重复申请、GET、Git LFS 与故障测试，失败 0/3 | `transport-repeat.log`、`transport-132m-1.log` 至 `transport-132m-3.log` |
| `REVIEWPLAN_LARGE_TEXT=1 ./script/test_sync.sh CloudTransport --filter LargeFilesTextTests` | 超大 TXT 和分块边界均过，后者与默认套件重复，退出 0 | `transport-large-text.log` |
| `REVIEWPLAN_PUBLIC_LINK_SMOKE=1 ./script/test_sync.sh CloudTransport --filter PublicLinkSmokeTests` | 真实公网 TLS、一份独立 JSON、SHA-256、隔离属性通过。两次有效响应分别有 296 和 254 字节，退出 0 | `transport-link-live.log`、`transport-link-live-final.log` |
| `./script/test_public_source.sh` | 旧只读 GitHub 来源实取固定提交的 15 文件、30 实体、6496 字节，逐字节与合成示例核对，无令牌及远端写入 | `public-read-retry.log` |
| `swift test --scratch-path .build/transport-actual --filter StudyStoreTests` | 84 个回归项，82 过，CI 专用 GitHub 读取和单独开启的旧钥匙串检查跳过，0 失败，退出 0 | `transport-store-final.log` |
| `./script/test_cloud_transport_preview.sh` | 编译真实附件视图并调用原生加载器，退出 0 | `transport-preview-final.log` |
| `./script/test_cloud_transport_cli.sh` | 旧示例严格校验有效。正例与四个负例均符合预期，退出 0 | `transport-cli.log` |
| 编译 ReviewPlan 共享方案 | Debug、Release 在 arm64 的 Xcode 构建退出 0。新下载页的两个 XCUITest 已编译，屏幕锁定时未操作 GUI | `transport-final-app-debug.log`、`transport-final-app-release.log`、`transport-release-last.log`、`transport-ui-test-build.log` |
| `./script/test_cloud_transport_reference.sh <DropSpace检出目录>` | 原 Windows 下载引擎 C# 源码与原始 DownloadTail 场景、新增分段和并发对照，均在这台 Mac 的 .NET 10.0.405 运行通过 | `transport-windows-repeat.log`、`transport-reference-budget.log` |

直接公开下载的实测使用 Google 公网服务的 example.org 示例查询，不需要账号或密钥。本机部分常用域名被网络环境映射到 198.18.0.0/15 保留网段，程序按策略停止这种连接。实测通过的公开来源为具有匹配 TLS 证书的公网地址。本次未更改系统网络设置。

## Windows 功能对照

对照基线为 [DropSpace 的下载实现](https://github.com/airanluo-dot/DropSpace/tree/762419298d939f7a2584fac7dfa941e5ec52ef2a/src/DropSpace.Infrastructure/Downloads) 及其[原始 DownloadTail 用例](https://github.com/airanluo-dot/DropSpace/tree/762419298d939f7a2584fac7dfa941e5ec52ef2a/tests/DropSpace.DownloadTail)。包含早期 NovaClip 算法的许可和版权说明位于 [ThirdParty](ThirdParty)。参考脚本将固定提交中的原始 C# 文件只读提取到 .build，在 macOS 上编译独立测试，未开发新客户端，未运行 Windows 系统或 WinUI，未改动 DropSpace 工作树。

| 能力及 Windows 对照 | ReviewPlan 原生实现 | 实测 |
| --- | --- | --- |
| 探测与分段，ParallelHttpFileDownloader | AcceleratedDownload、CloudWire | Git 与 LFS 各取 12,583,091 字节，共用四路读取。强 ETag 和精确 Content-Range 才允许组装。合法完整 200 复用原请求。弱 ETag、区间不符、表示变化回退到单流。 |
| 并发控制，DownloadConnectionBudget、DownloadTransferBudget | DownloadBudget、DownloadConcurrency | 动态从 1 路扩到 8 路，达到峰值 8。单独验证降上限等待、跨任务公平、取消、过期、不泄漏许可和每账户并发。 |
| 动态调度，AdaptiveDownloadScheduler | DownloadRangeLedger、DownloadRangePlan | 对照场景均为 16,777,219 字节，末尾 128 KiB 降至每 100 ms 发送 1 KiB。C# 两次分别在 16,758,641、16,758,787 处接管，原生在 16,758,787 处接管，原生耗时 0.351 s。未要求两种运行时每个字节的调度时间完全相同。 |
| 限流与重试，RetryExecutor、DownloadConcurrencyController | CloudRequestBudget、DownloadRetry | 原引擎与原生都在拒绝超过 4 并发的服务器前完成。原生收到 12 次 429 后自动降低并发并验证完整原件。300 秒长冷却立即阻止后续请求。还测了 403、主额度重置、x-poll-interval、断流和临时 action 过期。 |
| 带宽共享，DownloadBandwidthLimiter | DownloadBandwidth、DownloadFlow | 4 MiB/s 下下载 12,583,091 字节，3 次为 2.937、2.939、2.934 s。限速中取消在这三次分别用时约 4.2、2.8、3.5 ms。 |
| 稀疏暂存与安全续传，RangeDownloadFile、VerifiedDownloadAssembly | DownloadRangeFile、DownloadStaging | 取消后保留 1,572,864 字节，重开后重新探测 1 字节，只再请求 11,010,227 字节。收据不含 URL、签名或请求头。错误 SHA、被替换临时文件、错误长度、软硬链接均不会发布。 |
| 下载任务持久化，DownloadManager、DownloadTaskRepository | DownloadHistory、DownloadOwner、PublicDownloads | 逐任务暂停、继续、取消、重试、切账号冻结、任务标识和原件分离、损坏记录隔离、跨进程锁、发布后中断再核对、清理失败保留归属和重试。50 条终态分页始终保留未完成项。 |
| 自选目录与文件名，OutputReservationService | DownloadLinkSheet、PublicFolder | 用户明确输入链接，按公网 IP 和原域名验证 HTTPS。不发送其他来源身份信息。安全范围书签锁定目标，重名自增，隔离属性写好后才排他发布，清除历史不会删除下载件。 |
| 客户端显示与控制，DownloadPanel | CloudDownloadSettings、DownloadObservation | 设置与下载页已通过 SwiftUI 原生构建。下载操作与中断由实际服务和夹具执行。原生通用回归日志中大图跳转/缩放及 PDF 翻页两个场景分别通过。此处不据此推断所有 UI 测试通过。 |

## 排队、换账号与重新打开来源

[会话用例](../../Tests/SyncTests/CloudTransport/CloudSessionTests.swift) 采用合成账号和可控制的传输回调。先占满同一账户的 4 个读、1 个写或 2 个 LFS 请求许可，再等待实际队列中出现待发请求。排队时获取旧凭据的次数为 0。释放许可后，当前登录中的读取使用更新后的凭据。退出、切号和更换认证配置的三组等待请求都没有发往服务端。每分钟预算耗尽时不再获取令牌，刷新过程中出现的新冷却也能拦下请求。

对已获取的 LFS 签名，又分别模拟了 Batch 返回后退出、探测完成后切号、收到最后一块数据时退出、上传或验证前切号、暂停后登录过期。存储域名只收到该动作允许的请求头。失效请求未交付文件，暂停后没有重用旧授权。以上是离线的身份边界验证，未读写真实钥匙串或向 GitHub 发送认证请求。

[来源用例](../../Tests/SyncTests/CloudTransport/DownloadPurposeTests.swift) 在新建的私有测试目录重开旧版记录，并核对七类暂停中断的来源。当前进程没有运行中的任务时，“回到来源”只解除用户暂停，保留原始任务编号、已收字节和必要的附件或回收站 UUID。其他账户、无关任务编号、仍有执行者或已结束的任务都不能使用该操作。未实际发起下载时，列表不会显示已排队。

[账号冷却用例](../../Tests/SyncTests/CloudTransport/CloudCooldownTests.swift) 将两个测试进程隔离在同一个随机临时目录。第一进程收到模拟 429 和 93 秒 Retry-After，结束后换第二进程、另一资料库。测试时钟推进到第 25 秒，API 读取、写入、LFS、已签分片均被拦下。第 93 秒放行并清除过期记录。账户和测试配置各自隔离。另验证了最后一次成功耗尽主额度、403、503、并发写入取较晚截止、临时存储失败后补记及异常文件拒绝。没有读取用户偏好，也未实际等待 93 秒或请求 GitHub。

HTTP 200 也可能带有限流错误。在模拟 GraphQL 的 RATE_LIMITED 和 LFS Batch 的单对象 429 时，客户端分别保留了服务给出的 172 秒和 151 秒等待时间。重新创建调度器，在两次截止前各 1 秒检查，均未发出请求。

## 同一任务、多个调用与进程中断

使用[对照程序](../../script/test_cloud_transport_compare.cs)调用原始 C# 下载引擎。复核脚本仅替换临时目录中的测试入口。Swift 端由[回环服务器](../../script/test_cloud_transport_server.py)提供带独立权限头的 HTTPS 响应。两者的网络栈、协议和测试资料内容不同，比较重点是分区、总预算、最终收到的字节及任务状态。

| 对照项 | 复核结果 |
| --- | --- |
| HttpByteRangePlanner | 从 1 字节到 5 GiB，6 种长度 × 10 种连接数，逐条序列化所有分段的起止位置。两边端点清单 SHA-256 同为 `3b462370c766e2baeb9e64b5e2cbdf857831a368090bb55158a741d05190fbdc`。 |
| DownloadTransferBudget、DownloadConnectionBudget、DownloadBandwidthLimiter | 两个文件合计 29,360,310 B，共用 6 MiB/s，第三个排队后取消。原始 C# 用时 4.653 秒，Swift 4.617 秒，连接峰值均为 3，完成后任务和连接许可全部归还。Swift 另在传输中配置独立的测试调度器，确认其不会关闭共享限速。 |
| DownloadManager、DownloadTaskRepository | 相同授权范围的 6 个并发请求只触发 1 次 Batch、1 字节探测和 1 份原件。首个请求和一个跟随请求被单独取消。一个目标被其他写入者占用后保持原样。其余三个请求成功，两个同名目标只安装一次，两个不同目标的 inode 各自独立。 |
| Pause、Resume 与授权 | 同时暂停两个 LFS 原件后，同账号另一个资料库能继续下载。旧授权主动撤销并过期，再恢复原来的两个任务。三个任务合计申请 5 份授权，旧授权复用次数为 0。公开直链也测试了同一路径同一 ETag 下换签后内容不同，只收到新链接的字节。 |
| HttpRangeDownloader 顺序前缀 | 1,048,673 B 原件首次从 200 收到 196,608 B，中断后重新探测 1 B，只补余下 852,065 B。错误 Content-Range 及非预期内容编码均拒绝。手动直链也测试了单流转续传。 |
| DownloadRequestPolicy | 对携带 API bearer、Batch Basic、签名分片头的请求分别返回同源 302、308、307。接收跳转的陷阱路径未收到请求。另测了替换只读凭证、私网地址、错误用户、同 inode 修改和暂存目录替换。认证交换 POST 和事件订阅 SSE 独立执行。文档外部链接交给系统浏览器，不触发应用下载。 |

[强制终止脚本](../../script/test_cloud_transport_crash.py) 只终止自己刚创建的四个[原生测试子进程](../../script/test_cloud_transport_crash.swift)。在分片响应尚未结束且已有落盘收据时发送 SIGKILL，每个退出码均为 -9。再次启动全新进程，重新申请只在本次连接有效的授权，连接上限由 3 改为 5。每个任务复用原任务 ID，最终 SHA-256 均与 16,777,219 B 的原件一致，额外探测各 1 B。抢占同一任务的第二进程在 Batch 前被挡住。

| 杀进程后的人为变化 | 收据进度 B | 可信保留 B | 重新取得 B |
| --- | ---: | ---: | ---: |
| 不修改 | 6,881,280 | 6,881,280 | 9,895,939 |
| 原地修改 1 字节，文件号和长度不变 | 6,881,280 | 4,587,520 | 12,189,699 |
| 收据被替换为 1 MiB 的异常记录 | 6,881,280 | 0 | 16,777,219 |
| 服务端更改强 ETag | 6,881,280 | 0 | 16,777,219 |

首轮强制终止发现探测文件在中断后残留，现于分片启动前清理，重新验证后暂存目录只剩完整原件。各次终止进程时的字节数可能有少量波动。脚本按当次落盘数据独立计算应补区间，核对最终文件并检查任务锁已释放。未模拟硬件断电或磁盘控制器故障。

## 文件、资源和恢复

- **接近 2 GiB**。在隔离 TLS 服务器，以 2,147,483,647 字节的合成原件验证本机上传、服务 SHA-256 核对、重复申请免 PUT、并行下载与重读。最新复测原生处理用时 11.275 秒，Batch 3 次、PUT 1 次、verify 1 次。运行测试的 Swift 进程峰值从 34,504,704 B 增至 141,180,928 B。服务实际发出 2,147,483,648 B，含 1 B 探测，原件覆盖 2,147,483,647 B。客户端最终摘要与原件一致。数字不代表公网速度或 GitHub 套餐额度。
- **132 MiB 重复验证**。每次原件 138,412,145 B，三次均一次 PUT、一次 verify。峰值 RSS 分别为 94,666,752、95,371,264、94,093,312 B。测量口径为进程内 getrusage(RUSAGE_SELF) 的 ru_maxrss，含 Swift 测试运行时，未计入独立的 Python 服务、Git LFS 进程或编译器。
- **实际 Git 工具**。临时裸 Git 仓库和服务只包含合成文件。原生写入指针与带空格、中文和方括号的精确属性规则，官方 git-lfs 严格核对指针，再 clone、pull、逐字节 cmp 和 fsck。官方工具另推入一个 44 B 原件，ReviewPlan 再次取回并核对。测试使用独立 HOME、临时 CA 与明确证书信任，未关闭 TLS、未安装系统根证书、未执行真实仓库的钩子。
- **超过旧 128 MiB 边界**。135,266,348 字节 WAV 以磁盘引用进入预览、归类、导出、恢复，SHA-256 与源时间一致。多字节 TXT 为 273,422,223 B，原件摘要和 UTF-8 验证耗时 1.409 s，包含实际导入、分享导出和重读在内共 7.612 s。测试进程峰值起始为 42,270,720 B，校验后为 44,548,096 B，导出后为 48,365,568 B。2、3、4 字节 UTF-8 跨块、截断、无效编码、NUL 和中途写入均有检查。
- **只读 CLI**。对 144,834,560 字节中文附件运行真实 validate，合法版本退出 0，截断 UTF-8、NUL、符号链接和缺失原件各退出 1。每次执行前后独立比较文件名集合、inode、大小、权限、纳秒修改/状态变更时间和 SHA-256，均未发生写入。
- **原生预览**。PDFKit 读取 2 页，AVAudioPlayer 读取 135,266,348 字节的静音测试音频并识别时长，未启动播放。Image I/O 读到 32×16 缩略图。9,437,292 B 的 UTF-8 长文本通过 37 页重建原摘要。目录外文件、链接、内容变化、伪播放列表、LFS 指针和外部 URL 均拒绝。
- **曾发现并修复的偏差**。最初限速在传输尾部漏算已入队字节，约 1.8 s 即返回。增加最终等待和可取消的合并计费后已重测。早期 macOS 同步读取循环累积临时 Data，改用 768 KiB 原生复用缓冲和分块释放。首次近上限复测的服务统计只计算完整响应，未计入慢尾接管前已经送达的前缀。现同时统计传输字节及去重区间，并始终核对最终长度和 SHA-256。

## 重现

在 ReviewPlan 工程根目录运行。需要 macOS 27、Apple Silicon、完整 Xcode 27、Python 3、OpenSSL、Git 和[官方 Git LFS](https://github.com/git-lfs/git-lfs/releases/tag/v3.8.1)。参考测试另需 [.NET 10 SDK](https://dotnet.microsoft.com/en-us/download/dotnet/10.0) 和指定提交可读取的 DropSpace 检出目录。常规构建、App 运行及 GitHub 同步不依赖 git-lfs、Python 或 .NET。测试临时文件位于受控测试目录内。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./script/test_sync.sh CloudTransport
./script/test_sync.sh CloudTransport --filter "DownloadPurposeTests|CloudSessionTests|CloudCooldownTests"
(
  export REVIEWPLAN_COOLDOWN_TEST_ID="$(uuidgen)"
  REVIEWPLAN_COOLDOWN_TEST_PASS=write ./script/test_sync.sh CloudTransport --skip-build --filter retryAfterSurvivesAColdRestartAndAnotherLibrary
  REVIEWPLAN_COOLDOWN_TEST_PASS=read ./script/test_sync.sh CloudTransport --skip-build --filter retryAfterSurvivesAColdRestartAndAnotherLibrary
)
REVIEWPLAN_LARGE_TEXT=1 ./script/test_sync.sh CloudTransport --filter LargeFilesTextTests
./script/test_cloud_transport_cli.sh
./script/test_cloud_transport_preview.sh
./script/test_cloud_transport.sh
./script/test_cloud_transport.sh --near-limit
./script/test_cloud_transport.sh --crash
./script/test_cloud_transport_reference.sh "$DROPSPACE_CHECKOUT"
REVIEWPLAN_PUBLIC_LINK_SMOKE=1 ./script/test_sync.sh CloudTransport --filter PublicLinkSmokeTests
swift test --scratch-path .build/transport-actual --filter StudyStoreTests
xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS,arch=arm64' -configuration Debug -derivedDataPath .build/transport-app -quiet build
xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS,arch=arm64' -configuration Release -derivedDataPath .build/transport-app -quiet build
```

## 下载页的原生交互复核

[CloudDownloadTests.swift](../../UITests/CloudDownloadTests.swift) 使用独立测试配置。解锁后已实际运行 ⌥⌘J 打开、拒绝不安全输入、取消和重新打开清空输入，退出 0。中文输入法改变了原测试网址的标点，最终点击用例使用纯数字不安全输入。标准 IPv4、IPv6 和十进制回环网址另由原生解析器逐项拒绝。第二条命令需要显式打开公网界面测试，未执行该系统面板用例。免登录公网读取和默认目录安全书签另有独立记录。

```sh
./script/test_sync_ui.sh -only-testing:ReviewPlanUITests/CloudDownloadTests
TEST_RUNNER_REVIEWPLAN_PUBLIC_LINK_UI=1 ./script/test_sync_ui.sh -only-testing:ReviewPlanUITests/CloudDownloadTests/testExplicitPublicFileDownloadAndPersistentHistory
```

## 需要外部环境的验收

模拟 GitHub 对象 API、回环 HTTPS LFS 服务器及官方本地工具都不能验证真实 GitHub App UAT 的权限。仍需已注册的测试 App、可达的回调及认证服务、选定安装与隔离私库。未实测项包括 Private 创建与恢复、真实 GraphQL CAS 和规则拒绝、快速路径响应丢失、GitHub 私库的 LFS Batch/验证/额度、重命名、撤权与 webhook。详见[隔离环境操作](Sandbox.md)。正式快速路径保持关闭，直至相应组合验证通过。未开展 Windows 真机、物理断电或公网大文件测速。
