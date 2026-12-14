# Valora 稳定性第一批 · 2026-12-14

工作分支 `codex/valora-stability` 从 `v2.0.2`（`f7c9dcb0707b4df8721e20c1bb8a731787803117`）创建。第一批覆盖评审复现的六个问题、复查发现的锁屏旧歌词残留及三处窗口主线程隔离警告。生产代码涉及 11 个文件，测试涉及 8 个文件，新增 24 个测试方法。改动保留在工作区，未提交或推送。原有 `REQUIREMENTS.md` 修改及其他工作文件保留。

## 修复及体验边界

下表原行号以 v2.0.2 为准。归档参照以只读目录 `/Users/wangqing/code/alcove-revival-archive/Sources/AlcoveRevival/` 为根。

| 路径 | 原位置与问题 | 本批处理与观察 |
|---|---|---|
| 拖动进度 | `Controllers.swift` 339–347、435 附近。归档同名文件 171–179 已按曲目发命令，Valora 另有乐观进度与歌词校正。切歌和确认时只清空待定位置，旧失败仍能写回。 | 仅在曲目变化或来源确认时结束该次拖动的有效期。修复前两个合成用例均失败，旧失败可令下一首的歌词位置回退约一秒。修复后完整进度快照不变，同曲真实失败和超时的回退逻辑仍在。 |
| 逐字歌词 | Valora 新增功能，归档没有对应服务。`LyricsService.swift` 59、151 附近和 `LyricsCache.swift` 122 附近未区分临时降级与确定无逐字数据。 | `ReferenceCore/QQMusicLyrics.swift` 复用同一个响应分类入口。暂时失败、数据损坏或缺少歌曲数字 ID 时保留可用逐行歌词，记录下次可重试时间。明确返回 `-1` 的逐行结果与成功的逐字结果直接复用。磁盘仅在超限后排序清理，原容量限制保留。 |
| 静音时拖动 | `AudioOutputController.swift` 108–156，归档同名文件 78–83、90–130。乐观更新界面后丢失硬件解除静音意图。 | 将写入和解除静音意图绑定同一输出 UID 及同一次操作。合并后只在最后一笔正音量写入成功且设备可控时解除静音。换设备、关闭音乐、主动静音与写入失败均有独立测试。写入和刷新延迟沿用原设置。 |
| 锁屏播放卡 | `LockMusicCoordinator.swift` 919–974，归档同名文件 357–408。挂载失败后仍按预期显示状态取词。另在 `LyricsController.swift` 71、120 附近复现隐藏时切歌后模型保留上一首时间轴。 | 用展示需求及至少一个实际可见的卡片窗口共同驱动锁屏取词和进度更新。进场、退场延时不变。无可见面时完整媒体快照只清理失效的歌词。同一首可复用，恢复后只请求当前曲目。修复前新增测试的两次旧时间轴断言均失败，未由此推定肉眼可见的闪烁。 |
| 日历 | `CalmonHolidayProvider.swift` 254–338。源自 Calmon `72235116` 的 `CalMon/Calendar/HolidayProvider.swift` 297–396，Alcove 归档无对应模块。翻回缓存月份后旧请求仍能覆盖休假标记。 | 只保留最新需要读取的范围。命中缓存即撤销过期需求，读取前后检查范围、取消、可见性及授权状态。覆盖返回缓存月、复用在途月、取消后重开同月，核对网格和详情。 |
| 启动隔离 | `LaunchPolicy.swift` 61 附近和 `AppRuntimeDefaults.swift` 的重复名单。归档 `main.swift` 1–5 直接启动 AppKit，开发参数检查由 Valora 新增。 | Debug 与 Release 拒绝未注册的保留前缀和两个辅助参数的错误赋值形式。已登记参数与 QA 偏好使用同一份名单。普通参数和 Debug 模式映射由纯函数测试覆盖。 |
| 主线程隔离 | `WindowCoordinator.swift` 189–192、432–436。归档同名文件 28–33、285–297 直接操作 AppKit，Valora 新增分屏记录。 | 将分屏状态标为 `@MainActor`，在原主队列通知的同一隔离范围内查找和定位窗口。消除三条对应编译警告，未新增派发或修改位置、动画与触发条件。 |

逐字复查采用本批选定的 **5 分钟冷却、单次 1 秒网络复查预算**。只有下次独立取词需求才会触发，不在当前曲目中轮询或替换已显示的歌词。复查期间可能比直接命中缓存晚显示，超时则沿用原行，不重复下载逐行歌词。保留原控制器 3 秒总预算。旧格式逐行缓存再次用到时可复查，旧逐字缓存直接命中。取消不延长冷却。未调用线上歌词服务，时间取值还需日常使用验证。

## 验证结果

- Swift 6.4.2，Swift 6 语言模式，最低 macOS 27。最终一轮选中的 **353 项全部通过**，含 ReferenceCore 152 项和 Valora 201 项。前后多次运行的相同用例只计一次。新增 24 项包括进度 2、歌词服务及缓存 7、音量 8、锁屏 3、日历 3、启动 1。
- 定向集成覆盖刘海外轮廓、内嵌与下方占位、命中区域、桌面采样、歌词截止时间、锁屏恢复、监控入口及原生渲染器选择。音量、媒体、日历、锁屏窗口与歌词 HTTP 交互均使用替身或本地样本。锁屏恢复测试等待实际歌词状态，避免依赖固定睡眠。
- `VALORA_LYRICS_EXPERIMENT=1 swift build -c release --product Valora` 通过。SwiftPM 构建清单中 Debug 与 Release 均有歌词开关，只有 Debug 有 `VALORA_DEVELOPMENT`。内部 Release 二进制含 `NativeLyricsRowView`，抽查八类预览、审计和验证符号未命中。21 个登记参数及 6 个错误形式逐个运行，均在 `NSApplication.shared` 前由入口返回 2，并打印对应参数的拒绝信息。没有执行普通启动。
- 内部 Release 可执行文件 SHA-256 为 `8048c41d3eb7b81e1b6e2cc376dac974fcb45998708aa4fcd2496220e65bce33`。本批没有交付候选，无候选哈希、签名或安装包，未分配正式构建号。
- `python3 -B scripts/test_package_entry.py`、`python3 -B scripts/test_build_number.py` 使用临时状态目录通过。`git diff --check HEAD` 通过。新增音量测试文件另查空白格式。

复现最终定向测试可在仓库根目录执行以下命令。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'ReferenceCoreTests\.|ValoraTests\.(LaunchPolicyTests|IndependentDevelopmentIsolationTests|SeekProgressTests|AudioOutputTransactionTests|CalendarHolidayParityTests|IndependentHolidayDispatchTests|LockMusicCoordinatorTests|DesktopPlayingCadenceTests|LockLyricsTrackChangeTests|MusicDisplayPolicyTests|IndependentLyricsContourTests|IndependentLyricsDeadlineTests|LyricsServiceTests|LyricsCacheTests|LyricMetricsCacheTests|NotchHeadphoneReadingsTests|IdleNotchMonitorViewTests|MonitorExpansionRoutingTests|CodexUsageSummaryTests|NotchHitTestPrefilterTests)/|NotchFixedContourTests/test(CompactSlot|InlineSlot|MonitorAndPlayer|ExplicitSettings)|testExperimentBuildSelectsExperimentalRow|testOutputSamplingAndPendingVolumeWriteFollowTheMusicSwitch'
```

## 基线及未验项

- `main` 保持 `6c98d2b`。按 `Sources` 文件名比较，build26 到 v2.0.2 已有 64 个差异路径，计入本批未提交改动后共 68 个。生产源目录没有未跟踪文件。设置、共用显示器选择、空闲读数、锁屏定位和歌词渲染等已有变化保留。相对 v2.0.2，本批未改视图、刘海外框、歌词占位、动画参数或渲染器。文件比较和逻辑测试无法确认真实流畅度。
- 未进行真实播放器、人声同步、音量、设备、物理多屏、锁屏 Space、权限或个人日历验收。未运行压力、内存、反复开关和批量闪窗测试。未替换或重启现用 App，未安装或发布。正式候选前仍需完成 build26 交互对照和独立验收。
- 测试出现系统 `contactsd` 连接失败诊断，未见返回联系人数据，触发源未定位。另有 SwiftPM 资源声明、未改动测试文件的并发警告以及 `AppMemoryReader.swift` 和 `NotchWindowDiagnostic.swift` 的既有警告。这里不作零警告或全量验收结论。
- 本批止于稳定性修复。正式打包的旧产物保护、构建清单记录歌词后端等建议仍待单独处理。
