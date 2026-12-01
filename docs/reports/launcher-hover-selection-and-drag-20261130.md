# 启动台悬停、选择与窗口拖动

本批接续 `codex/native-app-launcher` 上的 2.0.1 build 113。旧版的结果行在 `mouseMoved` 中调用 `selectRowIndexes`，导致指针经过就改变了蓝色选中、详情与回车目标。窗口拖动曾从标题局部调用 `performDrag`，其实际位移在上次验收中没有得到验证，用户在运行版中反馈无法拖动。

## 结果列表

表格按鼠标位置绘制灰色悬停，仅更新指针离开和进入的行。键盘选择仍由表格维护，右侧详情、底栏操作和回车沿用同一选中项。点击结果时由按下和抬起共同确认目标，右键菜单保留原有显式选择。AppKit 在各结果行的矩形内提供名称、路径提示，滚动或过滤后按最新结果和指针位置读取。浮动底栏遮住的位置不返回结果提示。[结果表格](../../Sources/Valora/LauncherPanelTable.swift) · [窗口内容](../../Sources/Valora/LauncherPanelContent.swift)

用合成的「备忘录」与「计算器」验证蓝灰状态。初选备忘录，将指针移到计算器后，右侧仍显示备忘录，实际编辑器回车与底栏「显示简介」均向注入的动作服务传递备忘录；点击计算器则在抬起时传递计算器。上下方向键和鼠标悬停独立工作。八个按钮各显示一个图标与一个名称。提示文本通过原生工具提示回调核对，未测量操作系统弹出气泡的延迟。[原生联测预览](/private/tmp/valora-launcher-choice.eZUkgb/blue-selection-gray-hover.png) · [事件记录](/private/tmp/valora-launcher-choice.eZUkgb/verification.json)

## 窗口拖动

面板在字段编辑器开始选字前识别可拖动区域。从标题、搜索框文字后的空白、最后一条结果下方或无结果时的左侧空白按下，移动达 3 pt 即根据鼠标的屏幕位移更新窗口位置。轻点输入框空白可放置插入点，文字、图钉、实际结果、详情和底栏保留各自事件。拖动后的顶边和水平中心作为展开、收起的锚点。[面板事件](../../Sources/Valora/LauncherPanel.swift) · [拖动回归](../../Tests/ValoraTests/LauncherWindowDragTests.swift)

测试将 AppKit 按下、连续拖动和抬起事件交给生产面板，直接读取移动前后的 `window.frame`。搜索框空白起拖后实际位移 47 × 13 pt；输入文字后从其右侧再次拖动，实际位移 −29 × 4 pt。最后一项下方和无结果状态也测到实际位移。测试不移动用户的实体鼠标。

独立检查用原生面板复测标题、已有文本右侧以及两种列表空白，并以实际收起、再展开的窗口坐标确认顶边 880 pt、水平中心 1034 pt 一致。另核对文字单击、拖选 5 个字符、图钉点击和结果点击，控件交互期间窗口坐标保持不变。[窗口坐标记录](/private/tmp/valora-launcher-windowdrag.O78QCf/steps.json) · [控件记录](/private/tmp/valora-launcher-windowdrag.O78QCf/control-gestures.json)

本批 60 项启动台与相邻设置定向测试通过，包含选区、窗口几何、失焦、图钉、浮动底栏、单击目标、键盘与检索回归。[测试记录](/private/tmp/valora-launcher-interactions.diI5YK/verified-tests.log)

## 本机交付

本机已运行 2.0.1 build 114，使用 `VALORA_LYRICS_EXPERIMENT=1` 和 `Valora Self-Signed`。已核对 Info.plist、构建清单、Release 开发入口拒绝规则、应用及内嵌框架的严格签名，可执行文件 SHA-256 为 `6e122fb81bb147b5efee1cccef4a10bd60106ba59f931992f0a866b016c56d13`。build 113 正常退出并确认零进程后，从临时目录启动新包并验证只有一个实例（PID 67343）。Brew 安装包的二进制哈希在切换前后一致。[构建清单](/private/tmp/valora-launcher-interactions.diI5YK/build-verification.json)
