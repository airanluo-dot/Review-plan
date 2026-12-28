# 下载入口、登录边界与 Windows 源码对照

## 核对结果

这次离线检查覆盖 ReviewPlan 的 `App`、`Sources`、`UpdateInstaller` 和 `Service/src`。Git 对象、LFS 原件、手工 HTTPS 下载和软件更新都经过 [AcceleratedDownload](../../Sources/StudyStore/AcceleratedDownload/AcceleratedDownload.swift) 的文件、连接和带宽调度。GitHub 元数据 GET 共用连接、重试和限速，不为每页 JSON 建立独立的文件任务。

登录、订阅和写请求各自有协议。系统浏览器、访达和本地媒体解码另列。静态清单未找到未经登记的文件网络入口。断点、吞吐、故障和独立进程的实际结果见[传输验收记录](TransportValidation.md)。本检查没有发起网络请求、使用账号、启动应用或执行界面测试。

0.1.1 的本机记录见 `.evidence/Version011/routes.log` 和 `.evidence/Version011/routes-dropspace.log`。两种运行方式均通过，扫描 254 个 Swift 和服务源文件，核对 23 组路径、136 个 API 上下文。带参考源码的运行还读取了 26 个 C# 文件及一份 Windows 功能清单。62 个旁路片段、11 个删除保护措施的反例、51 个在内存中修改现有身份路径的反例全部被识别。上下文按调用类别、文件和函数去重，不等同于网络请求次数。原 0.1.0 软件更新核对记录保留在 `.evidence/Build7/routes-dropspace.log`。

### 复跑方式

在 ReviewPlan 仓库根目录使用 Python 3.9 或更高版本。第一条命令只需要当前仓库。第二条增加本地 DropSpace 源码核对，并写入与此次相同位置的证据。

```sh
mkdir -p .evidence/Version011
python3 -B script/check_download_routes.py --self-test >.evidence/Version011/routes.log 2>&1

python3 -B script/check_download_routes.py --self-test \
  --dropspace "$DROPSPACE_CHECKOUT" >.evidence/Version011/routes-dropspace.log 2>&1
```

`DROPSPACE_CHECKOUT` 指向已经有固定提交和相关对象的本地 Git 检出目录。检查器只调用 Git 读取对象，禁用延迟抓取及远端协议，缺少必要对象时退出失败。省略该参数时会明确标记只检查本仓库的实现。`--root` 可指向另一份 ReviewPlan 检出目录。

[检查器](../../script/check_download_routes.py) 在日志中逐条打印源码对应关系、路径组和已审核的 API 上下文。`#*` 表示声明、计算属性或模块范围。数字由当前源文件计算，不作为固定通过门槛。对于未登记的 API，错误会指向当前文件、行号与所在函数。对于丢失的调用，错误会指向路径组、文件、函数和缺失的代码片段。成功退出码为 0，发现问题时非零退出。

## 生产路径

| 用户操作 | 到达下载器的实际调用 | 识别和保护 |
| --- | --- | --- |
| [软件更新](../SoftwareUpdate.md) | SoftwareUpdater → SoftwareUpdateStore → UpdateChannel → AcceleratedDownload.metadata 或 execute → ObjectDownload → CloudURLSession | 不读取账号或仓库令牌。只检查固定的公开发布地址和同一仓库的文件跳转，验证签名、长度、摘要和版本。安装服务不发起网络请求。 |
| 「检查资料更新」 | [GitHubSheet](../../App/Views/UpdateSheet.swift) → GitHubClient.download → GitHubTransport.get → metadata 或 transfer | 单独的只读来源令牌。固定提交，补全截断的树，按 Git OID 去重。只读资料不会自动改成 GitHub App 可写连接。 |
| 发现、创建、初次预览和重新连接 | [CloudConnector](../../App/Sync/CloudConnector.swift) → CloudConnection.discover、create、preview 或 CloudActions.reconnect → CloudReader.manifest、read、fetch 和 ensure | 先查用户、安装、仓库与分支。第一次预览使用预览命名空间。确认前的内容由预览接管，确认后 CloudModel.confirmConnection 重新读取绑定，并用新下载归属执行同步和离线原件下载。 |
| 自动同步、手动同步、事件提醒 | [CloudModel](../../App/Sync/CloudModel.swift) → CloudEngine.synchronize → remote → CloudReader.read 或已核对的快照 | 提醒只安排检查。条件 HEAD 未变化时优先复用本机快照。变化时固定提交、核对祖先、补取缺少的树和 Git 对象。 |
| 下载 Git 文件 | [CloudReader](../../Sources/StudyStore/CloudSync/CloudReader.swift) 的 ensure 或 downloadOriginal → CloudGitRead.downloadBlob → GitHubCloud.api 的 object 分支 → transfer → tracked | 对象编号、长度、当前认证会话和绑定范围必须一致。Git 对象校验通过后再安装。 |
| 下载 Git LFS 原件 | CloudReader.downloadOriginal 或 CloudInbox.fetchOriginal → [CloudLFS.downloadLFS](../../Sources/StudyStore/CloudTransport/CloudLFS.swift) → tracked → fetchLFS → Batch → ObjectDownload.run | 指针、SHA-256、原件长度和本地限制分开验证。每账号至多两个 LFS 对象。一次暂停会释放许可，恢复后重取授权。签名存储主机仅收到当前 action 的请求头。 |
| 课次、清单、地图和 Markdown 附件 | Reader、LessonList 或 AtlasSession → [Session.showAttachment](../../App/Services/FileActions.swift) → materialize → hydrateOriginals | 本地附件按路径与租约预览。在线附件先取回原件。文本中出现网页地址不会创建下载任务。 |
| 附件与空间、保持离线、分享、备份、整理 | [CloudAssetManager](../../App/Sync/CloudAssetManager.swift)、FileActions.export、OrganizeModule 或 RecycleControls → hydrate、downloadPinned 或 Session.materialize → [OriginalDownloads](../../Sources/StudyStore/CloudSync/OriginalDownloads.swift) | 批量核对总额、单件、缓存和剩余空间。同一版本可共用传输，目标文件和状态单独安装。取消单项与取消整批分开。 |
| 历史版本和冲突 | CloudHistoryView、CloudConflictView → CloudReviewOriginalMenu → [VaultConflictOriginal](../../Sources/StudyStore/CloudFormat/VaultConflictOriginal.swift) → readBound → 本地证据或 downloadOriginal | 历史页只先看提交和列表，打开时再取对应版本。复核账号、绑定及历史，临时预览与课次原件分离。 |
| 回收站历史原件 | [RecycleControls](../../App/Sync/RecycleControls.swift) → materializeRemoved → [materializeTrash](../../Sources/StudyStore/CloudSync/RecycleOriginals.swift) → 历史提交 read → downloadOriginal | 用回收站条目 UUID 和原提交追溯对象。重新校验原件后才补齐私人归档，恢复另由资料库事务执行。 |
| 收件箱预览、领取和整理 | CloudInboxView → [CloudInbox](../../Sources/StudyStore/CloudSync/CloudInbox.swift) 的 previewArrival 或 checkInboxReferences → resolveInbox → ensure 或 fetchOriginal。整理时 CloudEngine.transform 再按已领取版本核对 | 只处理固定 Git 树和已选择的本地引用。LFS 指针大小与实际原件预算分别检查。 |
| 重新发布、历史恢复与转存 | [CloudPublisher](../../Sources/StudyStore/CloudSync/CloudPublisher.swift) 的 prepareLargeObjects 和 publish → fetchOriginal 或 ensure | 发布所缺的原件仍走文件下载器。Git 写、LFS PUT 和 verify 保留自己的写入、认证与重试语义。 |
| 从链接下载资料 | [DownloadLinkSheet](../../App/Sync/DownloadLinkSheet.swift) → PublicDownloads.enqueue 或 resume → history.run → AcceleratedDownload.execute → [PublicHTTPDownload.transfer](../../Sources/StudyStore/AcceleratedDownload/PublicHTTPStream.swift) | 明确输入公开 HTTPS 文件地址。先占用文件许可，再解析地址。核对公网 IP、原域名 TLS 和分段响应。拒绝重定向。完整响应可单流落地，合格的分段交给同一对象调度器。 |

## 0.1.1 登录边界

默认登录使用 GitHub 设备授权。在没有已保存选择、没有启动环境或应用包自定义配置时，[CloudAuthConfiguration](../../Sources/StudyStore/CloudAuth/CloudConfiguration.swift) 选择预置的公开 GitHub App 注册。用户也可在高级设置明确选择自定义认证服务。两种方式分别绑定认证配置指纹，只有自定义方式会启动认证服务的会话和 SSE。文件下载、旧只读来源及软件更新各自保留原有授权范围。

| 路径 | 检查内容 |
| --- | --- |
| 账号页和系统浏览器 | [CloudAccountSettings](../../App/CloudAccountSettings.swift) → [CloudSignIn](../../App/CloudSignIn.swift) → signInWithDevice。只打开固定的 `https://github.com/login/device`，不把验证码、令牌或回调地址拼入网址。界面只得到短用户码及到期时间。用户点击复制后，短码进入限定本机并带隐藏标记的剪贴板。 |
| 申请设备码 | [GitHubDeviceFlow.start](../../Sources/StudyStore/CloudAuth/GitHubDeviceFlow.swift) 只向 `https://github.com/login/device/code` 提交预置的公开客户端 ID。检查返回的验证网址、两种码的格式、有效期和轮询间隔。收到慢速提示时延长等待，取消、超时或配置变更时停止。 |
| 轮询和刷新 | 只向 `https://github.com/login/oauth/access_token` 提交表单。轮询表单包含预置客户端 ID、设备码和设备授权类型。刷新表单只含预置客户端 ID、刷新令牌和刷新类型。请求不带浏览器 cookie、GitHub Bearer 或 App 私钥，拒绝跳转，限定 JSON 响应为 64 KiB。清空仅作用于本次令牌 POST 的下载流上下文，避免把响应写进正在下载的分片。 |
| 登录身份 | [CloudAuth.verifyGitHubIdentity](../../Sources/StudyStore/CloudAuth/CloudAuth.swift) 使用刚取得的令牌请求 `https://api.github.com/user`，经 metadata 和账号许可检查 MIME、长度、正整数用户 ID 和预期账号。初次设备登录先检查身份和原会话，再写入钥匙串。 |
| 刷新中的身份核验 | 刷新前记录操作归属，收到新令牌对后先标记为待核验。只有在核对原用户 ID 后才能解除标记并把新令牌交给资料传输。临时核验失败可以继续核验，无法确认一次性刷新结果时需重新授权。为避免下载已经占满许可而阻碍刷新，额外保留单路核验许可，限定为上述固定 GET 和 256 KiB 上限，仍执行账号冷却、重试和限速。普通对象不能申请该许可。 |
| 高级自定义服务 | 已保存的旧服务配置仍可读取。缺失部分环境字段或配置文件损坏时停止。只接受验证通过的 HTTPS 根地址，拒绝内嵌身份、查询串、片段及非标准端口。切换时需退出当前账号。登录经 ASWebAuthenticationSession，检查固定 GitHub 授权地址、PKCE、回调和事务归属，再用新令牌核验数字用户 ID。 |
| 会话与本机凭据 | [CloudCredentials](../../Sources/StudyStore/CloudAuth/CloudCredentials.swift) 按账号、配置和本机登录身份核对读写。正式/Beta 共用既有应用凭据服务，开发、测试及独立工具分开。账号登录、旧只读凭据和用户主动保存的手工链接分别使用不同的钥匙串服务。直连退出在移除本机记录后结束，不把本机会话标识送给自定义服务。 |

这些是静态源码检查。它们没有向 GitHub 申请设备码、确认注册启用状态、交换真实令牌、验证钥匙串权限、连接部署服务或测量真实网络并发。

## 认证、控制面和本地资源

| 类型 | 已登记入口 | 限制 |
| --- | --- | --- |
| GitHub 身份和元数据 | [CloudAuth.verifyGitHubIdentity](../../Sources/StudyStore/CloudAuth/CloudAuth.swift)、GitHubCloud.api、旧 GitHubTransport.get → metadata | 固定 GitHub API 地址。首次身份验证使用刚兑换的令牌。受保护的读写请求在账号预算准入后获取当前令牌并复核登录会话。 |
| Git 和 LFS 的 HTTP 接收 | [CloudURLSession.send](../../Sources/StudyStore/CloudTransport/CloudWire.swift) → CloudReceiver.run | 临时会话禁用自动凭据、缓存和 cookie。拒绝跳转。流式写入并在交付前等待所有限速计费完成。 |
| 手工直链的网络接收 | [PublicTLSChannel](../../Sources/StudyStore/AcceleratedDownload/PublicDownloadLink.swift) → Network.framework 数字地址连接 | 单独构造固定 HTTPS 请求，不传 GitHub 授权。整段、探测和分片接受同一全局带宽控制。 |
| 自定义服务登录与订阅 | [CloudBrokerHTTP](../../Sources/StudyStore/CloudAuth/CloudBrokerHTTP.swift) 的 call 和 stream | 必须先有有效自定义服务地址。POST/DELETE 用于兑换、刷新、撤销和订阅管理。SSE 的 GET 只接收受限事件帧，不承载课件。直连登录不建立 SSE 订阅。 |
| 认证和事件服务 | [Service/src/github.mjs](../../Service/src/github.mjs)、broker.mjs、server.mjs 和 probe.mjs | GitHub 令牌兑换、用户/安装/仓库/引用授权、传入请求和本机就绪探测。服务端不代下载课件或 LFS 内容。 |
| 本机阅读器 | [AttachmentLoader](../../App/Support/AttachmentLoader.swift)、AttachmentPDF、[BoardAsset](../../Sources/StudyCanvas/BoardAsset.swift)、DiskObjects 和 Catalog | PDFKit、AVAudioPlayer、Image I/O 只接收已检查的本机文件描述符、文件 URL 或内存数据。PDF 操作仅允许文档内页跳转。画布检查资料库边界和链接，不自动取远端图片。 |
| 外部链接 | ReadingPage → ReadingTextView → FileActions.link，另有 CloudAccountSettings 和 CloudAssetManager 的固定 GitHub 链接 | 用户点击网页链接后交给系统浏览器。浏览器自行发出的请求不在应用调度范围内。 |
| 访达目录及文件定位 | DownloadLocationControls、CloudAssetManager、RecoveryHistory、CloudLibraryLocations、LessonList、CloudDownloadSettings | 三个目录入口限定为 `NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: …)`。本地 SDK 的 NSWorkspace.h 明确说明此方式由访达打开指定目录。文件定位使用 `activateFileViewerSelecting`。改回通用 `open` 会触发反例。 |
| 固定本机资源 | DownloadNotices、CloudConfiguration、ReviewBench、旧只读暂存映射 | 分别读取包内许可、本机公开配置、基准测试临时文件及已验证的本地 Git 文件。 |

## DropSpace 对照

固定参考为 `762419298d939f7a2584fac7dfa941e5ec52ef2a`。本次从本机 Git 对象直接核对 `src/DropSpace.Infrastructure/Downloads`、`src/DropSpace.Core/Downloads` 下全部 C# 文件，以及两个下载界面、Windows 更新器和 `docs/dev/beta12-downloads.md`。原始版权和许可见 [ThirdParty](ThirdParty)。日志逐文件列出对应的 Swift 实现。下表按使用场景合并说明。

| Windows 源代码 | macOS 中的行为 |
| --- | --- |
| HttpByteRangePlanner、HttpRangeDownloader 及 UserFiles、ParallelHttpFileDownloader | 单字节探测、强 ETag、精确区间、单流前缀与不安全分片回退。普通链接也核对 HTTPS 来源和响应内容。 |
| AdaptiveDownloadScheduler、DownloadConcurrencyController、DownloadConnectionBudget、DownloadTransferBudget | 同步、历史、旧只读与手工直链共用文件和连接许可。自动扩缩、慢尾接管、等待超时和实时调整连接上限。 |
| DownloadBandwidthLimiter、DownloadTransferProgress、HttpTransferDeadline、RetryExecutor | 共享限速、按任务报告速度与进度、空闲超时、受限重试及服务端要求的冷却。其他资料库和应用重启后仍遵守同一账号的有效冷却。 |
| DownloadStorage、RangeDownloadFile、VerifiedDownloadAssembly | 私有暂存区与缺口收据。分段独立摘要验证受损片段，Git/LFS 再校验受信对象编号。无发布者签名的直链摘要仅用于本机完整性检查。 |
| DownloadRequestPolicy、DirectFileRequestFactory、FileNameSanitizer、OutputReservationService | 建立独立的公开文件来源策略，检查文件名和目录身份，遇到重名另取编号，排他落地前写入隔离属性。 |
| DownloadModels、DownloadManager、DownloadPersistenceQueue、DownloadTaskRepository | DownloadHistory 与 DownloadOwner 按本机配置、库、账号和绑定隔离。任务记录在传输前持久化，未完成任务可暂停、继续、取消或返回对应来源重试。历史按 50 条终态记录分页。 |
| DownloadPanel、DownloadActionPanel | SwiftUI 下载管理、手工输入、可选文件名、自选默认目录和访达定位。2 个同时下载任务可调为 1–3，手动连接初值 64、范围 1–256，速度上限 0–1024 MiB/s。自动模式单独控制并发。保留原生按钮、辅助功能和延迟保存。 |
| HttpUpdateDownloader 与 beta12 列出的模型、CUDA、插件和安装程序 | 这些是 Windows 项目中的下载器调用方。ReviewPlan 复用其共享调度与内容核验思路，没有新增 Windows 安装器、模型下载器、媒体服务或其他客户端。 |

### 直链的目录和凭据

[下载位置](../../Sources/StudyStore/AcceleratedDownload/DownloadLocation.swift)按当前任务归属保存安全范围书签，检查目录设备和文件号。应用会检查已打开和登记但未打开的资料库，并保护 `Application Support/Review plan` 和 `Application Support/ReviewPlan` 两个目录。恢复和发布时会再次检查。

手工链接默认只放内存。仅当用户主动勾选时，[DownloadLinkKeychain](../../Sources/StudyStore/AcceleratedDownload/DownloadLinkKeychain.swift) 才按任务 UUID 与归属摘要保存这条链接，可能包含临时参数。该条目仅限本机解锁时读取，禁止同步。恢复时重新解析、核对来源身份。可选择不再记住，完成或取消时清理。GitHub、LFS 服务返回的签名 action 和授权头不进入这条路径。公开直链换签后重新下载，避免混入旧响应。

## 如何防止以后绕过调度

检查器同时核对两件事。第一，逐个检查可能取远程资源的调用点，按源文件、函数、接收者和参数形状限定已审核用法。第二，检查调用链上必需的操作和关键顺序。只删除下载器调用、留下同名注释，或者在原有网络文件中另外写一个下载入口，都会触发失败。

正向自测包括多行格式、嵌套注释、普通字符串、原始字符串和正则。反向自测在内存中加入未登记的 URLSession、异步下载、同步 URL 读取、NWConnection、外部预览、直接底层对象请求、公开通道授权头和服务端 fetch，并移除若干关键调用。针对身份边界，检查器还会修改实际路由中的固定端点、表单字段、账号比对、登录模式、刷新状态、专用许可、钥匙串分区和自定义服务门槛，逐项确认检查会拦截。不会改动生产源码。

这是词法与局部结构核查。它不能证明所有运行时分支都已执行，也无法替代对动态转发、第三方二进制、系统解码器内部行为或真实外部授权的验证。新增下载功能时，应先确定它属于文件、元数据、控制协议或外部交接，再登记具体入口、边界和相应反例。
