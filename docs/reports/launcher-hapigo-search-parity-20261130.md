# HapiGo 与 Valora 的应用、系统设置搜索对照

2026-11-30，在同一台 macOS 27.2.1 简体中文 Mac 上核对 HapiGo 2.23.1 (514) 与 Valora 启动台（当前候选 build 118）。本次为只读调查。

## 核对方法

- HapiGo 一侧按本机搜索目录和逆向得到的扫描规则重建候选清单。普通应用和现代系统设置分别按 bundle ID 对齐。磁盘候选不一定会出现在搜索窗口，因此下表单列真实窗口的结果。
- Valora 一侧用当前生产目录及检索代码运行，使用空的测试别名表。核对了 301 个不同输入，包括空查询和各条目的显示名称。131 个应用和 51 个系统设置按各自显示名称查询，都能在前 20 个结果中找到。
- 在已运行的 HapiGo「应用」窗口输入 15 个相同的词，读取结果顺序，与 Valora 对照。未打开结果，未检查私人搜索历史。以下 HapiGo 窗口数据只代表这台机器当时的结果。HapiGo 独立的「搜索系统设置」入口另行说明。

## 应用和系统设置覆盖

| 对象 | HapiGo 按规则得到的候选 | Valora 实际索引 | 相同 ID |
|---|---:|---:|---:|
| 普通应用 | 132 | 131 | 131 |
| 现代系统设置扩展 | 52 | 51 | 50 |

**普通应用。** 唯一多出的磁盘候选是显示器旧偏好面板包内的 `MirrorDisplays.app`。在两边输入 `MirrorDisplays` 都没有结果。本次没有确认漏掉日常应用。中文「活动监视器」和 Xcode 自带的 `FileMerge` 在两边都是唯一结果，指向同一应用。

**系统设置。** 两边的现代设置页共有三项不重合。

| 条目 | 本机差异 |
|---|---|
| 密码设置（`com.apple.Passwords-Settings.extension`） | HapiGo 的范围包含系统 Cryptex 内的密码设置扩展。Valora 跳过了指向该扩展的 `.appexlist`。HapiGo 搜「密码」有两条同名结果，其中第一条确认是独立的「密码」应用；另一条与磁盘中的「密码」设置扩展相符。Valora 只有一条同名结果，为应用。输入完整的「自动填充与密码」两边都是零条。 |
| 家庭隐私设置（`com.apple.Home.PrivacySettingsExtension`） | HapiGo 会收录此扩展，搜「家庭」有两条同名结果。Valora 只显示一条同名的「家庭」应用。扩展没有声明 Valora 用于判定能否打开的 URL 标志，本轮未验证直达路径。 |
| 耳机设置（`com.apple.HeadphoneSettings`） | HapiGo 扫描规则明确排除它。Valora 收录并显示包名 `HeadphoneSettingsExtension`；输入该串仅 Valora 有结果。 |

旧版 `.prefPane` 另算。本机 43 个路径中有 41 个通过 HapiGo 的第一层路径筛选，其中 31 个没有 bundle ID。可以在 HapiGo 窗口搜出并核实路径的是 `AppleIDPrefPane.prefPane`。Valora 搜不到这个旧名称，但已经收录「Apple账户」现代设置页。不能用旧包数量推算缺失功能数。

## 同词实测

| 输入 | HapiGo 的「应用」窗口 | Valora 启动台 |
|---|---|---|
| 电池 | ① 电池　② 锁屏 | ① 锁屏　② PowerPreferences。后者就是 HapiGo 第一条所指的同一扩展 |
| 声音 | 7 条，包含第 7 位的「声效」 | 6 条，缺少「声效」本页；该页已入库 |
| 设置 | 14 条，前三为隐私与安全、蓝牙、锁屏；系统设置第 8 | 8 条，前三为文件夹操作设置、系统设置、音频MIDI设置 |
| 密码 | 8 条，「密码」第 1、3 | 5 条，只有第 1 条名为「密码」 |
| 家庭 | 6 条，「家庭」第 4、5 | 5 条，只有第 1 条名为「家庭」 |
| gc | Google Chrome 第 2；读到 20 行，第 1 行未能识别 | Google Chrome 第 3，前两位是游戏控制器、Game Center |
| 原彩显示 | 仅「显示器」 | 仅「显示器」 |
| 活动监视器、FileMerge | 每个词各 1 条，均为对应应用 | 相同 |
| 自动填充与密码、辅助功能、输入监控、MirrorDisplays | 每个词均为 0 条 | 相同 |
| AppleIDPrefPane | 1 条，预览路径指向系统旧偏好面板 | 0 条 |
| HeadphoneSettingsExtension | 0 条 | 1 条 |

HapiGo 另有独立的「搜索系统设置」功能。其类型保留设置页、页内条目及可定位具体位置的 anchor。Valora 读取本地化搜索词后并入父页，结果只能指向页面。本机系统资源中能读到「自定义短语」「原彩显示」等条目；能读到这些词，不足以证明 HapiGo 普通「应用」框会返回可直达的子项。[HapiGo 设置检索类型](/Users/wangqing/code/tmp/hapigo-analysis/native/swift-types.tsv) · [Valora 设置解析](/Users/wangqing/code/Valora/Sources/Valora/LauncherSettingsPane.swift)

## 排序

**空查询。** Valora 将应用和设置混合按本地化显示名排序，取前 20。本机前五是「115-Desktop、备忘录、便笺、播客、菜单栏」。用户的 HapiGo 截图中前五为「夸克网盘、115-Desktop、HapiGo、抖音、Valora」，这些应用都在 Valora 索引中。HapiGo helper 会读取 Spotlight 的 `kMDItemLastUsedDate`，缺值记零，在发布应用索引前按此时间降序排列。这给出了空查询可以复用的信号。主窗口是否叠加个人启动频次、各来源如何合并，尚未证实。[读取时间](/Users/wangqing/code/tmp/hapigo-analysis/full-export/programs/HapiGoSearch-arm64/functions/10000/10000c908.c:490) · [发布前的调用](/Users/wangqing/code/tmp/hapigo-analysis/full-export/programs/HapiGoSearch-arm64/functions/10001/100012458.c:220) · [时间比较](/Users/wangqing/code/tmp/hapigo-analysis/full-export/programs/HapiGoSearch-arm64/functions/10001/1000132e4.c:69) · [Valora 目录排序](/Users/wangqing/code/Valora/Sources/Valora/LauncherCatalog.swift:254) · [Valora 空查询](/Users/wangqing/code/Valora/Sources/Valora/LauncherPanelContent.swift:390)

**有输入时。** Valora 复用了 Tinycast 的名称、备用名称和别名匹配，精确别名优先。系统设置的关键词另行精确匹配，只有名字检索结果不足 20 条才追加，所以关键词结果没有机会和应用名一起竞争位置。HapiGo helper 的 Fuse 模糊匹配会考虑匹配错误数、查询长度、匹配位置和字段权重，局部匹配分越低越优先。现有逆向没有闭合主程序合并应用与设置的最终权重，不能从这些代码还原每一个名次。[Valora 名称排序](/Users/wangqing/code/Valora/Sources/Valora/Tinycast/LauncherOrder.swift) · [Valora 关键词追加](/Users/wangqing/code/Valora/Sources/Valora/LauncherCatalog.swift) · [HapiGo 打分证据](/Users/wangqing/code/tmp/hapigo-analysis/search-analysis/closure/README.md)

建议先修复「电池」的显示名、「声音」召回「声效」以及「密码」设置的收录，核实「家庭」的可打开路径。排序的第一步可以保留 20 条上限，让空查询优先显示最近用过的应用，同时间或无记录时再按名称排。有输入时保留用户精确别名的优先权，把设置名称、同义词和应用名称放在一起比较，用上表逐项验收。

本轮仅新增本报告。没有产品改动、构建或候选替换。逐项清单和窗口取样位于本机临时目录。[普通应用 ID](/private/tmp/valora-hapigo-coverage.OTecY1/static-ordinary-apps.tsv) · [设置扩展 ID](/private/tmp/valora-hapigo-coverage.OTecY1/static-settings-pages.tsv) · [15 个词的原始顺序](/private/tmp/valora-hapigo-coverage.OTecY1/same-query.tsv)
