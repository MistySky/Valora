# Valora 3.0 第七轮 · 内存与资源生命周期

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

从[第六轮工作树](valora-3.0-idle-power-20261214.md)继续，按改动前的逐文件 SHA-256 确定本轮范围。修改 16 个 Swift 源文件，新增 6 个测试文件、25 项用例。保留原有界面、播放锚、动画参数与调度频率。下面的证据衡量对象持有、绘制和几何结果，未测进程常驻内存降幅。

## 从旧画面交给新画面

同一组临时离屏探针用弱引用和 `Data(bytesNoCopy:)` 释放回调观察对象，用合成封面与固定歌词比较两轮。退场时仍需要旧画面，到达交接点再释放。

| 观察时机 | 第六轮 | 第七轮 |
|---|---|---|
| 16×16 PNG 已准备好，封面仍可显示 | 原始编码数据仍存在 | 原始数据已释放 |
| 320×320 PNG 缩略图已准备好 | 原始数据已释放 | 相同 |
| 同一封面 ID 再次送达另一张图 | 重复图一直留到换面后 | 不再额外持有 |
| 换面前的旧封面 | 保留 | 保留 |
| 进入回弹后撤去封面、翻页控制器的外部引用 | 两者仍由任务持有 | 两者均已释放 |
| 歌词行退场 | 保留当前行 | 保留当前行，原生子视图放开整首时间轴 |
| 最终停止后触发旧绘制回调 | 旧行仍在，额外绘制 1 次 | 旧行已清，额外绘制 0 次 |

- [封面解码](../../Sources/Valora/ArtworkImage.swift)的直读小图路径原先会间接持有编码输入。只改 ImageIO 缓存选项仍可复现。现对不超过 256 像素、无需转向且布局符合条件的 8 位 RGB 或灰度图，使用原像素、行距、色彩空间和透明度创建独立位图。保留原缩略图、方向修正及非常规格式回退。准备仍在媒体读取队列内，代价是小图解码时可能短暂多一份像素数据。
- [封面翻转](../../Sources/Valora/TransitioningArtwork.swift)原来先写字典再检查状态，重复 ID 可能留下第二张图。改为当前、目标、最新排队图分别持有，换面时交接。[翻页](../../Sources/Valora/ExpandedPageFlip.swift)和[切页回调](../../Sources/Valora/NotchView.swift)在等待期间不再延长控制器寿命。封面仍在 150 毫秒后换面，保留 16 毫秒压缩帧和 650 毫秒收尾等待，弹簧和高光沿用原参数。
- [原生歌词行](../../Sources/Valora/NativeLyricsRow.swift)与[歌词宿主](../../Sources/Valora/LyricsRowExperiment.swift)共用文字准备实现，桌面子视图借用宿主资源，独立行按需创建自己的资源。退场冻结图层，最终拆卸清除输入、图像、测量值和回调，避免迟到布局重绘。宿主释放时回收计时器和离屏窗口。

## 服务和面板何时释放

- [启动](../../Sources/Valora/AppDelegate.swift)和[取词控制器](../../Sources/Valora/LyricsController.swift)按首次有效需求创建服务，短暂隐藏、换曲空档和锁屏交接保留会话。关闭音乐、完全停用歌词或停止控制器时放开服务，完成的任务按代次清理。[HTTP 客户端](../../Sources/Valora/LyricsService.swift)首次联网才创建临时会话，关闭重复 URL 缓存，析构时注销会话。[歌词缓存](../../Sources/Valora/LyricsCache.swift)有内容时才监听系统内存警告，清理内存记录后保留磁盘记录及逐字重试期限。测试直接调用清理逻辑，未制造系统内存压力。
- [共享弹窗](../../Sources/Valora/MenuBarModuleController.swift)关闭动画结束后核对宿主再卸载，忽略旧关闭通知。[锁屏卡片](../../Sources/Valora/LockMusicView.swift)、[设备行](../../Sources/Valora/LockInformationView.swift)及音量绑定弱引用[锁屏协调器](../../Sources/Valora/LockMusicCoordinator.swift)。正常停止仍重置共享状态，遗漏停止时析构只回收本会话的窗口、监听、延迟任务与 Space 关联。
- [系统采样](../../Sources/Valora/SystemMonitor.swift)不再跨同步读取强持有监控器，仍在返回时检查会话和清理过期结果。测试用阻塞的注入读取器验证采样中释放和迟到缓存清理。
- [额度子进程](../../Sources/Valora/CodexAppServerClient.swift)按实例在退出时注销，回收管道与缓冲，逐行解析并限制单行 256 KiB。预检时固定长度读取令 3 项离线用例失败，改为就绪时读取现有字节，并将正在读的句柄交给回调关闭。原超时和断言未放宽，16 项本地脚本用例通过。清理范围是直接启动的子进程，重启前等待上限仍为 250 毫秒，未测试派生进程继承输出管道的情况。

## 验证记录

- `VALORA_LYRICS_EXPERIMENT=1` 定向集成 719 项全部通过，含 Valora 554 项、ReferenceCore 165 项。对照用例名，第六轮 685 项无遗漏，增加本轮 25 项和 9 项既有子进程测试。`VALORA_LYRICS_EXPERIMENT=0` 回退配置复跑其中 86 项全部通过。
- 临时离屏对照中，31 个歌词采样点的高亮宽度、横移与行尾时间相同，记录 SHA-256 为 `70d5ae31340d1f3d1d077c9f77629ca817558104d61dab51d3b338e16e332dda`。20 组 SwiftUI 状态的观察点求值次数与拟合尺寸不变。57 组刘海外轮廓和 2,394 个命中结果一致，记录 SHA-256 为 `896e7fd9ecb5d2302e0f5100515f2f66c4427ca6434b41957dd1c80adb5b4c60`。
- 额外在临时副本生成 79×53 像素的 PNG、JPEG、TIFF，分别使用 sRGB、Display P3 和灰度。9 组与原 ImageIO 直读结果的像素摘要、调色板、色彩空间和透明度类型均相同。
- Swift 6、macOS 27 的 Debug 与内部 Release 编译通过。arm64 Release 包含原生歌词实现，未见所查开发符号，21 个开发入口与 6 个异常变体均在普通启动前返回 2。内部二进制 SHA-256 为 `b264bca2f9c4648ee90f5048de2f89ff148e36afec635d04b507066369f2c51e`。未生成交付候选。
- `git diff --check HEAD`、本轮源码与测试哈希核对通过。计入未跟踪文件，生产目录与 Package.swift 相对 `edbb164`、`f7c9dcb`、`6c98d2b` 分别有 49、60、85 个差异文件，包含前几轮。原工作树基线文件哈希未变。

在独立 3.0 工作树复跑 25 项新增测试。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'ValoraTests\.(ArtworkResourceLifetimeTests|LyricsResourceLifetimeTests|LyricsSessionLifetimeTests|MonitorResourceLifetimeTests|PanelResourceLifetimeTests|CodexResourceLifetimeTests)/'
```

## 验收边界

离屏样本无法确认实机帧时间、内存峰值与长期回落、真实切歌与逐字同步、物理多屏、锁屏和弹窗交互。未运行压力测试或真实窗口批量测试。集成日志仍有 CoreData 连接 `contactsd.persistence` 失败的提示，日志未见联系人数据返回。未启动普通应用，未操作真实播放、音量、设备、账号或权限，未改构建号、签名打包、安装、重启、替换、提交或推送。
