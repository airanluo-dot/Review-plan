# 资料协议、冲突、收件箱与历史恢复验收

运行环境为 Apple M5 Max、64 GiB、macOS 27.3（26C62）、Xcode 27.3（27C47）、Apple Silicon arm64。使用现有 ReviewPlan 开发分支的工作区改动，全部输入为合成资料。测试时间按本机 UTC+8 记录为 2026 年 12 月 28 日。

## 可以复跑的命令

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./script/test_sync.sh CloudFormat -j 4
./script/test_sync.sh CloudFormat --skip-build --maximum-repetitions 12
REVIEWPLAN_VAULT_GIB=1 ./script/test_sync.sh CloudFormat -c release -j 4 --filter VaultScaleTests
xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/format-review-ui -jobs 5 build
./script/test_sync_ui.sh -only-testing:ReviewPlanUITests/CloudReviewTests
xcrun swift-format lint -r Sources/StudyStore/CloudFormat Tests/SyncTests/CloudFormat App/CloudReview UITests/CloudReviewTests.swift
~~~

上述各类验收首次完成时分别退出 0。当时 8 个套件的 52 项用例各重复 12 次，共 624 次均通过。下节另列扩展覆盖后的 78 项结果，两次统计有重叠。大规模复跑一次单独的 Release 测试。UI 测试在使用隔离配置的真实原生应用中执行，共 4 项，均通过。日志和测试包由开发机保存在被忽略的 .evidence/Sync 目录中，不包含用户课程或生产凭据。

| 追踪范围 | 可复核的测试 | 本地验证结果 |
| --- | --- | --- |
| VAULT-04、05、06，SYNC-08，PRIVACY-04 | VaultValidationTests、VaultCheckpointTests | 有效空库与无法读取分开处理。拒绝未来版本、重复 UUID、路径别名、重复 JSON 键、非法相对链接、损坏指针。按完整候选核对总字节、单件、实体、引用和解析预算。 |
| LOCAL-04、05，MERGE-01 至 04、06、09 | VaultMergeTests、VaultCheckpointTests | 独立课次及不同块合并，移动与正文修改共存。未处理组的本机内容、云端内容及共同版本各自可用。下轮不会悄悄改用上次冲突的一方。发布期间的新编辑与已确认结果合并，包含同块再次冲突。 |
| MERGE-05、07、10 | VaultLifecycleTests | 课程删除与新增子项、长期离线、并发删除、只解除一项删除、错误身份或基线、选择性恢复和保留其他课次。验证历史树中的身份依据及不可变删除记录。复现了改名冲突后再删除仍指向旧路径的问题，现只校正尚未发布、明确指向当前提交的本机删除依据，保留原操作编号。 |
| PERSONAL-01 至 06，MERGE-08 | VaultPersonalTests | 真实 Personal 的便携字段白名单、每个迁移写入点中断后重跑、附件时间随 ID 移动、白板去掉视口后回填、独立设备位置、事件去重及按固定版本重算。关闭类别时不会复制未授权私人记录。 |
| ASSET-01、05、08、12，FILES-05 | VaultValidationTests、VaultOriginalTests | 未下载实体仍通过逻辑检查。拒绝延迟下载后的错误原件或冒充原件的指针。只清理临时预览文件，保留原始字节。相同大小但已更换的文件不能命中旧解析缓存。 |
| INBOX-01 至 04 | VaultInboxTests、VaultCheckpointTests | 领取与推广两次完整的候选快照，重复读取采用已提交映射。原始文件替换、重传同字节、并发目标、未选择的相邻文件、普通 Git 与 LFS 长度、命名冲突、中文链接和收件箱回执与冲突组的一致性。 |
| UI-01、02、04，MERGE-03、08、10 | CloudReviewTests | 真实 macOS 控件、快捷键、选取、搜索式原文面板、确认对话框、历史版本对照和收件箱。XCUITest 使用 MemoryRemote，真实 GitHub 仍需单独验证。 |

本表只列对应案例中实际覆盖的环节。需要远端写入、原生输入法、真实授权和多设备环境的复合案例，以完整验收矩阵为准。

## 补充兼容与交叉故障验收

完整工程使用实际 StudyStore、StudyCore 和 StudyCanvas 依赖。通过下列命令执行 11 个套件中的 78 项测试，退出 0。首次插入故障和修复后的日志均按 format-stress 前缀归档。汇总记录为 format-stress-verified.log。仅运行隔离脚本时，StudyCanvas 和完整的双库协调器夹具不在测试目标内，另有 format-stress-isolated.log 记录 10 个套件、75 项通过的结果。

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export REVIEWPLAN_SOURCE_ROOT="$PWD"
swift test --scratch-path .build/format-stress-native -j 4 \
  --filter 'VaultValidationTests|VaultMergeTests|VaultLifecycleTests|VaultPersonalTests|VaultOriginalTests|VaultCheckpointTests|VaultInboxTests|VaultScaleTests|VaultInteropStressTests|LocalPersonalCompatibilityTests|NativeVaultRoundTripTests'
REVIEWPLAN_PERSONAL_SCALE=1 ./script/test_sync.sh CloudFormat -c release -j 4 \
  --filter manyPrivateRecordsAreNotSubjectToAnIndividualPortableShardLimit
~~~

| 场景 | 首次结果与修复 | 复测 |
| --- | --- | --- |
| MERGE-04、08，ASSET-01、02、13 | 固定 UUID，交叉组合原位置、改名、跨课次移动、移动并改名，再组合无修改、仅一端改、双改。原实现把选中侧的位置和原件一并替换，普通 Git 有 14 条断言偏差，LFS 有 20 条。同一份输出可能同时出现路径和规则偏差。现在位置和内容独立比较，按原件版本一起选择字节、长度、摘要与存储。 | 两种存储各 64 组输入，分别 34 组需要选择。自动结果和选择本机、云端、两份共 264 次输出核对，偏差为 0。另验证普通 Git 未填可选 blob 编号时遇到对侧 LFS 转换会保留冲突。 |
| MERGE-05、07、09、10 | 三条独立删除分别形成八种恢复集合，逐一组合两侧所有情况。原有 12 组会在操作合并后缺少实际正文，导致整库报错。现保留该组的两侧证据，要求显式历史恢复。 | 64 组均符合预期。12 组缺少正文均进入对应冲突，其余 52 组正确合并。另验证后一次删除、双方恢复后重新删除、伪造历史树、缺少在先删除、父级变更和后继历史恢复。 |
| PERSONAL-01、03 至 06，MERGE-08 | 原生 Codable 会遗漏嵌套未知键，小写 UUID 的旧时间键也可能不被投影。改为按所有者保留本机扩展值，兼容旧键、缺省字段和 v0。超精度、重复编号及无法再关联的未知字段都会在写盘前停止。 | LocalPersonalCompatibilityTests 覆盖进度、位置、回收站、白板副本和来源元数据。实际 CanvasLayout 在重开、切换副本及再次同步后核对了文字、几何、引用、旧副本和本机视口。 |
| INBOX-02、04，PRIVACY-04 | 曾复现同一份已编号 Markdown 再次上传撞号、README.txt 派生文档名被忽略、领取与推广身份复用。现通过不同回执和同一原始版本识别明确重传，保留原件并为副本重新发号。 | 丢弃第二次推广的成功响应后重开，未增加重复提交。第二份内容没有继承第一份备注。首次挪用编号、已有回执冒充领取前版本、伪造同字节来源均被拒绝。 |
| VAULT-05，MERGE-02 | 原始文件时间扩展可能随整份时间记录丢失，Unicode 等价但实际码位不同的未知扩展也可能被当作相同。 | 独立扩展合并，双改进入冲突。已验证未知必需能力拒绝写入、极小和极大十进制数反复读取后不变。 |

普通模式的个人档案用例使用小样本。单独开启规模参数后，用 7,039,252 字节合成旧档测试 30,000 条学习记录、30,000 个续读位置和 6 条未知扩展。读取约 0.164 秒，改一条备注后完整编码约 0.160 秒。重开后模型一致，再编码的字节也一致。该项测量只覆盖资料模型的完整解码和编码。100 KB 课程编辑的本地保存延迟由应用层单独测试。记录见 format-stress-profile.log。

NativeVaultRoundTripTests 在两套独立的磁盘资料库之间使用同一个 MemoryRemote，实际执行已编号 Markdown 重传和丢响应、白板双向版本交换、原件双改并改名的完整协调器路径。另一次兼容回归覆盖了 43 项 StudyStore XCTest 以及相关的 31 项 Swift Testing。结果为 0 个失败，记录在 format-stress-local-regressions.log。各测试集会重叠，不能相加作为独立用例总数。

本轮补充测试未启动界面，未接触真实课程、用户凭据和外部服务。另用 Xcode 对 Debug arm64 应用执行关闭签名的本机构建，退出 0。普通 Git 与 LFS 的交叉用例验证本机协议与隔离传输，不能用来证明 GitHub App 用户令牌拥有生产权限。

## 冲突、历史与收件箱界面

本机运行的 4 项原生测试共 129.479 秒。结果包为 CloudUI-1798389874.xcresult，操作日志为 format-ui-suite2.log。测试包包含使用隔离配置截取的 12 张应用窗口截图。

- 深色外观下显示本机和云端正文。切换“完整原文”能看到模块标记。可查看共同版本、选择本机、撤回选择并留待稍后、选择云端，最终以“保留两份”同步，再从保留副本核对两份原文。
- 用键盘打开同步管理，选择历史文档，核对当前和旧版，查看变更清单并确认恢复，出现新提交反馈。
- 收件箱中读取上传文本预览，领取并修改导入文件名，选择已有课次，确认导入并收到完成提示。
- 从带计数的收件箱侧栏进入，领取后在应用内新建课程、单元、课次并导入。测试用数字名称避免自动化输入尚在组合状态时提交。

最初两次通过带计数行进入收件箱未能选中目标页，修正了侧栏标签层级。自动输入英文课程名时，输入法候选仍停在编辑框中，确认按钮未启用。修订后的测试使用明确完成的输入并单独核对重命名字段。测试工具在文字事件期间产生线程优先级提示，未据此宣称已完成输入法手工验证。新增的同组文件逐份切换和二进制原件预览已有原生构建与存储层测试，以上四条 UI 路径没有单独操作这两种扩展场景。

## 磁盘与规模

format-scale-integrated.log 在 Release 下记录了 15,000 份实际 Markdown、三个目录元数据文件和一份清单。共有 30,003 个课程实体和 15,004 个 Git 文件，精确工作集为 1,073,741,824 字节。测试将内容逐件写入独立磁盘对象，检查完整快照，再只改变其中一份文档的一个字节。超出工作集预算一个字节时拒绝候选。

| 测量项目 | 结果 |
| --- | ---: |
| 写入初始对象 | 1.786 秒 |
| 首次校验 | 11.771 秒 |
| 单文档变化后的合并 | 0.655 秒 |
| 首次读取对象次数 | 15,004 |
| 增量读取次数 | 14，含修改前和修改后正文，以及清单和目录元数据 |
| 本次新增对象 | 1 |
| 测试进程峰值常驻内存 | 118,931,456 字节 |
| 磁盘对象实际分配空间 | 1,106,010,112 字节 |
| 外部 HTTP 请求 | 0 |

此项测量仅覆盖协议层和真实文件读写。端到端同步、课程目录、搜索索引与窗口另占内存。首次测量发现单文档合并仍反复解析未变化的正文，耗时 32.189 秒。现在仅复用版本与文件身份、大小、修改时间和状态变更时间都吻合的已核验块编号及引用，仍逐项检查整棵逻辑树。缓存上限为 65,536 份记录和约 32 MiB 估算的结构数据，既不保存正文，也不会成为恢复基线。

## Schema 复核

使用 Draft 2020-12 和格式检查器独立复核了 6 份 schema、12 个合法的协议 JSON 和 22 个非法私人记录。非法样本包括插入凭据字段、版本错位、身份格式错误、非法角色、夹带视口和错误白板几何数据。原生 Swift 用例还将五份私人示例叠加在包内合成课程上，验证旧模型回填和实体关联。

未使用真实 GitHub App 用户令牌、付费额度、生产资料或真实用户仓库执行本节测试。
