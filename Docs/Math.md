# 原生公式与正文

## 设计记录 · 2026-12-26

设计阶段在 Linux / Swift 6.2 环境查阅 Apple 当前文档。以下为文档结论和设计推断。验证方式与测量结果另列。

- [WWDC26 · Elevate your app’s text experience with TextKit](https://developer.apple.com/videos/play/wwdc2026/370/) 和 [NSTextView](https://developer.apple.com/documentation/appkit/nstextview) 说明可以在 SwiftUI 中嵌入系统文本视图获得选择、复制和附件能力。选择一个只读、可选的正文视图，使正文和公式共享同一个选区。课程编辑器始终使用源 Markdown。
- [CTLineGetTypographicBounds](https://developer.apple.com/documentation/coretext/ctlinegettypographicbounds(_:_:_:_:)) 给出行的宽度、上升和下降量。[cellBaselineOffset](https://developer.apple.com/documentation/appkit/nstextattachmentcellprotocol/cellbaselineoffset()) 定义附件左下角相对排版点的位置。选择自底向上、基线为零的几何坐标。用 Core Text 度量字形，用本机矢量线和字形排分式、根式、矩阵。附件下移自身下降量避免行内分式把等号托高。独立公式使用独立的段落。超出窗口时允许横向滚动。
- [NSViewRepresentable.sizeThatFits](https://developer.apple.com/documentation/swiftui/nsviewrepresentable/sizethatfits(_:nsview:context:)) 可能在同一排版周期内以不同宽度反复调用。保持已解析的文档和已生成的附件，只有内容或字号改变才重建。排版按建议宽度重新测量。
- [写入选区](https://developer.apple.com/documentation/appkit/nstextview/writeselection(to:type:))、[处理链接](https://developer.apple.com/documentation/appkit/nstextviewdelegate/textview(_:clickedonlink:at:)) 提供文本系统的交互边界。复制文本时用原始公式替换附件占位符。链接只交还给应用的文件处理层，公式模块不访问本地文件或网络。
- 纯 Swift 解析器和几何层分别提供源位置及结构、基线与绘图指令。源文只读，错误仅影响当前公式。通过注入可预测的字体度量在无 AppKit 时验证布局不变量，Mac 另测真实字形和视图。

## 给内容编辑者

正文使用 UTF-8。行内写 `$i^2=-1$`，独立行写 `$$x=\frac{-b\pm\sqrt{b^2-4ac}}{2a}$$`。也接受 `\(...\)` 和 `\[...\]`。独立公式可跨行，内部请勿留空段。字面量美元符号写 `\$`。反引号代码、围栏代码和链接目标不会执行公式命令。编辑源文件时保留所属内容块 UUID。以下表达式可直接放入一个数学模块的正文。

~~~md
令 $z^2+2z+5=0$，先将常数移项，再加 $1$。
$$(z+1)^2=z^2+2z+1=-4$$
$$z+1=\pm 2i$$
得 $z=-1\pm 2i$，两根之和为 $-2$，积为 $5$。

当 $a\ne 0$，对 $ax^2+bx+c=0$ 两边乘 $4a$ 后配方。
$$(2ax+b)^2=b^2-4ac$$
$$2ax+b=\pm\sqrt{b^2-4ac}$$
$$x=\frac{-b\pm\sqrt{b^2-4ac}}{2a}$$
~~~

### v1 支持的 LaTeX 子集

- 分组和上下标可嵌套。多字符参数用花括号，例 `$x_{n+1}^{2}$`。分式写 `\frac{分子}{分母}`，根式写 `\sqrt{x}` 或 `\sqrt[3]{x}`。
- 普通分组的圆括号和方括号须配对。半开区间可以直接写 `[0,1)\cup(2,3]`，混合括号仅在当前层有一个逗号、两端均有内容时有效。函数参数或花括号内的逗号不计入，例如 `(f(a,b)]` 会报错。可伸缩定界符使用 `\left` 与 `\right`，支持圆、方、大括号、`\langle`、`\rangle`、`\lfloor`、`\rfloor`、`\lceil`、`\rceil`、单竖线、双竖线和省略一侧的点号。可伸缩的混合开闭区间可用 `\left[0,1\right)`。
- 支持小写希腊字母、常见变体和有独立形状的大写希腊字母，例如 `\alpha`、`\beta`、`\theta`、`\varphi`、`\pi`、`\Delta`、`\Omega`。
- 支持四则运算、比较、集合、逻辑、箭头和常用符号，例如 `\pm`、`\times`、`\cdot`、`\div`、`\ne`、`\leq`、`\geq`、`\approx`、`\equiv`、`\in`、`\subseteq`、`\to`、`\Rightarrow`、`\partial`、`\infty`。支持 `\sin`、`\cos`、`\tan`、`\log`、`\ln`、`\exp` 等直立函数。
- 支持 `\sum`、`\prod`、`\coprod`、`\lim`、`\int`、`\iint`、`\iiint`、`\oint`。独立公式的求和与连乘上下限垂直排列，行内及积分的上下限在右方。例 `$$\sum_{k=1}^{n}k=\frac{n(n+1)}{2}\qquad\int_0^{\pi}\sin(x)\,dx=2$$`。
- 分段函数 `cases` 自动根据各行高度伸展左大括号。每行用 `&` 分隔表达式和条件，两列都左对齐。推导用 `aligned`，在等号等对齐点前写 `&`，左式靠右、右式靠左。允许成对的多组列，第二行起可以省略第一个左式。用 `\\` 换行，每行列数必须相同，其他单元格不能留空。

~~~tex
$$f(x)=\begin{cases}x^2 & x<0 \\ \sqrt{x} & x\geq 0\end{cases}$$
$$\begin{aligned}2x+3&=11\\2x&=8\\x&=4\end{aligned}$$
$$[0,1)\cup(2,3]$$
$$\log_2(8)=3\qquad \sin^2(x)+\cos^2(x)=1$$
$$\frac{1+i}{1-i}=i\qquad A=\begin{pmatrix}1&2\\3&4\end{pmatrix}$$
~~~

- 支持 matrix、pmatrix、bmatrix、Bmatrix、vmatrix、Vmatrix。用 & 分列、`\\` 分行。每行列数必须相等，每个元素须有内容。例如 `$$A=\begin{pmatrix}\alpha&\beta\\\gamma&\delta\end{pmatrix}$$`。
- 支持 `\overline`、`\bar`、`\underline`、`\hat`、`\vec`、`\dot`。文字参数 `\text`、`\mathrm`、`\operatorname` 接受单层纯文字及特殊符号转义。黑板粗体 `\mathbb` 支持 R、C、N、Z、Q、H、P。空距命令包括 `\,`、`\:`、`\;`、`\quad`、`\qquad`。完整命令映射见 [Symbols.swift](../Sources/StudyMath/Symbols.swift) 和 [FormulaParser.swift](../Sources/StudyMath/FormulaParser.swift)。
- 没有宏展开、外部文件、任意环境和指令执行。单式限制为 16 KiB、2048 个元素、40 层嵌套，矩阵、分段和推导各最多 64 行 32 列。省略号、分步推导或拆成几行独立公式通常更易读。超限、未知命令、缺参数或错配分组均显示位置、原因和原始表达式，保留原文供复制修订。

从仓库根执行以下命令。普通校验给出相对路径和行列提示，严格模式把待核对项作为失败返回。校验不会改写文件。

~~~sh
swift run review-plan validate --strict content Examples/v2
swift test --filter StudyMathTests
~~~

### 阅读和核验

选中含公式的正文后按 ⌘C，复制的是普通文字和带原分隔符的 LaTeX。公式可通过快捷菜单复制源文。焦点在正文时，Return 打开当前链接或选中当前公式。长公式使用水平滚动条、双指横向滚动或 ⌥Page Up / ⌥Page Down。溢出时也提供「向右查看公式」「向左查看公式」辅助功能操作。VoiceOver 替代内容包含分子、分母、根号、上下标、矩阵行列、分支条件、推导行号及区间开闭。正文只使用显式链接，附件须由资料库核对后打开。搜索时临时标亮文字，命中 LaTeX 源码时标亮整道公式。清空搜索后取消高亮，原有选择和源文件不变。

Mac 上执行以下命令截取只含虚构例题的原生读图区。目检明暗两张图中等号基线、上下标间隔、根号覆盖范围和第二个公式在错误后能否正常显示。对照窄窗图的起点与终点，核对方向提示、等式最右侧和滚动前后的正文换行。随后在 App 内验证缩放、真实剪贴板、键盘和 VoiceOver。测试图仅是该控件的证据，不能代替整窗实测。

~~~sh
REVIEW_PLAN_EVIDENCE="$PWD/.evidence" swift test --filter StudyMathTests
open .evidence/math-*.png
~~~

### 长讲义与可复现测量

超出 12 KiB 或公式分隔符密集的单块会在后台切分显示范围。优先选择完整段落，保留公式、代码和 Markdown 链接目标的边界。单条超长纯文字可在字素间换行。各段按需构造 TextKit 视图，取消或换课后不发布旧任务结果。分段序号只服务当前视图，进度仍关联原块。跨视图区复制整块请用正文菜单中的「复制 Markdown 源码」。

~~~sh
REVIEW_PLAN_MATH_BENCHMARK=1 swift test -c release --filter ReadingSectionTests.testPlanningCostOnSyntheticTranscript
~~~

2026-12-26 在 Debian 13 x86_64、Xeon Platinum 8573C、4 核配额、Swift 6.2 Release 上用隔离的同源码 StudyMath 测试运行。15 万行虚构中英混排转录共 7,800,000 字节，后台切分为 3,125 段约 105 ms，首段 48 行的纯文本扫描与段落组装约 0.22 ms。此结果未计文件 I/O、字体测量、SwiftUI 布局或滚动。用完整仓库复测时以命令实际输出为准。
