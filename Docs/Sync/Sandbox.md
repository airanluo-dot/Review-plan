# 在隔离私库中手动验收 GitHub

[沙盒用例](../../Tests/SyncTests/CloudAuth/AuthorizedSandboxTests.swift) 默认关闭真实联网。普通构建没有读取沙盒令牌的代码。即使编入真实测试，CI 环境或未指定运行模式也会跳过。离线测试检查授权条件、请求范围、合成资料库和标准 Git LFS 指针。**看到 `skipped` 只表示真实测试未执行。**

真实写入会在获准的测试分支追加合成提交，还可能留下未发布的 Git 对象。LFS 模式会占用仓库所有者的存储和下载流量，可能产生费用。即使 Git 发布失败，已经上传的对象也可能继续占用存储。不要把删除当前指针当作撤销历史费用。具体口径见 [GitHub LFS 计费说明](https://docs.github.com/en/billing/concepts/product-billing/git-lfs)。

## 无凭据复测

在项目根目录执行。第二条命令使用运营者已核验的官方 `git-lfs` 二进制，仅在隔离的临时目录中运行本地 `pointer` 命令，禁止 Git 使用网络协议，不读取用户 Git 配置。

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./script/test_sync.sh CloudAuth --filter AuthorizedSandboxTests
REVIEWPLAN_OFFLINE_GIT_LFS_TOOL="/absolute/path/to/git-lfs" \
  ./script/test_sync.sh CloudAuth --filter AuthorizedSandboxTests
~~~

2026-12-28 在 arm64 macOS 27.3、Xcode 27.3、Git LFS 3.8.1 环境实测，4 项离线检查通过，1 项真实联调跳过。另以 `-Xswiftc -DREVIEWPLAN_AUTHORIZED_SANDBOX` 编译，强制 `CI=1` 和 `REVIEWPLAN_SANDBOX_RUN=disabled` 验证保护仍生效。本次没有读取真实凭据、调用 GitHub 账户 API、提交到测试分支或传输真实云端 LFS 对象。记录位于 `.evidence/Sync/auth-sandbox-default.log` 与 `.evidence/Sync/auth-sandbox-opt-in-disabled.log`。

## 实际运行前的准备

1. 取得测试账号与仓库所有者对具体目标、操作和预算的授权。按 [认证服务配置](../../Service/SETUP.md) 准备独立测试 GitHub App、可信 HTTPS 回调与事件服务。使用同一 GitHub App 的新鲜短期用户令牌（UAT）。测试不接受 PAT、安装令牌、应用私钥或服务会话。
2. 使用个人测试账号名下专用的 GitHub.com 私库。仓库名以 `reviewplan-sandbox-` 开头，使用 SHA-1，不是 fork、模板或存放真实资料的仓库。只选择这个仓库。用例要求令牌可见的安装恰好一个，该安装的 `repository_selection` 为 `selected`，其授权交集中也只有这个仓库。现有账号安装范围太大时请使用隔离测试账号，切勿为通过测试更改生产授权。
3. 由获准的操作员预先建立一个非默认分支，名称为 `reviewplan-sandbox/<新生成的小写 UUID>`。不要从已有课程库分支派生。分支保留一个普通文件 `REVIEWPLAN-SANDBOX.txt`，可另有一个不超过 1 MiB 的普通 `README.md`。不要添加工作流、可执行文件、脚本、链接、LFS 配置、课程或任何其他文件。检查仓库外部订阅和自动化，确认测试推送不会触发其他业务。
4. 标记文件使用 UTF-8 无 BOM，内容为下方一行，替换尖括号部分，末尾恰有一个 LF。记录添加标记后的完整 40 位小写提交 SHA。用例会在发送任何上传请求前核对固定目录树、文件模式、标记字节及其 Git OID。

~~~text
reviewplan-sandbox-v1 <仓库数字ID> reviewplan-sandbox/<小写UUID>
~~~

5. 由测试凭据管理器在工程外创建当前用户独占的临时目录，权限 `0700`。将本次专用 UAT 注入目录下的 `reviewplan-<仓库数字ID>.uat`，权限 `0400` 或 `0600`，仅一个普通文件链接，只含本次令牌，可有一个末尾 LF。测试仅读这一项，不尝试旧版令牌、系统钥匙串、`gh`、Git 凭据助手或通用令牌变量。凭据由操作员在测试后撤销并销毁，测试不会自行删除操作员提供的文件。切勿在终端参数、源码、聊天、剪贴板、证据或 shell 历史中填写令牌本身。
6. 在 GitHub 页面核对 App ID、用户数字 ID、安装 ID、仓库数字 ID、区分大小写的仓库全名和目标分支。提交前会重新核对身份、可见性、权限和 HEAD。任何一项不符都应停止并排查。不要在同一分支并发运行其他验收或自动同步。

## 选择单次操作

| `RUN` 值 | 真实操作 | 预期观测 |
| --- | --- | --- |
| `read` | 只读取当前用户、安装交集、私库资料、分支、固定树和标记 | 不发送写入请求，停在身份和初始目录核实成功 |
| `cas` | 创建合成 content v1 和 manifest，发布一次，再尝试错误 HEAD 的后继提交 | 一次新提交可读，第二个虽可快进仍被拒绝，旧文件未改动 |
| `fast` | 完成 `cas` 后追加一笔小文本提交，在本机拦下服务成功响应 | 通过批次标记、精确变更和提交历史找回第二笔提交，无重复请求 |
| `lfs` | 在 `cas` 中增加一个 **65,536 字节**的合成 LFS 原件 | 上传成功、再次 Batch 确认已有、再发布指针和注册表。下载后核对 SHA-256、长度与官方指针 |
| `large` | 同 `lfs`，原件为 **135,266,304 字节（129 MiB）** | 验证超过旧 128 MiB 边界的实体传输。预留至少三倍对象大小的本机临时空间 |

先选 `read`。进行写入前重新确认目标和额度。每个写入模式都必须使用新的空白测试分支和对应标记。已成功写过的资料库不再符合初始目录条件。不要在未知结果后重新发送一轮写入。

`cas` 验证 [updateRefs 的 beforeOid](https://docs.github.com/en/graphql/reference/git#updaterefs)。如果初始 HEAD 为 R，首笔发布得到 C，第二个候选 D 的父提交为 C。用例故意传入过时的 R 作为 D 的前置条件。仅凭快进关系会允许 C → D，正确的服务端条件应当拒绝，并保持 HEAD 为 C。全程 `force=false`。`fast` 对真实的 [createCommitOnBranch](https://docs.github.com/en/graphql/reference/commits#createcommitonbranch) 结果在测试端模拟响应丢失。只有真正收到成功响应并完整核实历史时才算通过。

## 手动授权命令

在本机终端的一次性子 shell 内填入经复核的**公开标识与专用目录路径**。下面默认为只读。`APPROVE` 需按顺序逐项填写，字段间使用竖线，不能保留尖括号。任何模式、用户、App、安装、仓库、分支或起始 HEAD 的变化都要求重新明确批准。不要把这些开关保存在启动文件、CI 或共享项目配置中。

~~~sh
(
  set +x
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  export REVIEWPLAN_SANDBOX_RUN='read'
  export REVIEWPLAN_SANDBOX_USER_ID='<数字用户ID>'
  export REVIEWPLAN_SANDBOX_APP_ID='<数字AppID>'
  export REVIEWPLAN_SANDBOX_INSTALLATION_ID='<数字安装ID>'
  export REVIEWPLAN_SANDBOX_REPOSITORY_ID='<数字仓库ID>'
  export REVIEWPLAN_SANDBOX_REPOSITORY='<所有者>/reviewplan-sandbox-<唯一名称>'
  export REVIEWPLAN_SANDBOX_BRANCH='reviewplan-sandbox/<小写UUID>'
  export REVIEWPLAN_SANDBOX_HEAD='<40位小写提交SHA>'
  export REVIEWPLAN_SANDBOX_CREDENTIAL_DIR='/absolute/path/to/isolated/private-directory'
  export REVIEWPLAN_SANDBOX_APPROVE='read|<用户ID>|<AppID>|<安装ID>|<仓库ID>|<所有者/仓库名>|<完整分支名>|<起始HEAD>'
  ./script/test_sync.sh CloudAuth -Xswiftc -DREVIEWPLAN_AUTHORIZED_SANDBOX \
    --filter explicitlyAuthorizedGitHubRoundTrip
)
~~~

如果已明确授权写入，手动将 `RUN` 和 `APPROVE` 首项一起改为对应模式。`lfs` 与 `large` 另需在同一子 shell 内为 `REVIEWPLAN_SANDBOX_LFS_TOOL` 指定官方 `git-lfs` 的绝对路径，并设置 `REVIEWPLAN_SANDBOX_LFS_BUDGET`。

- `lfs` 的预算确认值为 `accept-storage-and-bandwidth-65536`。
- `large` 的预算确认值为 `accept-storage-and-bandwidth-135266304`。

预算确认对应测试对象大小。失败重试、额外克隆和 CLI 检查仍可能产生额外流量。测试限制为一次实际 PUT，不会改动平台账单、分支保护或仓库可见性。它不会创建或删除 GitHub App、仓库或分支。

## 证据、互操作与停止条件

- 记录真实执行模式、起始 SHA、确认后的 SHA、测试结果及失败类别。确认第二次条件发布失败时分支保持 C。若打印 `upload-completed`，表示该次服务没有要求独立 verify 动作。只有 `verify-completed` 可作为真实 verify 动作通过的证据。不要保存授权头、临时对象 URL、服务请求正文或真实课程内容。
- LFS 用例调用官方 `git-lfs pointer --check --strict` 检查原生生成的指针，再用下载原件生成指针并逐字节比对。该检查只涉及本机指针互操作。还需在独立、干净的 Git 环境中人工核对远端克隆与 pull/push。使用只允许该测试仓库的临时凭据助手，关闭 Git 跟踪日志和仓库钩子。不在 URL 中携带认证信息。先检查固定提交仍是本次合成目录，仅克隆测试分支，跳过初始 smudge，检查 `.gitattributes` 和 Git 原始 pointer。再执行该测试分支的 `git lfs pull`、`git lfs fsck`，核对 `content/Sandbox/Unit/Lesson/附件/Probe.txt` 的 SHA-256 与大小。在单独授权上传后，只对刚核对的合成对象执行 `git lfs push`，回到 Mac 导入该分支并下载原件。参考 [Git LFS 官方工具](https://github.com/git-lfs/git-lfs/tree/main/docs/man)。
- 应用内新建私库另行手工验收。仅在获准的隔离账号中，从“连接资料库”创建全新的私有资料库，前后核对数字仓库 ID、实际 private、初始 README、独立 vaultId、权限与授权范围。不要复用这个已初始化的仓库作为上述空白分支用例。真实系统浏览器 PKCE、UAT 到期与轮换、GitHub webhook、移除安装和撤销授权按 [服务配置](../../Service/SETUP.md) 验收。
- 网络中断、403/404、限流、支付或策略拒绝、缺少 LFS action、HEAD 变化、身份变更和部分成功都应先核对实际远端。工具不会自动强推、回退、删除已发布内容或清理云端对象。保留测试证据并由操作员决定如何处置测试分支。缺少授权或凭据时在总矩阵中记为 `blocked_environment`，不能把离线测试或跳过记录当作真实通过。
