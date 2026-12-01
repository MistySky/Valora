# 启动台设置精简、图钉命中与搜索插入光标

本批接续 `codex/native-app-launcher` 上的 2.0.1 build 115。用户反馈图钉难以点中，固定后看不到搜索插入光标。

## 设置与搜索

启动台设置保留启用开关、唤起快捷键和应用别名。移除了简约窗口、模式选择器、结果数量输入框与步进器。菜单与唤起快捷键使用同一个无参数入口，直接打开完整窗口；搜索、清空和无匹配项时都维持窗口大小。在小屏上继续适配可用范围，拖动后继续使用该屏幕的窗口锚点。[设置页](../../Sources/Valora/SettingsView.swift) · [打开启动台](../../Sources/Valora/LauncherPanel.swift)

空查询显示最多 20 个应用。输入后仍检索完整目录，排序后显示前 20 条；为应用设置别名时可选择完整列表。用 21 个样例应用分别验证旧「简约、1 条」和旧「完整、100 条」的存储值，实际唤起、检索均显示 20 条。另用 23 个应用验证默认列表外的应用可通过别名排在首位。[旧偏好验证](../../Tests/ValoraTests/LauncherResultLimitTests.swift) · [搜索与排序验证](../../Tests/ValoraTests/LauncherPanelTests.swift)

## 图钉

旧版两种模式的图钉均占 28 × 28 pt，四周属于可以拖动窗口的标题区。在图钉中心及横纵各偏移 21 pt 的九个位置，旧版两种模式都只有中心命中按钮。新布局将实际按钮扩为 44 × 44 pt，图形仍在原处，中心距窗口右缘 30 pt。按钮宽度的变化由标题尾距和拖动空白分摊。手形提示覆盖整个按钮。[标题布局](../../Sources/Valora/LauncherPanelContent.swift) · [图钉](../../Sources/Valora/LauncherPinButton.swift)

取消简约模式前，两种布局共 18 个取样位置均命中扩大的按钮；最终保留的完整窗口再次通过九个位置及相邻标题拖动检查。单独向原生按钮投递按下、抬起以及拖出事件，非 key 窗口的首次点击和按钮边缘点击都切换一次，拖出再松开取消切换。[命中回归](../../Tests/ValoraTests/LauncherPanelTests.swift) · [控件回归](../../Tests/ValoraTests/LauncherPinButtonTests.swift)

## 搜索插入点

原实现只恢复字段编辑器焦点。编辑器已经拥有焦点时，即使系统插入点处于隐藏状态也会直接返回。现在图钉操作完成后，在下一次主队列执行时核对窗口、编辑器、选区和输入法组合状态，仅在仍应显示插入点时重启 AppKit 自带的闪烁。[插入点实现](../../Sources/Valora/LauncherPanelContent.swift)

对有字的搜索框主动构造「编辑器拥有焦点、原生插入点已隐藏」的状态，再向图钉投递鼠标点击。旧版连续 12 帧均无蓝色插入点，新版的两个有效取样帧均在第四个字符后呈现 226 个光标像素。旧版在正常空框点击时原本就可能闪烁。新版空框的独立长时取样遇到用户输入后结束，此项未计入通过。此对照验证了从隐藏状态恢复的能力，用户遇到隐藏状态的完整触发顺序仍待实际反馈。[画面对照](/private/tmp/valora-caret-visual.LyKpsh/caret-before-after.png) · [像素记录](/private/tmp/valora-caret-visual.LyKpsh/caret-evidence.json)

## 交付

60 项启动台和相邻设置回归通过。Release 保留 `VALORA_LYRICS_EXPERIMENT=1`，最终包为 2.0.1 build 116，可执行文件 SHA-256 为 `96c8472cee024f2ced27b4e3792041807612f5041262608ce97eb5db21bc234e`。Info.plist、构建清单、Release 开发参数拒绝规则、应用及内嵌框架的 `Valora Self-Signed` 严格签名已核验。build 115 正常退出并确认零进程后，启动了唯一临时候选（PID 89171）。Brew 安装包在切换前后哈希相同。[最终测试](/private/tmp/valora-launcher-pin-caret.kkJalb/verified-tests.log) · [构建清单](/private/tmp/valora-launcher-pin-caret.kkJalb/build-verification.json)

读取运行候选自身的设置窗口辅助功能树，确认显示「启用启动台」「唤起快捷键」「应用别名」「选择应用」，窗口中未出现「默认窗口模式」「简约」「结果数量」。
