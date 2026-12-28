# ReviewPlan

用户可见产品名必须是 **ReviewPlan**。只交付 macOS 27+ 的 Apple Silicon 原生 arm64 应用。以当前 Apple HIG、macOS 27 和 Liquid Glass 指南为准。采用 SwiftUI、AppKit 与 Apple 原生框架。保留已有分支、用户改动和隐私设置，未经明确授权不得发布、强推或提交课堂隐私。

## 只更新资料时

只读 [content/AGENTS.md](content/AGENTS.md)、[资料编辑指南](Docs/ContentEditing.md) 和 [格式规范](Docs/Format.md)。唯一写入范围是获准的资料根目录内的课程文件。不得为改资料修改程序、测试、规则、构建配置、示例备份或私人数据。真实资料请用独立的本地资料库或私有资料仓库，源码仓库只用虚构示例。校验工具只读，不维护索引。

## 工程开发时

- 先阅读 [研究](Docs/AppleResearch.md)、[架构](Docs/Architecture.md) 和所涉测试。公共内容由 StudyCore 校验，文件改动经 StudyStore，个人记录独立。UUID 是身份，不能用路径、行号、哈希或标题代替。
- [世界树与超级时间线](Docs/Atlas.md)共用 StudyAtlas 的只读投影。布局以文件身份和原始时间为准。日期声明由 StudyCore 校验，文件时间和个人覆盖经 StudyStore。重排、折叠和缩放均不得写入课程目录。
- 不引入浏览器运行时、网页公式或外部渲染命令。仅在用户明确连接的 GitHub 资料库中启用双向同步。保留旧只读来源。认证与事件服务不得中转课程原件。使用语义色、原生焦点、系统撤销和当前窗口的命令目标。未知模块保留原文，拒绝有损降级。
- 修改前明确数据边界、兼容性和回滚策略。新增解析、迁移、更新分支必须附失败测试。私有素材、令牌和真实资料库不得进入提交、日志、CI 或截图。
- 执行 `swift test`、`swift run review-plan validate --strict content Examples/v2`。Mac 上执行 `./script/verify_mac.sh`。说明设备、版本、已运行和未覆盖的场景。Linux 结果不能替代原生验收。

## 本地交付

- GitHub Actions 限公开仓库使用免费标准 xcode-27 运行器。仓库转私有后停止云端作业，不使用大型运行器、不变更账单。应用和验收均保留本地路径。提交时沿用当前协作分支。
- 双击「构建并打开 ReviewPlan.command」使用完整 Xcode 27、项目的共享方案和 App/ReviewPlan.icon 构建本机应用。独立命令行工具缺少 SwiftUI 宏时不能构建应用。日常资料编辑无需碰工程、图标或构建脚本。
- Release 禁止自动注入调试权限。打包前及解压后均验签，核对实际权限与 Config/ReviewPlan.entitlements 一致并启用强化运行时。不能只核对项目源文件或只验证签名是否完整。
