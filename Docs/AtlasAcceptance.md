# 世界树与超级时间线验收记录

2026-12-26 · ReviewPlan 1.0（构建 5） · [操作](Atlas.md) · [时间与身份](TimelineDates.md) · [本地构建](LocalBuild.md) · [构建 3 历史数据](https://github.com/airanluo-dot/ReviewPlan/blob/4e3e3c2832698d497372041e3bacfce8c17ad0c4/Docs/AtlasAcceptance.md)

## 交付结果

[下载 DMG](https://github.com/airanluo-dot/ReviewPlan/releases/download/v1.0/ReviewPlan-1.0-build5-macOS27-arm64.dmg) · [发布页](https://github.com/airanluo-dot/ReviewPlan/releases/tag/v1.0) · [安装验证](https://github.com/airanluo-dot/ReviewPlan/actions/runs/51943245638) · [完整视图验收](https://github.com/airanluo-dot/ReviewPlan/actions/runs/51936299605) · [视图源代码](https://github.com/airanluo-dot/ReviewPlan/tree/a08838d97e19a0458070c46aa14a51fc4db90cd8)

**更名与安装**　构建 5 统一应用名、可执行文件、桌面命令和安装镜像为 ReviewPlan。保留原有 Bundle ID、资料库路径与钥匙串服务名。使用标准公开 Apple Silicon 运行器，从源码重新构建 Release。挂载 DMG 检查窗口、图标位置、指向 /Applications 的链接与只读属性。将应用复制到隔离目录，逐文件比较签名包并启动安装副本。见[访达安装窗口](Screenshots/Installer.png)和[安装后的首次启动](Screenshots/Welcome.png)。应用使用临时签名，未做 Developer ID 签名和公证。

首个 DMG 设置隐藏扩展名时写入了 FinderInfo，复制后严格验签未通过。现在沿用用户的访达扩展名偏好，不给签名应用写入额外元数据。启动检查按安装副本 URL 选取应用，并核对运行进程的实际路径。

**测试归属**　以下整套功能、性能及视图截图记录来自更名前的构建 4，使用 Apple M1 (Virtual)、macOS 27.0.1、Xcode 27.2 和 macOS 27.2 SDK。构建 5 沿用同一份视图实现，单独验证更名和安装，不重复跑整套功能与性能测试。

| 验收范围 | 结果 |
| --- | --- |
| SwiftPM | 251 项核心与原生组件测试通过，包括时间线、世界树、数据完整性、导入更新、读写冲突、编辑、公式和画布 |
| GitHub | 1 项真实读取测试通过，使用只读临时权限拉取已固定版本的公开示例并核对重复应用 |
| 窗口交互 | 24 项 XCUITest 通过，其中 14 项覆盖两个视图。包括以同一文件为中心连续放大两次再缩小两次 |
| 资料与打包 | 7 套目录严格校验均无提示。4 项 Python 构建检查通过。Release 构建为原生 arm64，最低 macOS 27.0，内置 15 份虚构示例文件，虚拟 Mac 启动成功 |
| 签名 | 在 Mac 打包前和解压后验签并核对实际权限，核对 Mach-O、Info.plist、图标、示例和签名权限 |

合计 **276 项 Mac 自动化测试通过**。同一测试的 Release 性能复测、Linux 复跑和 Python 脚本检查均不重复计数。本地 Linux x86_64、Swift 6.2 的 Debug 与严格并发 Release 各通过 222 项。干净导出后用 llvm-cov 统计的可执行行覆盖率为 StudyAtlas 98.25%、StudyCore 95.03%、StudyStore 97.19%，范围不含 AppKit、SwiftUI 或实际触控板输入。

发布包的应用权限限定到沙盒、用户选中的文件、应用范围书签及出站网络。Release 启用强化运行时并禁止调试器附加权限。下载的应用若无法通过系统的安全检查，见[本机构建说明](LocalBuild.md)。镜像的 SHA-256 如下。

~~~sh
shasum -a 256 ReviewPlan-1.0-build5-macOS27-arm64.dmg
# c46763aa93afe79e3668a06e55e05fc70873e9530008b14047c3632e9f3c1268
~~~

## 实际画面

证据包内有 25 张应用窗口截图和 21 张 AppKit 离屏绘制图，均使用虚构资料。世界树保留原有二维层级、分类配色和系统符号。连线只表达实际资料关系。

| 场景 | 实际核对内容 |
| --- | --- |
| [世界树](Screenshots/World-tree.png) · [深色](Screenshots/Tree-dark.png) | 课程、单元、课次、文档、附件目录和原件可以沿分枝追溯到当前根 |
| [折叠](Screenshots/Tree-folded.png) · [多列文件](Screenshots/Tree-file-columns.png) | 收起分支后显示文件数量。子文件共用部分枝干，各自仍能选择 |
| [搜索命中](Screenshots/Tree-search.png) · [时间线保留选择](Screenshots/Timeline-dark.png) | 搜索 tram 并定位到词汇，换视图后仍选中原文件 |
| [时间线](Screenshots/Super-timeline.png) · [反转](Screenshots/Timeline-reversed.png) | 同一个文件仍在原来一侧。显示顺序和时间刻度同步反转 |
| [全程](Screenshots/Timeline-dense.png) · [拉长后](Screenshots/Timeline-same-instant.png) | 20 个文件中 12 个同刻。放大后其它日期离开视口，同一时刻的分枝保留，所选文件没有跳到其它分支 |
| [个人时间](Screenshots/Time-editor.png) · [冲突提示](Screenshots/Time-conflict.png) | 时间编辑时由另一写入者改动文件。旧表单无法覆盖新内容，磁盘字节仍然一致 |
| [窄窗树](Screenshots/Tree-narrow.png) · [窄窗时间线](Screenshots/Timeline-narrow.png) | 实际拖动窗口边角缩到 640 点宽，重新适合窗口并检查搜索、菜单和状态栏 |
| [1,600 个文件](Screenshots/Tree-1600.png) · [定位 Lesson1234](Screenshots/Timeline-1600.png) | 从临时目录打开 40 个子目录，每目录 40 个文件。点开汇总、检索、切换、拖动滑块并反转，再返回概览 |
| [极端拉伸](Screenshots/Timeline-maximum.png) | 拖动至滑块末端，反转并退出重开，验证所选事件仍在窗口内 |
| [世界树高对比](Screenshots/atlas-contrast-tree.png) · [时间线高对比](Screenshots/atlas-contrast-timeline.png) | 使用 AppKit 的提高对比度外观，离屏绘制相同的内容层。没有模拟整个系统辅助功能设置 |
| [树概览](Screenshots/atlas-overview-1000.png) · [时间概览](Screenshots/atlas-timeline-1000.png) | 1,000 份虚构资料。对照可见身份集合，检查是否丢项、重复或产生新的资料身份 |

下面的实窗用例还检查了空库、时间来源、外部订正及更新后的再次打开。

| 用例 | 核对内容 |
| --- | --- |
| [空资料库](Screenshots/Timeline-empty.png) · [导入副本](Screenshots/Time-personal.png) | 空库只提示导入，隐藏时间滑块。外部放入文件后直接选择导入副本。设置、撤销和重做个人时间，原文件内容和时间保持不变 |
| [课次改名](Screenshots/Observation-tree.png) · [秒级订正](Screenshots/Observation-timeline.png) | 导入户外观察的两个版本。两名观察者分别使用 UTC 和东八区，记录落在同一轴点。重开后可从第三条记录进入订正的正文 |
| [多处日期提示](Screenshots/Time-warnings.png) | 显示两份无效日期的路径，按 Esc 关闭弹出提示仍停留在时间线。外部修正后提示自动消失，文件仍可定位 |

### 缩放细节和大库

| 规模 | 世界树 | 超级时间线 |
| --- | --- | --- |
| 55% 图标与标题过渡 | [查看](Screenshots/atlas-tree-zoom-55.png) | [查看](Screenshots/atlas-timeline-zoom-55.png) |
| 10,000 份 | [查看](Screenshots/atlas-tree-10000.png) | [查看](Screenshots/atlas-timeline-10000.png) |
| 30,000 份 | [查看](Screenshots/atlas-tree-30000.png) | [查看](Screenshots/atlas-timeline-30000.png) |

## 连续性与几何检查

- 原版的汇总网格以当次时间原点为参照。在 940 × 550 点窗口放入 10,000 份逐日资料，在上方微调 0.0000001 级，曾出现 35.93 点的汇总跳动。现在用真实节点固定标记。100、400、1,600、10,000 份资料各测上方、中点、选中项三种锚点，12 组均未发生换组，标记位移小于 0.0001 点。
- 10,000 份资料每 5 份同刻，以 0.02 级连续拉伸。原版窗口内的横向移动峰值超过 130 点。当前同一测试区间的最大单轴位移为 5.7131 点。文件和日期身份由模型保持，卡片移动以真实时间间距与避让空间为准。
- 随机间隔、跨年断档、同刻与亚秒组合共 35 条轨迹，29,252 个连续区间。每次调整 0.02 级，窗口内最大横移 12.0264 点、最大纵移 6.9930 点。按升序拉长时间轴时检查分支的模型横向距离没有重新增大。
- 4,800 个布局共检查 7,164,000 张卡片和 33,733,938 段连线。核对模型矩形与连线控制点包围盒，没有卡片互相相交或连线穿过其他卡片。按窗口尺寸和数据分布额外检查 120 组、8,748 帧，未意外显示空白。
- 适合窗口覆盖 140 组。检查 6,320 个可交互标记，最小可见边距 8.000 点。另用 81 个中间位置检查手动折叠和展开。AtlasLabelTests 在 42% 至 140% 每隔 0.1 个百分点检查图标、标题及日期的实际分配矩形。Mac 在 1× 和 2× 测试上下文比较直接绘制与复用的非对称系统箭头。
- [日期定位的失败记录](https://github.com/airanluo-dot/ReviewPlan/actions/runs/51932666163)中，250 个文件每 5 份同刻。定位后拉伸至 4.4 级，选中文件仍有正确日期，卡片中心却落在窗口左侧 249 点处。定位原本同时清空了自适应时间间距。现在只恢复可读字号并保留当时的时间基准。按原顺序经过 4.4、7、29、200、600 级再缩回 4.4 级，5 张同刻卡片都在窗口内，目标中心两次都位于横坐标 356.77 点。保留原生点击断言，并增加跨平台回归与旧偏好校验。
- 修复过程包括压缩时汇总层叠加、短暂空隙造成整列弹回、断档拉大局部位移、紧凑窗口的短标题丢失、折叠重算无关时间线、连接线在中间尺寸脱离卡片，以及旧排布晚到时盖过新手势。

## Mac Release 性能

测试用生产 AppKit 绘制器、1,024 × 528 点离屏上下文和相同的命中计算。1,000 份资料测广域往返缩放。10,000 和 30,000 份资料测全程附近连续小幅往返，时间线每 5 份资料同刻，每帧改变 0.02 级。各规模的输入轨迹不同。大库计时包含时间线重新排布、绘制计划和实际矢量绘制。应用可将部分工作交给后台。

| 视图 | 文件数 | 帧数 | 中位数 | P95 |
| --- | ---: | ---: | ---: | ---: |
| 世界树 | 1,000 | 40 | 3.547 ms | 6.780 ms |
| 超级时间线 | 1,000 | 40 | 1.035 ms | 2.171 ms |
| 世界树 | 10,000 | 60 | 6.324 ms | 7.039 ms |
| 超级时间线 | 10,000 | 60 | 3.992 ms | 4.627 ms |
| 世界树 | 30,000 | 60 | 9.795 ms | 10.413 ms |
| 超级时间线 | 30,000 | 60 | 8.958 ms | 9.848 ms |

[构建 3 对照](https://github.com/airanluo-dot/ReviewPlan/actions/runs/51916181577)的 1,000 份资料测试中，世界树中位数为 8.535 ms，P95 为 15.960 ms。超级时间线中位数为 3.608 ms，P95 为 9.737 ms。虚拟机负载与缓存状态会影响结果。离屏时间不包含窗口合成、辅助功能刷新和物理输入延迟，不能换算为实机帧率承诺。

同轮另生成 1,000 课次、20,000 个内容块的合成资料库。首次扫描 1114.85 ms，搜索中位数 9.73 ms，搜索 P95 11.79 ms。每次修改一个模块时仅重读 1 个模块和重建 1 个检索行。进程峰值 105 MiB，范围为基准工具进程。

## 复现

~~~sh
swift test
REVIEW_PLAN_ATLAS_STRESS=1 swift test -c release --filter AtlasScaleTests
swift run review-plan validate --strict content Examples/Starter Examples/v2 Examples/Editorial/v1 Examples/Editorial/v2 Examples/Chronology/v1 Examples/Chronology/v2
swift run -c release review-bench 1000 20
# 在 macOS 27 和完整 Xcode 27 下运行
REVIEW_PLAN_EVIDENCE="$PWD/.evidence" ./script/verify_mac.sh
~~~

默认测试采用固定种子和较小子集。完整压力复测在 Linux Release 运行，不读取任何实际课堂目录。完整的 Mac 窗口验证在标准公开运行器上进行，使用隔离配置。五款原生应用的历史观察另见 [Apple 设计研究](AppleResearch.md)。

## 内容交接与范围

本轮按[编辑指南](ContentEditing.md)自行复核仓库已有的虚构[户外观察](../Examples/Chronology)两次更新。把两个版本分别与最初的雅思和数学课程合并到隔离目录，两次都是 3 课程、4 单元、4 课次、20 个内容块。9 个原有 UUID 与转录字节均保持不变。应用测试还检查了改名、教师订正、私人时间覆盖及清除、重复导入和重新打开。

本轮没有实体 Mac 触控板、不同刷新率的外接显示器或真实课堂资料。系统级「减少动态效果」和「减少透明度」、完整 VoiceOver 朗读、中文输入法长时间组词、系统分屏及意外断电仍需单独验证。模拟输入和高对比度离屏绘制只覆盖对应路径。XCUITest 记录了内部线程优先级提示，相关操作断言通过，尚未定位到确定的应用调用栈。
