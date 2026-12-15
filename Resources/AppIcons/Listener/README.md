# 小听 · 白橙

3.0 的应用图标使用 `Valora-Listener-Ivory.icns`。打包脚本把它复制成 `Contents/Resources/AppIcon.icns`，系统“关于”窗口也使用这个图标。菜单栏单独加载单色模板，不使用这张彩色图。

`export.swift` 按尺寸绘制图标，在小尺寸下调整外边距和眼睛的宽度。从仓库根目录运行以下命令，可在临时目录生成独立副本。正常打包直接使用已选定的 ICNS。

```sh
out="$(mktemp -d)"
swift Resources/AppIcons/Listener/export.swift "$out/Listener.iconset"
iconutil --convert icns --output "$out/Listener.icns" "$out/Listener.iconset"
```

文件含 16、32、128、256、512 pt 的 1× 和 2× 表示。256 像素画布上，图标主体宽度为 206 像素，左右各留 25 像素，按透明度至少 50% 计算。原来的浅色和深色图标仍分别保存在相邻的 `light`、`dark` 目录中。
