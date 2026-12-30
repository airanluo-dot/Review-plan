# ReviewPlan 0.2.0 原生开发验收（开发分支，非正式发布）

## 学业首屏

GitHub 标准 macOS 27 托管机上的组件截图曾连续三次不能读取首帧文字（[第62轮](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52595909337)、[第63轮](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52663235706)、[第64轮](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52664756534)）。第63、64轮的 650×470 首课图及重建图像所有 RGBA 通道均为零；同一轮已有课程的深色学业工作区正常绘制。不能将透明离屏捕获视为实际应用首屏通过或失败的充分证据。

- 本机保留原始严格组件视觉检查：`./script/test_sync_components.sh --filter academicFirstCourseCanStartFromLesson`。
- 在托管的专项 `./script/verify_mac.sh probes academic` 中，只有这一个不可靠的组件捕获明确跳过，并强制运行真实应用的 XCUITest。需要从已打开的课次进入学业，实际点击「建立第一门课程」并等到学校、学期、课程输入控件和保存按钮可用，取消后能返回原阅读位置。真实窗口截图及表单截图均须从测试结果导出；缺少证据或任一测试失败都会使该工作流失败。
- 第64轮的学业评分、原文关联、跨窗口过期编辑检查均实际通过；未跳过这些测试。
- [第65轮真实应用验收](https://github.com/airanluo-dot/ReviewPlan/actions/runs/52668203730) 已成功进入学业窗口；AX 树明确显示「建立第一门课程…」按钮位于 125×24 的有效区域，但标识被外层 `academics.workspace` 覆盖，导致找不到控件。移除了外层标识，保留每个原生控件各自的标识和文案；真实点击、表单与截图要求不变。后续结果待验收。测试机还显示一个系统通知中心对话框，未擅自处理。


## 课堂资料

第64轮明确记录 Vision 错误域 `TextRecognition.CRImageReaderError`、代码9，测试只利用合成扫描页真实绘图像素，通过独立离线读图器验证旋转后的两端文字；真实 Vision 测试仍需本机验收。课堂模型实际 localhost HTTP 接口的三个任务（作业、词汇、问答）及无效引用拒绝通过，使用的是合成服务夹具，不代表模型实际推理。真实本机模型专项测试需显式运行。

未使用真实课堂资料、第三方付费模型或个人设备。此文档不声明开发分支已完成正式发布验收；专项通过与实际产物、全量构建、真实 Vision 和真实模型推理分别记录。
