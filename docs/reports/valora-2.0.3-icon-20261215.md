# Valora 2.0.3（128）· 小听应用图标与菜单栏图标

2026 年 12 月 15 日。在 2.0.2 的发布分支 `codex/2.0.0-idle-notch` 上，以 `v2.0.2`（`f7c9dcb`）为基线。正式包使用已验收的构建 128，应用图标为「小听 · 白橙」，菜单栏图标为「小听 · 微倾」。保留 2.0.2 的功能、交互及动画。

## 变动范围

- [打包脚本](../../scripts/package.py)采用[白橙 ICNS](../../Resources/AppIcons/Listener/Valora-Listener-Ivory.icns)与[微倾模板](../../Resources/MenuBarIcon-Listener/)。ICNS 和三份 PNG 与用户选定的 3.0（126）包内资源逐字节相同。旧资源保留，菜单栏不再使用 `MenuBarIcon-User-v11`。
- [版本参数](../../scripts/package_args.py)默认 2.0.3。README 同步两款图标的来源和 [2.0.3 下载链接](https://github.com/MistySky/Valora/releases/tag/v2.0.3)。
- [AppDelegate](../../Sources/Valora/AppDelegate.swift)仅更新注释。[开发验证](../../Sources/Valora/Verification.swift)仅更新三条图标描述，避免误报旧 V 形图标。`statusBarImage()` 与 2.0.2、3.0 一致。`Tests`、`vendor`、`Package.swift` 和正式版的程序逻辑未改动。

## 验证

macOS 27.2.1（26B131），Apple Silicon，Swift 6.4.2，`VALORA_LYRICS_EXPERIMENT=1`。本次仅正式打包分配一次构建号，由 127 递增到 128。

- [2.0.2 发版回归](display-reconnect-20261207.md)的 37 项与 1 项菜单栏图标开关偏好测试均通过，共 38 项。打包入口和构建号分配器隔离检查通过。保留 2.0.2 原有的并发隔离、弃用 API 与未使用变量等编译警告。
- ICNS 含 16 至 1024 像素的 10 份表示。`NSWorkspace` 返回的图标按 16、32、128、512 像素渲染，四份 PNG 均与 126 一致。
- 从候选包通过离屏 AppKit 检查模板。使用同一段 `statusBarImage()`，仅指定读取候选包资源。图标为 22 × 18 pt，`isTemplate` 为真。22 × 18、44 × 36、66 × 54 像素的图像分别与源 PNG 的透明度逐像素一致。三档的浅色、深色背景共 6 组着色预览均可辨认，四周留有透明边距。未截取实际系统菜单栏。
- 与 127 比较，29 份资源中仅三份菜单栏 PNG 发生变化。主程序和媒体框架分别与 127 的签名区以外字节相同。对照本机 2.0.2（121），主程序 47 个有文件内容的 Mach-O 节均相同，含 1,820,456 字节的 `__TEXT,__text`。工作树路径、构建号与签名会影响整个文件的哈希。
- 相对 2.0.2 的资源差异为上述四个图标文件和 `MediaRemote/provenance.json` 的框架打包前哈希。127 的独立对照确认，框架的链接名包含工作树路径。15 个适配器源文件的哈希不变，指定 2.0.2 的原始链接名可以复现原始哈希。
- `Info.plist` 只有版本和构建号与 2.0.2 不同。签名身份、指定要求和授权项一致。核对 `build-verification.json`，应用与框架通过严格深度验签。DMG 通过 `hdiutil verify`，只读挂载后应用内 35 个文件均与签名候选一致。5 个开发参数在 Release 下均于生产启动前以状态码 2 退出。

## 交付范围

发布标签 `v2.0.3` 对应 `codex/2.0.0-idle-notch` 的发布提交。沿用已验证的 128 安装包。附件为 ARM64 DMG、公开构建清单和 SHA-256 校验文件。公开清单仅列出版本、构建、平台、签名和校验信息。

最低 macOS 27.0，使用 `Valora Self-Signed` 签名，未公证。验收前后均为 `/Applications/Valora.app` 的 2.0.2（121）单实例。未启动 2.0.3 常规界面，未重测播放、锁屏和交互。未替换 Brew 安装。3.0 的开发分支单独维护，本次发布不合入 `main`。

| 文件 | SHA-256 |
|---|---|
| Valora-2.0.3-arm64.dmg | `82bb63ed30715972dd7ad61e4d1498cffc6c02381aa255e281328dbb888c5b0e` |
| 主程序 | `8eaca064318c8167af372370cce860b38416ef8b7f917f995ae83c709a8af132` |
| 媒体框架 | `eda06b71a54c8a9cfe465fb2b6d3e34f1960cdf4833b573a924ed6710c6109a0` |
| AppIcon.icns | `490d9aef9809d8071d4794e5b8e22781474d7b86f5df9ddcc64c49fad3ce11fd` |
| MenuBarIcon.png | `9f907aee373f40c8b7b88fe5f5f1a43b1dd90515e1333177e9a11f3cee6c849b` |
| MenuBarIcon@2x.png | `04bc366c329fdd8095ed7e38c031c42e1f55af6a677ee394700d174f571b8dbc` |
| MenuBarIcon@3x.png | `9b57df60a6a49e5504bd0869c8b368fb6b56f1ba7386b80727a95768abddaac6` |
| build-verification.json（公开附件） | `078627ed33ab630da323430465e047a54d90766aa4801517d0aa5c034bae8776` |
| SHA256SUMS.txt | `6b208916996327722d76c45c99a293a5cbaf2dcbb9f381f93f06a82715598b16` |
