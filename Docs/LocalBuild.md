# 在 Mac 上本地构建

ReviewPlan 仅支持 Apple Silicon 和 macOS 27 或更新系统。从源码构建需要完整 Xcode 27。已有可运行应用时，平常新增或更新资料都不需要编译。

## 从访达开始

1. 在访达中完整解压源码包，保留项目目录结构。如果使用仓库，请取得包含 ReviewPlan.xcodeproj 的分支。
2. 双击项目根目录里的「构建并打开 ReviewPlan.command」。它会在终端显示构建进度，不需要输入 GitHub 账号、令牌或课程信息。首次使用先打开一次 Xcode 并完成组件安装。构建脚本不更改全局的开发工具设置。
3. 成功后访达会显示已验证的 ZIP，解压后将 ReviewPlan 拖到「应用程序」。dist 每次只新增独立的归档目录。若旧版正在运行，脚本会保留现有窗口，先保存并退出旧版再安装。
4. 如果系统安全策略不允许直接启动下载的脚本，请用 Xcode 27 打开 ReviewPlan.xcodeproj，选择 **ReviewPlan** 和 **My Mac**。在「产品 → 方案 → 编辑方案」的运行配置里选择 Release，取消「调试可执行文件」再按 ⌘R。不要关闭 Gatekeeper 或计算机的安全保护。

首次安装开发工具可能需要联网。完成后访达入口和 Xcode 共享方案都使用随项目提供的本地 Swift 包。应用首次启动可直接试用示例、导入资料或打开目录。资料目录和私人记录不会被构建脚本扫描。

## 构建与签名依据

- 使用完整 Xcode 27 及 macOS 27 SDK。工程的共享方案构建 Release，通过 Icon Composer 源文件生成图标，核对签名、主程序和 15 份固定的虚构示例资源。脚本只给当前进程指定 DEVELOPER_DIR，不切换系统的全局工具链。
- [Apple 的独立命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)包含 SDK，但部分功能仅随完整 Xcode 提供。实测独立工具在编译本项目的 SwiftUI 27 代码时缺少 SwiftUIMacros.StateMacro。构建入口会明确提示需要完整 Xcode。图标直接从项目源文件生成。
- 主程序必须是单一 arm64 架构的 Mach-O，实际链接平台、最低版本、SDK、应用名称和资料库标识均需核对。先验证签名，再解压重查。未使用 Developer ID 证书，也未公证。正式对外分发前需要独立的签名与公证流程。

## 运行时权限

本机 Release 的主程序仅允许应用沙盒、读写用户明确选择的文件、保存应用范围的目录书签、建立出站网络连接及使用音频输入设备。录音操作会单独请求系统麦克风授权。外部学习模型请求每次确认，回环模型支持本机网络。Xcode 给开发构建附加的调试权限可能超出项目配置中列出的权限。构建 3 开始明确禁止 Release 自动注入这类权限。打包和解包后均使用系统 codesign 检查签名、实际权限和强化运行时。参考 [Apple 签名指南](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-macos)。

0.1.0 另含按需运行的用户级应用 XPC 服务 UpdateInstaller，用于替换当前应用。它在主程序沙盒外运行，不申请管理员权限，不安装常驻服务。检查脚本会验证它的安装位置、身份、版本、架构、签名及权限。普通本机构建不要求持有发布密钥。正式更新清单的签名与验证见[软件更新](SoftwareUpdate.md)。

使用构建 1 或 2 的用户建议退出旧版，再替换应用。保留原资料目录和容器，重新授权时选回原资料根。正式资料请使用 Release。调试构建用于虚构资料和测试，允许开发调试器连接。

## 制作拖动安装镜像

已下载 DMG 的用户直接拖动安装。只有制作安装包时才需要下列工具。使用 macOS 27、完整 Xcode 27、Python 3.11 或更新版本，选取签名检查已通过的 ReviewPlan.app。

~~~sh
./script/package_dmg.sh "/path/to/ReviewPlan.app"
~~~

脚本在临时环境中按锁定的版本和 SHA-256 安装镜像制作工具。使用系统图形框架绘制两种分辨率的背景。挂载只读镜像，检查访达布局与指向 /Applications 的符号链接，复制至临时安装目录，比对所有文件与签名权限。成功后 DMG 会出现在原应用旁边。制作过程不改动系统「应用程序」目录。应用本身不包含这些打包工具。

在已完成主体功能验收的版本上，推送提交说明以 `[installer-only] ` 开头时，公开仓库的构建作业只做 Release 打包、挂载和安装启动检查，保留访达与首次启动截图。新建功能和常规开发沿用完整验证。工作流只有读取仓库内容的权限，发布是单独步骤。

## 开发与复测

正式版和 Beta 使用同一标识和用户容器，支持原位更新。Debug 为 ReviewPlan Dev，Testing 为 ReviewPlan Tests，分别使用独立图标、沙盒、钥匙串范围和 XPC 标识。内部版本不注册正式版的登录回调，不会安装正式版更新。自定义服务的浏览器登录结果由发起请求的认证会话接收。

项目脚本将临时应用和验包副本放入 .build/ReviewPlan.noindex 的专用子目录。正常结束和可捕获信号退出时清理当次工作区，下次运行回收可确认已过期的遗留工作区。仍在运行、目录身份不匹配或无法核实所有权时不删除。不会改动系统索引设置或扫描「应用程序」中的用户副本。直接使用 Xcode 图形界面构建时仍按该工具选择的 DerivedData 位置保存，因此推荐以下脚本。

~~~sh
./script/verify_mac.sh core
./script/test_sync_components.sh
./script/test_sync_ui.sh --compile-only
./script/build_and_run.sh --verify
~~~

前三条命令不操作用户桌面。最后一条只启动独立的隐藏开发版并关闭它自己。完整桌面操作测试请在独立会话中显式执行 ./script/verify_mac.sh ui，普通回归不触发。签名发布可运行 ./script/package_release.sh 输出目录 Docs/ReleaseNotes-0.2.0.txt，交付目录只保存 DMG、ZIP、签名清单和校验文件。

仅验证组装规则可运行下方命令。测试只在临时目录创建 Mach-O 头部夹具，不启动程序，不生成可交付应用。

~~~sh
python3 -B script/test_local_build.py
~~~

仓库的托管作业仅在公开状态下使用 [GitHub 免费标准运行器](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) 中的 xcode-27。仓库转为私有时会跳过该作业。用户本地构建、日常学习和资料编辑均不依赖托管作业。
