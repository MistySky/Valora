# 刘海剩余额度与后台任务检查

基线为 `codex/2.0.0-idle-notch` 上的 2.0.0 build 102（`5b85b06`）。通过工作区 Release 验证后，应用户要求打包并切换至本地体验版 build 103。

## 额度与对齐

[展开监控](../../Sources/Valora/IdleNotchMonitorView.swift)的文字、绿色填充和 VoiceOver 共用 [CodexQuotaWindow](../../Sources/Valora/CodexUsageModels.swift) 推导的剩余值。5 小时与每周均以绿色表示剩余，灰底表示已用。未知百分比保留「—」与全灰底条，仍独立显示已知的重置时间。两行使用同一种颜色后移除了旧的双色图例。重置卡的张数与未来到期时间仍分别取自本次读数。

播放器截图为 776 × 288 px。两侧按钮以暂停键为中线，监控和耳机的可见图形中心分别在 x = 92.5 和 618.5 px，距中线均为 263 px，垂直中心均在 y = 104 px。两种符号的可见宽度相差约 4 px。播放器继续使用共享的 46 × 44 pt 按钮布局。

## 资源与复用

- [额度传输](../../Sources/Valora/CodexAppServerClient.swift)将启动子进程、注册管道和建立超时任务与取消操作互斥。子进程退出时会先处理已收到的完整回包，没有完整回包则结束等待。假进程测试覆盖启动前取消、未换行的末条回包、提前关闭输入和提前退出。
- [额度读取器](../../Sources/Valora/CodexUsageProvider.swift)在已有成功读数的后台刷新超时时保留当前值，避免为不可见的错误标志再次发布相同读数。删除已失效的百分比文本和计数器。日期使用 Foundation 值类型格式，避免每次绘制为各行重新创建 DateFormatter。
- [日历模型](../../Sources/Valora/CalmonCalendarModel.swift)统一发起节假日范围读取。[菜单栏控制器](../../Sources/Valora/MenuBarModuleController.swift)在普通设置变化时仍能恢复日历图标，已有日历网格可以直接复用。系统唤醒由日历模型处理一次。
- [屏幕状态监听](../../Sources/Valora/ScreenStateMonitor.swift)按事件来源注册并移除通知。停止后会释放工作区唤醒监听，切换应用、Space 和显示器参数的事件也由各自正确的通知中心发送。

## 验证

89 项定向集成测试全部通过，包括模拟额度进程、节假日数据源、通知取消、日历图标恢复、VoiceOver 所用读数、原生监控绘制和播放器两侧按钮。离屏渲染验证了非对称剩余值、0%、100%、未知值、右侧重置日期和四种播放器高度。使用 `VALORA_LYRICS_EXPERIMENT=1` 的 Release 编译与 `git diff --check` 通过。

资源结论来自具体调用路径与回归断言。本轮未读取真实账号额度，也未进行长期 CPU、内存或压力测试。

## 本地体验版 build 103

使用 `VALORA_LYRICS_EXPERIMENT=1` 构建 Release。构建号分配器生成 103，应用与内置媒体框架均通过严格签名校验。已核对 Info.plist、构建清单、Mach-O UUID 和签名后主程序 SHA-256（`292c2e9b98c66aab14874b689b78501a49581f0b89dbfe883ddbf785a36d21cd`）。

原 build 102 正常退出并确认进程数为零后，从 `/private/tmp/valora-2.0.0-green-quota.QNqVZW/Valora.app` 启动体验版。切换后复核仅有一个 Valora 主进程，路径指向临时包。前后两次核对的 Brew 主程序 SHA-256 均为 `a6fff56a7700f489689e6cdde3aaf589c7ca280435563ca37037517d74916fe0`。
