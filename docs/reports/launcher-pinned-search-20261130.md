# 启动台图钉与简约搜索展开

本轮在 `codex/native-app-launcher` 上接续 2.0.1 build 110。按用户确认的交互，点亮图钉后打开应用，搜索窗口继续显示，目标应用获得键盘焦点。

## 窗口与搜索

- 右上角的原生图钉按钮提供灰色轮廓和蓝色实心两态、提示文字及无障碍选中状态。未固定时，打开应用或点击其他窗口沿用 build 110 的收起行为。固定时保留关键词、选中行与窗口；在目标应用中使用唤起键会重新聚焦同一个启动台。启动台已聚焦时，Esc 或唤起键可以收起。图钉只对当前窗口生效，下次新开默认未固定。别名编辑和输入法组合期间沿用原有的 Esc 处理。[图钉](../../Sources/Valora/LauncherPinButton.swift) · [窗口控制](../../Sources/Valora/LauncherPanel.swift)
- 简约模式空态保留 750 × 56 pt 的搜索栏。输入首个非空搜索词即展开到与完整模式相同的 800 × 600 pt，包含应用列表、详情和八项底栏。匹配数量不决定尺寸，单项或零匹配也保留完整窗口；清空时回到搜索栏并释放详情视图。受屏幕可用空间限制时预留边距，沿顶部向下展开，底部空间不足时上移以完整显示。[布局](../../Sources/Valora/LauncherPanelContent.swift) · [屏幕定位](../../Sources/Valora/Tinycast/TinycastPaletteSurface.swift)

## 验证

56 项定向测试通过，涵盖图钉状态、失焦、菜单、重复打开、Esc、休眠清理、尺寸、详情与别名。另用临时合成应用走生产 `NSWorkspace` 和正常表格点击入口。点击固定后输入 `Pin`，单击结果，系统确认目标应用位于前台、搜索窗已让出键盘焦点，仍可见且保留 800 × 600 pt、当前查询及选中行。调用唤起键所用的窗口入口后同一窗口可以继续输入为 `PinLaunch`。Esc 关闭后，测试应用正常退出，剩余零实例。本次未操作用户个人应用或进行压力测试。[窗口验收记录](/private/tmp/valora-launcher-pin.QxSsES/pin-check/result.txt)

三个离屏画面中，图钉中心距右边缘 30 pt、距顶部 28 pt。单项及无匹配画面均为 800 × 600 pt。[简约展开实图](/private/tmp/valora-launcher-pin.QxSsES/preview/pinned-results.png)

## 本机交付

2.0.1 build 111 位于 `/private/tmp/valora-launcher-pin.QxSsES/Valora.app`。测试和 Release 都使用 `VALORA_LYRICS_EXPERIMENT=1`。核对了构建清单、Info.plist、arm64、最低 macOS 27、随包许可证、应用和内嵌框架的严格签名，以及 Release 对五个开发参数的拒绝。签名为 `Valora Self-Signed`，主程序 SHA-256 为 `8f705a524b133971616fbef334f75d1b3653f0866842148f8cf9290c0efb18b0`。build 110 正常退出并确认零进程后启动本轮体验包，复核唯一实例 PID 24469 来自该路径。Brew 安装的主程序切换前后哈希一致。
