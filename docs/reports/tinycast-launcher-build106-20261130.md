# 启动台 · Tinycast 本地集成 · build 106

在 `codex/native-app-launcher` 分支上接续 build 105。采用用户本地 `/Users/wangqing/code/tmp/tinycast-main` 的应用启动组件，核对了该目录的截图、许可证和引用的 Swift 源文件，内容与 Tinycast 提交 `ea30b309809b1337a7716c4239a28a119d831fc5` 的本地副本一致。另查阅了本地 `LaunchX-main` 的主面板截图。本轮离线完成。

## 源码与体验

- [引入的源码](../../Sources/Valora/Tinycast)均标注上游位置与修改。界面取自 Tinycast 的 CompactBar、RootPaletteView、LauncherList.AppRow、BarButton 和 KeyCapChip，接到 Valora 已有的键盘面板与可复用结果列表。空态为 750 × 56 pt 胶囊，有结果时从同一顶部向下展开；结果采用上游选中样式与名称旁的别名标签。
- 检索取自 LauncherMatch 的字符对齐和评分、LauncherOrder 的应用名称和别名排序、SearchRelevance 的归一化及 ScriptRomanization 转写。Valora 在后台建立本地应用目录，将本地化名称、中文多音词全拼及首字母提供给匹配器。精确别名优先。
- 设置依次为「启用启动台」「唤起快捷键」「应用别名」。应用选择器改自上游 AppPickerPopover。选中应用后可填写、修改或移除别名，沿用 build 105 的存储。已卸载应用的旧别名也可移除。
- 生产入口按总开关门控快捷键和菜单。停用会关闭窗口、注销热键、取消待执行和进行中的目录读取并释放索引。设置与面板共享目录，空别名页首次展示无需扫描。启动台没有周期扫描、运行状态轮询或额外后台进程。
- 随包带有上游作者声明与完整 [AGPL-3.0-or-later 许可证](../../Resources/Licenses/Tinycast-AGPL-3.0.txt)。原有刘海、音乐、歌词和锁屏代码未改动。

## 验证和本机切换

Swift 6.4.2，Release 与测试均使用 `VALORA_LYRICS_EXPERIMENT=1`。33 项定向测试通过，包括模糊排序、中文检索、别名迁移和清除、停用期间取消读取、组合输入命令、快捷键冲突与恢复、布局及启动隔离。离屏核对了深浅色的紧凑态和展开态；两行结果展开为 750 × 206 pt。修正底部操作组早期宽度不足的问题，两种外观下实测为 206 × 36 pt，距右边缘 8 pt。原生设置控件与选择器用临时应用和偏好验证。离屏检查不覆盖窗口服务器对真实桌面的折射，未做长期资源采样。

临时包 `/private/tmp/valora-tinycast.cMQosr/Valora.app` 为 2.0.1（106），arm64，最低 macOS 27。应用与媒体框架通过严格签名验证，签名为 `Valora Self-Signed`。Info.plist 与构建清单匹配，主程序 SHA-256 为 `3f35f3d250e0a718edf15cb851706b55cc8f5542e920358116b3c7966f8ce7dc`。核对了五个 Release 开发参数的退出码及随包许可证与本地上游文件的一致性。

build 105 正常退出并确认零进程后，启动 build 106 并指定「启动台」设置页，复核唯一进程 PID 87945 及临时包路径。Brew 安装前后哈希相同。本轮为本机体验，未提交、推送或发布。
