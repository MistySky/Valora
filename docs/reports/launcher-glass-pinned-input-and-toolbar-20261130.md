# 启动台整窗毛玻璃、固定窗口输入和底栏图标

本批接续 `codex/native-app-launcher` 上的 2.0.1 build 114。

## 整窗玻璃

用户的对照图里，结果列表空白处的主色在 Valora 为 `#F2F2F2`，在前景的 HapiGo 约为 `#FAFAFB`。两个选中行的内部像素均为 `#247AFF`。原实现把 60% 的浅底色放在 regular 玻璃后面，原生材质会把这层白色也染灰。现在浅色窗口把白色叠在 regular 玻璃上方，覆盖同一个主窗轮廓，搜索栏、列表和详情透出同一层背景。深色继续使用原生深色材质，降低透明度走原实底。图钉和选中行共用蓝色，搜索占位文字单独调整明度并支持提高对比度。[主窗材质](../../Sources/Valora/Tinycast/TinycastPaletteSurface.swift)

在同一白色色板上方放置独立的原生透明窗口，用 WindowServer 合成并按显示器 ICC 配置转换到 sRGB。旧版和新版浅色面板分别为 `#F2F2F2` 和 `#FAFAFA`。蓝色背景上新面板为 `#ECF4FF`，棕色上为 `#E3D9D5`。蓝棕交界处相同的 40 像素宽度，经玻璃后有 33 种过渡色，裸露背景上有 8 种。四块色板上新旧深色窗口的取样均相同。材料的实际颜色随背后的内容变化。[色值和取样结果](/private/tmp/valora-launcher-pinned-input.P7fT1p/colors.json)

## 固定窗口输入

build 114 只凭面板是否为 key 判断能否输入。窗口有时已经是 key，但搜索框没有接收按键的字段编辑器。另一个独立故障出现在固定窗口打开已经在前台的应用时。AppKit 的非激活面板仍借用目标的键盘焦点，Launch Services 可以让目标显示在前台而没有把键盘还给目标。

图钉和唤起入口现在核对搜索字段编辑器。在固定窗口打开应用、重启应用或在访达中显示时，先通过 AppKit 归还键盘，再将同一面板按原位保留在屏幕上。用户主动点回或唤回后恢复输入和查询选区。原生输入法组合期间沿用同一编辑器。[面板控制](../../Sources/Valora/LauncherPanel.swift) · [焦点回归](../../Tests/ValoraTests/LauncherPinnedInputTests.swift)

使用三个隔离进程观察 WindowServer 选择的键盘接收者，并只向已识别的测试进程投递按键。点图钉后、切到另一应用后、点回搜索框后、固定打开目标后和通过唤起入口返回后，文字都进入预期输入框。旧版在打开已运行目标后仍将键盘留在启动台。本轮没有向用户应用广播物理按键，唤起调用的是快捷键使用的控制器入口。[旧版记录](/private/tmp/valora-launcher-pinfocus.2BClWX/baseline-owner/observations.json) · [新版三进程记录](/private/tmp/valora-launcher-pinfocus.2BClWX/distinct-foreground-verified/observations.json)

## 底栏

根据本机 HapiGo 的 Dock 动作映射、图形资源与用户截图，按 28 pt 画布绘制可缓存的原生矢量图。两色打开图标、重叠拷贝框、访达脸形、退出和重启八角框、隔空投送和简介文档对应原动作。第四项沿用 Valora 的「编辑别名」及铅笔图标，四种拷贝操作仍在「拷贝」菜单里。普通图标与标题分别取浅灰 `#BEBEBF` 和深灰 `#656565`，关闭的动作使用系统禁用色。每个按钮仅显示一个图标和名称。[原生图形](../../Sources/Valora/LauncherActionBarGlyphs.swift) · [底栏预览](/private/tmp/valora-launcher-pinned-input.P7fT1p/ui/toolbar.png)

## 本机验证与交付

最终 62 项启动台及相邻设置测试全部通过。图标中心像素使用显式 sRGB 画布检查。按钮以零高度创建时的约束警告已消除，最终用例覆盖 36–60 pt 高度的底栏以及窄窗口的溢出菜单。首轮无关的设置悬停时序用例在独立复查和最终合跑中均通过。另用生产视图和样例数据核对悬停、键盘选择、回车目标、单击与八个工具提示。[最终测试记录](/private/tmp/valora-launcher-pinned-input.P7fT1p/final-layout-tests.log) · [整窗预览](/private/tmp/valora-launcher-pinned-input.P7fT1p/ui/blue-selection-gray-hover.png)

2.0.1 build 115 使用 `VALORA_LYRICS_EXPERIMENT=1` 构建。本轮只分配一次构建号，交付前在未运行的候选中更新了最终可执行文件，用 `Valora Self-Signed` 重新签名，核对 Info.plist、实际签名权限、嵌套框架、构建清单、UUID 和 Release 开发参数拒绝。最终二进制 SHA-256 为 `a859ff9bc1e401ca702b751be24a7f2e2374ce6a61006589aa7a060703417592`。build 114 正常退出并确认零进程后，从本轮临时目录启动 build 115，确认唯一实例 PID 77171。Brew 安装包在切换前后哈希一致。[构建清单](/private/tmp/valora-launcher-pinned-input.P7fT1p/build-verification.json)
