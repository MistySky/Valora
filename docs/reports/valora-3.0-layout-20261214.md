# Valora 3.0 第三轮 · 刘海布局与按需更新

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

本轮以[第二轮完成后的工作树](valora-3.0-runtime-20261214.md)为对照，包含当时的未提交和未跟踪文件。对照前记录了 248 个 Swift 文件的 SHA-256。本轮改动 11 个生产文件和 7 个测试文件。分支最后一次提交仍为本地基线 `edbb164`。

## 改前与改后

以下数据来自两份临时副本的相同输入。只在副本中统计函数调用，计数代码未进入工作树。每次视图测量都用未接入窗口的 `NSHostingView`，画布为 624 × 320 pt。两次测量各求值一次 `NotchView.body`。

| 相同输入 | 改前 | 改后 | 对照结果 |
|---|---:|---:|---|
| 收起播放器，歌词开启、正在播放 | 15 次尺寸计算 | 1 次 | 宿主拟合尺寸均为 258 × 64 pt |
| 开始展开，暂无歌词内容 | 13 次尺寸计算 | 1 次 | 宿主拟合尺寸均为 345 × 175 pt |
| 红图、重复红图、蓝图、同曲缺图、同一蓝图、换曲缺图 | 3 次图片准备 | 2 次 | 同一蓝图恢复时沿用现有对象，无全局通知。进度仍更新，下一首缺图时清空 |
| 更换媒体应用标识、切换前台应用、写回相同空闲状态 | 3 次歌词更新检查 | 0 次 | 有效可见性未变。切歌仍按完整媒体快照同步处理 |
| 2021 年 8 月 1 日选到 2 日，月份网格 6 周 | 新建 42 个日期格 | 新建 0 个 | 变更选中标记与日期详情。首次构建仍为 42 格 |

次数反映上述调用路径的工作量。不能用它们推算 CPU、内存或帧率变化。

## 轮廓与交互

改前与改后分别使用物理刘海、模拟刘海、胶囊三种注入几何。每种检查 19 个状态，涵盖加载、短句、长句、空行、悬停、展开开始、圆角显现、展开完成、音量、监控、被动屏、收起中、收起完成、锁屏收翼、中性轮廓、锁定、解锁、交还中与恢复。每种状态检查 7 个横向位置 × 6 个纵向位置。

- **57 组轮廓和 2,394 个命中结果逐项一致。** 比对字段包括宽高、样式、上下圆角、顶部偏移、悬停缩放、轮廓路径描述的 SHA-256 与命中布尔值。每份输出中 57 行记录的合并摘要均为 `896e7fd9ecb5d2302e0f5100515f2f66c4427ca6434b41957dd1c80adb5b4c60`。
- 单独比较每种几何内的加载、短句、长句、空行、完成收起和解锁恢复，外轮廓保持一致。新增[布局测试](../../Tests/ValoraTests/NotchSurfaceLayoutTests.swift)还将点击判定与原始形状路径直接对照。
- 沿用原动画事务、翻转依据、时长、透明度、缩放与位移。悬停退出检测仍按 1/120 秒调度。没有跨帧几何缓存，实际点击时重新读取宽度。测试没有测量屏幕呈现帧间隔。

## 实现与原位置

| 第二轮工作树中的位置 | 本轮调整 |
|---|---|
| [NotchView.swift](../../Sources/Valora/NotchView.swift) 72–104、111–259，[Models.swift](../../Sources/Valora/Models.swift) 376–410 | 一次求值产生一组尺寸与轮廓。填充、裁剪、内容形状和歌词宽度复用这组值。锁屏与被动屏仍沿用各自几何规则 |
| [WindowCoordinator.swift](../../Sources/Valora/WindowCoordinator.swift) 453–511、601、725、775 | 活动屏命中测试按本次尺寸得出轮廓，跟踪区域与感应面板共享同一次求得的跟踪尺寸。未改变事件顺序和点击穿透判断 |
| [SystemMediaSnapshot.swift](../../Sources/ReferenceCore/SystemMediaSnapshot.swift) 16–61、[Controllers.swift](../../Sources/Valora/Controllers.swift) 290–293、Models 201–220 | 将读取队列已经算好的摘要与成功显示的封面一起保存。手工替换、清空和解码失败会移除旧摘要。真实换曲即使封面相同也按原路径处理。进度和命令仍不持有图片原始数据 |
| [LyricsController.swift](../../Sources/Valora/LyricsController.swift) 35–62 | 在排入主队列前比较桌面与锁屏歌词开关、有效隐藏状态、空闲可见性及元数据。保留单字段更新和同步整包入口，未改请求超时、取消与恢复机制 |
| [SettingsDisplayCatalog.swift](../../Sources/Valora/SettingsDisplayCatalog.swift) 51–55 | 一次选屏中每块屏幕只构造一次描述。重连和主屏切换时重新读取。注入测试覆盖同名、重复 ID、离线回退和原顺序 |
| [SystemMonitor.swift](../../Sources/Valora/SystemMonitor.swift) 73、285–301、[MenuBarModuleController.swift](../../Sources/Valora/MenuBarModuleController.swift) 409–419、473–490、CalmonMenuBarStyle 136–140 | 状态栏订阅按原规则取整后的 CPU 与内存读数。时间戳、磁盘或小数变化且显示值相同时，不再唤醒状态栏观察者。3 秒采样和面板完整精度保留 |
| [CalmonCalendarModel.swift](../../Sources/Valora/CalmonCalendarModel.swift) 197–248 | 同月选日复用当前网格。月份、今天、日历、时区、节假日开关或数据版本变化时重建。保留节假日刷新，刷新中撤权也清除标记。[测试](../../Tests/ValoraTests/CalendarSelectionDemandTests.swift)对照强制重建后的所有日期格字段和详情 |

## 构建与验证

- 独立工作树 **613 项定向测试通过，0 失败**。Valora 448 项，ReferenceCore 165 项。按名称比对，上一轮 589 项全部保留，新增 21 项测试并扩入 3 项已有监控测试。此前 71 项重点测试包含在本轮回归中，不重复累计。
- Debug 和内部 Release 均为 Swift 6、macOS 27、`VALORA_LYRICS_EXPERIMENT=1`，无编译警告。Release 为 arm64，检查到原生歌词实现，未发现抽查的开发启动和验证符号。21 个开发参数与 6 个异常变体均在正常启动前以状态 2 退出。
- 内部 Release 二进制 SHA-256 为 `082a283f8dd5fa31442f8987111c4df8a1691c3a290e015f45e322b9097ab255`。未打包正式候选、改构建号、安装、替换运行实例、提交或推送。
- `git diff --check HEAD` 通过。计入未跟踪文件后，生产目录及 Package.swift 相对 `edbb164` 有 28 个差异文件，相对 `f7c9dcb` 有 42 个，相对 `6c98d2b` 有 81 个。以上包含此前各轮改动。原工作树前四批基线文件哈希保持一致。

可在 3.0 工作树复跑以下重点用例。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'SystemMonitorTests/test(MemoryAndDiskFormatting|CPUCalculationAndInvalidSamples|MemorySnapshotFormulaAndRejections)|ValoraTests\.(NotchSurfaceLayoutTests|MenuBarReadingDemandTests|LyricsDemandTests|DisplaySelectionDemandTests|CalendarSelectionDemandTests|SeekProgressTests|LockLyricsTrackChangeTests|NotchHitTestPrefilterTests|ArtworkGapTransitionTests)/|ReferenceCoreTests\.SystemMediaSnapshotTests/|NotchFixedContourTests/test(CompactSlot|InlineSlot|MonitorAndPlayer|ExplicitSettings)'
```

## 验证边界

使用模拟媒体、离屏视图、注入显示器和节假日数据。未运行普通 App，未控制真实播放、音量、设备、权限或账号。测试日志和上一轮一样出现 CoreData 连接 `contactsd.persistence` 失败，来源尚未定位，日志未见联系人数据返回。未进行压力测试、驻留内存测试或批量开窗测试。真实多屏、锁屏交接、人声同步、CPU、内存及与 build26 的实机动画流畅度仍未验证。
