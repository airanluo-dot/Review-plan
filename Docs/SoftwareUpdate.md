# ReviewPlan 软件更新

0.1.0 是新版本规则下的首个正式版。旧编号系列的用户需要先手动安装一次。请保存并退出旧版，将[发布页](https://github.com/airanluo-dot/ReviewPlan/releases/latest)的 DMG 中的应用拖到「应用程序」。保留资料目录、应用容器和钥匙串。软件更新不修改课程仓库、分支、账号或私人学习记录。

## 更新渠道

「设置 → 软件更新」可在本机切换以下渠道。下载过程中可先取消再切换。切换后旧渠道的待安装状态会清空，已开启自动检查时会重新查询。

| 选择 | 接收范围 | 示例 |
| --- | --- | --- |
| 正式版（默认） | 只接收正式版 | 已安装 0.1.0 时，跳过 0.1.1-beta.1 |
| Beta 版 | 同时接收正式版和 Beta 版，选择版本号更高的一项 | 0.1.1-beta.10 高于 0.1.1-beta.2，0.1.1 正式版高于两者 |

版本依次比较主版本号、次版本号、修订号和 Beta 序号。以 0.1.1-beta.3 为例，切回正式版后不会退回 0.1.0。等 0.1.1 或更新的正式版发布后即可升级。旧式标签、重复发布的不同包、降级和不符合所选渠道的包均不会自动安装。

## 日常使用

选择「ReviewPlan → 设置 → 软件更新」，或从应用菜单点「检查软件更新」。有新版本时，欢迎页和侧栏也会提示。设置页顶部的「检查更新」会变成「立即更新」。点一次，应用会按需下载、验证安装包、保存资料，安装成功后重新打开。检查和下载过程都可以取消。

| 设置 | 默认值 | 行为 |
| --- | --- | --- |
| 自动检查 | 开 | 启动时检查到期情况，应用保持打开时每 12 小时检查一次 |
| 后台下载 | 开 | 提前取回已通过发布签名校验的新版安装包 |
| 闲时安装 | 关 | 应用连续退到后台满 5 分钟后，如无编辑、对话框、同步或传输任务，完成安装并在后台重新打开 |

关闭「自动检查」也会关闭后两项。关闭「后台下载」会同时关闭「闲时安装」。手动检查和更新仍可使用。休眠和唤醒会重置闲置计时，正常退出不会留下常驻安装进程。遇到限流时遵守服务端的重试时间。仍有编辑冲突或无法保存时，保留原应用和窗口，在处理完问题后重试。

从「文件 → 检查资料更新…」可以单独更新课程。该命令只使用现有的只读资料来源。

## 更新包的核验与安装

- 主程序使用固定的 GitHub Releases 公开地址。逐次核对同一仓库的版本路径和资源主机，不使用资料库令牌、Cookie 或用户提供的更新地址。版本信息通过共享下载器的元数据通道获取，ZIP 通过同一下载器调度、限速、分段和重试。
- 正式版从 GitHub Latest 获取签名清单。Beta 渠道也检查同一仓库的 Releases Atom 列表。列表只用于发现候选版本，应用不会访问其中提供的任意链接。只比较已验证的正式版与符合规范的较新 Beta 候选。每个渠道独立保存已核验的清单，升级前再次检查渠道及版本。
- 主程序与内嵌安装服务均使用预置的 Ed25519 公钥验证清单。清单格式为第二版，核对应用标识、渠道、平台、版本、包名、长度和 SHA-256。只允许安装比当前版本更新的包。缓存只保留签名清单和安装所需文件，不记录临时下载地址。
- 主程序仍在沙盒内。应用级 XPC 服务按需以当前用户身份在沙盒外运行。它检查调用进程的身份和签名，只能在当前应用的位置安装已验证的包。服务不接收自定义命令、路径或网络地址。它在同一卷准备新版，核对主程序和嵌套代码、权限与版本，原子交换两份应用。若启动请求失败且两份应用身份未变，会交换回原版本。新进程等待旧进程退出后才打开资料。
- 本机临时签名与发布清单签名用途不同。0.1.0 未使用 Apple Developer ID 和公证。macOS 可能阻止启动或替换。应用不会关闭系统防护、请求提权或静默修改系统设置。遇到只读镜像、目录权限不足或系统阻止时，请从官方发布页手动安装，或按[本地构建](LocalBuild.md)操作。

## 维护者发布流程

1. 在 Xcode 项目中设置三段数字的 MARKETING_VERSION，正式版保持 REVIEWPLAN_VERSION_SUFFIX 为空，Beta 版填入形如 -beta.1 的后缀。主程序与安装服务共享这两项。macOS 的两个数字版本字段镜像基础版本，应用比较完整版本，不维护独立构建序号。正式版标签示例为 v0.1.1，测试版标签示例为 v0.1.2-beta.1。分别发布正式 Release 和 Pre-release，只有正式版设为 Latest。
2. 发布工具从干净的临时目录生成 Release、DMG、ZIP、签名清单和摘要，检查打包前后字节与签名。使用已有的本机发布钥匙串条目。发布密钥必须匹配应用内置公钥，不得重新生成或写入仓库。

~~~sh
./script/package_release.sh "$OUT" Docs/ReleaseNotes-0.1.2.txt
~~~

3. 按对应提交创建标签和对应渠道的 Release，上传四个文件。保持 `ReviewPlan-update.json` 文件名不变。正式版发布后按下方命令验证两个渠道。将两个版本号替换为最新正式版与要验证的旧版。测试在独立临时目录下载、准备并复核包，不会替换已安装应用。

```sh
REVIEWPLAN_VERIFY_PUBLISHED_UPDATE=0.1.2 REVIEWPLAN_INSTALLED_VERSION=0.1.1 ./script/test_sync.sh CloudTransport --filter latestPublishedVersionRoundTrip
```

## 本机验证

```sh
./script/verify_mac.sh core
./script/test_sync_components.sh
./script/test_update_install.sh foreground
./script/test_update_install.sh background
./script/test_update_install.sh rollback
./script/test_update_install.sh manual-flow
./script/test_update_install.sh beta-flow
./script/test_update_install.sh idle-flow
python3 -B script/check_download_routes.py --self-test
```

安装测试会创建独立标识的沙盒应用、临时密钥和合成构建，实际交换、校验并重新启动测试副本。回退用例仅在临时服务中模拟系统拒绝启动。三个流程测试使用隔离网络和实际的更新控制器、AppKit 退出与重启流程。idle-flow 按实际的五分钟计时执行。测试不使用发布密钥，不退出或替换用户的 ReviewPlan。

## 0.1.2 的签名选项

不加参数时继续使用本机临时签名。仅在已获授权且本机钥匙串已配置相应身份时，才在打包命令末尾追加以下参数。请将环境变量设置为本机证书的完整名称及已有的 notarytool 钥匙串配置名。不要把密码、私钥或令牌放入命令行。

~~~sh
./script/package_release.sh "$OUT" Docs/ReleaseNotes-0.1.2.txt --developer-id "$IDENTITY"
./script/package_release.sh "$OUT" Docs/ReleaseNotes-0.1.2.txt --developer-id "$IDENTITY" --notary-profile "$PROFILE"
~~~

两条命令任选其一，使用新的空输出目录。第一条为安装服务、主应用与 DMG 进行 Developer ID 签名并请求安全时间戳。第二条还会向 Apple 提交临时应用 ZIP 和 DMG，等待接受后分别装订并检查票据。正式更新 ZIP 从已检查的应用生成，ZIP 本身由独立的更新清单签名保护。任一步失败均停止，不会自动切换成未公证或临时签名。两个模式都需要原有更新签名钥匙串条目才能生成清单，均不创建 Release 或上传 GitHub 资产。

应用通过完整的 ReviewPlanReleaseVersion 和两个相符的数字版本字段解析版本。SwiftPM、CLI 或测试宿主缺少可信版本时，网络请求回退到 StudyStore 中的 packageVersion。每次改工程版本须一并更新此回退值。更新器专用协议标识 ReviewPlan-SoftwareUpdate/2 保持原义。

安装演练中的 manual-flow、beta-flow、idle-flow 还会在独立的 UpdateProbe 沙盒内创建合成课程、目录书签、私人备注、模拟仓库基线和一笔离线编辑。交换应用之后，再用新版启动相同的测试标识，核对原件目录身份、UUID、设置、备注、基线与待传编号。探针只使用测试容器内与受管资料库分离的文件夹，不访问用户选择过的目录。两个测试应用使用当前源码和不同版本元数据，此演练验证安装机制和数据延续，不能代替旧正式二进制在个人 Mac 上的升级观察。
