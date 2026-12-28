# ReviewPlan 构建、验收与复查

先在 Apple Silicon Mac 安装完整 Xcode 27 和 macOS 27 SDK。以下命令均从解压后的工程根目录运行。Swift 工程使用本地包。认证与事件服务使用 Node.js 24.24.0 的内置 HTTPS 和 SQLite。除明确标出的依赖准备、公网只读检查和另行批准的沙盒联调外，测试使用临时资料库、进程内远端或本机回环服务。

## 一条命令检查本机交付

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./script/verify_sync.sh
~~~

[验收脚本](../../script/verify_sync.sh)会为本次运行新建一份 `.evidence/Sync/run-…/exit-codes.tsv`，在同一目录按检查项保存命令输出。某项失败后仍继续其他检查。默认运行软件包和原生组件测试、Node 服务、跨进程恢复、文件事件、命令行、原件预览、界面测试编译、Debug 启动与 Release 构建。运行成功只表示本次选定的检查命令返回成功。Swift Testing 的汇总数包含跳过项，应以实际通过、跳过与失败行分别计数。重跑、参数组合、性能采样和故障点都不能重复累加为新的测试函数。

| 额外选项 | 执行范围与环境 |
| --- | --- |
| `--keychain` | 测试系统钥匙串。仅操作隔离标识和合成凭据，结束后删除测试项目 |
| `--contracts` | 检查 OpenAPI 3.1、七份 JSON Schema、示例、反例和原生同步写出的两份仓库快照 |
| `--transport` | 实际 HTTPS 字节传输、官方 Git LFS CLI 双向互操作、分段失败与下载进程强退 |
| `--disk` | 在新建的小型 APFS 磁盘映像中验证空间不足和重试，脚本卸载自己的临时映像 |
| `--large` | 大文本、100 至 15,004 文件的基准测试和原生渲染性能。与 `--transport` 同时使用时还会生成约 2 GiB 的合成原件 |
| `--all-local` | 以上五项与默认检查。需要完整的本地依赖和足够的临时磁盘空间 |
| `--reference <DropSpace 源码目录>` | 编译固定提交的 C# 下载器并运行原始回归和分段对照。原工程不会被修改，无需启动 Windows 应用 |
| `--ui` | 在已解锁的独立桌面上运行常规 XCUITest 和同步 XCUITest。锁屏时会单列阻断，编译通过不会计入界面运行通过 |

完整的本地检查只使用合成内容。运行前请保留足够空间并关闭其他对同一个工程构建目录的写入。在性能复测期间，另一个并行的大型负载可能影响时延。若需要保留单独截图和原始性能样本，同步复制对应运行时的 `.evidence/Sync/components/`、`scale-*.log` 和 `large-save.log`。这些日志供本机核对，可能含本机路径或随机标识。对外分享前需脱敏。

## 本地依赖

安装 Git LFS 3.8.1 和 .NET SDK 10 的方式见[下载器对照记录](TransportValidation.md)。运行参考引擎时只读取 DropSpace 的固定提交 `762419298d939f7a2584fac7dfa941e5ec52ef2a`。脚本为工具链创建独立的工作目录，不改变系统 Git 配置。一般构建 ReviewPlan 不需要这些测试工具。

独立格式验证使用 Python 3 和以下两个验证器。安装命令需要软件包源，已有离线环境可直接将 `REVIEWPLAN_CONTRACT_PYTHON` 指向对应 Python 可执行文件。

~~~sh
python3 -m venv .build/BrokerOpenAPICheck
.build/BrokerOpenAPICheck/bin/python3 -m pip install 'jsonschema==4.25.1' 'openapi-spec-validator==0.7.2'
./script/test_sync_contracts.sh
~~~

[契约检查](../../script/test_sync_contracts.py)拒绝外部引用与重复 JSON 键。它会先校验仓库中的协议示例，再读取两份由 [Swift 原生库](../../Tests/SyncTests/CloudEngine/ContractExportTests.swift)生成的临时数据。原件使用独立计算的摘要、Git blob 身份和 LFS 指针校验。私人记录还需匹配各自的目录和实体编号。完整路径、历史、配额及跨文件关联检查由 StudyStore 执行。

## 需要单独复跑时

~~~sh
./script/verify_mac.sh core
./script/test_sync.sh CloudAuth
./script/test_sync.sh CloudFormat
./script/test_sync.sh CloudEngine
./script/test_sync.sh CloudTransport
(cd Service && node --test test/*.test.mjs)
REVIEWPLAN_BROKER_NODE="$(command -v node)" swift test --filter twoAuthorizedDevicesFromLocalHTTPS
./script/test_sync_crash.sh
./script/test_sync_disk.sh
./script/test_sync_events.sh
./script/test_sync_locations.sh
./script/test_sync_components.sh
./script/test_cloud_transport.sh
./script/test_cloud_transport.sh --crash
./script/test_cloud_transport.sh --near-limit
./script/benchmark_cloud.sh
./script/verify_mac.sh benchmark
./script/build_and_run.sh --verify
./构建并打开\ ReviewPlan.command --verify-only
~~~

- 软件包全量测试包含 StudyCanvas、StudyAtlas、XCTest 和 Swift Testing。四个独立分组便于定位问题，覆盖面比完整工程小。
- [服务到 Git 的集成测试](../../Tests/SyncTests/Integration/ServiceToGitTests.swift)经过真实 HTTPS、服务进程、SSE、Swift 客户端、Git 数据库与受控的 GitHub 兼容端点。GitHub 账号和网络返回来自测试夹具。
- [进程测试](../../script/CloudCrashProbe.swift)对子进程发送 SIGKILL。每个故障点使用新克隆的测试目录，重启后核对正文、原件、私人记录、待传修订、基线与冲突。它覆盖独立编辑、同处冲突、复习记录、双端迁移、下载安装和释放缓存。电源故障与存储设备物理失效未包含在内。
- [原生组件测试](../../Tests/NativeComponents)在未显示的窗口里构建 SwiftUI 和 AppKit 控件，实际写入 TextKit，检查撤销、焦点、组合输入、亮暗模式和呈现文字。这些检查不能替代真实桌面的鼠标、键盘与系统面板验收。
- [桌面测试](../../script/test_sync_ui.sh)通过单独的 Debug 编译开关使用虚构账号和资料。标准 Release 不包含这个开关。用户输入法、屏幕锁定、辅助功能授权和系统文件面板会影响可执行的用例。
- [Release 构建与镜像](../LocalBuild.md)检查实际包内资源、架构、签名、强化运行时和权限。本机签名仅用于本机验收。正式分发需要单独的 Developer ID 与公证。

## 数据一致性检查

| 要核对的事实 | 自动检查与主要代码 |
| --- | --- |
| 本机保存与队列一起成功或一起回滚 | [Journal](../../Sources/StudyStore/Transaction.swift)、[队列](../../Sources/StudyStore/CloudSync/LocalOutbox.swift)、[进程恢复夹具](../../script/CloudSyncCrashFixture.swift) |
| 只确认成功的提交与当时已捕获的修改 | [发布](../../Sources/StudyStore/CloudSync/CloudPublisher.swift)、[应用](../../Sources/StudyStore/CloudSync/CloudApply.swift)、[重叠编辑](../../Tests/SyncTests/CloudEngine/ForwardConflictTests.swift)、[发布结果复查](../../Tests/SyncTests/CloudEngine/PublicationReviewTests.swift) |
| 修改共享范围时保留正文基线、未传修改及未选择的私人状态 | [范围变更](../../Sources/StudyStore/CloudSync/ScopeTransition.swift)、[范围回归](../../Tests/SyncTests/CloudEngine/ScopeTransitionTests.swift) |
| 复习事件去重、计划可重算、私人备份可恢复 | [主动复习](../../App/Views/ReviewAction.swift)、[双端事件](../../Tests/SyncTests/CloudEngine/ReviewEventTests.swift)、[本机恢复预览](../../Tests/SyncTests/CloudEngine/UndoPreviewTests.swift) |
| 中断任务可以重试，缓存清理不删除活跃或未确认字节 | [下载恢复](../../Sources/StudyStore/CloudSync/DownloadRecovery.swift)、[缓存管理](../../Sources/StudyStore/CloudSync/CloudMaintenance.swift)、[分组下载验证](../../Tests/SyncTests/CloudEngine/BatchHydrationTests.swift) |
| 旧证据只能在确认历史延续、操作和关键引用完全相同时使用 | [历史验证](../../Sources/StudyStore/CloudSync/HistoryEvidence.swift)、[更改与回退](../../Tests/SyncTests/CloudEngine/HistoryReuseTests.swift)、[反例](../../Tests/SyncTests/CloudFormat/HistoryWitnessTests.swift) |

所有时间、请求数、内存和测试结果以实际日志为准。请同时查看[完整验收矩阵](acceptance/ACCEPTANCE_MATRIX.csv)、[认证与事件](AuthVerification.md)、[格式与合并](FormatVerification.md)、[本机位置](Locations.md)和[下载器](TransportValidation.md)。

## 外部条件

[服务配置](../../Service/SETUP.md)与[沙盒联调](Sandbox.md)单独列出注册、配置和真实请求范围。本机脚本不申请仓库和权限，不创建付费资源，也不调用用户真实账户。GitHub App 回调、实际用户令牌刷新、真实安装与组织策略、受保护分支、真实 Webhook、外部 LFS 配额和受控写入均需在获得独立授权的沙盒上确认。没有实际证据时，要求上述环境的案例保留 `blocked_environment`。
