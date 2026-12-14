# Valora 第二批优化 · 打包保护与编译一致性

2026-12-14 · `codex/valora-stability` · 基线 `v2.0.2`（`f7c9dcb`）及[第一批未提交修复](valora-stability-20261214.md)。

## 本批改动

### 交付目录和构建号

原 `scripts/package.py` 65–80 行在检查输入前分配构建号，随后删除已有的同名应用。只读归档 `alcove-revival-archive/scripts/package.py` 13–30、53–61 行保留了先检查、在相邻目录组装、最后整体移入的做法。本批恢复这三个步骤。保留 Valora 现有的固定签名、媒体框架、授权声明和自动编号机制。

- `scripts/package_args.py` 检查三段版本号、重复的二进制参数与缩写。省略输出目录时使用 `/private/tmp` 下的独立目录。显式路径支持新目录和预先创建的空目录。拒绝已有内容、目录符号链接、应用包内路径、系统 Applications 目录及打包输入树。
- `scripts/package.py` 用目录锁隔离同时写入，同一文件系统内先组装临时包。分配号码和发布之前再次检查目录身份与内容。验证通过后整个目录一次移入，App 和清单同时出现。不删除已有候选。
- 在申请构建号前检查实际可执行文件、架构、资源、日历声明、适配器与许可的来源哈希，核对签名身份并完成内置框架签名和验证。使用与 `Valora Self-Signed` 对应的证书指纹签名，清单中的 SHA-1 和 SHA-256 来自同一证书。
- 主程序签名前通过 `package_args.resolve` 调用原分配器一次。最终签名和发布仍可能失败，此时不公布半成品，也不回收已经分配的编号。保留原构建号状态格式和单调递增规则。

### 歌词配置和编译警告

- 归档 `scripts/build.sh` 7–10 行及 v2.0.2 同名入口依赖调用环境。`scripts/build.sh` 现在默认选用 `VALORA_LYRICS_EXPERIMENT=1`，显式冲突值在编译前退出。直接 SwiftPM 构建保留原对照能力。用法见 [README](../../README.md#build)。
- 对暂存二进制运行 `lipo` 和 `nm`，核对原生歌词及开发专用符号。仅有 `NativeLyricsRowView` 不能证明启用了原生桌面歌词，还要找到 `ExperimentalDesktopLyricsView`。无法确认时停止打包。清单新增 `lyrics_backend`、`lyrics_backend_evidence` 和 `build_input_sha256`，保留签名后的 `binary_sha256`。如果后续改名或裁剪符号，需同步维护这项检查。
- `Package.swift` 对手工复制的节气文件、按测试源码路径读取的 QRC 样本及独立 Python 测试脚本显式声明排除。未改 App 资源来源、界面、动画与渲染代码。
- `AppMemoryReader.swift` 原 254–257 行来自 Calmon `72235116` 的 `CalMon/Monitoring/AppMemoryReader.swift`。按首个空字节截取进程路径并解码 UTF-8，替换废弃的字符串初始化。Valora 新增的 `NotchWindowDiagnostic.swift` 原 137、189、204–205、243、285 行保留诊断开关和写入行为，删除未使用的绑定。`MenuBarMemoryAudit.swift` 原 31、282、297 行使弹窗标识类型与实际值一致。
- 10 个测试文件中，8 个主线程测试类使用异步的 XCTest 初始化及清理接口，另两处修改去掉无效的异常捕获和多余的弱引用可变声明。归档仅有 `Tests/AlcoveSettingsTests/RevivalSettingsReloadTests.swift` 9–16 行对应早期实现。保留原有断言和测试选择。

## 验证

| 项目 | 结果 |
|---|---|
| 编译 | Swift 6.4.2，Swift 6 语言模式，macOS 27。原生与对照配置的 Debug（含所有测试目标）和 Release，四份从空目录开始的编译日志均无编译警告。此前新编译的测试目标有 220 条代码警告和 3 组未声明资源提示。 |
| 定向 Swift 测试 | 原生 390 项，另跑离线日历 5 项，对照配置 19 项中 18 项与原生重合。按名称去重后 **396 项通过**。含歌词后端选择、节气、缓存、按需采样、模拟媒体、锁屏和日历回归。 |
| 实际二进制与资源 | 新编译的原生 Release 连同本地资源通过签名前检查。原生 Debug 和未启用原生歌词的 Release 被拒绝。测试在调用签名身份查询前截断，未分配真实构建号。 |
| Release 入口 | 21 个已登记的开发参数及 6 个错误形式全部返回 2，未进入 AppKit 正常启动。 |
| 打包保护 | `scripts/test_package_safety.py` 在 Python 3.9.6 和 3.14.3 各通过相同的 18 项用例。包含空目录、已有文件、失效链接、竞争、错误后端、证书不匹配、失败清理、清单一致性及构建入口环境传递。使用模拟签名工具、假资源及真实分配器的临时计数目录。 |
| 其他检查 | `scripts/test_package_entry.py`、`scripts/test_build_number.py`、`zsh -n scripts/build.sh` 和 `git diff --check HEAD` 通过。 |

原生内部 Release 输入的 SHA-256 为 `6157020c4361c69a4cb716fe4730f4c22fc38a152063911952b159d9d19ac96e`。本批没有正式候选，无候选哈希或正式构建号。签名过程的自动测试采用模拟工具，尚未用本机证书实签、验证正式包或制作 DMG。

## 边界

测试运行时仍出现系统 `contactsd` 连接失败提示，未见返回联系人数据，触发源尚未确定。编译无警告的结论只覆盖上述四次编译。本批未执行真实应用交互、播放器、设备、权限、物理多屏、锁屏或压力和内存测试。没有安装、启动替换、发布、提交、推送或修改原有 `REQUIREMENTS.md`。正式交付前仍需完成独立验收与 build26 交互对照。
