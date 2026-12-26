# 在 Mac 上本地构建

Review plan 仅支持 Apple Silicon 和 macOS 27 或更新系统。完整 Xcode 和独立命令行工具使用同一套 Swift 源码。已有可运行应用时，平常新增或更新资料都不需要编译。

## 从访达开始

1. 在访达中完整解压源码包，保留项目目录结构。如果使用仓库，请取得包含 ReviewPlan.xcodeproj 的分支。
2. 双击项目根目录里的「构建并打开 Review plan.command」。它会在终端显示构建进度，不需要输入 GitHub 账号、令牌或课程信息。若缺少开发工具，可以在确认提示中选择打开 Apple 的系统安装器。安装完成后再打开一次构建入口。
3. 成功后访达会显示生成的 Review plan.app。应用和可备份的 ZIP 都在项目的 dist 目录下，每次构建新建一个子目录。可以把应用拖到「应用程序」。旧版本已运行时，脚本保留现有窗口，先保存并正常退出，再打开新版。
4. 如果系统安全策略不允许直接启动下载的脚本，请用 Xcode 27 打开 ReviewPlan.xcodeproj，选择 **ReviewPlan** 和 **My Mac**，按 ⌘R。不要关闭 Gatekeeper 或计算机的安全保护。

首次安装开发工具可能需要联网。完成后两个本地构建入口都使用随项目提供的本地 Swift 包。应用首次启动可直接试用示例、导入资料或打开目录。资料目录和私人记录不会被构建脚本扫描。

## 构建与签名依据

- 优先使用完整 Xcode 27 及 macOS 27 SDK。工程的共享方案构建 Release，通过 Icon Composer 源文件生成图标，核对签名、主程序和 15 份固定的虚构示例资源。脚本只给当前进程指定 DEVELOPER_DIR，不切换系统的全局工具链。
- 仅装有 [Apple 命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools) 时，需要该工具包含 macOS 27 SDK 及 Swift。SwiftPM 的 ReviewPlanLocal 产品仅在 Mac 上启用。它复用 App 源码和五个本地模块。组装脚本只复制固定示例和图标，并使用 Config/ReviewPlan.entitlements 进行本机临时签名。不会随程序分发 Swift 解释器或脚本。
- 独立命令行工具不带 Xcode 的图标编译器。Design/LocalIcon 中的 Assets.car 与 ReviewPlan.icns 是从本项目采用同一套图标源的 Xcode 27.2 构建中提取的图标资源。每次打包前对照 SHA256SUMS 核查图标源与资源，出现差异时停止并提示使用完整 Xcode。没有复用旧版可执行文件。
- 主程序必须是单一 arm64 架构的 Mach-O，实际链接平台、最低版本、SDK、应用名称和资料库标识均需核对。先验证签名，再解压重查。未使用 Developer ID 证书，也未公证。正式对外分发前需要独立的签名与公证流程。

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
