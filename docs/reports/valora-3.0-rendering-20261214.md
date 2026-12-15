# Valora 3.0 第五轮 · 主线程与渲染流水线

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

以[第四轮工作树](valora-3.0-swiftui-20261214.md)为对照，包含未提交和未跟踪实现。开始前记录了 258 个 Swift 文件的 SHA-256。本轮改动 11 个源码文件和 6 个测试文件，另新增本报告。

## 离屏对照

同一台机器上用两份隔离副本记录调用次数。计数代码只放在临时副本中。封面用合成 PNG 和损坏数据，歌词用固定时间轴，跑马灯用相同标题和视口。在本组输入中，渲染结果相同，主线程执行的工作减少。

| 观察点 | 第四轮 | 第五轮 |
|---|---:|---:|
| 8 条媒体事件中主线程调用 ImageIO 准备封面 | 5 次 | 0 次 |
| 同组事件中主线程生成像素摘要 | 4 次 | 0 次 |
| 31 个原生歌词采样点查找下一句边界 | 32 次 | 1 次 |
| 同组采样中比较词起始时间 | 2,528 次 | 217 次 |
| 跑马灯初始化及三次布局访问共享测量缓存 | 8 次 | 1 次 |

- 封面按同曲红图、遗漏、重复红图、蓝图、新曲同一蓝图、坏图、红图、再切至无图曲目的顺序输入。第五轮仍执行 5 次图像准备和 4 次像素摘要，均在后台读取路径完成。8 条记录逐项核对了曲名、像素身份、显示尺寸和调色板，结果一致。坏图不会复用旧图。
- 128 个有序词，行宽 90 pt，使用 Core Text 离屏后端。第 2 秒应用快照，再按 1/30 秒间隔采样到第 3 秒。两版均完成 31 次绘制采样、31 次遮罩更新、1 次切入，未创建捕获窗口。高亮宽度、横向位移和行尾时间逐点一致。采样记录 SHA-256 为 `70d5ae31340d1f3d1d077c9f77629ca817558104d61dab51d3b338e16e332dda`。
- 跑马灯在 64 pt、文字宽度加 1 pt、文字宽度减 1 pt 三个视口，固有尺寸逐项一致。原先为 1 次未命中、7 次缓存命中，现在只需最初的 1 次测量。
- 复跑第四轮两个 SwiftUI 离屏宿主的 20 个状态。每个状态的拟合尺寸和各观察点的 `body` 求值次数均相同。进度锚点仍各更新一次进度条和歌词，剩余时间开关只更新进度条。
- 实体刘海、模拟刘海、胶囊三种几何输入各 19 个状态，含长短句、空行、悬停、展开收起及锁屏交接。57 组轮廓和 2,394 个点击命中结果逐项一致。记录摘要仍为 `896e7fd9ecb5d2302e0f5100515f2f66c4427ca6434b41957dd1c80adb5b4c60`。

调用计数不能换算成 CPU 或帧率降幅。未修改动画曲线、时长、位移、透明度值、触发条件、波形时钟、歌词刷新频率和播放器进度调度周期。

## 实现

原位置按第四轮记录。

| 原位置 | 本轮处理 |
|---|---|
| [SystemMediaSource.swift](../../Sources/Valora/SystemMediaSource.swift) 16–24、120–156，[Controllers.swift](../../Sources/Valora/Controllers.swift) 5–17、195–212、237–290 | 沿用串行管道读取队列和每次读取的自动释放池。读取时先记录接收时刻，然后准备封面，把元数据与封面作为同一帧投递。准备前及交付时检查流代次，控制器再核对会话。待确认的 seek 继续按交付时刻和系统运行时间处理。 |
| [ArtworkImage.swift](../../Sources/Valora/ArtworkImage.swift) 1–45，[ArtworkPalette.swift](../../Sources/Valora/ArtworkPalette.swift) 6–103 | 在读取队列用 ImageIO 准备最长边至多 256 像素的图像，计算像素摘要和调色板数值。保留 EXIF 方向、色彩空间、透明度、缩放选项和颜色排序。主线程按需封装 NSImage 和 NSColor。 |
| [Models.swift](../../Sources/Valora/Models.swift) 215–248、550–559，[MediaProgressView.swift](../../Sources/Valora/MediaProgressView.swift) 45–60、97–123 | 每次封面发布时派生进度颜色与歌词强调色，沿用亮度阈值和灰色回退。可见时间与辅助功能共用格式化结果。正常总时长模式格式化两次，剩余时间模式三次。拖动和辅助功能调节继续读取实时进度。 |
| [CompactLyricsView.swift](../../Sources/Valora/CompactLyricsView.swift) 48–58、104–163，[NativeLyricsRow.swift](../../Sources/Valora/NativeLyricsRow.swift) 375–385、431–492、1034–1044 | 词宽、前缀和时间来自同一行，测量时校验顺序，有序词用二分查找，乱序或非有限时间沿用原顺序扫描。8 项缓存按整行及曲目结构比较，保留先进先出。原生行切换或应用新快照时刷新行尾，末行滚动时长不作为下一句唤醒点。 |
| [MarqueeLabel.swift](../../Sources/Valora/MarqueeLabel.swift) 8–29、107–205、261–269 | 标题、歌手各测量一次，将尺寸传给原生视图，布局和文字图层重建复用同一结果。保留溢出判定、启动相位、字体、字距和缩放处理。 |
| [ResourceBaselineAudit.swift](../../Sources/Valora/ResourceBaselineAudit.swift) 1–30，[Verification.swift](../../Sources/Valora/Verification.swift) 707–751 | 开发用注入源把合成输入转为同一帧类型。原有只读验证通过字节数判断非空封面，保留重启检查。开发适配代码在 Release 中排除。 |

每条流只缓存当前曲目最近一次成功的封面。同曲缺图保持显示，明确传入空数据或坏图则清空，下次继续尝试。换曲、空事件和新会话均不沿用上一首缓存。交付的快照不携带编码 Data。ImageIO 内部持有底层数据的时长未测量。串行准备可保序，单次慢解码仍可能延后后续事件的读取。没有增加额外等待或独立封面回调。

## 回归与构建

- 原生歌词配置下 **662 项定向测试通过，0 失败**。Valora 497 项，ReferenceCore 165 项。按用例名核对，第四轮的 643 项全部保留。另以 `VALORA_LYRICS_EXPERIMENT=0` 复跑其中 61 项，全部通过。
- 新增 19 项，分别为[媒体帧和播放锚点 6 项](../../Tests/ValoraTests/MediaRenderPipelineTests.swift)、[封面准备 4 项](../../Tests/ValoraTests/PreparedArtworkTests.swift)、[逐字和行尾 5 项](../../Tests/ValoraTests/LyricsRenderPipelineTests.swift)、[跑马灯和进度 4 项](../../Tests/ValoraTests/PlayerRenderingTests.swift)。现有两处测试调用同步改用与歌词行绑定的测量对象。另做了上表的临时对照，未计入 662 项。
- 覆盖 P3、方向变换、小图、缩略图、透明图、损坏重试、旧会话迟到、跨曲同图、缺少时间戳、仅暂停状态改变、同句替换时间轴、时间相同的词、回退和末行。模拟无时间戳播放后 0.25 秒暂停，进度和歌词均从 4 秒前进到 4.25 秒，并在暂停后保持该位置。
- 工作树 Swift 6、macOS 27、`VALORA_LYRICS_EXPERIMENT=1` 的 Debug 和内部 Release 均构建通过，无编译警告。仅 Debug 定义 `VALORA_DEVELOPMENT`。核对 arm64 原生歌词、媒体帧和封面预处理符号及开发代码隔离。21 个开发参数和 6 个异常变体均在普通启动之前以状态 2 退出。内部二进制 SHA-256 为 `cd8c39c34062a3c2da001f5042633e9449f11cfb9ac0c940c376a3c2e16c444c`。
- `git diff --check HEAD` 与本轮逐文件哈希核对通过。计入未跟踪文件后，生产目录与 Package.swift 相对 `edbb164`、`f7c9dcb`、`6c98d2b` 分别有 41、54、83 个差异文件，含之前各轮。原工作树前四批基线文件哈希未变。

在 3.0 工作树复跑新增用例。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'MediaRenderPipelineTests/|PreparedArtworkTests/|LyricsRenderPipelineTests/|PlayerRenderingTests/'
```

## 未验项

与第四轮相同，集成测试日志出现 CoreData 连接 `contactsd.persistence` 失败的提示。来源未定位，日志未见联系人数据返回。未启动普通应用，未控制真实媒体，未进行真实设备联调或权限操作。实机帧间隔、切歌延迟、真实锁屏和多屏、人声同步、长期 CPU 和内存仍待实测。没有修改版本或构建号，没有签名打包、安装、替换、Git 提交或推送。
