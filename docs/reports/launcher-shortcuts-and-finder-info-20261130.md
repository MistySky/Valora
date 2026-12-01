# 启动台快捷键与访达简介

2026-11-30，`codex/native-app-launcher`。

## 快捷键

设置页原先用一个灰色按钮显示组合键，旁边单独放置清除按钮。现在使用单个 145 × 29 pt 原生控件，按 HapiGo 截图从左到右显示 ⇧、⌃、⌥、⌘。点按后可以输入组合键，或连续轻点同一个修饰键两次。选中的键显示蓝色；双击绑定显示「轻点两次」。录制时 Esc 取消、Delete 清除。未设置时留空，原来已保存的组合键及显式清除值继续有效。旧版仅在内存中推定的 ⌥空格不占用系统快捷键。[录制控件](../../Sources/Valora/LauncherShortcutSetting.swift) · [浅色双击效果](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/recorder/double-shift.png) · [未绑定效果](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/recorder/unbound.png)

组合键沿用 Carbon 注册。仅绑定双击时安装只读的系统事件监听，录入时暂停，清除绑定或关闭启动台时释放。两次分别按住至多 250 ms，前次释放到后次按下间隔至多 300 ms，第二次释放时唤起；中间按其他键或点击鼠标会打断。如果 macOS 未授予输入监控权限，设置页显示授权入口并保留原快捷键。该识别器借鉴本地 Tinycast 实现，来源已加入随包许可说明。[注册与偏好](../../Sources/Valora/LauncherShortcut.swift) · [手势识别与监听](../../Sources/Valora/LauncherDoubleTap.swift)

## 底栏和简介

已从底栏、窄屏「更多」及系统动作移除「拷贝」和四种子项。保留打开、在访达中显示、编辑别名、退出应用、重启应用、显示简介六项。此前「显示简介」打开 Valora 自绘资料窗。现在它先关闭启动台，再通过访达公开的 `Finder/Show Info` 服务打开所选软件包的原生简介窗口，固定状态也执行相同顺序。所选路径通过独立的临时粘贴板传给服务。右侧预览继续使用原有实现。[面板动作](../../Sources/Valora/LauncherPanel.swift) · [访达服务调用](../../Sources/Valora/LauncherApplicationActions.swift)

## 验证

- 67 项启动台和相邻设置的定向测试通过，包括选中目标、固定时先关窗再请求简介、双击时间边界、录制暂停、授权失败保留原值和已有偏好恢复。[测试日志](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/final-tests.log)
- 通过独立原生 AppKit 控件自身的事件队列完成四种双击、普通组合键、Esc 和 Delete 的录入验证。使用隔离偏好检查空值、浅色和深色的实际渲染。[控件记录](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/flow.log) · [深色效果](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/recorder/double-shift-dark.png)
- 在已有权限的独立测试进程内，通过系统事件监听列表核实创建、录入时暂停、恢复与释放。未向全局投递按键，物理键盘在其他应用中双击唤起未实测。[监听记录](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/gesture-qa/lifecycle.log)
- 针对临时合成应用执行生产「显示简介」动作，实测访达出现名称匹配该应用的原生简介窗口，随后定向关闭了测试窗口。[访达记录](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/info-qa/result.log)

## 本机候选

Valora 2.0.1 build 118 使用 `VALORA_LYRICS_EXPERIMENT=1` 构建。已核验 Info.plist、构建清单、Release 开发参数拒绝及应用、内嵌框架的 `Valora Self-Signed` 严格签名。二进制 SHA-256 为 `37e16ac0b35e1f2414a07bb8c21c538fc3e9bfab8d7c861dc781486d12d5dc49`。build 117 正常退出，确认零进程后启动唯一的 build 118 临时候选，并核对「启动台」设置窗口中的新录制控件。[构建清单](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/build-verification.json) · [切换记录](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/switch.log) · [设置窗口记录](/private/tmp/valora-launcher-shortcut-gesture.DLSRbC/settings.log)
