# Valora 3.0 启动、服务生命周期与全局状态

2026 年 12 月 14 日 · `codex/valora-3.0-architecture`

本轮从 [首轮架构改造](valora-3.0-architecture-20261214.md) 完成后的工作树继续。保留该轮未提交成果。相对首轮，本轮改动 11 个 Swift 源文件和 7 个测试文件，另新增本报告。下表计数来自注入数据和真实状态发布器，不代表渲染次数、帧率或内存降幅。

## 可复现的变化

| 一次输入 | 改前 | 改后 | 仍然生效的行为 |
|---|---:|---:|---|
| 同一首歌的进度报告，歌词开或关 | 1 次全局通知 | 0 次 | 进度锚点、曲目路由和预览过期标记继续更新 |
| 设置一张封面 | 3 次全局通知 | 1 次 | 图像、像素身份和调色板一起更新。非空新图仍按原逻辑处理 |
| 已无播放，再收到空报告 | 17 次全局通知 | 0 次 | 保留时间采样、会话失效和歌词清理。后续新错误仍通知 |
| 休眠中关闭唯一需要显示器监听的额度功能 | 1 次额外创建读取器 | 0 次 | 真正唤醒和新会话按当前需求读取 |
| 日历订阅创建后立即取消 | 1 次排队回调 | 0 次 | 活跃订阅在属性赋值提交后收到最新权限 |

计数前 3 项来自 [MediaNotificationDedupTests](../../Tests/ValoraTests/MediaNotificationDedupTests.swift)。其中进度用例经过原始预览逻辑，不用单独的路由计数器替换它。预览的显隐仍在原动画事务内通知。身份和取消代次变化继续使旧到期任务失效。

## 架构与原位置

原行号对应本轮开始前的 3.0 工作树。

| 原位置 | 改动 |
|---|---|
| `AppDelegate.swift` 78–532 | [应用入口](../../Sources/Valora/AppDelegate.swift) 统一持有初始化参数。生产启动独立，控制器构造、窗口和锁屏装配保留在共享编译区。开发入口移到 [AppDelegate+Development.swift](../../Sources/Valora/AppDelegate+Development.swift)，按启动枚举穷举分派，复用模拟显示器与输出路径解析。设置预览不再创建播放和设备控制器 |
| `AppDelegate.swift` 56–76、217、835 与 `AppPermissions.swift` 110–120 | 开发模式显式注入预览权限，登录项仅在对象内存中模拟。注入静态状态的刷新先返回，避免多余的日历权限读取。真实生产权限路径保留 |
| `AppDelegate.swift` 493–512、598–629、866–890 | [DesktopServices](../../Sources/Valora/DesktopServices.swift) 按会话管理锁屏、显示器休眠、额度、音乐、音量与设备服务。退出时先取消订阅与刷新回调，再停止读取、交还锁屏面板、取消歌词并停止控制器。已停止的旧会话不能重新接管，新会话在启动媒体前同步屏幕状态 |
| `DisplayPowerMonitor.swift` 12、41–66 | 区分没有有效读数、屏幕醒着、全部休眠三种情况。额度消费者只接收实际读数，停止监听时不会出现一次虚假的唤醒 |
| `WindowCoordinator.swift` 240–243、1140、1162–1180 | 窗口协调器只注册一次，模型弱引用当前曲目接收者。旧协调器析构不再访问可能已释放的模型或清掉新接收者。锁屏释放桌面面板后再释放协调器 |
| `Controllers.swift` 84–104、132–140、224–255 和 `ConnectivityController.swift` 276–295 | 每次媒体重连单独核对回调归属，时钟与媒体流分开失效。设备首次延迟读取和 3 秒轮询共用同一个启用代次，旧任务不能插入新会话。原轮询频率和播放锚点采样频率保留 |
| `Models.swift` 196–204、247 与 `Controllers.swift` 244–255 | 合并封面发布，只在预览显隐变化时广播，清空播放状态前按当前值判断。保留收翼前的旧几何和原有时间轴逻辑 |
| `CalendarAuthorizationRefresh.swift` 16–21 和 `AppDelegate.swift` 537–574、699–712 | 主队列交付归订阅管理，退出时取消延时诊断。切屏暂时没有面板时，诊断将可见性写为 false、共享类型写为 null，仍能结束。用模拟曲名和设备名核对了 JSON 不包含这些内容 |

## 验证

- 改前用 14 个针对性用例检查原行为。其中 13 个暴露了通知、观察者归属、权限、停服或旧回调问题，1 个验证显式刷新源仍有效。改后上述用例均通过。测试使用模拟源，不据此认定用户的实际设备出现过同样的情况。
- 3.0 独立工作树最终 **589 项定向测试通过，0 失败**。ReferenceCore 165 项，Valora 424 项。按用例名核对，上一轮 548 项全部保留，本轮增测 41 项。覆盖歌词外轮廓、封面切换、播放速率、拖动、休眠恢复、锁屏状态、设备事件、离屏音量条、日历授权交付等。
- Debug 与 Release 均使用 Swift 6、macOS 27 和 `VALORA_LYRICS_EXPERIMENT=1`，仅 Debug 定义 `VALORA_DEVELOPMENT`。内部 Release 为 arm64，包含生产服务及原生歌词宿主和视图。抽查未见开发启动、预览权限和验证实现符号。21 个开发参数和 6 个异常变体均在进入 AppKit 前以 2 退出。
- 内部 Release SHA-256 为 `2d8a33ccbc93a2d3dbb2b85367b22e7b20e6bd641f109b1c07d48ff25a303467`。无正式交付候选。未改版本号或构建号，未签名打包、安装、重启、发布、提交或推送。原工作树仍为 `codex/valora-stability`。当前分支最后提交为本地基线 `edbb164`。
- `git diff --check HEAD` 通过。计入未跟踪文件后，`Sources` 和 `Package.swift` 相对本地基线有 20 个差异文件，相对 `f7c9dcb` 有 38 个，相对 `6c98d2b` 有 80 个。后两组含本轮之前的差异。原动画曲线、时长、位移、缩放和手势未改。

以下命令只复跑本轮重点覆盖的用例子集。

```sh
VALORA_LYRICS_EXPERIMENT=1 swift test --filter 'RuntimeRegressionTests/|DesktopServicesTests/|PowerShutdownTests/|RetiredCallbackTests/|PreviewPermissionTests/|MediaNotificationDedupTests/|LaunchPolicyTests/'
```

## 未验项

测试仍记录 CoreData 连接 `contactsd` 失败，日志未见联系人数据返回，触发来源未确认。未启动普通应用或实际诊断模式，未操作真实媒体、音量、设备、系统权限、登录项或账号。未做压力、长时驻留或批量开窗测试。物理多屏、真实锁屏恢复、人声同步、CPU、内存和与 build26 的真实交互流畅度仍待验收。
