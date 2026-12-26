# Review plan

用户可见产品名必须是 **Review plan**。只交付 macOS 27+ 的 Apple Silicon 原生 arm64 应用。以当前 Apple HIG、macOS 27 和 Liquid Glass 指南为准。采用 SwiftUI、AppKit 与 Apple 原生框架。保留已有分支、用户改动和隐私设置，未经明确授权不得发布、强推或提交课堂隐私。

## 只更新资料时

只读 [content/AGENTS.md](content/AGENTS.md)、[资料编辑指南](Docs/ContentEditing.md) 和 [格式规范](Docs/Format.md)。唯一写入范围是获准的资料根目录内的课程文件。不得为改资料修改程序、测试、规则、构建配置、示例备份或私人数据。真实资料请用独立的本地资料库或私有资料仓库，源码仓库只用虚构示例。校验工具只读，不维护索引。

## 工程开发时

- 先阅读 [研究](Docs/AppleResearch.md)、[架构](Docs/Architecture.md) 和所涉测试。公共内容由 StudyCore 校验，文件改动经 StudyStore，个人记录独立。UUID 是身份，不能用路径、行号、哈希或标题代替。
- [世界树与超级时间线](Docs/Atlas.md)共用 StudyAtlas 的只读投影。布局以文件身份和原始时间为准。日期声明由 StudyCore 校验，文件时间和个人覆盖经 StudyStore。重排、折叠和缩放均不得写入课程目录。
- 不引入浏览器运行时、网页公式、外部渲染命令或上传服务。使用语义色、原生焦点、系统撤销和当前窗口的命令目标。未知模块保留原文，拒绝有损降级。
- 修改前明确数据边界、兼容性和回滚策略。新增解析、迁移、更新分支必须附失败测试。私有素材、令牌和真实资料库不得进入提交、日志、CI 或截图。
- 执行 `swift test`、`swift run review-plan validate --strict content Examples/v2`。Mac 上执行 `./script/verify_mac.sh`。说明设备、版本、已运行和未覆盖的场景。Linux 结果不能替代原生验收。

## 本地交付

- GitHub Actions 限公开仓库使用免费标准 xcode-27 运行器。仓库转私有后停止云端作业，不使用大型运行器、不变更账单。应用和验收均保留本地路径。提交时沿用当前协作分支。
- 双击「构建并打开 Review plan.command」复用同一份应用源码。完整 Xcode 从 App/ReviewPlan.icon 编译图标。命令行工具打包会对照 Design/LocalIcon 中的资源清单。更新图标时必须从同一项目核对、更新这两份预编译图标，切勿复用旧可执行文件。日常资料编辑无需碰这些文件。
