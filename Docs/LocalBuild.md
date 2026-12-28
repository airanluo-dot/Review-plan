# 在 Mac 上本地构建

ReviewPlan 仅支持 Apple Silicon 和 macOS 27 或更新系统。从源码构建需要完整 Xcode 27。已有可运行应用时，平常新增或更新资料都不需要编译。

## 从访达开始

1. 在访达中完整解压源码包，保留项目目录结构。如果使用仓库，请取得包含 ReviewPlan.xcodeproj 的分支。
2. 双击项目根目录里的「构建并打开 ReviewPlan.command」。它会在终端显示构建进度，不需要输入 GitHub 账号、令牌或课程信息。首次使用先打开一次 Xcode 并完成组件安装。构建脚本不更改全局的开发工具设置。
3. 成功后访达会显示生成的 ReviewPlan.app。应用和可备份的 ZIP 都在项目的 dist 目录下，每次构建新建一个子目录。可以把应用拖到「应用程序」。旧版本已运行时，脚本保留现有窗口，先保存并正常退出，再打开新版。
4. 如果系统安全策略不允许直接启动下载的脚本，请用 Xcode 27 打开 ReviewPlan.xcodeproj，选择 **ReviewPlan** 和 **My Mac**。在「产品 → 方案 → 编辑方案」的运行配置里选择 Release，取消「调试可执行文件」再按 ⌘R。不要关闭 Gatekeeper 或计算机的安全保护。

首次安装开发工具可能需要联网。完成后访达入口和 Xcode 共享方案都使用随项目提供的本地 Swift 包。应用首次启动可直接试用示例、导入资料或打开目录。资料目录和私人记录不会被构建脚本扫描。

## 构建与签名依据

- 使用完整 Xcode 27 及 macOS 27 SDK。工程的共享方案构建 Release，通过 Icon Composer 源文件生成图标，核对签名、主程序和 15 份固定的虚构示例资源。脚本只给当前进程指定 DEVELOPER_DIR，不切换系统的全局工具链。
- [Apple 的独立命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)包含 SDK，但部分功能仅随完整 Xcode 提供。实测独立工具在编译本项目的 SwiftUI 27 代码时缺少 SwiftUIMacros.StateMacro。构建入口会明确提示需要完整 Xcode。图标直接从项目源文件生成。
- 主程序必须是单一 arm64 架构的 Mach-O，实际链接平台、最低版本、SDK、应用名称和资料库标识均需核对。先验证签名，再解压重查。未使用 Developer ID 证书，也未公证。正式对外分发前需要独立的签名与公证流程。

## 运行时权限

本机 Release 的主程序仅允许应用沙盒、读写用户明确选择的文件、保存应用范围的目录书签和建立出站网络连接。Xcode 给开发构建附加的调试权限可能超出项目配置中列出的权限。构建 3 开始明确禁止 Release 自动注入这类权限。打包和解包后均使用系统 codesign 检查签名、实际权限和强化运行时。参考 [Apple 签名指南](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-macos)。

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

完整 Xcode 可运行如下命令。前两条分别用于本地 Debug 启动和两种新视图的组件、窗口测试，最后一条运行整套验收。界面测试会临时使用鼠标与键盘，请在可供测试的独立桌面会话中执行。

~~~sh
./script/build_and_run.sh --verify
./script/verify_mac.sh atlas
./script/verify_mac.sh
~~~

仅验证组装规则可运行下方命令。测试只在临时目录创建 Mach-O 头部夹具，不启动程序，不生成可交付应用。

~~~sh
python3 -B script/test_local_build.py
~~~

仓库的托管作业仅在公开状态下使用 [GitHub 免费标准运行器](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) 中的 xcode-27。仓库转为私有时会跳过该作业。用户本地构建、日常学习和资料编辑均不依赖托管作业。
