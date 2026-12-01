# 启动台应用和设置检索

2026-11-30，`codex/native-app-launcher`。基于本机 macOS 27.2.1、简体中文，以及 HapiGo 2.23.1 (514) 主程序和搜索辅助进程的本地分析。本批从 Valora 2.0.1 build 118 继续。

## 系统设置

- 电池设置包的 Info.plist 只提供内部名。现在用该包 Localizable 中的 `BATTERY_PREF_TITLE` 作为本地化显示名。「声音」从系统真实关键词中匹配「声效」设置页。密码设置包位于 Cryptex 的 CoreServices，本批将它纳入已有的设置扫描。
- 家庭隐私扩展本身没有直达 URL 标志。实机打开系统隐私路由的 `Privacy_HomeKit` 锚点，确认系统设置窗口标题是「家庭」，再为该扩展建立对应条目。测试只核对窗口标题，之后关闭了新窗口。
- 设置名按每种语言取首个可用的显示名，缺少时才用内部名或包名。检索词来自本地化目录中的 `.searchTerms` 文件，合并有标题的行及其索引词。普通应用和设置均保留各自的结果身份，同名的「密码」与「家庭」各有应用和设置两个条目。[设置收录与路由](../../Sources/Valora/LauncherSettingsPane.swift) · [名称解析](../../Sources/Valora/LauncherLocalizedName.swift)

## 输入后的排序

build 118 把 Tinycast 的名称打分与设置关键词分成两步，关键词只有在名称结果不足 20 条时才追加。本批用 HapiGo 主程序的应用检索顺序处理所有候选。输入可匹配本地化名称、缩写、拼音和设置关键词。手动别名优先，其余按完全匹配、前缀、后缀、包含排列，组内沿用最近使用排序。本机 HapiGo 默认关闭可选的跳字模糊匹配，普通应用搜索走上述四档。辅助进程里的通用 Fuse 打分用于解释其他搜索路径，未用于此次应用排名。[HapiGo 主程序按档拼接](/Users/wangqing/code/tmp/hapigo-analysis/full-export/programs/HapiGo-arm64/functions/1003a/1003a18fc.c:1366) · [本地匹配](../../Sources/Valora/Tinycast/LauncherOrder.swift)

HapiGo 还会对已入选的候选应用个人选择记录。Valora 只在用户通过启动台成功打开结果时，才在本软件的偏好中记住输入与目标。下次输入相同词或其前缀时，已选过的结果在当前候选中前移，手设别名继续优先。记录最多 256 对。初次使用时，和已有使用记录的 HapiGo 可以有不同名次。[HapiGo 返回前调整次序](/Users/wangqing/code/tmp/hapigo-analysis/full-export/programs/HapiGo-arm64/functions/1003a/1003a18fc.c:2866)

## 空查询与资源

空输入显示最近使用的 20 个普通应用。启动台在当前会话内成功打开过的应用优先采用自己的打开时间，其余使用 Spotlight 的 `kMDItemLastUsedDate`。无时间或相同时间按本地化名称、稳定 ID 排序。设置也有独立的会话使用时间，参与有输入时的排序。应用索引沿用按需后台刷新，拼音和设置词在建索引时准备，输入时只查内存。没有为最近使用增加后台轮询。[目录与最近使用](../../Sources/Valora/LauncherCatalog.swift) · [面板触发与打开结果](../../Sources/Valora/LauncherPanel.swift)

## 验证与启动

- 25 项定向测试通过，覆盖真实应用和设置的匹配档位、中文和拼音、别名、会话时间、查询学习、跨启动保留、上限和面板更新。使用隔离偏好的本机探针核实索引为 131 个应用和 53 个设置。系统为其中 53 个普通应用提供了上次使用时间。独立按 Spotlight 时间排序得到的前 20 个与启动台空查询逐项一致。[测试记录](/private/tmp/valora-launcher-search.tT7aC9/final-tests.log) · [本机索引验证](/private/tmp/valora-launcher-search.tT7aC9/probe.log)
- 与上轮真实 HapiGo 应用窗口的 15 个相同输入对照。12 个查询的结果集合一致（计入同名行数），8 个连顺序也一致。「电池」返回电池、锁屏；「声音」命中相同的 7 项，声效在两边均为第 7；「密码」8 项、「家庭」6 项、「设置」14 项均对齐结果集合。组内顺序仍会受各自的使用记录和同分顺序影响。其余三项是 `gc`（本机 Valora 的 Chrome 第 1，HapiGo 当时第 2，前 20 项有差异）、旧 `AppleIDPrefPane` 与内部 `HeadphoneSettingsExtension`。后两者的收录差异见前一轮清单。[逐词结果](/private/tmp/valora-launcher-search.tT7aC9/comparison.txt) · [上一轮覆盖核对](launcher-hapigo-search-parity-20261130.md)
- Valora 2.0.1 build 119 以 `VALORA_LYRICS_EXPERIMENT=1` 构建。核验 Info.plist、构建清单、Release 开发参数拒绝、应用及内嵌框架严格签名。签名为 `Valora Self-Signed`，二进制 SHA-256 为 `12252df819385a2de70a36eeab566c6d3edfa26880f8adcd9e70e75a9e5b8130`。build 118 正常退出，确认零进程后启动临时目录中的 build 119，核实唯一实例。尝试在 Release 中唤起面板时，macOS 报告当前桌面已锁定；未在这次锁定会话中目视验收面板。[构建清单](/private/tmp/valora-launcher-search.tT7aC9/build-verification.json) · [单实例切换](/private/tmp/valora-launcher-search.tT7aC9/switch.log)
