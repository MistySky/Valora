# Valora 3.0 首轮架构改造

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

音量调节开始只更新读数和滑块。注入同一组拖动、设备回读和静音操作，`AppModel.objectWillChange` 通知从 **3 次降到 0 次**。展开音量区仍产生 1 次布局通知。这个计数只衡量共享状态通知，实际帧率、CPU 和内存没有测量。

## 基线与范围

- 3.0 独立工作树从 v2.0.2 的 `f7c9dcb` 建立。在此分支按当次授权把前四批 59 个文件本地提交为 `edbb164d23009e1f2c58b2161273304f02200315`，逐个 SHA-256 核对原目录。原 `codex/valora-stability` 工作区和其中的 `REQUIREMENTS.md` 改动保持原样。
- 3.0 的代码和文档保持未提交。旧版 [开发约定](../history/AGENTS-2026-12-14-pre-3.0.md) 与 [迁移要求](../history/REQUIREMENTS-2026-12-14-pre-3.0.md) 按分支基线原文归档。新 [开发目标](../../REQUIREMENTS.md) 放开内部架构、实现方式和工作顺序。V0001 任务和接续计划标为历史。
- 以 `Sources` 与 `Package.swift` 统计，包含未跟踪的 `PlaybackSession.swift`。相对 `edbb164` 有 12 个相关文件，相对 `f7c9dcb` 有 32 个，相对 main 的 `6c98d2b` 有 76 个。后两组含历史差异。未改变包配置、版本号、构建号、图标、许可和本地运行实例。

## 职责与行为

| 原位置，以 edbb164 为准 | 当前处理 |
|---|---|
| `Sources/Valora/Controllers.swift` 56–99、152–258、290–380、430–465 | [PlaybackSession](../../Sources/ReferenceCore/PlaybackSession.swift) 管理最近一次无封面媒体报告、两个时钟和拖动请求。控制器负责采样、适配器、媒体元数据和界面交付。会话只接收调用方给出的时间，能在无系统播放器的环境里复现边界 |
| `PlaybackProgress.swift` 9–43 | `PlaybackSample` 一次交付播放时间、歌词时间及各自校正区间。`PlaybackProgress` 保留单次发布和相同值去重。继续使用原先的 `SystemMediaTimeline` 校正规则 |
| `Models.swift` 235–237、`AudioOutputController.swift` 34–52、137–165 | [AudioOutputStore](../../Sources/Valora/AudioOutputController.swift) 用 Observation 分离完整音量状态和输出设备信息。设备名称仍与连接服务共享。静音和音量一起写入，重复回读不通知。设备标识、型号和可调节能力变化仍能被对应读者看到 |
| `MusicPlayerContent.swift` 45–65、`OutputVolumeView.swift` 3–37 | 按钮读取设备信息，滑块观察完整音量快照。保留手势开始时的设备标识、无障碍操作、桌面与锁屏分别控制的展开状态以及原有过渡 |
| `SettingsView.swift` 8–25、`LockInformationView.swift` 13–21、`LockMusicCoordinator.swift` 216 | 去掉两处没有读取的 `AppModel` 订阅。设置页保留偏好、导航、草稿、权限对象和显示器通知，构造时显式传入权限对象。锁屏耳机行继续观察原协调器。同步更新生产入口、开发验证入口和相关测试构造 |

旧实现可在只读归档 `Sources/AlcoveRevival/Controllers.swift` 31–39、62–87、171–179、`Sources/ReferenceCore/SystemMediaSnapshot.swift` 54–68 和 `Sources/AlcoveRevival/AudioOutputController.swift` 26–45、82–105 查到。双时钟和逐字校正沿用 Valora 后续实现。当前锁屏设备行只读协调器，已没有归档 `LockInformationView.swift` 6–10 对旧电池设置的依赖。

## 回归证据

- 改动前用 43 项对照测试固定原有表现，包含旧进度回报和同曲重新出现两项新增用例。改动后播放相关定向测试 66 项通过。扩展模拟适配器后，复现停止时旧快照可把 75 秒写回 30 秒。先使会话和回调失效，再关闭适配器，最后验证失败通知、快照和错误同步返回时都不改进度与错误状态。生产适配器本身另有代次保护，未声称真实播放器曾发生同样问题。
- 拖动仍即时反馈，1.5 秒默认确认期限用系统运行时间，位置容差仍为 1.5 秒。原始进度不满足确认条件时继续更新可用元数据。失败或超时恢复到最近一次来源报告，迟到的旧指令不能覆盖新会话。沿用可见进度 4 Hz、收起 1 Hz 的采样安排，动画、插值与逐字渲染没有降频。
- [音量测试](../../Tests/ValoraTests/AudioOutputTransactionTests.swift) 使用注入的设备、写入器和队列。复用同一台 SwiftUI `ImageRenderer`，等待视图失效通知后检查 260 × 24 离屏音量条。由静音到 75% 再回读 25%，填充像素按预期移动，尺寸不变。另覆盖同名换机、型号补报、设备能力、去重和失败回退。
- 最终在 3.0 工作树中定向运行 **548 项，0 失败**，含 ReferenceCore 165 项及 Valora 383 项。之前的 43、66 和 536 项均按用例名核对为最终集合的子集。覆盖歌词轮廓路径、暂停和 seek、显示器休眠恢复、封面、切页中断、点击命中、悬停设置、带歌词与音量的监控页离屏布局和锁屏状态。相对本地基线未改动动画曲线、时长、位移、透明度或手势代码。
- Debug、内部 Release 均无编译警告。清单核实 Swift 6、macOS 27 和 `VALORA_LYRICS_EXPERIMENT=1`，仅 Debug 定义 `VALORA_DEVELOPMENT`。Release 为 arm64，含原生歌词宿主和视图，未发现抽查的验证实现符号。21 个开发参数和 6 个异常变体均在进入 AppKit 前以 2 退出。
- 内部 Release 二进制 SHA-256 为 `a89cd6673acb69000f5594ef5e998f76eeb805516b0093d30756fcd711aa5a3f`。无正式候选或候选哈希，未签名打包、安装、替换、推送或发布。

在 3.0 工作树复跑最相关的无窗口用例可使用以下命令。该子集不包含全部 548 项。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'PlaybackSessionTests/|SeekProgressTests/|AudioOutputTransactionTests/|DesktopPlayingCadenceTests/|IndependentLyricsContourTests/|HoverMonitorLayoutTests/testMonitorUsesThePlayersFullHeightWithVolumeAndLyrics'
```

## 未验项

自动审批因真实窗口风险拒绝了一条含 `IndependentPersistedPermissionTests` 的回归命令，后续完全排除该类。该文件只验证编译。测试日志仍出现 CoreData 连接 `contactsd` 失败的诊断，未见联系人数据返回，具体触发源未定位。

未启动普通应用，未控制真实媒体、音量、蓝牙、账号或系统权限。未实测物理多屏、真实锁屏、长时资源或人声同步。与 build26 的真实切歌、逐句歌词、悬停、点击穿透、展开收起、拖动暂停、隐藏返回和锁屏恢复仍需独立体验验收。历史版本中已确认的显示器选择、歌词预留空间、锁屏位置与监控页等差异保留。
