# Valora 2.0.1 · build 104

本版从 `codex/2.0.0-idle-notch` 分支交付，基线为 2.0.0 的 `5b85b06`。5 小时和每周额度均显示剩余百分比，绿色表示可用额度。详见[额度展示、后台任务修复及测试记录](notch-remaining-quota-20261130.md)。

## 验证

- build 103 对应的功能代码通过 17 个测试套件的 89 项定向回归。2.0.1 沿用相同的功能代码与 `VALORA_LYRICS_EXPERIMENT=1` 编译配置。正式打包入口和构建号分配器的隔离检查均通过。
- 在只读挂载的 DMG 中核对了版本、构建号和 macOS 27.0 最低系统要求。主程序 Mach-O UUID 与 build 103 相同，应用资源目录内的 29 个文件逐个 SHA-256 匹配。应用和内置媒体框架均通过严格签名检查。五个开发专用参数均以预期的状态码 2 退出。
- 安装包面向 Apple Silicon，使用 `Valora Self-Signed` 签名，未做 Apple 公证。本次打包使用临时目录，保留本机体验实例和 Brew 安装。

| 项目 | SHA-256 |
| --- | --- |
| 签名后的 Valora 主程序 | `7c0145593eb4257e3cf146c0d41ee5709a5c7bd38398feb74ebebc6e93e58709` |
| Valora-2.0.1-arm64.dmg | `ecc498243c9b88f26a86d832a51c24543848803a22180975223cfe24959fc5dc` |
| 发布附件 build-verification.json | `82ad5754507912cab30fb4aa586366fd3a0a810ddaa731ae8035e9bdffb5a9d2` |
