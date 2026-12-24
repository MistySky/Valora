# Valora 2.0.5（132）发布记录

分支 `codex/valora-stability`。试用版 131 所在工作区从 2.0.2 分出，提交 409a90d 保存四源歌词、稳定性及打包改动。发布代码 e79d86b 的第二父提交为 2.0.4 的 4c4aa38，包含 2.0.3 小听图标及 2.0.4 歌词占位和日历重开修复。未将改动合入 main。原有 REQUIREMENTS.md 草稿未纳入。

- MultiSourceLyrics、AlternateLyrics 和 AlternateTiming 接入备用源，首次请求失败即换源。逐行与短语时间轴可继续升级，旧缓存按时间点密度重新判断。酷狗仅逐行。保留原生歌词绘制与动画。
- CalmonCalendarModel 保留重开回到今天和生命周期清理。scripts/package.py 使用 Listener 资源，保留独立暂存和构建号分配逻辑。桌面歌词视图、占位模型和菜单栏面板与 v2.0.4 一致。
- 93 项应用、38 项核心测试及 18 项打包安全测试通过。打包入口及构建号检查通过。未做真实人声同步、真实锁屏、物理多屏、交互流畅度或压力测试。
- 正式构建使用 VALORA_LYRICS_EXPERIMENT=1，Valora Self-Signed 签名，未经 Apple 公证。只读挂载后应用与候选逐文件一致，核验了签名、版本、原生后端和 Listener 图标。未替换试用实例或安装到 Applications。

| 文件 | SHA-256 |
|---|---|
| Valora-2.0.5-arm64.dmg | `190310e2e180671de566aa5c6c0473009b3c35d49959b55fd38ecbc7b2b5ca2a` |
| 主程序 | `dd8f8f196f64efb08e4fa330172614914c82ccd205efe68a686545be034ab8c9` |
| 媒体框架 | `caf41d05d2e41f2b90fe31325a9807e60e945a4f0ecb5e467ffa4114b47d6d1a` |
| 公开清单 | `72269ba37d0c7c76c209e8f304062e1db08b8b230f07e5e2919f3f9662edf8ed` |
