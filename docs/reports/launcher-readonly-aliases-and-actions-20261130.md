# 启动台底栏与只读别名列表

2026-11-30，`codex/native-app-launcher`，Valora 2.0.1 build 117。

## 交互

启动台底栏现在依次显示「打开」「拷贝」「在访达中显示」「编辑别名」「退出应用」「重启应用」「显示简介」。已从宽屏底栏、窄屏「更多」菜单、图标和系统服务调用中移除「隔空投送」。「拷贝」可以选择应用本身、名称、路径或标识符。「显示简介」打开 Valora 的原生信息窗口。退出和重启仅在选中应用正在运行且允许退出时启用。

设置页的「应用别名」卡仅列出名称和已有别名，没有别名时提示从启动台添加。旧偏好继续有效。已在本地索引中识别的应用和系统设置项显示本地化名称，未能解析的旧条目显示原标识。修改别名后，已打开的设置页同步更新。

启动台沿用底栏「编辑别名」、结果行右键和 ⌘E 三个入口。输入框显示当前别名，回车保存，清空后回车移除，Esc 放弃。原来的保存和取消按钮已移除。编辑期间右击其他结果会保留当前编辑目标，输入法仍在组词时由原生编辑器处理回车。完成后回到原搜索。

实现位于 [底栏](../../Sources/Valora/LauncherActionBar.swift)、[底栏图标](../../Sources/Valora/LauncherActionBarGlyphs.swift)、[系统动作](../../Sources/Valora/LauncherApplicationActions.swift)、[别名设置](../../Sources/Valora/LauncherAliasSettings.swift)、[面板输入](../../Sources/Valora/LauncherPanelContent.swift) 与 [结果表](../../Sources/Valora/LauncherPanelTable.swift)。原设置页专用的 Tinycast 应用选择器已移除，对应使用范围已在 [来源说明](../../Resources/Licenses/Tinycast-NOTICE.txt) 更新。

## 验证

- 启动台及相邻设置共 61 项定向测试通过。新增原生输入框回归覆盖中文组词、固定窗口、编辑时右击、回车保存和恢复搜索焦点。已有用例覆盖清空、Esc、简介窗口复用、动作禁用状态及窄屏菜单。[测试日志](/private/tmp/valora-launcher-alias-actions.wDgYqr/tests.log)
- 通过生产系统动作对临时测试应用实测打开、重启、退出。重启后进程从 98035 变为 98066，退出后测试应用进程归零。四种拷贝内容均通过独立的 macOS 剪贴板读回，访达定位在注入的系统接口验证了传入的选中路径，未打开真实访达窗口。[进程记录](/private/tmp/valora-launcher-alias-actions.wDgYqr/action-lifecycle.log) · [剪贴板记录](/private/tmp/valora-launcher-alias-actions.wDgYqr/copy.log)
- 使用隔离偏好与合成条目，核对同一原生设置视图的初始列表、修改与移除后的列表、空状态。已在运行候选的设置窗口核对开关、唤起快捷键、别名标题及选择按钮移除。未做 VoiceOver 朗读测试。[初始列表](/private/tmp/valora-alias-qa-ZJfEtW/fixtures/list-1.png) · [更新后](/private/tmp/valora-alias-qa-ZJfEtW/fixtures/list-2.png) · [空列表](/private/tmp/valora-alias-qa-ZJfEtW/fixtures/list-3.png) · [候选设置窗口](/private/tmp/valora-launcher-alias-actions.wDgYqr/settings-visible.log)

## 本机候选

Release 构建启用 `VALORA_LYRICS_EXPERIMENT=1`。已核对 Info.plist、构建清单、Release 开发参数拒绝行为、应用和内嵌框架的严格签名。签名身份为 `Valora Self-Signed`，二进制 SHA-256 为 `3f07f888357f4005188a0ddec431a1337294280e6212fd8bd99de8a595d1685a`。build 116 正常退出并确认零进程后，启动唯一的 build 117 临时候选，打开启动台设置。[构建清单](/private/tmp/valora-launcher-alias-actions.wDgYqr/build-verification.json) · [单实例切换记录](/private/tmp/valora-launcher-alias-actions.wDgYqr/switch.log)
