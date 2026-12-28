# 登录、更新提示与位置核验记录

本次运行环境为 arm64 Mac，macOS 27.3 (26C62)，Xcode 27.3 (27C47)，Swift 6.4.4，Node.js 24.24.0，SQLite 3.54.1。记录日期为 2026-12-28，UTC+8。

## 已运行

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| Node 服务 | 连续三轮各 46 项通过，0 失败、0 跳过，退出 0 | `.evidence/Sync/auth-service.log`，覆盖 [授权](../../Service/test/auth.test.mjs)、[事件](../../Service/test/events.test.mjs)、[HTTPS 与 OpenAPI](../../Service/test/https.test.mjs)、[跨账号和撤销](../../Service/test/isolation.test.mjs)、[部署文件](../../Service/test/packaging.test.mjs) |
| Swift 认证与迁移 | 本轮注册 44 项，42 项通过，2 项跳过，退出 0 | `.evidence/Sync/auth-reliability-swift.log`。本轮关闭钥匙串与真实沙盒。此前 `.evidence/Sync/auth-framework.log` 中 27 项通过，包含独立钥匙串账户 |
| Mac 位置注册表探针 | 退出 0 | `.evidence/Sync/auth-location-probe.log`。真实目录与书签接口、同名双库、旧偏好键、目录改名与同名替换、应用内和外部双向迁移 |
| macOS 原生界面 | 2 项通过，0 失败，退出 0 | `.evidence/Sync/auth-panels-ui.log`。真实文件面板与重开外部库、外部改动到达时的时间编辑冲突 |
| 独立 OpenAPI 校验 | 退出 0 | `openapi-spec-validator 0.7.2` 对 `Service/openapi.json` 返回 OK，见 `.evidence/Sync/auth-openapi.log` |

工程根目录下运行以下命令。位置探针见 [位置迁移说明](Locations.md)，部署配置见 [服务部署说明](../../Service/SETUP.md)。提交的测试不包含真实用户凭据。构建日志、测试生成的证书和 Xcode 截图均不提交到 Git。

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
(cd Service && node --test test/*.test.mjs)
REVIEWPLAN_BROKER_NODE="$(command -v node)" REVIEW_PLAN_KEYCHAIN_TESTS=1 \
  ./script/test_sync.sh CloudAuth
xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/AuthLocationApp \
  -parallel-testing-enabled NO \
  -only-testing:ReviewPlanUITests/AtlasFlowTests/testTimeSheetRejectsExternalChange \
  -only-testing:ReviewPlanUITests/StudyFlowTests/testExternalAtomicWriteInForeground test
python3 -m venv .build/BrokerOpenAPICheck
.build/BrokerOpenAPICheck/bin/python3 -m pip install openapi-spec-validator==0.7.2
.build/BrokerOpenAPICheck/bin/python3 -m openapi_spec_validator Service/openapi.json
~~~

## 进程故障与权限复测

[进程恢复用例](../../Service/test/restart.test.mjs)直接启动交付的 Node HTTPS 入口。测试夹具只在子进程内接管出站 Fetch，通过进程间通信模拟 GitHub。初始登录、回调、订阅、重投和刷新均使用实际 TLS 请求。证书仅由测试客户端信任，未改系统信任设置。以下测试没有使用真实 GitHub 账户、生产服务器或现有钥匙串凭据。

| 断点或变化 | 实际结果 |
| --- | --- |
| 发出 state 后、临时兑换票据生成后、登录成功后分别用 SIGKILL 终止服务 | 重启后仍可用原交易继续一次，重复回调和重复兑换被拒绝。上游兑换共 1 次 |
| 两个进程争用同一 SQLite 代次，首个客户端断开连接 | 其余请求返回 409。两进程终止后，同一操作号可找回已提交的完整新令牌对。再次重启后 ACK 仍生效，上游刷新共 1 次 |
| 上游已消耗旧 refresh、结果尚未抵达服务时终止进程 | 重启后先返回 409，测试时钟越过 45 秒保留窗后返回 401，未重复提交旧 refresh |
| 持久通知写入过程中注入 SQLite 失败并重启，重投后再重启 | 只有一条通知。另一条通知鉴权受阻时撤销授权，原 SSE 在测试 3 秒检查窗口内终止，没有向失效账号投递第二条。再启动后订阅返回 401 |
| 1,024 条合成推送积压 | [生命周期测试](../../Service/test/lifecycle.test.mjs) 记录每通道保留 128 条，落后游标返回 `resync-required`。清理后不再保留过期提示，去重期结束后删除投递记录 |
| 选定仓库范围缩小、通道续期和到期 | 只含未受影响仓库的通道保留。涉及移除仓库的通道终止，范围不明时整项安装重新核验。旧通道续期后旧连接关闭，通知到期不注销登录 |
| SQLite 文件变为其他人可读、状态目录权限异常、硬链接、悬空链接、孤立伴随文件 | 拒绝新写入或停止启动，就绪检查返回 503，不改动外部目标。ACK 后清除恢复密文与旧令牌摘要，过期后清理交易、订阅及会话 |
| HTTPS 域名错配、证书过期、证书与密钥不配对、秘密来源含糊或文件过大 | Node 启动检查拒绝，标准输出和错误流均未包含密钥或本机路径 |
| Mac 已保存新令牌对，ACK 暂时丢失 | [Mac 故障用例](../../Tests/SyncTests/CloudAuth/BrokerOutageTests.swift) 中连续 256 次取用凭据仍只发送一次 ACK。退避结束后补发一次，刷新操作仍只执行 1 次。订阅、SSE 和 ACK 均能保留 240 秒的 Retry-After |

三轮服务测试耗时约为 5.12、5.01、4.97 秒。日志在 `.evidence/Sync/auth-reliability-1.log` 到 `auth-reliability-3.log`，同一批测试的重复运行没有相加计数。额外单独运行记录在 `auth-restarts.log` 和 `auth-lifecycle.log`。本轮 Mac 测试使用本地 Git LFS 3.8.1 检查指针，真实外部联调的启用条件见 [隔离私库说明](Sandbox.md)。

~~~sh
(cd Service && node --test test/restart.test.mjs test/lifecycle.test.mjs)
REVIEWPLAN_SANDBOX_RUN=disabled REVIEWPLAN_BROKER_NODE="$(command -v node)" \
  REVIEW_PLAN_KEYCHAIN_TESTS=0 \
  REVIEWPLAN_OFFLINE_GIT_LFS_TOOL="$PWD/.build/transport-tools/git-lfs-3.8.1/git-lfs" \
  ./script/test_sync.sh CloudAuth
~~~

## Mac 会话隔离复测

[会话测试](../../Tests/SyncTests/CloudAuth/SessionFenceTests.swift)的 10 项检查包含在 Swift 组内。测试以可暂停的本地认证夹具复现网络等待，未调用真实账号或系统浏览器。单独命令为 `./script/test_sync.sh CloudAuth --filter SessionFenceTests`，日志在 `.evidence/Sync/auth-session-fence.log`。

- 每个运行中的请求携带发起时的用户编号、公开配置指纹和非秘密本机会话标识。该标识绑定部署和设备登录，正常刷新或重启不变，同一账号重新登录后会改变。已签名的对象请求可先做本机核验，无需额外联网或向对象主机附加 GitHub 凭据。
- 同一用户换到另一认证服务后，旧任务不能读取新凭据或向新服务提交旧库分支。订阅 POST 等待中、断线重连前和事件返回时分别切换身份，均未让旧提示生效。取消单通道只发送该通道的退订，保留设备登录。Unicode 显示相同但 UTF-8 字节不同的 Git 分支分开处理。
- 同一服务重新登录时，旧任务、返回过晚的刷新结果及旧退出确认都不能替换新凭据。另测 GitHub 拒绝现有令牌而服务会话已过期时，界面读取的账号状态要求重新授权。服务端退出响应被人为延迟时，先移除本机凭据并通知界面，远端结果晚到也不覆盖新登录。

## 能证明什么

- **AUTH-02、AUTH-05**。错误 state、非允许回调、错误 verifier、票据和 code 重放、取消、过期均不能创建错误会话。36 个并发调用共用一次刷新。不同 SQLite 连接同时申请同一 generation 时只有一个上游请求。服务持久化后模拟重启，可用同一操作号找回同一结果。上游已轮换但服务未保存结果时，明确要求重新授权。Mac 在写入新令牌对前后注入中断，确认先原子写入、后 ACK。独立钥匙串条目已实测读、写、并发旧值拒绝与删除。
- **AUTH-07、AUTH-08、AUTH-09 的认证侧**。切换账号、部署身份不同和刷新并发退出时不能交叉使用凭据。令牌有效且认证服务不可达时，Mac 可取本机凭据。停止事件服务后登录和刷新仍可工作。没有配置时不创建登录会话。课程保存、账号队列、轮询与真实窗口的判定还应结合应用层证据。
- **EVENT-04、EVENT-05、EVENT-06 的服务侧**。实际启动 Node HTTPS 进程，验证配置齐全或缺失时的存活、就绪和探测命令。真实 HTTPS 请求逐项检查 OpenAPI 路径、请求体、响应体及 SSE。对原始字节验签，拒绝错误签名、目标 App 错误、错误用户、仓库和分支。模拟 worker 写入失败后重启并重投，只有一次持久路由。实测 HTTPS 心跳、重连只读取游标之后的提示及退出后关闭连接。Swift 端断线后重新授权，按原事件 ID 恢复，并在补查提示时清空游标。过期游标、重放和积压都需重新检查收件人权限。撤销、暂停和移除仓库会终止相关订阅。消息没有正文和文件名。
- **PRIVACY-03 的服务侧**。读取临时数据库和 WAL，检查没有明文 OAuth code、票据、服务会话、刷新令牌、UAT、webhook 原文或测试文件名。检查请求日志只包含随机 ID、类别、状态码和耗时。用户主动导出、系统崩溃报告和发布产物须另核对。
- **FILES-01、FILES-02、FILES-03 的存储侧**。原生位置探针与真实 App 共享 `LibraryLocation.swift`，使用随机测试 profile，未取用实际用户课程。持久队列与私人记录在迁移前后保持，其他进程的旧目录写入会被拒绝。迁移用实际流式复制验证原字节和纳秒时刻，在六个边界注入中断，识别来源变化、磁盘不足、目标替换与授权失败。还验证了迁移后既有完整导出不包含本机位置凭据、排队状态和书签。未对真实用户磁盘做拔盘或物理断电实验。

## 现场发现与修复

原有文件面板测试在这台 Mac 上连续两次误点未关闭的选取面板。测试现在核对路径栏输入、处理输入法的额外确认、选择系统确认按钮并等待面板完全关闭。共享面板辅助函数改用短的隔离临时目录名，避免组合输入长度截断。最终两例分别在 35.739 秒与 46.035 秒内通过。未更改系统输入法或全局设置。

复核还发现，服务若只看全局撤销序号，可能误拒绝同时登录的另一用户。现按受影响的用户、安装、仓库与通道匹配，并测试已签名正文更换投递 ID、主动退订和轮换结果确认的竞态。独立核对 Docker Hub 的固定多架构镜像摘要（`.evidence/Sync/auth-docker-tag.json`），并按 Dockerfile 仅复制运行文件和迁移文件，在干净目录内以模板配置和临时秘密执行启动检查。此项覆盖运行时文件闭包和配置读取，不包含 Docker 引擎构建。

## 尚需外部环境

受控测试中，GitHub 授权服务、仓库 API 和 webhook 来源均由隔离夹具替代。Swift 交叉测试通过测试专用 URLProtocol 将真实 Mac 请求交给本机 TLS 实例，未打开真实 GitHub 登录窗口。未创建外部服务或仓库，未调整任何权限和付费设置。

- **AUTH-01、AUTH-04、AUTH-06、EVENT-04、PRIVACY-05 的 GitHub 部分**需要已注册且允许隔离账号使用的 GitHub App、受信任的 HTTPS 服务和回调、真实 secret 和真实隔离仓库。应验证授权和安装范围、UAT 到期和旧令牌失效、真实推送与授权撤销。
- GitHub 私库创建、代表用户的条件写入与 Git LFS 传输权限必须在相同安装和真实用户访问令牌下验证。服务的模拟身份断言无法替代这些项目。
- 本机通过的是 Node 进程部署入口。这里没有安装 Docker 或 Podman，容器构建与生产域名、证书、密钥管理和公网部署均未验证。
