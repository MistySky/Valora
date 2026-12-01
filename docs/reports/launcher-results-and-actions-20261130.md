# 启动台结果、单击启动与底栏

本轮接续 `codex/native-app-launcher` 的 2.0.1 build 107。依据用户给出的 HapiGo 窗口及「结果数量」截图调整启动台。源码对照使用本机的 Tinycast 与 LaunchX。

## 查找与启动

「设置 → 启动台 → 结果数量」默认 20，支持 1 至 100，可输入或步进调整。每次唤起读取保存值。完整模式空搜索只展示指定数量的应用，输入后两种模式都在全部已安装应用中匹配、排序，最后截取列表。设置中的别名选择器可访问完整目录。[数量设置](../../Sources/Valora/LauncherResultLimit.swift) · [目录](../../Sources/Valora/LauncherCatalog.swift)

build 107 的完整模式用双击打开，控制器等待系统返回启动结果后才关窗。现在鼠标单击、回车、底栏「打开」均同步收起面板，再调用系统异步打开应用。鼠标按下和松开时核对所在行及应用身份。键盘选中和完整模式下的鼠标移过只更新预览。启动完成不会关闭下一次唤起的窗口。系统报告打开失败时发出提示音并写入私有错误日志。[窗口控制](../../Sources/Valora/LauncherPanel.swift) · [鼠标处理](../../Sources/Valora/LauncherPanelTable.swift)

应用匹配与别名排序沿用改自 Tinycast 的代码。Valora 提供本地应用索引、中文词组拼音、设置和窗口控制。Tinycast 对单词边界和精确别名有独立排序逻辑，适合本轮只检索应用的范围。LaunchX 的文件搜索还包含 SQLite 索引和文件系统变更监听。本轮核对了两者先隐藏面板、再发起打开请求的顺序。[匹配](../../Sources/Valora/Tinycast/LauncherMatch.swift) · [排序](../../Sources/Valora/Tinycast/LauncherOrder.swift)

## 原生界面

两种模式共用连续圆角的原生材质背景、描边和蓝色选中行。简约空态只显示 750 × 56 pt 搜索栏，出现结果时从同一顶部锚点向下展开。完整模式保留应用列表和详情两栏。底栏提供「打开 ↩」和「编辑别名 ⌘E」，使用系统图标、原生按钮及既有动作。快捷键继续由搜索框处理，保留中文输入法确认和别名保存。结果行无数字编号。[面板布局](../../Sources/Valora/LauncherPanelContent.swift) · [操作栏](../../Sources/Valora/LauncherActionBar.swift)

桌面音乐、刘海与锁屏的生产代码未改动。按项目约定使用 `VALORA_LYRICS_EXPERIMENT=1` 进行测试和构建。

## 验收

- 用 23 个合成应用覆盖数量限制、首行精确别名与完整的设置选择器。用隔离偏好和真实原生编辑控件从 20 步进到 21、减回 20，再手动输入 37 并按回车，重新读取获得 37。
- 使用仅索引一个临时测试应用的启动台控制器，经本进程 AppKit 事件队列投递一次鼠标按下、松开。观察到窗口已经隐藏，随后临时应用经生产 `NSWorkspace.openApplication` 入口启动并自行退出。另用注入的延迟启动覆盖两个模式下重新唤起的窗口不会被旧回调关闭。未打开用户的个人应用作测试。
- 使用合成应用在浅、深色下分别离屏渲染简约空态、简约单行和完整模式。底栏高 46 pt，左、右、下边距均为 8 pt。简约选中行与底栏两端对齐，二者间距 8 pt；完整模式列表与底栏相距 10 pt。原生按钮的图标与文字共同居中。未做压力测试或长期资源采样。

## 本机体验版

44 项定向测试全部通过。build 108 在离屏核对中出现原生按钮图文沉底，未切换至该包。调整为共同居中的原生图标与文本后重新构建，分配器生成 2.0.1 build 109。最终实图中「打开」上下留白为 7.5 与 8.5 pt，强调色落在图标上。浅色和深色三个画面的外框底角在三个透明度阈值下均左右对称。[简约实图](/private/tmp/valora-launcher-aligned.wTlar7/toolbar-preview/launcher-light-results.png) · [完整实图](/private/tmp/valora-launcher-aligned.wTlar7/toolbar-preview/launcher-light-full.png)

体验包位于 `/private/tmp/valora-launcher-aligned.wTlar7/Valora.app`。核验了 Info.plist、构建清单、arm64、最低 macOS 27、主程序 SHA-256、随包上游许可证、五个 Release 开发参数拒绝入口和应用及内嵌框架严格签名。`Valora Self-Signed` 签名最终主程序 SHA-256 为 `cfb01379e8afc66d59c7c0c1ed83f38ab734ae372ed877f22e0fed6fda639b16`。

build 107 正常退出并确认零进程后，启动 build 109 并指定「启动台」设置页。复核唯一 Valora 主进程 PID 7483 来自本轮临时包。切换前后 Brew 主程序 SHA-256 一致。本批仅本机体验，未提交、推送或发布。
