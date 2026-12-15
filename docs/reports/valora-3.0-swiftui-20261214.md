# Valora 3.0 第四轮 · SwiftUI 状态依赖解耦

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

以[第三轮工作树](valora-3.0-layout-20261214.md)为对照，包含此前的未提交与未跟踪文件。开始前记录 253 个 Swift 文件的 SHA-256。本轮改动 14 个生产文件和 5 个测试文件，另新增本报告。

## 同一组输入的离屏对照

在改前和改后的临时副本中，用一个 624 × 320 pt 的刘海宿主和一个独立的桌面歌词宿主分别记录 SwiftUI `body` 求值与歌词宿主对象初始化。两个宿主均未接入窗口。每次输入后执行布局并读取拟合尺寸。单独挂载歌词行可以在无真实歌词、未启动播放服务时追踪它的更新，不涉及逐字绘制的每帧成本。

| 观察点 | 第三轮 | 第四轮 |
|---|---:|---:|
| 歌词宿主对象初始化 | 16 | 1 |
| 刘海根视图 | 16 | 9 |
| 桌面歌词外层 | 16 | 2 |
| 原生歌词 SwiftUI 容器 | 18 | 7 |
| 收起播放按钮 | 8 | 3 |
| 展开播放器 | 11 | 6 |
| 跑马灯 | 10 | 2 |
| 展开波形 | 10 | 2 |
| 进度条 | 12 | 5 |

20 个取样点依次为初始挂载、前台切换、内部错误、输出名、悬停、歌词宽度、媒体修订标识、展开、清除错误、再次切换前台、输出 UID、音量值、进度锚点、剩余时间开关、暂停、换曲、速率、展开音量、收起音量、收起播放器。表中仅列两版都有的观察点，新拆出的输出按钮另有 5 次求值。数据不代表 CPU、内存或帧率降幅。

- 两个宿主在 20 个取样点的拟合尺寸全部一致。播放器高度为 175 pt，音量展开后为 207 pt。另核对了音量子视图在展开时实际求值。
- 前台应用、内部错误和输出名称变化不再使表内视图求值。输出 UID 变化只唤醒输出按钮，剩余时间切换只唤醒进度条。进度锚点仍同时更新进度条与歌词行。
- 同一首歌调整歌词行宽度时，文本宿主及其代次保持不变。切歌继续更新跑马灯与歌词身份。原生文字准备器按首次挂载创建，测试注入的宿主仍可在挂载前收到回调。

## 改动及边界

原位置按第三轮工作树记录。

| 原位置 | 调整 |
|---|---|
| [Models.swift](../../Sources/Valora/Models.swift) 70–94、193–344，[LyricsController.swift](../../Sources/Valora/LyricsController.swift) 39–52 | [PlaybackViewUpdates](../../Sources/Valora/PlaybackViewUpdates.swift) 按视图合并现有发布器，同步转发原事务，保留原始状态和控制器订阅。前台与媒体来源只按实际隐藏状态变化通知。歌词可用性影响轮廓，具体内容和播放速度单独更新歌词 |
| [NotchView.swift](../../Sources/Valora/NotchView.swift) 39–52、270–273 | 刘海观察外形、紧凑内容、交互与锁屏所需的变化。音量行保持双向绑定。切歌预览的显隐继续在原动画事务内通知，内部取消代次不会触发重绘 |
| [MusicPlayerContent.swift](../../Sources/Valora/MusicPlayerContent.swift) 6–70、[CompactPlaybackControl.swift](../../Sources/Valora/CompactPlaybackControl.swift) 9–70、[MediaProgressView.swift](../../Sources/Valora/MediaProgressView.swift) 6–44 | 跑马灯、波形按值接收展示输入。音频输出按钮单独观察路由，保留刷新后切换音量的顺序和动画。进度条保留原始拖动与点击手势、独立进度锚点及曲目标识，宽度由播放器显式传入。单色进度跳过不使用的调色板筛选 |
| [LyricsRowExperiment.swift](../../Sources/Valora/LyricsRowExperiment.swift) 55–72、92–97、420–459，[CompactLyricsView.swift](../../Sources/Valora/CompactLyricsView.swift) 10–37 | 自动宿主通过 SwiftUI 的 StateObject 延迟创建。宽度回报和内部去重键不单独广播。保留真正驱动换行的显示行、展示身份、前后行过渡及锁屏计时策略。原生与备用歌词行均保留进度订阅 |
| [LockMusicView.swift](../../Sources/Valora/LockMusicView.swift) 9–92、[LockInformationView.swift](../../Sources/Valora/LockInformationView.swift) 13–16、[LockMusicCoordinator.swift](../../Sources/Valora/LockMusicCoordinator.swift) 92–99 | 电量窗口、播放器显隐和音量、锁屏歌词开关与玻璃强度分别订阅。歌词中继层只传参数。电量变动不会使播放器重新求值 |
| [CalendarMonitorSharedView.swift](../../Sources/Valora/CalendarMonitorSharedView.swift) 9–75、[MenuBarModuleController.swift](../../Sources/Valora/MenuBarModuleController.swift) 22–26、74–75、130–164 | 只有可见的监控摘要读取完整采样。五段格式化文案相同则复用摘要，日历与滚动容器不订阅采样。重复应用相同显隐设置不广播，状态项修复和采样生命周期保留 |

新增展示字段时，需同步检查相应视图的输入列表，尤其留意间接读取的计算属性。视图仍从原始模型读取值。分组通知未增加异步调度、限频或额外等待。

## 验证

- 独立 3.0 工作树原生歌词配置 **643 项定向测试通过，0 失败**，其中 Valora 478 项，ReferenceCore 165 项。按名称核对，第三轮全部 613 项保留，新增 19 项，纳入已有测试 11 项。前置 147 项重点测试包含在 643 项内。另用 `VALORA_LYRICS_EXPERIMENT=0` 验证备用路径，33 项通过，单独计数。
- [视图依赖测试](../../Tests/ValoraTests/PlaybackViewDependencyTests.swift)核对同步通知、共享订阅全部取消后重新挂载、模型与偏好释放、封面替换、歌词可用性边界和离屏几何。离屏 SwiftUI 子视图收到的动画与原悬停弹簧一致。[歌词宿主测试](../../Tests/ValoraTests/LyricsHostDependencyTests.swift)检查惰性创建与所有权。[路由测试](../../Tests/ValoraTests/PlayerRouteDependencyTests.swift)覆盖迟到的设备型号。[监控测试](../../Tests/ValoraTests/MonitorSummaryDependencyTests.swift)检查显示精度与可访问文本。锁屏分离测试最初注入空屏幕列表，触发了无屏保护，改用有效模拟屏幕后核对了电量 70% 到 30% 及音量通知。
- 复跑第三轮 3 种屏幕 × 19 个状态，57 组轮廓与 2,394 个命中结果一致。记录摘要 `896e7fd9ecb5d2302e0f5100515f2f66c4427ca6434b41957dd1c80adb5b4c60`。保留悬停、翻转、逐句切换、锁屏交接和音量展开的动画参数。未调整时钟、帧率或鼠标检测间隔。
- Swift 6、macOS 27、`VALORA_LYRICS_EXPERIMENT=1` 的 Debug 与内部 Release 均通过，无编译警告。仅 Debug 定义 `VALORA_DEVELOPMENT`。arm64 Release 确认包含原生歌词实现与新的更新分组，未发现抽查的开发入口和自动宿主计数回调。21 个开发参数与 6 个异常变体均在正常启动前以状态 2 退出。内部二进制 SHA-256 为 `c740559cf038b6943ccd5f7a02e003bbf9dbd6acf118825eda076a3f0882a6a8`。
- `git diff --check HEAD` 通过。计入未跟踪文件后，生产目录与 Package.swift 相对 `edbb164` 有 35 个差异文件，相对 `f7c9dcb` 有 49 个，相对 `6c98d2b` 有 82 个，含此前各轮。原工作树的前四批基线文件哈希未变。

可在 3.0 工作树复跑新增用例。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'PlaybackViewDependencyTests/|PlayerRouteDependencyTests/|LyricsHostDependencyTests/|MonitorSummaryDependencyTests/|LockMusicCoordinatorTests/testBatteryAndPlayerWindows'
```

## 未验项

测试日志仍有 CoreData 连接 `contactsd.persistence` 失败的提示，来源未定位，日志未见联系人数据返回。未启动普通应用或操作真实媒体、音量、设备、账号、登录项和权限。未验证实机帧间隔、物理多屏、真实锁屏、歌词人声同步或长时 CPU 与内存。未改版本及构建号，未签名打包、安装、重启、替换、提交或推送。
