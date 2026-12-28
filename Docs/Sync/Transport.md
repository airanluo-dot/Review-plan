# 下载、附件与 GitHub 传输

## 在 Mac 上使用

打开「文件 → 下载管理…」或按 ⌥⌘J，可以查看当前资料库的任务。系统设置里的「下载」页管理这台 Mac 的独立链接下载。两处共用连接和限速设置。每个本地配置、账号、资料库和绑定各自保存任务记录。

- 点击「从链接下载资料…」，输入一个公开 HTTPS 文件直链并选取存放位置。可以自定文件名。重名时应用会添加编号，已有文件保持原样。
- 可为这个范围设置默认下载文件夹，之后仍可逐次另选目录。点「在访达中打开」查看当前默认位置，点「每次选择」移除默认书签，原有文件保持不变。已经登记的外部资料库即使没有打开也受保护。开始、继续和最终写入前都会重新核对目标地址和文件夹身份。
- 资料下载到你选择的文件夹，应用会设置 macOS 隔离属性。点击「在访达中显示」只定位文件。需要归入课程时，再使用现有的导入或添加附件操作。
- 可暂停、继续、取消或重试单个任务。暂时离线或网站拒绝请求时，列表会说明原因。服务器能提供强 ETag 和正确分段数据时，继续下载会复用已核对的区间。否则会从头下载。
- 默认情况下，手工链接只留在本次运行的内存中。勾选「用本机钥匙串记住此链接」后，可以在下次启动时点「继续」。这项选择只保存对应手工链接，包括可能存在的临时查询参数。不同账号、资料库和连接有各自的存储范围。点「不再记住」、完成、取消或退出对应账号时清理。钥匙串暂时锁定时会先阻止下一次读取，随后重试删除。普通任务记录不含 URL。暂停、中断或失败后，可点「更新链接…」。链接必须指向同一站点和文件。公开直链换签后会重新下载，以免把两个授权下的不同文件拼在一起。GitHub 和 LFS 的原件有独立的对象编号，重新授权后仍可核对并复用原有片段。
- 清除历史只移除已完成和已取消的记录。列表保留所有未完成任务，每次可多看 50 条历史。无法安全清理的临时目录会保留归属并自动重试，外来文件或链接需要先自行核对。
- GitHub 同步所需文件会自动进入相同的下载管理器。取消某一次传输后，下一次同步仍会重新核对资料需求。旧的「检查更新」来源继续只读，凭据仍按原资料来源管理。
- 已中断的历史版本、冲突、收件箱、连接预览和只读来源可通过「回到来源…」重新选择。只有重新发起读取后，任务才会进入下载队列。课次附件和回收站原件另存稳定编号，继续时可以核对所选版本。
- 保存一份完整资料包或私人导出时，需要先取回相应原件。在线附件和 LFS 指针不会被打包成空文件。恢复前会校验清单、原件和文件时间，预览之后若原始数据已变更，需要重新预览。

### 下载设置

| 设置 | 范围和影响 |
| --- | --- |
| 同时下载的文件 | 1–3 个，默认 2 个。更低的上限会等正在进行的请求完成。 |
| 自动调整连接 | 默认开启。按实际吞吐、活跃任务、重试和服务端压力决定并发。连接总上限为 256。 |
| 手动连接数 | 1–256 个，初始值 64。切换上限时只重新分配尚未写入的区间。 |
| 速度上限 | 0–1024 MiB/s，0 表示不限速。所有文件共用一个限速器。 |
| 单个手动链接文件 | 本机保护上限 5 GiB。GitHub、LFS 套餐、缓存和每库预算另行核对。 |

普通网站必须能通过系统证书验证，且域名解析出的地址均为公网地址。只支持 HTTPS 标准端口。应用拒绝嵌入账号密码、跳转、登录页面、回环、局域网和保留地址。某些网络代理会把域名解析到 198.18.0.0/15 等保留网段，在这种环境中应用会明确拒绝该直链。无需把 GitHub 令牌填入网址。授权资料库和 LFS 有各自独立的认证过程。

## 实现和边界

### 请求、身份与发布

[CloudDiscovery.swift](../../Sources/StudyStore/CloudTransport/CloudDiscovery.swift) 先核对数字用户 ID，按每页 100 个读取安装和安装授权仓库，验证唯一性与 total_count。改名按数字仓库 ID 和真实节点 ID 重新定位。没有安装、未选择仓库、账号不符与同名重建均不会被当作空资料库。对象格式从[仓库算法接口](https://docs.github.com/en/rest/repos/repos#get-the-hash-algorithm-for-a-repository)读取。只写已确认的 SHA-1 仓库。参考 [GitHub App 用户令牌的安装列表与仓库权限](https://docs.github.com/en/rest/apps/installations#list-repositories-accessible-to-the-user-access-token)。

新建使用[个人账户建库接口](https://docs.github.com/en/rest/repos/repos#create-a-repository-for-the-authenticated-user)，明确传递可见性、自动初始化和 sha1。创建时使用随机操作标记，响应不确定时仅按授权范围、用户身份、时间、名称、可见性和标记核对。授权未包含新仓库时，请在 GitHub 添加该仓库再继续。不会按仓库名称反复创建。

[CloudGitRead.swift](../../Sources/StudyStore/CloudTransport/CloudGitRead.swift) 用选定分支的精确引用固定提交。单次读取始终沿固定提交、树和文件对象 ID 进行。递归树截断时丢弃不完整清单，逐层补取，必要时停止。完整子树按仓库及对象 ID 在内存中有限复用。磁盘暂存与离线基线由资料库协调器按绑定管理。参考 [GitHub 树对象](https://docs.github.com/en/rest/git/trees#get-a-tree)与[文件对象](https://docs.github.com/en/rest/git/blobs#get-a-blob)。

[CloudGitWrite.swift](../../Sources/StudyStore/CloudTransport/CloudGitWrite.swift) 逐块生成普通 Git 对象的 base64 请求，核对返回 ID。变更从原树开始构建，提交只指定原 HEAD 作为父提交，最后以 [updateRefs](https://docs.github.com/en/graphql/reference/git#updaterefs) 绑定 beforeOid、afterOid 和 force=false。整条路径保留非受管文件。缺少必要结果或存在 GraphQL errors 都不会确认提交。

小文本快速路径用 [createCommitOnBranch](https://docs.github.com/en/graphql/reference/commits#createcommitonbranch) 和指定分支的真实节点 ID，原始字节不超过 512 KiB，路径不超过 100 个，编码后再检查请求上限。正式环境须先在授权隔离库验证权限、完整提交和丢响应核对，再显式启用 REVIEWPLAN_VERIFIED_FAST_PATH=1。默认使用通用路径。[CloudGitRecovery.swift](../../Sources/StudyStore/CloudTransport/CloudGitRecovery.swift) 固定后继 HEAD，从历史核对批次标记、父提交、祖先关系和完整树。证据不足时保留待确认的批次。

### Git LFS

[CloudLFS.swift](../../Sources/StudyStore/CloudTransport/CloudLFS.swift) 每次为一个对象调用 [Batch API](https://github.com/git-lfs/git-lfs/blob/main/docs/api/batch.md)，一次最多两个 LFS 对象。使用选定的完整分支引用和 basic transfer。GitHub 专用的 Batch 认证是以 x-access-token 为用户名、用户访问令牌为密码的 HTTPS Basic。该组合的真实 GitHub App 权限仍需在隔离仓库验证。

- 逐项检查 OID、原件长度、错误和 action。先 PUT 原件，若服务返回 verify 则再 POST 核对，确认后才允许上层发布指针。服务确认已存在时不重复 PUT。
- action 只接受经过认证的 Batch 响应。允许的存储域名为 github-cloud.s3.amazonaws.com 和 github-cloud.githubusercontent.com，另允许 github.com 中当前仓库、当前 OID 的对象及验证路径。拒绝任意云厂商通配符、嵌入用户信息、非 HTTPS、非标准端口和重定向。依据是 [GitHub 列出的 Git LFS 网络目标](https://docs.github.com/en/actions/reference/runners/github-hosted-runners#communication-requirements-for-github-hosted-runners)。
- 存储请求只携带当前 action 允许的请求头。GitHub API 的 bearer 和 Batch 的 Basic 不会自动转发到对象存储。expires_in 优先，失效时重新申请 action。基本 PUT 失败时按对象安全重传。参考 [Basic transfer](https://github.com/git-lfs/git-lfs/blob/main/docs/api/basic-transfers.md) 与 [LFS 认证](https://github.com/git-lfs/git-lfs/blob/main/docs/api/authentication.md)。
- 下载逐块写入，完整长度和 SHA-256 对得上才能安装。指针使用[标准 v1 格式](https://github.com/git-lfs/git-lfs/blob/main/docs/spec.md)。只修改 .gitattributes 内 ReviewPlan 管理且可核对的区块。保留用户的其他规则。

### 共享下载器与独立直链

[AcceleratedDownload](../../Sources/StudyStore/AcceleratedDownload) 为旧只读来源、Git、LFS 和公开链接提供任务许可、连接、分片、限速、进度、取消、重试和暂存。GitHub 身份核验与仓库元数据 GET 也使用共享连接和速率策略。登录交换、刷新、写请求、webhook 和 SSE 按自身协议执行。账户级 API 仍遵守 4 个读取、串行写入和响应中的限流提示，签名存储上的分片另受全局连接池约束。

强 ETag、单字节 206 探测、完整长度和 identity 编码决定能否并行。公开直链和自动连接模式从 2 MiB 起允许多段读取，手动连接模式下的 Git、LFS 从 4 MiB 起允许。大文件按约 8 MiB 起算，最多预排四轮，单次初始计划最多 256 段。实际并发受文件、连接、服务商、限速和重试状态共同约束。自动和手动模式都为同时起步的任务预留连接。250 毫秒后，持续活跃的下载可借用未使用的名额。到期的排队请求不会拿到名额。小文件有强 ETag 时，同样支持单流中断转分段续传。合法完整 200 可复用，丢失校验条件时先停止所有分片，再安全回退。

每个区间只有一个写入者。每三秒检查是否需要刷盘，中断时也会保存。[分片收据](../../Sources/StudyStore/AcceleratedDownload/DownloadRangeProofs.swift) 记录未完成区间和已写入各段的 SHA-256，重启后逐段与本机文件核对。某段受损时只补缺失或受损的部分。收据损坏、超过上限、缺少分片摘要或服务端表示变化时从头下载。删除缓存时核对锁、路径、文件标识和可恢复性。应用只在自己的暂存目录中回收 24 小时前遗留的无主临时文件。

[相同对象请求](../../Sources/StudyStore/AcceleratedDownload/DownloadFlights.swift) 只有在同一授权、账号和资料库范围内才合并。取消一个调用不会取消仍有人等待的传输。每个目标单独排他安装，同一路径只落地一次。跨进程按对象与任务分别上锁。暂停 LFS 下载会释放对象和连接许可，恢复时再核对当前权限并重取 Batch。公开直链保持各自独立，排到任务时才解析网址。

GitHub App 请求在取得[账户许可](../../Sources/StudyStore/CloudTransport/CloudRequestBudget.swift)之后获取当前用户令牌。读写 API、LFS Batch、探测、分片、上传和验证请求在发出前检查账号、认证服务配置和登录会话。已签名的存储请求也必须通过会话检查，不附加 GitHub 用户令牌。交付已下载的文件前再检查一次会话，阻止换账号后仍在接收的内容进入新预览或安装。

[账号冷却记录](../../Sources/StudyStore/CloudTransport/CloudCooldowns.swift) 保存在 App 容器中认证配置同级的 GitHubCooldowns 目录。测试配置沿用单独的 Tests-UUID 目录。文件名使用账号标识的摘要，记录中仅含版本和截止时间。收到限流、服务端要求稍后重试、最后一次成功请求耗尽配额或 GraphQL 明确要求暂停时，同一账号的其他资料库和重启后的应用都遵守较晚的截止。重新访问时清理过期记录。单个轮询地址的间隔不会阻断其他读写。存储暂时不可用时，本次进程仍保留截止，并在存储恢复后的下一次检查补写。

[PublicDownloadLink.swift](../../Sources/StudyStore/AcceleratedDownload/PublicDownloadLink.swift) 按 [IANA IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml) 与 [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml) 的特殊用途地址分类做检查，用 [Network.framework](https://developer.apple.com/documentation/network/nwconnection) 连接校验后的数值地址，同时验证原主机名的 TLS 证书。HTTP/1.1 请求仅使用固定的公开 GET 字段和经过验证的 Range、If-Range。实现拒绝同时声明长度与分块编码的响应、超长响应头和非预期内容编码，支持规范的 chunked 响应。

[DownloadHistory.swift](../../Sources/StudyStore/AcceleratedDownload/DownloadHistory.swift) 在应用支持目录的 Review plan/Downloads 下用账号和资料库摘要分区，按任务保存独立记录。记录只包含本地控制信息、来源摘要、进度和必要的目标书签。公开链接暂存放在用户所选文件夹内的隐藏任务目录。验收成功后，用 [macOS 下载隔离属性](https://developer.apple.com/documentation/foundation/urlresourcekey/quarantinepropertieskey) 标记文件并排他改名。发布中断由记录的目录身份、文件标识、大小和 SHA-256 核对。公开下载的 SHA-256 是本机对收到字节的记录，不能代替发布者签名。该入口不接受 Markdown、仓库配置或网页内容触发。

### 大文件与旧资料

原有 content v1、私人导出 v1、UUID、回收站和个人时间格式继续使用。超过 4 MiB 的托管附件以只读文件引用参与更新预览、冲突处理和事务写入。本机扫描、导出、恢复及预览对单件原件使用 5 GiB 的保护上限。正文仍按 8 MiB 校验。大原件不作为内存中的整个 Data 写入导出包。导入引用只在用户明确选择的文件集合内解析。

PDF、音频、图片使用固定本地文件描述符和原有原生阅读控件。长文本按 256 KiB 分页，跨页 UTF-8 字符不会丢失。符号链接、错误类型、未下载指针和外部网址均不可作为本机原件预览。

命令行的 `review-plan validate --strict` 同样以流式方式校验原件，不创建资料库、个人数据、缓存或同步队列。

[下载入口核对表](DownloadRoutes.md)逐项列出原始源码、Mac 对应模块和控制请求的范围。验证命令和实测边界见[对照与验收记录](TransportValidation.md)。
