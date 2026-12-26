# 原生公式与正文

## 设计记录 · 2026-12-26

在 Linux / Swift 6.2 环境阅读 Apple 当前文档。文档结论和本项目的设计推断如下，均不代表已在 Mac 上实测。

- [WWDC26 · Elevate your app’s text experience with TextKit](https://developer.apple.com/videos/play/wwdc2026/370/) 和 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) 说明可以在 SwiftUI 中嵌入系统文本视图获得选择、复制和附件能力。选择一个只读、可选的正文视图，使正文和公式共享同一个选区。课程编辑器始终使用源 Markdown。
- [CTLineGetTypographicBounds](https://developer.apple.com/documentation/coretext/ctlinegettypographicbounds(_:_:_:_:)) 给出行的宽度、上升和下降量。[cellBaselineOffset](https://developer.apple.com/documentation/appkit/nstextattachmentcellprotocol/cellbaselineoffset()) 定义附件左下角相对排版点的位置。选择自底向上、基线为零的几何坐标。用 Core Text 度量字形，用本机矢量线和字形排分式、根式、矩阵。附件下移自身下降量避免行内分式把等号托高。独立公式使用独立的段落。超出窗口时允许横向滚动。
- [NSViewRepresentable.sizeThatFits](https://developer.apple.com/documentation/swiftui/nsviewrepresentable/sizethatfits(_:nsview:context:)) 可能在同一排版周期内以不同宽度反复调用。保持已解析的文档和已生成的附件，只有内容或字号改变才重建。排版按建议宽度重新测量。
- [写入选区](https://developer.apple.com/documentation/appkit/nstextview/writeselection(to:type:))、[处理链接](https://developer.apple.com/documentation/appkit/nstextviewdelegate/textview(_:clickedonlink:at:)) 提供文本系统的交互边界。复制文本时用原始公式替换附件占位符。链接只交还给应用的文件处理层，公式模块无权访问本地文件或网络。
- 纯 Swift 解析器和几何层分别提供源位置及结构、基线与绘图指令。源文只读，错误仅影响当前公式。通过注入可预测的字体度量在无 AppKit 时验证布局不变量，Mac 另测真实字形和视图。
