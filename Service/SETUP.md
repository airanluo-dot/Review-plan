# ReviewPlan 认证与更新提示服务

0.1.1 的默认连接由 Mac [直接向 GitHub 申请设备授权](../Docs/Sync/DeviceLogin.md)。本页仅适用于「高级设置」里的可选服务。登录使用系统浏览器、GitHub App 用户授权、PKCE S256 和服务端兑换。课程正文、备注和原件由 Mac 直连 GitHub 与 Git LFS。服务会接触 GitHub 令牌和 webhook 正文，验签后仅保留必要的路由字段。此实现没有额外网页客户端，也不使用安装私钥、个人访问令牌或 device flow。

## 可先在本机运行的验证

使用 Node.js **24.24.0** 和 `openssl` 命令。生产代码只使用这个 Node 版本随附的 HTTPS、Fetch、Crypto 和 SQLite 接口，运行时版本固定在 [package.json](package.json) 与 [Dockerfile](Dockerfile)，无需安装 npm 包。SQLite 使用 WAL、完整同步、外键和单机文件锁。它适合一个持久本地卷上的一个服务实例，不能把同一数据库放到网络共享卷或横向复制多个独立数据库。[Node.js SQLite](https://nodejs.org/docs/latest-v24.x/api/sqlite.html) · [Crypto](https://nodejs.org/docs/latest-v24.x/api/crypto.html)

在项目根目录执行下列命令。测试使用随机的内存凭据、临时证书和本机回环地址。GitHub 端由请求夹具替代，连接本机 HTTPS 实例时只信任本次测试生成的证书。不会设置系统信任、创建 GitHub 仓库或调用用户的真实授权。

~~~sh
(cd Service && node --test test/*.test.mjs)
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
REVIEWPLAN_BROKER_NODE="$(command -v node)" REVIEW_PLAN_KEYCHAIN_TESTS=1 \
  ./script/test_sync.sh CloudAuth
~~~

第二条命令附带了独立随机账户的 macOS 钥匙串测试和 Swift 客户端与本地 HTTPS 服务的交叉验证。测试结束会删除该钥匙串条目。测试目录位于工程 `.build` 及系统临时目录。普通应用没有替换 GitHub 地址或跳过服务器证书验证的开关。

仅复测服务进程恢复时运行 `(cd Service && node --test test/restart.test.mjs test/lifecycle.test.mjs)`。测试会结束自己启动的临时 Node 子进程、关闭客户端连接并重开临时数据库。使用本机 TLS 及独立的进程间测试夹具，外部 GitHub 请求不会离开测试进程。没有在正式服务中增加跳过鉴权或替换上游地址的运行选项。

## 创建 GitHub App

1. 在 GitHub 的个人或组织设置中进入 **Developer settings → GitHub Apps → New GitHub App**。填写名称、已有项目主页和维护者说明。自用可选私有 App，向其他用户开放安装时选择允许外部账号安装。App 可见性与课程仓库可见性分别设置。
2. 将 **Callback URL** 固定为 `https://<broker-host>/v1/auth/github/callback`，只配置自己的受信任服务。关闭安装即发起用户授权的选项，从 Mac 发起授权时服务才会颁发有 PKCE 绑定的 state。不要在 GitHub 登记 `reviewplan-auth:`，该专用 scheme 仅用于服务把临时票据交回 Mac。
3. 启用 **User-to-server token expiration**。请求显式包含 `scope=offline_access`，刷新时使用授权请求对应的 Client secret。权限由 GitHub App 注册和用户对仓库的实际权限共同决定。[授权与 PKCE](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app) · [令牌轮换](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)
4. 授予 **Metadata read**、**Contents read and write** 与 **Repository creation write**。创建个人私库使用 [认证用户创建仓库接口](https://docs.github.com/en/rest/repos/repos#create-a-repository-for-the-authenticated-user)。不需要申请 Administration、Workflows 或私有邮箱。安装时建议选择 **Only select repositories**。企业审批或 SSO 仍须在 GitHub 上完成。授权列表按 [安装和仓库接口](https://docs.github.com/en/rest/apps/installations) 完整分页，固定 REST 版本 `2026-03-10`。
5. 启用 **Webhook**，URL 为 `https://<broker-host>/v1/github/webhooks`，选择 JSON 与证书校验。使用独立高熵 webhook 密钥。订阅 **Push** 和 **Repository**。服务还处理 GitHub App 自动投递的 `installation`、`installation_repositories` 与 `github_app_authorization`。检查首个 ping 和测试推送的投递状态。[事件合同](https://docs.github.com/en/webhooks/webhook-events-and-payloads) · [原始字节验签](https://docs.github.com/en/webhooks/using-webhooks/validating-webhook-deliveries) · [投递最佳实践](https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks)
6. 保存 App ID、Client ID、App slug（GitHub 应用主页中 `/apps/` 后的标识）。生成 Client secret，直接放入部署平台的秘密管理器中，无需生成 GitHub App 私钥。安装入口为 `https://github.com/apps/<app-slug>/installations/new`。

## 服务端配置与启动

使用 [.env.example](.env.example) 制作部署平台配置。将实际文件放在工程外的受保护配置目录。开发与生产必须使用独立的 App、HTTPS 域名、密钥和数据库。部署账户仅需读取挂载的密钥并写入一个独占状态目录。不要把密钥粘到聊天、源代码、命令行参数、Mac 设置或日志中。

| 配置 | 约束 |
| --- | --- |
| `REVIEWPLAN_PUBLIC_URL` | 小写 HTTPS 域名，不含尾斜杠、路径或查询。对外端口 443。所有回调从此值及固定路径产生。 |
| `GITHUB_APP_ID` · `GITHUB_CLIENT_ID` · `GITHUB_APP_SLUG` | 实际注册返回的数字 App ID 和两个公开标识。数据库绑定这三项及公开 URL，变更部署身份须用新数据库并重新登录。 |
| `GITHUB_CLIENT_SECRET_FILE` · `GITHUB_WEBHOOK_SECRET_FILE` | 不同的秘密文件，后者至少 32 个可打印非空白字符。也可使用同名去掉 `_FILE` 后的秘密变量，二选一。 |
| `REVIEWPLAN_STORAGE_KEY_FILE` | 由部署密钥管理器生成的 32 个安全随机字节的规范标准 Base64 编码，带末尾填充。当前密钥、轮换旧密钥及两个 GitHub 秘密必须彼此不同。用于 AES-256-GCM 保护短时验证码、刷新结果和事件验证用 UAT。 |
| `REVIEWPLAN_TLS_CERT_FILE` · `REVIEWPLAN_TLS_KEY_FILE` | 公网主机的 PEM 完整证书链和配对私钥，由只读挂载提供。启动时检查证书与私钥配对、有效期和 SAN 域名。内部代理到进程同样使用 HTTPS 并验证证书。 |
| `REVIEWPLAN_STATE_DIR` | 绝对目录，由运行服务的账号独占，权限 `0700`。数据库及其 WAL、共享内存和回滚日志文件由相同账号独占，权限 `0600`。首次启动在单个事务中依次执行 [001.sql](migrations/001.sql)、[002.sql](migrations/002.sql) 和 [003.sql](migrations/003.sql)。旧库按版本升级，拒绝未知数据库版本。 |
| 时间与队列 | 登录事务最长 600 秒，服务会话默认 90 天，刷新响应恢复 900 秒，事件授权缓存最多 600 秒，通知重放 300 秒，delivery ID 保留 7 天。所有 TTL 以秒为单位，值域见 [core.mjs](src/core.mjs)。 |
| 通知与诊断 | `REVIEWPLAN_EVENTS_ENABLED=false` 停止 SSE 授权并清空订阅，撤销事件仍生效。`REVIEWPLAN_LOG_LEVEL=silent` 关闭逐请求摘要。默认日志只含随机请求 ID、类别、响应状态与耗时。 |

在已配置运行环境下，从 `Service` 目录运行。`--check` 会验证配置、打开或迁移数据库并测试持久写入。它不会向 GitHub 验证真实密钥。

~~~sh
node --env-file=/etc/reviewplan/broker.env src/server.mjs --check
node --env-file=/etc/reviewplan/broker.env src/server.mjs
~~~

秘密挂载必须是普通文件。认证、webhook 和存储密钥文件最多 4 KiB，证书和私钥各最多 1 MiB。启动检查拒绝关闭上游证书验证的配置。证书更新后重启服务，检查就绪探针和实际公网证书链。

进程默认监听 `127.0.0.1:8443`。对外由 TLS 透传或受信任的 HTTPS 反向代理提供 443 端口。不要改写 webhook 正文、转发凭据至其他主机或缓存回调。代理和 APM 必须关闭原始 URL、查询、请求头、响应头及请求体记录，尤其是授权码、票据和临时授权。为 SSE 禁用响应缓冲，代理空闲超时要长于 15 秒心跳间隔。Webhook 请求默认上限 5 MiB，可调到 25 MiB。超限会拒绝接收，Mac 依靠周期检查补齐。按入口负载配置额外的连接和速率限制。

可用同一组环境变量运行 `node --env-file=/etc/reviewplan/broker.env src/probe.mjs` 检查本地 TLS 连接与就绪状态。也可从可信网络验证两个公开路径。

~~~sh
curl --fail --silent --show-error "https://<broker-host>/healthz"
curl --fail --silent --show-error "https://<broker-host>/readyz"
~~~

`/healthz` 返回进程存活状态。`/readyz` 仅在配置有效且队列能读写时返回 200。若 TLS 配置缺失进程直接退出。若 TLS 可用而应用秘密或持久队列缺失，只有健康检查仍可使用，业务接口返回 503。如果持久队列中已有连续失败五次以上的任务，就绪检查会暂时返回 503。解决存储问题后正常启动服务，后台工作线程会重试积压任务，恢复后再检查就绪状态。不要手工清空队列。上述状态都不能证明 GitHub 授权已通过。

若收到 `storage-permissions` 或 `storage-changed`，先停止服务，核对专用卷、所属账号和文件权限。状态目录必须为该账号的真实目录，数据库与伴随文件必须为同一账号的单链接普通文件。发现外部链接、孤立的 WAL、卷更换或来源不明的数据库时，保留原文件，按原部署恢复完整卷后再启动。不要递归修改其他目录权限或单独删除 WAL。

### 容器运行

在 `Service` 目录构建。为容器单独准备 `broker.env`，把监听地址改为 `0.0.0.0`，选用样例中的容器内路径，确保 `node` 用户可读秘密文件并独占持久卷。构建上下文只包含运行时源码、迁移及包信息。基础镜像已固定到 [Docker Hub 的官方发布索引](https://hub.docker.com/v2/repositories/library/node/tags/24.24.0-bookworm-slim) 给出的多架构摘要。升级时按 [Docker 的版本固定建议](https://docs.docker.com/build/building/best-practices/#pin-base-image-versions) 同时更新版本与摘要，重新验证对应架构。

~~~sh
docker build -t reviewplan-broker:1.0.0 .
docker run --name reviewplan-broker --read-only --cap-drop=ALL \
  --security-opt=no-new-privileges --env-file /etc/reviewplan/broker.env \
  --mount type=volume,src=reviewplan-broker-state,dst=/var/lib/reviewplan \
  --mount type=bind,src=/etc/reviewplan/secrets,dst=/run/secrets,readonly \
  -p 127.0.0.1:8443:8443 reviewplan-broker:1.0.0
~~~

## Mac 设置和联调

在「设置 → GitHub 与同步 → 高级设置」开启「使用自定义认证服务」，填写可信的服务地址、客户端 ID 和应用标识，参见 [公开配置样例](CloudConfiguration.example.json)。配置存于当前应用容器的 `Application Support/ReviewPlan/CloudConfiguration.json`。部署也可一次性提供 `REVIEWPLAN_BROKER_URL`、`REVIEWPLAN_GITHUB_CLIENT_ID` 和 `REVIEWPLAN_GITHUB_APP_SLUG`，可选 `REVIEWPLAN_EVENTS_ENABLED`。环境覆盖只接受完整配置，不会和其他来源拼接。客户端只在本机钥匙串中持久化令牌对、有效期、账号、设备服务会话和刷新操作标记。

1. 点击「登录 GitHub」，在系统浏览器选择账号并授权。关掉浏览器授权窗口可以取消。登录后点击「刷新授权」，检查安装账号、选定范围和内容权限。
2. 在「安装并选择仓库」中只选择隔离测试仓库。回到资料库选择器，核对数字 ID、分支、可见性和协议后再连接。用另一测试账号验证不能列出未获授权的私库。
3. 在隔离库写入合成改动，检查 webhook 返回 202、在线 Mac 收到提示后重新从 GitHub 读取固定快照。暂停事件服务并再次修改，检查轮询恢复。重复投递和乱序事件只能触发重新检查。
4. 在 GitHub 中移除仓库、暂停安装或撤销授权，确认相应订阅停止。验证实际的令牌到期与轮换，检查同一 generation 的并发访问只产生一次刷新。在独立环境验证应用内私库创建、严格条件发布及 Git LFS 原件往返。真实测试须使用相同 GitHub App 的用户令牌，普通 REST GET 的成功无法证明上述权限组合。

## 故障与停用

- 服务使用 [OpenAPI 合同](openapi.json)。`/v1/auth/start` 只接受 `reviewplan-mac`，回调只向 `reviewplan-auth://github/callback` 返回交易号和一次性票据。`/v1/auth/refresh` 把随机操作号、会话、generation 与旧 refresh 的摘要绑定。新一代整包进入钥匙串后才 ACK。服务端先加密保存结果，再发响应。响应丢失时同一请求可在 TTL 内取回。若 GitHub 已旋转但服务未能保存结果，或无法确定交换结局，需重新登录。不要重试另一条 refresh 授权或覆盖旧账号队列。
- 通知订阅和 SSE 分别需要服务 Bearer 与 `X-ReviewPlan-Channel`，订阅另需当前 UAT。重连使用 `Last-Event-ID`。失效游标或超过 128 条待提示会触发 `resync-required`。断开的通道在数据库中也至多保留 128 条提示。若通知因超量或到期被回收，落后游标重新核验授权后会收到补查提示。每批通知发送前重新核对用户、安装与仓库交集。服务限流或 GitHub 不可用时暂不发送，Mac 继续周期检查。
- `401` 重新登录，`403` 检查授权与组织策略，`409` 检查会话代次或重复请求，`429` 按 Retry-After 等待，`503` 先核对就绪状态和磁盘权限。GitHub 的签名没有新鲜性证明，去重保留期仅限制本地记录体积。验证失败或超过请求上限时 GitHub 端可检查投递状态，处理失败时重投原 delivery。禁止把原始 webhook 复制到诊断报告。
- 同一 delivery ID 和正文不会重复执行。若相同已签名的授权撤销正文带有另一个 delivery ID，服务立即关闭该用户的订阅，并在解密恢复响应后、返回给 Mac 前重新向 GitHub 核对授权。此过程不会发出第二次刷新。相同撤销正文一分钟内最多接受八个不同投递编号。用户、安装、仓库和通道的失效记录单独核对，避免因一个用户退出而打断另一个用户登录。明确移除的仓库只关闭涉及它的通道。无法从移除列表判断范围时，要求该安装重新订阅。授权检查还在等待 GitHub 响应时也会独立检查通道有效期，撤销或过期会终止连接。
- 更换存储密钥时，先把旧密钥挂载为 `REVIEWPLAN_PREVIOUS_KEY_FILE`，用新密钥启动并确认就绪。等待超过所有短期加密记录的最长 TTL 和清理周期后移除旧密钥并重启。Client secret、webhook secret 和证书在 GitHub 或可信部署端配套替换，重启后检查真实授权和测试投递。轮换期间遗漏的事件由 Mac 轮询补齐。
- 关闭更新提示、单库暂停、断开资料库、退出本机账号、从 GitHub 撤销授权分别生效。退出仅删除该设备会话和事件路由。服务不可达时本机仍清除凭据并提示远端退出未确认。切换账号不会把旧库的队列转给另一个账号。停止服务可发送 SIGTERM，不会删除 Mac 资料或 GitHub 仓库。回滚服务时只使用兼容同一数据库版本的构建，保留状态卷与部署密钥。
