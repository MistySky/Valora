# Valora 3.0 第六轮 · CPU 与空闲功耗

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

对照[第五轮工作树](valora-3.0-rendering-20261214.md)，保留此前所有未提交与未跟踪改动。开始时记录 262 个 Swift 文件、8 个 Objective-C 源文件和 1 个头文件的 SHA-256。本轮涉及 14 个源码文件、9 个测试文件，另新增本报告。

## 定时器回调与音频读取

在两份隔离副本中，分别用相同的 5 组输入启动独立会话，每组在启动后观察 1.125 秒。使用真实的 Foundation Timer 和主运行循环，注入媒体源、音频快照及成功注册的模拟监听。期间不发送额外设备通知。进度发布统计排除场景初始化时的首次赋值。表内均为这段时间里的调用次数，箭头左边是第五轮，右边是第六轮。

| 场景 | 媒体定时器回调 | 进度发布 | 周期性音频快照读取 |
|---|---:|---:|---:|
| 已连接，尚无曲目报告 | 4 → 0 | 0 → 0 | 2 → 0 |
| 稳定暂停，播放器收起 | 4 → 0 | 0 → 0 | 2 → 0 |
| 正在播放，播放器收起 | 4 → 4 | 1 → 1 | 2 → 0 |
| 正在播放，锁屏卡可见 | 4 → 4 | 4 → 4 | 2 → 2 |
| 来源撤去曲目 | 4 → 0 | 0 → 0 | 2 → 0 |

每次建立音频监听先读一次，安装完成再回读一次，避免注册期间切换设备导致读数过期。初始读取因此从 1 次变为 2 次，单列于表外。监听完整且控件收起时，仍有 30 秒一次的校正定时器，允许 1 秒系统调度容差。上表的短采样不包含这次校正。展开播放器、显示锁屏卡、无设备或监听不完整时保留 0.5 秒轮询。进入可见状态时另触发一次刷新。

媒体定时器的停用范围限定在显示器清醒、媒体流已连接、没有未确认操作且无歌或已稳定暂停的状态。仍保留媒体流监听、断流后的重连调度、seek 超时检查、播放状态尚未同步时的处理，以及休眠期间原有的漏唤醒检查。播放中保留原有时钟，收起每秒发布一次进度锚点，可见进度条每秒四次，展开和唤醒仍立即更新。

## 改动及体验边界

原位置按第五轮记录。

| 位置 | 改动 |
|---|---|
| [Controllers.swift](../../Sources/Valora/Controllers.swift) 107–215、238–290、325–370 | 媒体流与进度定时器分开管理。空闲时注销计时器，播放、断流、拖动进度及显示器休眠时按需恢复。定时器内发生唤醒或 seek 超时后再次校验代次，防止旧回调推进新周期。同步更新 [ResourceBaselineAudit.swift](../../Sources/Valora/ResourceBaselineAudit.swift) 的静默源说明。 |
| [AudioOutputController.swift](../../Sources/Valora/AudioOutputController.swift) 98–160、172–212，新 [AudioOutputEvents.swift](../../Sources/Valora/AudioOutputEvents.swift) | 监听默认输出、设备拓扑、服务重启、路由、静音和实际音量声道。合并同一轮通知，设备变更重新绑定，部分注册失败时撤销已装监听并使用原轮询。拖动期间过滤自身音量回声，保留设备 UID 校验、写后回读和最后可听音量。测试注入读取器时，缺省监听与写入不触及真实设备。 |
| [NativeBridge.m](../../Sources/NativeBridge/NativeBridge.m) 65–85、156–198 | 复用原快照已经识别的设备 ID 和声道。蓝牙扫描仅在需要匹配地址时查询输出 UID，匹配成功才读型号和名称，过滤后再读充电盒和 PnP 字段。保留原先的连接轮询周期、输出名独立读取和低电量逻辑。 |
| [DesktopServices.swift](../../Sources/Valora/DesktopServices.swift) 47–59、[Models.swift](../../Sources/Valora/Models.swift)、[PlaybackViewUpdates.swift](../../Sources/Valora/PlaybackViewUpdates.swift) | 复用显示器电源监测，向歌词时钟单独传递休眠状态。先恢复媒体锚点，再通知歌词和波形。不清空歌词，不改变取词需求。 |
| [NativeLyricsRow.swift](../../Sources/Valora/NativeLyricsRow.swift) 355–425、488–537、1000–1090、[LyricsRowExperiment.swift](../../Sources/Valora/LyricsRowExperiment.swift) 61–80、520–621、856–918 | 全部显示器休眠时撤销共享逐帧时钟注册和单次换行唤醒。唤醒后按当前时间重新定位。末句最后一个词完成 100% 绘制且没有后继行时才停表，回拖、补入后继行会重新计算。保留逐词间隙、前奏和有后继行时的原有交接。 |
| [CompactLyricsView.swift](../../Sources/Valora/CompactLyricsView.swift) 18–40、92–100、[LockMusicView.swift](../../Sources/Valora/LockMusicView.swift) 的歌词回退路径 | SwiftUI 时间线在无行、不可见、暂停或休眠时停表。锁屏与桌面有各自的可见性。前奏中即使当前行为空，只要存在未来歌词就继续工作。 |
| [ScreenStateMonitor.swift](../../Sources/Valora/ScreenStateMonitor.swift) 49–72、100–162、[WindowCoordinator.swift](../../Sources/Valora/WindowCoordinator.swift) 240–253、333–345、953–962 | 单屏监测不再构造完整显示器描述，多屏仍按每次输入重新选屏。按需读取窗口字段，一次遍历检查全屏和任务控制。初始化共用首次检测结果，去掉两个偏好初始值触发的重复检测。拖动中跳过已知会被忽略的鼠标位置查询，仍保持 120 Hz 检查和拖动结束后的下一次采样。屏幕扫描仍为 0.75 秒一次。 |

## 验证

- 独立 3.0 工作树 **685 项定向测试通过，0 失败**，Valora 520 项，ReferenceCore 165 项。按名称核对第五轮 662 项全部保留，本轮新增 22 项，另纳入一项已有的停止后偏好变更测试。使用 `VALORA_LYRICS_EXPERIMENT=0` 复跑其中 71 项，全部通过。
- 新增[媒体时钟 5 项](../../Tests/ValoraTests/IdleMediaClockTests.swift)、[音频通知 7 项](../../Tests/ValoraTests/IdleAudioOutputTests.swift)、[歌词停表与恢复 5 项](../../Tests/ValoraTests/IdleLyricsClockTests.swift)、[屏幕监测 5 项](../../Tests/ValoraTests/IdleScreenScanTests.swift)。旧的媒体调度测试调整为推送播放报告后断言单定时器，增加静默启动、稳定暂停和暂停 seek 超时后零定时器的断言。
- 两个原生桥接测试用宏替换硬件调用。[音频快照 12 个场景](../../Tests/NativeBridgeTests/AudioSnapshotReadTests.m)与[设备型号查找 8 个场景](../../Tests/NativeBridgeTests/ConnectedAudioModelLookupTests.m)通过。对照原实现，`ARConnectedAudioDevices` 在没有连接设备时查询当前输出从 4 次降到 0 次，非当前输出的设备从 4 次降到 2 次，命中当前输出仍为 4 次。单独的 Clang 编译各有 9 条与第五轮相同的空值标注警告。
- 复跑第五轮固定歌词片段，31 个采样点的高亮宽度、横移和行尾时间完全一致，记录 SHA-256 为 `70d5ae31340d1f3d1d077c9f77629ca817558104d61dab51d3b338e16e332dda`。20 个 SwiftUI 状态中各观察点求值次数、两个宿主的拟合尺寸逐项相同。57 组刘海轮廓及 2,394 个命中结果相同，记录摘要为 `896e7fd9ecb5d2302e0f5100515f2f66c4427ca6434b41957dd1c80adb5b4c60`。
- 原生歌词配置下 Swift 6、macOS 27 的 Debug 和内部 Release 构建通过。Release 为 arm64，确认包含原生歌词行、歌词电源状态与音频监听实现，仅 Debug 定义 `VALORA_DEVELOPMENT`。21 个开发参数和 6 个异常变体均在普通启动前以状态 2 拒绝。内部二进制 SHA-256 为 `3e85e06ea96c05c96128a2053804a5767cf4556963a41feb9351c7847cc37d14`。
- `git diff --check HEAD` 及本轮变更逐文件哈希核对通过。生产目录和 Package.swift 计入未跟踪文件后，相对 `edbb164`、`f7c9dcb`、`6c98d2b` 分别有 44、57、84 个差异文件，含此前各轮。原工作树前四批基线文件哈希未变。

在 3.0 工作树复跑新增用例。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'IdleMediaClockTests/|IdleAudioOutputTests/|IdleLyricsClockTests/|IdleScreenScanTests/'
```

## 仍需实机确认

本轮测得定时器回调、快照读取和离屏渲染结果。未测整机功耗、进程 CPU 百分比、真实掉帧、切歌同步、锁屏和多显示器体验。第三方音频驱动的通知可靠性仍需实机验证。若监听已注册但驱动静默漏报，控件收起时可能延至下一次校正或主动刷新才发现变化。

集成测试日志仍有 CoreData 连接 `contactsd.persistence` 失败的提示，日志未见联系人数据返回。未启动普通应用，未操作真实媒体、音量、设备、账户或权限，未改版本与构建号，未签名打包、安装、重启、替换、提交或推送。
