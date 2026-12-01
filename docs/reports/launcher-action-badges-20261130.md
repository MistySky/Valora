# 启动台底栏快捷键角标

从 `LauncherActionButton` 移除「打开」和「编辑别名」图标上的黑底快捷键标签及定位约束。八个操作各显示图标和标题，鼠标停留提示使用操作名称。回车打开和 ⌘E 编辑别名沿用原键盘处理，辅助功能仍可读出快捷键。[操作栏](../../Sources/Valora/LauncherActionBar.swift)

操作栏与搜索窗口共 13 项定向测试通过，覆盖按钮文字、图标、菜单、窄窗口布局、焦点及操作派发。[测试记录](/private/tmp/valora-launcher-bar.CE1q1w/tests.log)

对生产操作栏做了一次 780 × 60 pt 的离屏渲染，八项均只有一个图标和一个标题。未在用户桌面逐项点击操作。[底栏预览](/private/tmp/valora-dock-no-badges.u6iyYm/toolbar.png)

本机体验包为 2.0.1 build 113，沿用 `VALORA_LYRICS_EXPERIMENT=1` 与 `Valora Self-Signed`。已核对 Info.plist、构建清单、应用及内嵌框架的严格签名和 Release 验证参数。可执行文件 SHA-256 为 `02fa2bcd0734dc62c60e89e7213e8306d13cd671b7828e28aee9e05d3cfe4c98`。build 112 正常退出并确认零进程后启动新包，唯一运行实例为 PID 62506。[构建清单](/private/tmp/valora-launcher-bar.CE1q1w/build-verification.json)
