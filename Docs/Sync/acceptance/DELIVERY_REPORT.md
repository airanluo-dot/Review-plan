# ReviewPlan 1.0 · 构建 6

**macOS 原生应用、同步与下载器交付报告**　2026 年 12 月 28 日，北京时间

**结论**　Mac 端已构建，安装镜像已挂载、拷贝并再次验签。认证与事件服务可在本机运行。开发包 107 项验收覆盖 14 个领域，**78 项通过，29 项受外部环境限制**。所有要求真实 GitHub 沙盒的组合项都保留为受阻。未部署生产服务，尚不能将真实账号、云端写入、LFS 配额和 Webhook 标为验收通过。

## 先使用

1. 打开同目录的 `ReviewPlan-1.0-build6-macOS27-arm64.dmg`，将 ReviewPlan 拖到“应用程序”。适用 Apple Silicon、macOS 27 或更新版本。此包使用本机签名和强化运行时，未用 Developer ID 签名或公证。其他 Mac 若受安全策略限制，可按源码中的 `Docs/LocalBuild.md` 用 Xcode 本机构建，不建议关闭系统保护。
2. 无需登录即可使用现有资料库、示例、原生编辑、画布、整理和导出。按 ⌥⌘G 打开“GitHub 与同步”，⇧⌘R 立即同步，⌥⌘J 打开下载管理。接入真实账号之前先准备下文的外部配置。
3. `ReviewPlan-1.0-build6-Source.zip` 含当前源码、Swift 包、Xcode 工程、服务、示例、测试及操作说明。`ReviewPlan-QA.zip` 含脱敏日志、复测记录、四幅测试窗口截图和源码清单。`ACCEPTANCE_MATRIX.csv` 保留原表编号和验收条件，逐项填写结果与依赖。`SHA256SUMS.txt` 用于校验同目录交付文件。

## 工程和范围

对现有远端 `airanluo-dot/ReviewPlan` 执行了分支核对。实际使用 `codex/native-workspace`，基线 `52750e4a21eb1bbd2238fc84321c7b851e36639f`。交付前再次查询远端，该分支仍指向同一提交。远端默认分支 main 仍为早期提交。改动保留在现有本地工作树，源码归档包含未提交的实现。未向 GitHub 推送、创建真实仓库、改权限、发布 Release 或变更账单。

读取开发包 34 个文件并核对 33 个列出的文件摘要。保留旧只读 GitHub 来源、原生资料管理、content v1、既有 UUID 与私人档案、现有导出和恢复流程。未开发 Windows、移动或独立网页客户端，未修改 LifeOS。沿用原有应用标识和资料根。版本与变更以归档源码为准。

| 功能 | 入口与实现 |
| --- | --- |
| 登录、授权、更新通知 | “设置 → GitHub 与同步”。`App/CloudAccountSettings.swift`、`Sources/StudyStore/CloudAuth`、`Service/src`。系统浏览器、PKCE、一次性票据、钥匙串、刷新轮换和 ACK、Webhook 验签、SQLite 事件队列、SSE 和条件轮询 |
| 发现、创建、首次与增量同步 | `App/Sync` 和 `Sources/StudyStore/CloudSync`。用户明确选择仓库、分支和共享类别。固定提交读取、完整树验证、磁盘暂存、本地事务及待传队列，发布时校验旧分支提交 |
| 合并、删除与恢复 | `CloudFormat`、`App/CloudReview` 和 `App/Views/RecoveryHistory.swift`。按 UUID、字段及内容块合并，保留双方原件与共同版本，按因果记录恢复。历史恢复产生新提交，撤销先预览影响 |
| 私人学习记录 | 备注、收藏、掌握状态、画布、时间和按设备续读。内容块的日历按钮用于主动记录复习。稳定事件编号去重，版本 1 算法重算建议时间。不会自动改变掌握状态 |
| 收件箱与原件 | 预览、领取、改名、选择课次并正式导入。普通 Git 与 LFS、先确认原件再发布指针、按需下载、离线保留、缓存清理、历史取回和完整导出 |
| 资料位置 | 位置管理、外部书签、改名移动、独立复制、回收站和受控迁移。迁移核对后才切换使用目录。旧副本保留。未获得可靠时间的原件可在时间线补充个人时间 |

## Windows 下载器移植

实际对照 DropSpace 提交 `762419298d939f7a2584fac7dfa941e5ec52ef2a`，包含 26 个 C# 源文件与功能清单。依照原引擎和界面在 Swift、AppKit、SwiftUI 中实现，保留 DropSpace 与 NovaClip 的许可和署名。对应表在源码的 `Docs/Sync/DownloadRoutes.md`、`Transport.md` 和 `TransportValidation.md`。

- 旧只读来源、首拉、增量、Git blob、LFS、按需及固定原件、收件箱、历史、冲突、回收站取回和手工链接统一调度。认证、SSE 与上传按自身协议处理。未把其他 Windows 产品功能带进 ReviewPlan。
- 每次可同时传输 1 至 3 个文件，自动或手动管理 1 至 256 个连接，速度上限 0 至 1,024 MiB/s。接口权限、服务端限流与本机预算同时生效。配置上限并非对公网速度或实际并发数的保证。
- 手工链接默认留在内存，可单独选择由本机钥匙串记住。默认目录按归属隔离并核对书签，防止写入已登记的课程和认证目录。Git 与 LFS 使用对象身份和重新申请的临时授权。直链换签不能拼接旧数据。
- 静态复查覆盖 245 个生产源文件、16 组路径和 85 个 API 调用位置。32 个旁路反例和 8 个删除保护的反例全部被检测。60 个原 C# 与 Swift 分段计划的端点摘要相同。原 C# 回归在这台 Mac 上用 .NET 10.0.405 执行，未运行 Windows 客户端。
- 暂停、另一资料库接手、过期后重取授权共 6 轮、12 次成功。另有 12 轮共 1,200 次取消竞态。4 次真实下载进程强退复查覆盖完整断点、单段损坏、超大收据和 ETag 改变。只在身份和校验可证明时复用片段。

## 实际验证

Apple M5 Max，64 GiB，macOS 27.3（26C62），Xcode 27.3（27C47），Swift 6.4.4，Node.js 24.24.0，Git 2.54.0，Git LFS 3.8.1。以下命令从工程根目录执行。引用的日志位于验收证据包。

| 运行内容 | 实际结果 | 主要证据 |
| --- | --- | --- |
| `./script/verify_mac.sh core`，启用合成钥匙串与本机 Node | 退出 0。91 个 XCTest 通过。Swift Testing 登记 382 项，365 通过、17 按条件跳过。7 组严格内容校验零提示 | core.log |
| `cd Service && node --test test/*.test.mjs` | 退出 0。47 项通过，零跳过。两台模拟设备经过真实本机 HTTPS 服务、一次刷新、一次签名通知、一次响应丢失确认和 156,800 字节 LFS 取回 | service.log、service-to-git.log |
| `./script/test_sync_crash.sh`、`test_sync_disk.sh`、`test_sync_events.sh` | 各退出 0。123 处 SIGKILL，两轮 10 进程抢写，4 个临时 APFS 空间不足点。20 次原子写入合并成一次稳定更新 | process-crash.log、apfs-pressure.log、file-events.log |
| `./script/test_sync_contracts.sh`、`test_sync_locations.sh` | 各退出 0。OpenAPI 3.1 的 12 条路径、7 份 Schema、13 组示例和 46 个反例。真实书签、目录替换与位置回迁 | wire-contracts.log、native-locations.log |
| `./script/test_sync_components.sh`、`test_sync_ui.sh` 与 `xcodebuild … -only-testing:… test` | 16 个非显示原生组件测试通过。开发期间分组实测 45 个当前桌面用例，各自末次通过，含键盘同步、辅助功能读取、中文组合输入、冲突对照、下载设置和大型目录搜索 | native-components.log、mac-ui.log、mac-screens/ |
| `./script/test_cloud_transport.sh`，另加 `--near-limit` 和 `--crash` 分别执行 | 普通、近上限复跑和强退命令均退出 0。实际回环 TLS、裸 Git、官方 CLI 下载、反向上传及逐字节校验 | tls-lfs.log、near-limit-lfs.log、restart-lfs.log |
| `./script/test_cloud_transport_reference.sh <DropSpace目录>`，`python3 -B script/check_download_routes.py --self-test` | 各退出 0。原始引擎回归与下载入口复核通过 | original-engine.log、routes.log |
| `./script/build_and_run.sh --verify`、`./script/verify_mac.sh release`、`./script/package_dmg.sh <ReviewPlan.app>` | 各退出 0。隔离 Debug 实例启动并正常退出。Release 仅含 arm64，签名、实际权限、镜像布局和拷贝后复验通过 | debug-launch.log、release.log、package-verify.log |

**复测说明**　完整批次初跑有两条失败记录，未从原始清单删除。服务测试客户端在流开始后遇到超时，已修正测试工具并增加受控超时用例。另一次并行运行中，一项模拟事务中断先遇到文件系统错误，后续 6 轮定向回归及完整核心复跑均通过。近上限测试初跑有暂停和时序断言失败，复跑全组通过。原 GUI 地址输入受中文标点和候选影响，改用固定数字不安全输入验证拒绝与取消。标准回环 URL 由解析器单测独立验证。大型目录搜索使用唯一数字后缀寻址，再核对完整目标文件名。桌面测试为分组记录，未将其声称为整套一次通过。首次安装镜像的可执行文件含构建用户路径。Release 现会移除调试符号并在验签前检查路径，已重新构建和挂载。6 项打包测试和最终 24 个应用包文件检查均通过。未测试实体断电、完整人工读屏或真实公网下载的系统面板全流程。

## 容量与时间

按 `./script/benchmark_cloud.sh` 的本机合成对象图测量，文件和实体分别统计。下表选取同一轮连续执行的 `capacity-active-run.log`。打开耗时从首次预览开始累计，增量和复查分别计时。这里不包含 GitHub 公网延迟。

| 文件 | 逻辑实体 | Git 字节 | 首次打开 | 单文件增量 | 无变化复查 | 峰值内存 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 195 | 1,000,000 | 0.21 s | 0.11 s | 0.01 s | 59 MiB |
| 1,000 | 1,995 | 10,000,000 | 1.83 s | 0.83 s | 0.05 s | 205 MiB |
| 4,000 | 7,995 | 40,000,000 | 7.20 s | 2.97 s | 0.14 s | 263 MiB |
| 15,004 | 30,003 | 1,073,741,824 | 56.86 s | 22.22 s | 0.57 s | 777 MiB |

最大库分配磁盘约 2.07 GiB，首拉 15,004 个对象，单正文变化只下载 1 个，无变化 0 个。固定副本另一轮测量包含长时间间隔，累计首次打开 950.86 秒，记录保留在 `capacity.log`。网络等待中保存 100 KB 文本 60 次，P95 为 15.01 ms。近 1 GiB 库连续保存 80 次，P95 为 16.06 ms。原始采样位于 `samples/`。

独立 HTTPS 夹具上传、复查和下载 2,147,483,647 字节原件，原生阶段约 12.06 秒，测试进程峰值约 135 MiB。服务器记录 PUT 1 次、verify 1 次。双窗口模拟远端的小文本测试，从保存到确认 64.70 秒，对端收到 119.85 秒。上述数据不能推算公网带宽、GitHub 额度或真实多机服务时效。

## 外部配置和未验证项

29 项真实联调受阻，详见 CSV 的 `blocked_environment` 行。没有启用额外收费资源。以下条件集中列出，凭据应由部署端保管。

| 仍需准备 | 影响与下一步 |
| --- | --- |
| 已注册 GitHub App 的 App ID、Client ID、slug、服务端 Client secret 与 Webhook secret | 设置授权回调 `/v1/auth/github/callback`、Webhook `/v1/github/webhooks`，验证实际登录、授权范围、撤销、过期刷新和签名投递 |
| 公开 HTTPS 域名、证书与私钥、32 字节随机存储密钥的 Base64 值、可持久写入的私有 SQLite 数据目录 | 按 `Service/.env.example` 与 `Service/SETUP.md` 部署并核对就绪状态。Mac 只填写服务地址、Client ID 和 slug。未在生产环境部署，容器镜像未用 Docker 实跑 |
| 获准的独立测试账号、选定安装范围、独立私库和非默认分支、组织授权、可用 LFS 额度与第二台 Mac | 根据 `Docs/Sync/Sandbox.md` 在隔离环境验证真实 GitHub 访问、创建、并发发布、规则拒绝、LFS 计量与多机时效。普通发布使用严格旧 HEAD 检查，真实沙盒确认前默认不启用快速发布 |
| 对外分发所需的 Apple Developer ID 与公证配置 | 当前为本机签名安装包。未执行正式对外分发 |

真实 GitHub 仅做过免登录只读样例核对，15 个文件、6,496 字节与本机样例一致。用户令牌、真实付费额度、生产服务及其配置没有被用于模拟联调。

## 停用与恢复

暂停或断开会保留本机资料和未传记录。发布结果不明时，先让应用核对同一提交及其历史。不要手工删除队列或强推。改为公开不会让旧的 Git 历史自动消失。迁移中断后在“资料库位置”继续核对。需要退回旧构建前，先补齐所需原件，完成并验证私人备份。私人备份包含个人记录，需由本人妥善保管。
