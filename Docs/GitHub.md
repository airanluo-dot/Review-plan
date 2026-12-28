# 用只读 GitHub 来源更新资料

此页说明「文件 → 检查资料更新」。要连接自己的资料仓库、上传修改或同步私人记录，请看[双向同步指南](Sync/README.md)。两条路径的凭据、权限和写入目标独立。

日常学习不需要 GitHub。使用远端时，准备一个只含可授权资料的 GitHub.com 仓库，按[资料规范](Format.md)保存。真实课堂资料建议保留在本地或单独的私有仓库。不要把私人备份提交到资料目录。

1. 选择「检查资料更新」。仓库填 `所有者/仓库名`，分支默认 `main`，也可指定完整提交 SHA。目录默认 `content`，支持相对路径。只有整个仓库都按资料格式组织时才用空目录指向根。
2. 公开源可免令牌。私有源使用限定到该仓库的细粒度个人访问令牌，只需 **Contents 只读**。只在令牌输入框填写。切换仓库、分支或目录后，凭据和上次应用的版本分别管理。令牌失效时请在 GitHub 撤销旧令牌、创建替代项并重新授权。
3. 查看新旧版本和新增、修改、移动、删除、冲突。需要处理的冲突逐项核对，无法确认身份时取消，保留本地资料并向资料提供方核对 UUID。确认后选择「应用更新」。应用期间若资料已被其他窗口或外部程序更改，重新检查后再决定。
4. 再次检查同一版本，已应用的资料和个人记录应保持不变。只在主动检查时联网，不向远端写入资料、批注或布局。离线、限流、授权失效或检查中断时，既有资料可继续使用。

## 下载与安全边界

- [GitHubClient](../Sources/StudyStore/GitHubClient.swift) 通过[提交列表](https://docs.github.com/en/rest/commits/commits#list-commits)一次解析分支，固定提交及根树 SHA。按[树对象](https://docs.github.com/en/rest/git/trees#get-a-tree)逐层定位子目录，只递归读取目标树。按[文件对象](https://docs.github.com/en/rest/git/blobs#get-a-blob) SHA 取原始字节，核对长度及 Git 对象 ID。同一次检查的相同对象共用下载结果。SHA-1 用于与 Git 对象格式互操作，服务器身份由系统 HTTPS 信任链验证。
- [传输层](../Sources/StudyStore/GitHubTransport.swift) 使用[临时会话](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/ephemeral)，关闭 Cookie、磁盘缓存及自动凭据存储。仅向 `https://api.github.com` 发 GET 请求，忽略清单中嵌入的网址，拒绝所有重定向。令牌只用于 Authorization 请求头。错误不回显服务端正文、请求头或底层网络异常。仓库改名后请核对新来源。
- 使用[系统钥匙串](../Sources/StudyStore/GitHubKeychain.swift)的非同步通用密码项，按来源键的 SHA-256 摘要区分账户。为支持没有团队配置描述文件的本机开发构建，使用 macOS 登录钥匙串，参阅 Apple [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)。令牌不写入内容包、个人 JSON、恢复点或 App 备份。在新设备上恢复后需重新授权。私人备份含来源标识和版本，请妥善保存。
- 检查不推进基线。[资料库](../Sources/StudyStore/Library.swift)收到完整快照后，用 `source.key` 与 `revision` 进入和本地导入相同的校验与[三方比较](../Sources/StudyStore/Updates.swift)。应用时重验本地版本，内容与新基线共同提交。下载器无资料库写权限接口。

## 故障与限额

远端只接受普通文件、目录。异常路径、名称冲突、符号链接、可执行项、子模块、Git LFS 指针、空文件、空资料集、无法补全的目录或校验不符都会终止检查。规则文件、隐藏项、生成物按 `ContentPath.ignored` 过滤。请先在来源修正，或将完整原件放入本地资料包再导入。

只读来源的完整清单上限为 100,000 个资料文件、总计 1 GiB，普通文件每份 64 MiB，文本每份 8 MiB。单次目录响应上限为 48 MiB，累计检查最多 200,000 个文件和目录条目，路径字节合计最多 64 MiB，提交响应最多 1 MiB。递归清单被截断时丢弃部分结果，按固定树编号逐层补读，无法取得完整目录就停止。单一 Git 对象只取一次，同一批次最多提交四个并行请求，还会受[统一下载器](Sync/Transport.md)的全局文件和连接数限制。每次检查约需一次解析提交、每层目录一次请求、一次目标清单，以及每个不同文件对象一次请求。GitHub 的[接口限额](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)可能更早耗尽。遇到限流会停止，稍后再试或改用本地包。

## 复核

在仓库根目录运行 `swift test --filter GitHub`。离线测试用自定义 URLProtocol 模拟私有源、目录异常、传输损坏、取消、HTTP 错误和重定向，并验证暂存、应用、重开、分享和备份。测试使用虚构凭据。

在有登录会话的 Mac 可单独运行 `REVIEW_PLAN_KEYCHAIN_TESTS=1 swift test --filter testKeychainOnAnIsolatedSource`。此项用随机来源测试钥匙串增删和更新，结束后清理。真实网络复核应在单独的测试资料源进行，只放虚构样例。先应用 v1、留下一条个人备注，再将同一分支的资料换成 v2。对照远端提交 SHA，分别试验取消、撤销授权、断网、恢复授权及再次应用。确认旧版在应用前始终可用、应用后原词条备注仍在。请勿在测试报告附上请求头、令牌或私人资料。
