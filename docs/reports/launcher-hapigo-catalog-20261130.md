# 启动台应用目录、窗口拖动与 HapiGo 玻璃

本批在 `codex/native-app-launcher` 上接续 2.0.1 build 111。用户指定先对齐能找到的应用、显示名称和搜索窗口，应用之间的优先级另行对照。参考为本机 HapiGo 2.23.1（514）、其安装包的系统搜索资源以及用户提供的三张截图。

## 应用与系统入口

- build 111 的 `LauncherIndexEntry` 使用宿主进程隐式选择的语言读取目标 bundle。改为按 Mac 的首选语言读取目标包的 `InfoPlist.strings` 或 `.loctable`，并保留磁盘名、英／简／繁名称及相应拼音。系统简体中文下，活动监视器、磁盘工具、访达、系统设置和日历都已核对。[名称解析](../../Sources/Valora/LauncherLocalizedName.swift)
- 按本机 HapiGo 的应用搜索范围核对安装目录。纳入 CoreServices 的 Applications、Finder 自带入口、添加打印机及 Xcode 两代目录中的开发工具，解除普通安装目录的三层上限。按 bundle 标识去重，继续跳过后台包、隐藏目录和通向其他目录的符号链接。[应用目录](../../Sources/Valora/LauncherCatalog.swift)
- 系统设置独立读取声明了可打开 URL 的设置扩展和第三方偏好面板。名称及别名使用原匹配规则，系统随附的页面关键词只作精确补充，例如「原彩显示」定位到「显示器」页。设置项打开对应页面。内建扩展元数据随活动目录缓存，关闭启动台功能时释放。[设置页识别](../../Sources/Valora/LauncherSettingsPane.swift) · [打开动作](../../Sources/Valora/LauncherApplicationActions.swift)
- 独立枚举安装范围并按磁盘名称逐项查询，131 个应用全部出现在默认前 20 项。另识别出 51 个声明可打开的系统设置页。HapiGo 的公开脚本接口支持发起查询，未发现导出其全部结果的接口。131 是本机约定安装范围的分母。HapiGo 的系统操作命令、第三方扩展与个性化历史排序不在本轮软件覆盖计数内。[逐项核对记录](/private/tmp/valora-launcher-catalog.Gjm9xt/coverage/report.json)

## 检索窗口

标题行的「应用」、上下留白以及输入框与图钉之间均可拖动窗口。输入区继续选字，图钉、别名编辑与操作栏分别响应点击。每块显示器在本次运行期间记住手动选择的位置。简约模式按同一标题锚点展开或收起，屏幕边缘对整窗作可视区约束。[窗口控制](../../Sources/Valora/LauncherPanel.swift)

对照 HapiGo 完整模式的尺寸与层级，调整搜索头、系统蓝选中行、右侧图标和详情、悬浮底栏。底栏覆盖可滚动内容，键盘导航会把选中末行移到操作栏上方。底栏保留应用操作，设置页仅启用适用动作。用户指定的无数字选取、图钉和简约展开方式继续生效。[检索布局](../../Sources/Valora/LauncherPanelContent.swift) · [底部材质](../../Sources/Valora/LauncherActionBar.swift)

本机 HapiGo 偏好 `appearance.useGlassEffect` 已开启。2.23.1 ARM64 中，主窗与底栏样式默认值的初始化地址分别为 `0x100b278b4`、`0x100b27afc`，背景不透明度默认值见 `0x100b27924`、`0x100b27b68`。Valora 主窗采用 regular 玻璃和独立 0.60 底色，底栏采用 clear 玻璃和独立 0.30 底色，列表选中行圆角 12 pt、底栏圆角 14 pt。文字和图标保持原透明度。系统降低透明度时两处使用实底。具体背景颜色与合成效果属于本地近似。[主窗材质](../../Sources/Valora/Tinycast/TinycastPaletteSurface.swift)

## 验证

59 项启动台和设置入口定向测试通过。另对生产目录同时开启软件与系统设置、使用隔离的空别名配置，131 个应用和 51 个设置页按各自显示名检索均在前 20 项。用「活动监视器」「活動監視器」「Activity Monitor」「hdjsq」「huodongjianshiqi」检索均首位命中同一应用。设置目标通过元数据和隔离路由测试核对，未逐页打开用户的系统设置。[真实目录检索](/private/tmp/valora-hapigo-launcher.iEZWiM/queries.log)

测试窗口验证标题命中并交给 AppKit 原生拖动。WindowServer 没有接受进程内合成事件驱动的实际位移，另用 AppKit 移动测试窗口后，已测得展开、收起和再展开保持相同的顶边与水平中心。物理鼠标手感待体验。[窗口移动记录](/private/tmp/valora-launcher-catalog.Gjm9xt/drag-check/result.txt)

在单个测试进程自有的非激活窗口内，以相同青、橙色块和 4 pt 黑白条纹比较最终材质。两块底色的 RGB 距离为 216.57。加上单独底栏后为 138.37，单独主窗为 81.06，两层叠加为 51.82。条纹经独立底栏后的两处采样亮度都是 182。由此确认底栏仍透出下层颜色，同时将细条纹融合。截图未采集用户桌面。[浅色结果](/private/tmp/valora-launcher-catalog.Gjm9xt/final-clear/light-result.png) · [深色结果](/private/tmp/valora-launcher-catalog.Gjm9xt/final-clear/dark-result.png) · [受控材质对照](/private/tmp/valora-launcher-catalog.Gjm9xt/final-clear/dock-glass-composited.png)

## 本机交付

2.0.1 build 112 使用 `VALORA_LYRICS_EXPERIMENT=1` 和 `Valora Self-Signed` 构建。已核对 Info.plist、构建清单、Release 验证参数拒绝规则、应用及内嵌框架的严格签名和可执行文件 SHA-256。build 111 正常退出，确认零实例后启动临时包，唯一进程为 PID 60015。Brew 管理的安装包没有覆盖。

临时运行包为 `/private/tmp/valora-hapigo-launcher.iEZWiM/Valora.app`，可执行文件 SHA-256 为 `cf0622f7db1d6a20164e4a5207cf5428495c3e388b93d5b7cba0194788fd688f`。[构建清单](/private/tmp/valora-hapigo-launcher.iEZWiM/build-verification.json) · [测试记录](/private/tmp/valora-hapigo-launcher.iEZWiM/verified-tests.log)
