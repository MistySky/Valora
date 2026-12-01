# 启动台玻璃与应用操作栏

本批在 `codex/native-app-launcher` 接续 2.0.1 build 109。依据用户提供的 HapiGo 截图补全应用操作，并修正简约与完整模式的桌面玻璃。

## 桌面合成

build 109 在 `.regularMaterial` 上覆盖了不透明度 92% 的系统文本背景色。新实现使用系统 Liquid Glass，并将上方色层降到 16%。简约空态、结果与完整模式共用 17 pt 连续圆角。底栏保持 8 pt 内边距，常规底色从 65% 调低到 18%。系统「降低透明度」开启时使用不透明背景。[面板玻璃](../../Sources/Valora/Tinycast/TinycastPaletteSurface.swift) · [操作栏](../../Sources/Valora/LauncherActionBar.swift)

用测试进程自己的两个窗口叠放，让 WindowServer 将真实启动台面板合成在青绿、橙色及细条纹上。完整面板两侧采样的 RGB 距离在浅、深色模式分别为 112.2、124.4。单独对照旧材质时，build 109 两侧距离仅为 9.5、11.0。条纹经新材质模糊；降低透明度的对照结果无色差。仅捕获测试进程自己的窗口。[窗口合成与测量](/private/tmp/valora-launcher-glass.4msneY/glass-preview/metrics.json)

## 操作

两种模式共用八个底栏入口：打开、拷贝、在访达中显示、编辑别名、退出应用、重启应用、隔空投送、显示简介。拷贝菜单提供应用文件、名称、路径和原始大小写的 Bundle ID。菜单保存展开时选中的应用；窗口变窄时较后的项目归入「更多」。简介复用已有详情视图，在单个原生窗口显示。别名编辑保留当前搜索；外部操作先收起启动台，再交给系统。

退出与重启针对选中安装路径的运行实例，只请求正常退出。拒绝退出或等待超时即放弃重启。普通打开允许复用运行中的同标识符实例，重启使用选中安装路径。生命周期处理改自本机 Tinycast 的 `Features/Launcher/Service/AppLauncher.swift`，来源和许可证随包保留。运行状态使用系统快照，并在搜索窗口打开期间观察启动、退出通知。隔空投送在用户点击时复核系统服务是否可用。[应用动作](../../Sources/Valora/LauncherApplicationActions.swift) · [窗口与状态路由](../../Sources/Valora/LauncherPanel.swift)

## 本机验收

使用无窗口、可正常退出的合成应用走生产系统入口，确认初次启动 PID 12520，重启后 PID 12521，随后正常退出，进程数回到零。拷贝内容、访达派发、服务可用性与拒绝退出等分支采用隔离测试。未操作个人应用或系统剪贴板，未进行真实的设备间文件投送或压力测试。[进程记录](/private/tmp/valora-launcher-glass.4msneY/actions-check/lifecycle.log)

53 项定向测试通过。浅深窗口、八项底栏、窄宽度的「更多」菜单以及不可用状态均用合成应用检查。保留了 `VALORA_LYRICS_EXPERIMENT=1` 的构建配置。2.0.1 build 110 的 Info.plist、构建清单、随包许可证、五个开发参数的 Release 拒绝路径及主程序和媒体框架严格签名均已核验。签名为 `Valora Self-Signed`，主程序 SHA-256 为 `980839fe73e0ff5ea5da0b4f1b51b8b4b3c23a69ab9c128e3f956633ef601fc3`。

build 109 正常退出并确认零进程后，启动 `/private/tmp/valora-launcher-glass.4msneY/Valora.app`，指定启动台设置页。复核唯一 Valora 主进程 PID 13249 对应 build 110。Brew 安装主程序 SHA-256 切换前后一致。未提交、推送或发布。
