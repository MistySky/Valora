#if VALORA_DEVELOPMENT
import AppKit
import SwiftUI
import ReferenceCore

extension AppDelegate {
    /// Every non-production mode returns to the caller here. No preview can
    /// enter the live service path, even if a new mode lacks a handler.
    func launchDevelopment() {
        // Standalone development extras are not a valid launch on their own:
        // reject them before any controller is constructed or started, so they
        // can never silently fall through to a live production startup.
        if let flag = LaunchPolicy.developmentStartupRejection(startupMode) {
            fputs("Valora: \(flag) cannot run standalone; it only modifies --preview-music, which already starts the isolated synthetic preview. No media, audio, Bluetooth or calendar service was started.\n", stderr)
            exit(2)
        }

        switch startupMode {
        case .production, .invalidDevelopmentCombination:
            preconditionFailure("Unexpected mode in the isolated development launch")
        case .verifyCalendarParity:
            guard let output = outputDirectory(for: "--verify-calendar-parity") else { return }
            CalendarParityVerification.run(output: output)
        case .previewMenuBarModules:
            setupMenuForVerification()
        case .auditMenuBarMemory:
            guard let output = outputDirectory(for: "--audit-menubar-memory") else { return }
            MenuBarMemoryAudit.run(output: output)
        case .auditCalendarFixedWindow:
            guard let output = outputDirectory(for: "--audit-calendar-fixed-window") else { return }
            CalendarFixedWindowAudit.run(output: output)
        case .auditCalendarPopover, .auditCalendarPopoverFixed:
            let fixed = startupMode == .auditCalendarPopoverFixed
            let flag = fixed ? "--audit-calendar-popover-fixed" : "--audit-calendar-popover"
            guard let output = outputDirectory(for: flag) else { return }
            CalendarPopoverAudit.run(output: output, fixedDisplay: fixed)
        case .lockCardPreview:
            constructControllers()
            showLockCardFixture()
        case .verifyMenuBar:
            constructControllers()
            guard let output = outputDirectory(for: "--verify-menubar") else { return }
            setupMenuForVerification()
            guard let statusItem = applicationStatusItemForVerification else {
                fputs("--verify-menubar requires the application status item\n", stderr)
                NSApp.terminate(nil); return
            }
            MenuBarIconVerification.run(statusItem: statusItem, output: output)
        case .verifySettings:
            guard let output = outputDirectory(for: "--verify-settings") else { return }
            SettingsVerification.run(output: output)
        case .previewSettings:
            showSettings()
        case .verifySystemMedia:
            guard let output = outputDirectory(for: "--verify-system-media") else { return }
            SystemMediaVerification.run(output: output)
        case .verifyMultiDisplay:
            constructControllers()
            guard let output = outputDirectory(for: "--verify-multidisplay") else { return }
            verifyDisplays(output: output)
        case .verifyLyrics:
            constructControllers()
            guard let output = outputDirectory(for: "--verify-lyrics") else { return }
            verifyLyrics(output: output)
        case .auditFluidity:
            constructControllers()
            guard let output = outputDirectory(for: "--audit-fluidity") else { return }
            auditFluidity(output: output)
        case .auditResources:
            constructControllers()
            let auditFlag = arguments.contains("--audit-resources-short")
                ? "--audit-resources-short" : "--audit-resources"
            guard let output = outputDirectory(for: auditFlag) else { return }
            auditResources(output: output)
        case .verifyConnectivity:
            constructControllers()
            guard let output = outputDirectory(for: "--verify-connectivity") else { return }
            verifyConnectivity(output: output)
        case .verifyMusic, .previewMusic:
            constructControllers()
            launchSyntheticPlayer()
        }
    }

    private func outputDirectory(for flag: String) -> String? {
        guard let output = AppRuntimeDefaults.value(after: flag, arguments: arguments) else {
            fputs("\(flag) requires an output directory\n", stderr)
            NSApp.terminate(nil)
            return nil
        }
        return output
    }

    private func showLockCardFixture() {
        model.previewMode = true
        model.title = "锁屏音乐卡预览"
        model.artist = "材质与布局检查 · 非真实播放"
        model.album = "开发预览"
        model.playbackSource.name = "预览"
        model.playing = true
        model.duration = 236
        model.elapsed = 74
        let art = NSImage(size: NSSize(width: 64, height: 64))
        art.lockFocus()
        NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.62, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 64, height: 64)).fill()
        NSColor(calibratedRed: 0.86, green: 0.55, blue: 0.28, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 10, y: 10, width: 44, height: 44)).fill()
        art.unlockFocus()
        model.artwork = art
        lockCardPreview = LockCardPreviewController(model)
        lockCardPreview?.setVisible(true)
    }

    private func startFixtureDisplays() -> WindowCoordinator {
        let builtIn = DisplayDescriptor(id: "builtin", name: "Built-in display",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            auxiliaryLeftWidth: 771.5, auxiliaryRightWidth: 771.5, menuBarHeight: 32, isBuiltIn: true)
        let external = DisplayDescriptor(id: "external", name: "External display",
            frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080), safeAreaTop: 0,
            auxiliaryLeftWidth: nil, auxiliaryRightWidth: nil, menuBarHeight: 24)
        let coordinator = WindowCoordinator(model, displayProvider: { [builtIn, external] })
        startCoordinator(coordinator, trackPointer: false)
        return coordinator
    }

    private func verifyDisplays(output: String) {
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = "All displays"
        settings.reloadPreferences()
        settings.showNotch = true
        settings.forceSimulatedNotch = false
        settings.hoverEnabled = false
        settings.autoCollapse = false
        model.title = "多屏音乐面板预览"
        model.artist = "活动屏与被动屏独立呈现"
        model.playbackSource.name = "系统"
        model.playing = true
        model.duration = 236
        model.elapsed = 74
        let coordinator = startFixtureDisplays()
        MultiDisplayVerification.run(model: model, coordinator: coordinator, output: output)
    }

    private func verifyLyrics(output: String) {
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = "All displays"
        settingsDraft.binding("showLyrics", false).wrappedValue = true
        settings.reloadPreferences()
        settings.showNotch = true
        settings.forceSimulatedNotch = true
        settings.hoverEnabled = false
        settings.autoCollapse = false
        settings.nowPlayingEnabled = true
        settings.hideWhenIdle = false
        model.playing = true
        model.elapsed = 1
        model.title = "晴天"
        model.artist = "周杰伦"
        model.album = "叶惠美"
        model.duration = 269
        model.playbackSource.name = "预览"
        let art = NSImage(size: NSSize(width: 64, height: 64))
        art.lockFocus()
        NSColor(calibratedRed: 0.16, green: 0.62, blue: 0.55, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 64, height: 64)).fill()
        NSColor(calibratedRed: 0.86, green: 0.48, blue: 0.22, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 32, height: 64)).fill()
        art.unlockFocus()
        model.artwork = art
        let lines = [
            LyricLine(start: 1, text: "短句歌词", words: [
                LyricWord(text: "短句", start: 1, duration: 0.5),
                LyricWord(text: "歌词", start: 1.5, duration: 0.5)
            ]),
            LyricLine(start: 5, text: "这是一句很长的歌词，需要在紧凑区域中慢速从左向右跟随当前字，同时保持当前唱到的部分可见", words: [
                LyricWord(text: "这是一句很长的歌词，", start: 5, duration: 0.5),
                LyricWord(text: "需要在紧凑区域中", start: 5.5, duration: 0.5),
                LyricWord(text: "慢速从左向右跟随当前字，", start: 6.0, duration: 0.5),
                LyricWord(text: "同时保持当前唱到的部分可见", start: 6.5, duration: 0.4)
            ]),
            LyricLine(start: 7, text: ""),
            LyricLine(start: 9, text: "第二句", words: [
                LyricWord(text: "第二句", start: 9, duration: 1)
            ]),
            LyricLine(start: 12, text: "这是一句没有逐字时间的长歌词，只有LRC整行时间，需要按行时间平滑滚动显示后半句，不能平均分字伪造成逐字同步"),
            LyricLine(start: 20, text: "第三句")
        ]
        model.lyricsController = LyricsController(model: model,
            provider: StaticLyricsProvider(result: .timed(LyricTimeline(lines: lines))))
        let coordinator = startFixtureDisplays()
        model.lyricsController?.start()
        LyricsVerification.run(model: model, coordinator: coordinator, output: output)
    }

    private func auditFluidity(output: String) {
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = "All displays"
        settingsDraft.binding("showLyrics", false).wrappedValue = true
        settings.reloadPreferences()
        settings.showNotch = true
        settings.forceSimulatedNotch = true
        settings.hoverEnabled = false
        settings.autoCollapse = false
        settings.nowPlayingEnabled = true
        settings.hideWhenIdle = false
        model.playing = true
        model.elapsed = 0.5
        model.title = "audit-track"
        model.artist = "audit-artist"
        model.album = "audit-album"
        model.duration = 120
        model.playbackSource.name = "预览"
        let provider = AuditLyricsProvider(result: .wordTimed(FluidityFixtures.timeline()))
        model.lyricsController = LyricsController(model: model, provider: provider)
        let coordinator = startFixtureDisplays()
        model.lyricsController?.start()
        FluidityAudit.run(model: model, coordinator: coordinator, provider: provider,
                          settings: settings, defaults: runtimeDefaults, output: output)
    }

    private func auditResources(output: String) {
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = "Main display"
        settingsDraft.binding("showLyrics", false).wrappedValue = true
        settings.reloadPreferences()
        settings.showNotch = true
        settings.forceSimulatedNotch = false
        settings.hoverEnabled = false
        settings.autoCollapse = false
        settings.nowPlayingEnabled = false
        settings.hideWhenIdle = false
        model.playing = false
        model.elapsed = 0
        model.title = "baseline-A"
        model.artist = "baseline-artist"
        model.album = "baseline-album"
        model.duration = 240
        model.playbackSource.name = "预览"
        model.lyricsController = LyricsController(
            model: model,
            provider: AuditLyricsProvider(result: .wordTimed(FluidityFixtures.timeline())))
        let coordinator = WindowCoordinator(model)
        startCoordinator(coordinator, trackPointer: false)
        model.lyricsController?.start()
        ResourceBaselineAudit.run(model: model, coordinator: coordinator,
                                  settings: settings, defaults: runtimeDefaults,
                                  output: output,
                                  short: arguments.contains("--audit-resources-short"))
    }

    private func verifyConnectivity(output: String) {
        settingsDraft.binding("showOnDisplay", "Main display").wrappedValue = "All displays"
        settingsDraft.binding("showLyrics", false).wrappedValue = true
        settings.reloadPreferences()
        settings.showNotch = true
        settings.forceSimulatedNotch = true
        settings.hoverEnabled = false
        settings.autoCollapse = false
        settings.nowPlayingEnabled = true
        settings.hideWhenIdle = false
        settings.bluetoothEnabled = true
        model.playing = true
        model.elapsed = 0.5
        model.title = "晴天"
        model.artist = "周杰伦"
        model.album = "叶惠美"
        model.duration = 269
        model.playbackSource.name = "预览"
        let art = NSImage(size: NSSize(width: 64, height: 64))
        art.lockFocus()
        NSColor(calibratedRed: 0.16, green: 0.62, blue: 0.55, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 64, height: 64)).fill()
        NSColor(calibratedRed: 0.86, green: 0.48, blue: 0.22, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 32, height: 64)).fill()
        art.unlockFocus()
        model.artwork = art
        model.lyrics = LyricsDisplayState(status: .ready,
            timeline: LyricTimeline(lines: [
                LyricLine(start: 0, text: "连接提示结束后的歌词", words: [
                    LyricWord(text: "连接提示", start: 0, duration: 1),
                    LyricWord(text: "结束后的歌词", start: 1, duration: 1)
                ])
            ]), identity: LyricsTrackIdentity(title: model.title, artist: model.artist,
                                              album: model.album, duration: model.duration))
        let sound = ConnectivitySoundSpy()
        let controller = ConnectivityController(model, source: EmptyConnectivitySource(),
                                                sound: sound)
        model.bluetooth = controller
        let coordinator = startFixtureDisplays()
        ConnectivityVerification.run(model: model, coordinator: coordinator,
                                      controller: controller, sound: sound, output: output)
    }

    private func launchSyntheticPlayer() {
        model.lyricsController = LyricsController(model: model, provider: NoLyricsProvider())
        model.lyricsController?.start()
        let coordinator = WindowCoordinator(model)
        startCoordinator(coordinator, trackPointer: false)
        if startupMode == .verifyMusic {
            guard let output = outputDirectory(for: "--verify-music") else { return }
            // Existing fake-media/coordinator verification exercises the
            // independent Calmon status items alongside the notch coordinator.
            // Calendar data is injected; no production media, Bluetooth,
            // permission request or EventKit query is started by this QA mode.
            setupMenuForVerification()
            MusicPresentationVerification.run(model: model, coordinator: coordinator, output: output)
            return
        }
        if startupMode == .previewMusic {
            // Synthetic preview never starts production media or audio polling.
            settings.autoCollapse = false
            settings.hoverEnabled = false
            setupMenuForVerification()
            previewMusic(coordinator)
            if arguments.contains("--preview-long-title") {
                model.title = "长标题滚动检查 · 原生文字图层与两端渐隐效果"
                model.artist = "歌手名称滚动检查 · 与标题共享循环周期"
            }
            return
        }
    }

    private func previewMusic(_ coordinator: WindowCoordinator) {
        model.media?.invalidate()
        model.previewMode = true
        model.title = "音乐面板预览"
        model.artist = "界面与动画检查 · 非真实播放"
        model.playbackSource.name = "预览"
        model.playing = true
        model.duration = 236
        model.elapsed = 74
        model.artwork = nil
        model.pinned = true
        settings.showNotch = true
        coordinator.expand()
    }
}
#endif
