# 0.1.2 验收证据与复跑入口

验收按[本版 61 行](qa/acceptance.csv)的“要求环境”列判定。表中“证据路径”相对 CSV 所在的目录解析。每个有外部依赖的用例都保留原编号和原操作要求。[历史对照](qa/legacy.csv)只追溯规则。以下为合成数据或公开项目的代码检查，不包含真实课堂资料、设备码或密钥。

## 本机记录

| 证据 | 对应用例与解释 |
| --- | --- |
| [Swift 测试名和耗时](evidence/swift.txt) | D1、D2、D3、D5、O1 对应 CloudConnectionRecoveryTests、ScopeTransitionTests、CloudDiscoveryTests。D4、O6 对应 ReviewEventTests、ReviewStudyTests。O5 对应 BackupAutomationTests 与旧格式回归。O7 对应 MathSyntaxTests、MathTypesetterTests 和 ReadingTests。仅编译进入 Linux 的测试计入本机统计。 |
| [调度与原件测量](evidence/measurements.txt) | O2 至 O4。虚拟时钟模拟 7 次编辑。调用次数由 MemoryRemote 记录，不能折算为 GitHub 账单或物理网络时延。2 GiB 流式夹具只检查本地字节、限额、指针和去重。 |
| [进程中断检查](evidence/recovery.txt) | 集成中的 Linux 副本。SIGKILL 覆盖提交前后、回滚、下载、逐出、确认、复习、交叉编辑及迁移。两个写入竞态分别检查独立块都能写入和同块只接受一个版本。没有做物理断电试验。 |
| [服务及协议检查](evidence/contracts.txt) | O9。Node 24.24.0 在隔离目录运行本地 HTTPS、事件、重放和授权回归。Swift 生成的两组快照交给 Python 校验器检查 7 份模式、OpenAPI、样例与反例。 |
| [打包与校验](evidence/build.txt) | D6、O8、O10。三组 Xcode 配置与 plist、更新版本、授权白名单、合成 Mach-O 头、通知文件、拒绝公证后不装订。Linux 优化构建只生成 CLI 和基准工具。 |

本机完整 Release 回归对应 99e532a，合计 547 项。4c15c3b 细化了图谱搜索与画布专注菜单、缩放边界，并修正手动将 LFS 转为普通 Git 时的跨存储去重。之前的 Debug 和定向测试没有重复计数。

在模拟网络尚未应答时连续保存 60 次 100 KB 正文，开启 `REVIEWPLAN_CHECK_LATENCY=1` 的 Release 首轮 P95 为 331.96 毫秒，未达到仓库 100 毫秒门槛。减少无标记行的重复处理，保留原 UTF-16 边界，较长的原正文沿用有前置核对的增量提交。没有取消事务、摘要或落盘校验。最终同样在普通工作盘上复测，P95 为 65.99 毫秒。详见原始毫秒样本。这里测量的是本机保存，不是联网提交。

## 诊断与修正

- 单个仓库首次返回 502 时，已有传输层会自动重试并成功。改用单库 404 验证错误隔离和用户发起的单项重试，另外保留全局认证、分页和限流失败场景。
- Linux 的排他安装先创建目标硬链接，原来要等 writer 销毁才移除临时名。保持 writer 存活时，正常文件会被判断为多链接对象。改为文件身份复核后立即移除临时名。原测试 `onlyUnownedNonRecoverableCacheCanBeReclaimed` 与链接保护断言均保留。
- 首次导出协议夹具时路径不满足保护条件，拒绝写入。改用 `.build/WireContracts/<UUID>`，不放宽目录保护。
- 真正无分支仓库缺少可作为 CAS 条件的父提交。初次 Contents 请求不带覆盖用的 SHA，前后复核授权、分支、清单与根提交。若第三方抢先写入了其他文件，GitHub 可能已将清单附在其提交之后。客户端会停止连接，保留远端现场供核对。

## 原生检查

[首次验证](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52441121378) 对应 fcef488，GitHub 多次未能分配托管运行器，在任何步骤执行前取消。[主验证重试](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52443451248) 对应 4c15c3b。[首次附加检查](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52442179323) 同样未分配到运行器。[原生附加重试](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52447365316) 对应 99e532a。只使用公开仓库标准 xcode-27 运行器。以实际完成的步骤和产物作为证据。队列、语法解析、测试框架编译和历史截图都不算运行通过。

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
