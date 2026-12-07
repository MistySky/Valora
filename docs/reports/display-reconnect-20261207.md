# 「显示于」在重连后恢复首选屏

修复基于 `codex/2.0.0-idle-notch` 的 `v2.0.1`（`ba1ef04`）。该版本的 `SettingsDraft.reconcileDisplaySelection` 在启动及屏幕变更时把临时回退屏写入 `showOnDisplay`。一旦写入内建屏，原先选择的外接屏标识就丢失了。归档的 Alcove 复刻已将手动设置和在线屏幕查询分开，见 `Sources/AlcoveRevival/SettingsDisplayCatalog.swift` 的 `selectedScreens`。

现在继续用原设置键记录首选屏。外接屏离线时优先使用活动的内建屏，合盖时使用首块活动屏。系统暂时没有活动屏时保留首选。同一显示器的硬件标识重新出现后，桌面刘海、设备提示和锁屏自动移回。用户手动点选任何在线屏幕都会更新首选，包括点选当前临时使用的内建屏。设置与菜单栏「显示器」子菜单标示当前实际使用的屏幕。

旧版按名称记录的显示器在离线期间保留，匹配到在线屏幕后迁移为稳定标识。如果此前运行的版本已经把首选覆盖为内建屏，使用修复版时需要重新选择一次外接屏。

## 回归验证

使用 `VALORA_LYRICS_EXPERIMENT=1`，23 项定向测试通过。显示器策略 13 项、锁屏协调器 2 项、设置重新载入 6 项、显示设置行 2 项。测试覆盖断开、重连、全屏幕离线、离线时重建设置对象、内建屏优先于其他外接屏、手动改选以及旧偏好迁移。锁屏测试用注入的屏幕和窗口验证刘海、播放卡及信息面板的位置。用户在 build 120 上实测确认拔掉 U2701B 后回到内建屏，重新插上后自动切回 U2701B。真实锁屏状态下的热插拔仍待实机验证。

## 本地体验包

2.0.1（build 120，arm64），位于 `/private/tmp/valora-display-reconnect.jVVZpe/Valora.app`。构建号由打包脚本分配。已核对 Info.plist、最低系统 macOS 27.0 和 build-verification.json。使用本机信任的 `Valora Self-Signed` 身份完成应用及内置框架深度严格验签。Release 对 `--verify-music` 按预期以 2 退出。

签名后主程序 SHA-256 为 `dd32636396ff8f1114bc7f485bbf65e6e5e9ece7907fbd4cb2daa27ab3c955c6`，与构建清单一致。

按用户随后提出的试用要求，正常退出了从 `/Applications/Valora.app` 运行的旧实例。确认 Valora 主进程数为零后启动上述临时包，复核仅有一个主进程（PID 45705），其可执行路径位于该临时包内。Brew 安装文件保留。

## Valora 2.0.2 正式版

从 `codex/2.0.0-idle-notch` 打包，自动分配 build 121。DMG 内的 arm64 主程序与已实测的 build 120 具有相同的 Mach-O UUID（`545B7FED-23AF-3900-954B-9FAD8AFA0926`），29 个资源文件逐一比对相同。最低系统为 macOS 27.0。应用及内置框架通过严格深度验签，使用 `Valora Self-Signed` 证书，未做 Apple 公证。

发布前复跑 37 项测试通过，包含上述 23 项定向回归及 14 项启动策略测试。打包入口和构建号分配器的隔离检查通过。只读挂载验证了安装包完整性、版本、签名、资源及 5 个已注册的开发参数在 Release 返回退出码 2。

| 文件 | SHA-256 |
| --- | --- |
| DMG 内签名后的 Valora 主程序 | `10ab24cd7cc6ff53f60e60a01a58f15adf807dd4c4682299929b654e8e285b82` |
| Valora-2.0.2-arm64.dmg | `dc3bd8e420cc90e99bebc0da16b3bf713419110fa715b44d8ffb5ed929b7a7ef` |
| 公开附件 build-verification.json | `904b49ffc37dc38004b3d163a463c471ccaa57ab9e3422b562cb91ab39d6440d` |
