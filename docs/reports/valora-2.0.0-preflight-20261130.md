# Valora 2.0.0 发布前审查

审查对象为 `codex/2.0.0-idle-notch` 基于 `f8f4af1` 的工作区差异，包含新增的生产代码、图标及测试。审查定位了以下两处问题。

审查完成后，用户将 Codex 用量与耳机电量的显示位置统一为刘海，取消了菜单栏额度读取。最终修复与验收见[发布记录](valora-2.0.0-release-20261130.md)。

## 空闲刘海隐藏后 Codex 仍会读取

在无物理刘海的显示器上开启空闲额度，关闭菜单栏额度。从收起状态锁屏或隐藏整个刘海，桌面读数随之隐藏。此时 [AppDelegate](../../Sources/Valora/AppDelegate.swift) 用屏幕类型推导空闲位置的可用性，[NotchStatusPreferences](../../Sources/Valora/IdleNotchStatus.swift) 据此继续请求额度。展开、可见和锁定这三个输入又先合并为一个布尔值，收起时的锁屏或隐藏会被去重。因此最后一个桌面读数消失后，成功读取时的 180 秒轮询仍然存在。

建议把「桌面刘海可见且未锁定」纳入空闲位置的读取条件，保留菜单栏的独立开关。回归应覆盖从收起状态锁屏、隐藏、返回，及菜单栏仍有读取需求的组合。

## 从展开音量的播放器进入监控，多出 32 pt 底部空白

[MusicPlayerContent](../../Sources/Valora/MusicPlayerContent.swift) 的右侧按钮展开音量后，左侧监控入口仍可用。翻页期间播放器的音量展开状态保留。[PresentationMetrics](../../Sources/ReferenceCore/PresentationMetrics.swift) 为外框增加 32 pt，而 [NotchView](../../Sources/Valora/NotchView.swift) 给监控内容的高度只包含基础高度和歌词。以 175 pt 基础高度为例，无歌词时外框为 207 pt，监控仍只布局在 175 pt；有歌词时分别为 247 和 215 pt。结果是重置卡下方额外留下 32 pt。

最小调整是让监控使用对应播放器的完整展开高度，再用已有布局分配各行间距。可用注入状态覆盖音量和歌词的四种组合。

## 检查记录

开启 `VALORA_LYRICS_EXPERIMENT=1`，两组 Swift 测试共通过 364 个不同用例（应用 212 项、核心逻辑 152 项）。打包入口与构建号分配器的隔离检查均通过，`git diff --check HEAD` 通过。上述两处问题从生产路径确认，现有测试未覆盖对应组合。未操作真实播放、设备或锁屏。

独立本地探针使用当前空闲位置策略与编译后的 ReferenceCore 几何计算，核实桌面隐藏、菜单栏关闭时仍返回有读取需求，并核实音量已展开时的两组高度为 207/175 pt 和 247/215 pt。
