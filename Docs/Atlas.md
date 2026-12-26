# 世界树与超级时间线

2026-12-26，两个平面 2D 视图的实现依据。设计基准为 macOS 27 和 Apple Silicon。两者都从当前已授权资料库读取，所有图形在本地直接绘制。

## 前期研究

以下为原典、作者机构、博物馆、影视制作访谈和发行方资料。把神话中的宇宙树、生命树以及其他承载相近叙事作用的树分别看待。取样用于理解组织方式，作品图像不进入仓库、构建或用户资料。

| 来源 | 观察 | 在应用中如何取舍 |
| --- | --- | --- |
| [《散文埃达》Gylfaginning 第 15 节](https://cdn.britannica.com/primary_source/gutenberg/PGCC_classics/proseedda.htm) 与 [冰岛手稿 AM 738 4to](https://commons.wikimedia.org/wiki/File:AM_738_4to_Yggdrasill.png) | 原典写到横跨世界的树枝和分开的根。手稿图中主干贯穿全图，向上分出不同层次的枝叶 | 采用可追溯的中心路径。从文件沿上一级一直追到根。分枝数由实际资料决定 |
| [三星堆博物馆，Ⅰ号大型铜神树](https://www.sxd.cn/showinfo.asp?id=18) | 多层枝条在主干上有清楚的节位。博物馆列出建木、若木等不同解释 | 取层次与节位，避免给真实目录强加固定层数或神话含义 |
| [宾夕法尼亚大学博物馆，玛雅的时间与宇宙树](https://www.penn.museum/documents/publications/expedition/54-1/time-kingship-and-the-maya-universe.pdf) | 中轴联系树冠、地面与地下的不同空间 | 选择一个稳定中轴，缩远仍能辨认起点与方向 |
| [托尔金遗产管理机构，《精灵宝钻》插图](https://www.tolkienestate.com/painting/the-silmarillion/) | 《The Shores of Faery》用两棵发光的树框出场所 | 同一树根的主枝使用可区分的色彩，选中项另有形状与路径标记，避免仅以颜色传达身份 |
| [《阿凡达》官方资料，灵魂树](https://www.avatar.com/pandorapedia/the-tree-of-souls) | 官方图中的垂枝和向外放射的根群提示各部分互联 | 用柔和弧线连接真实节点，避免荧光特效或仿制电影场景 |
| [《珍爱泉源》导演访谈](https://mande.net/btl/commentary/director-series/director-series-darren-aronofsky-the-fountain) 和 [《洛基》第二季主创访谈](https://deadline.com/2023/11/loki-season-2-finale-details-kevin-wright-eric-martin-interview-marvel-1235600870/) | 前者重复视觉线索连接三段时间，后者把多条时间分支放在同一结构里 | 从两个视图看同一份资料，使用同样的文件图例、选择和打开操作 |
| [PlayStation，《战神》里的世界树与九界](https://blog.de.playstation.com/2022/09/15/god-of-war-wie-die-nordische-mythologie-im-spiel-umgesetzt-wurde/) · [暴雪，诺达希尔](https://worldofwarcraft.blizzard.com/en-us/media/short-story/charge-of-the-aspects) · [万代南梦宫，黄金树](https://en.bandainamcoent.eu/elden-ring/news/elden-ring-story-summary-explained) | 在不同游戏中分别承担连接、共同聚集的场所与地标等作用 | 根节点和面包屑用于定位，子树可以单独查看；资料本身是交互目标。避免场景道具、角色和纹理贴图 |

## 设计决策

- 用户的更正明确了平面 2D 文件关系和无级缩放。界面保留根、主干、层次与分枝，去除装饰性的世界设定。时间线服务于查看和整理，随输入实时改变长度。
- 新视图在资料库级可用，不依赖当前是否选中课次。默认收起管理分栏，给横向分枝完整的窗口宽度。标准工具栏、搜索、菜单和键盘焦点遵循 [Apple 设计研究](AppleResearch.md)。只有导航与控件使用系统材质，数据层保持清晰。
- StudyAtlas 是可在无图形环境验证的投影和几何模块。世界树按实际父子关系排布，课次文件和附件均为独立目标。超级时间线由同一批文件投影，保留精确时间锚点，仅移动拥挤事件的标签。时间顺序可逆。空间缩放与时间拉伸互相独立。
- StudyStore 负责时间和权限，私人指定时间只进入私人存储。AppKit 负责绘制、手势、命中测试及键盘事件，SwiftUI 管理两种视图的切换和菜单。用世界坐标与屏幕坐标之间的变换直接重绘贝塞尔曲线、文字与符号。所有倍率均连续，极端值必须受浮点精度与系统绘制安全约束。
