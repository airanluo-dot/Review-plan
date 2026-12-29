# ReviewPlan 0.1.2 开发验收

本版基于 `codex/native-workspace` 的 `4bc92469c8830bcfd43f339fe909c71d8a5eaaae`，与 `v0.1.1` 一致。旧版 [1.0 Build 6 报告](../Sync/acceptance/DELIVERY_REPORT.md)只用于追溯，不能代替本版测试。

[最终安装验证](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52475679745) · [程序与镜像校验值](evidence/SHA256SUMS.txt) · [Mac 菜单截图](Evidence.md#菜单和-pdf-的实测截图) · [备份及迁移](../Backup.md)

## 本版结论

**61 个场景中，25 项通过，36 项因环境或授权不足保留受阻状态。** D1 至 D6 的 13 项均有新证据。另有 12 项优化场景通过。历史通过数不计入本版结果。

- 首次选库、创建恢复、分享范围、状态回执、离线原件、备份、复习、公式和升级路径已完成本机或隔离测试。查看[菜单实测截图](Evidence.md#菜单和-pdf-的实测截图)和[逐项证据](qa/acceptance.csv)。
- 原有 29 项外部受阻场景和本次新增 7 项仍受阻。O1-2、O9-1、O9-2 缺专用真实账户、私库与双 Mac 环境。O5-2 缺第二台 Mac。O6-2 和 O8-1 缺真实通知授权与辅助功能操作。O10-2 缺发布凭据及公证授权。
- 应用为临时签名的开发构建，未用 Developer ID 或公证。没有发布正式版本、签名更新清单或修改实际安装。临时签名可能触发系统安全提醒；如受阻，可参照[源码构建说明](../LocalBuild.md)，请保留系统安全保护。

## 验收索引

[本版 61 项](qa/acceptance.csv) · [证据与复跑方法](Evidence.md) · [107 项历史对照](qa/legacy.csv)

Mac 原生主验证、最终 23 项组件测试、安装与重开演练均通过。真实私库和公网下载等明确受限的用例保留跳过记录。

在 Debian 13 x86_64 与 Swift 6.2.3 上，99e532a 的 Release 配置通过 236 项 XCTest 与 311 项 Swift Testing。后续增加了分页检索回归。1b51c4a 的 548 项复核中有一次保存延迟超标，三轮独立复测均达标，详见[分轮数据](evidence/index-release.txt)。测试数与验收场景数口径不同。详见[脱敏测试明细](evidence/swift.txt)。真实私库、双 Mac、付费 LFS、签名和公证均需各自的外部条件。

在项目根目录运行 `python3 Docs/Acceptance-0.1.2/qa/check.py --report` 只检查表格填写情况。`--all-passed` 另要求所有场景均通过。尚未取得原生或真实联调证据的场景不得计入通过。

## 升级与回退

1. 先在旧版保存编辑，核对账户、分支、私人类别、队列和离线原件，验证一份完整私人备份。升级只替换应用，保留原资料目录、容器、钥匙串和外部目录授权。
2. 旧的未完成申请没有提交证据时只核对，不重新发起创建。先前的基线、续传文件与隐私选择沿用原位置。详见[连接与重试](../Sync/Connection.md)。
3. 需要回退时先停止同步并保存本机副本。旧程序不可直接读取加密备份。按[迁移步骤](../Backup.md)在独立、未连接的库中核验恢复后，再导出旧格式。不要删除原容器或用旧客户端强制覆盖更高版本数据。重新连接前核对预览和同步范围。
4. 安装演练只操作隔离副本。签名、公证与回退入口见[软件更新](../SoftwareUpdate.md)。本次开发不发布正式版本。

## 菜单复核

依据 Apple [Menus](https://developer.apple.com/design/human-interface-guidelines/menus) 与 [The menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)，需要输入和选择的命令保留省略号。选择“检查软件更新”仍打开对应设置并检查，选择“移入回收站”仍先显示确认。没有目标时固定项目留在原位置并置灰。

- `StudyFlowTests` 在欢迎页、阅读、专注模式、画布及两个窗口切换时核对菜单。⌘D 反映当前块的收藏状态，⌥⌘B 和 ⌥⌘F 只作用于当前学习窗口。
- `AtlasFlowTests` 检查折叠前后菜单、时间轴不可用状态和打开所选文件。共享缩放快捷键只由前台视图注册。
- `CloudWorkspaceTests` 覆盖应用菜单与设置、⌥⌘G、⇧⌘R 和选库草稿。⌥⌘J 打开下载管理，在传输面板中保留相应操作。

## 复跑

使用项目根的 `swift test` 和 `swift run review-plan validate --strict content Examples/v2`。完整 Mac 需 Apple Silicon、macOS 27、Xcode 27 和解锁的原生会话。运行 `./script/verify_mac.sh`、`./script/verify_mac.sh ui`，再用 [同步验证入口](../Sync/Verification.md) 检查组件、文件事件、崩溃、APFS 和同步界面。已由主包执行的 SyncTests 无需为累计数量再运行一次。真实环境按[隔离沙盒要求](../Sync/Sandbox.md)单独授权。

`./script/verify_mac.sh probes` 将额外的原生组件、崩溃、目录事件、隔离磁盘、库位置、同步界面和升级回退演练合并到一个入口。仅在解锁的隔离 Mac 会话运行。公有仓库的现有工作流允许以 `[native-probes] ` 为提交标题前缀只运行这组附加检查。沿用标准 xcode-27 运行器及只读权限，不访问应用用户的 GitHub 私库，不使用发布密钥。本地可用以下命令进行附件上限检查，需要额外约 5 GiB 临时空间，不传输到 GitHub。

~~~sh
REVIEWPLAN_LARGE_ORIGINALS=1 swift test --filter originalStorageBoundariesWithDefaultLimits
~~~
