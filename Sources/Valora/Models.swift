import AppKit
import Combine
import SwiftUI
import ReferenceCore

/// Read-only connected-audio snapshot used by the connection toast. The ID is
/// stable native Bluetooth address/UID; no random fallback is generated.
struct AudioDevice: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var left: Int?
    var right: Int?
    var single: Int?
    var active: Bool
    var isAirPods: Bool
    var modelUID = ""
    var rawColorID: Int? = nil
    /// Raw in a native snapshot, last known nonzero reading in the connected model.
    var caseBattery: Int? = nil
    /// Bluetooth PnP identifiers; preferred over the CoreAudio model UID.
    var productID: UInt16? = nil
    var vendorID: UInt16? = nil

    var nonzeroCaseBattery: Int? {
        guard let caseBattery, (1...100).contains(caseBattery) else { return nil }
        return caseBattery
    }

    /// 0 is a real measured battery value; nil means unavailable/invalid.
    var battery: Int? {
        let model = airPodsModel
        if model == .max || model == .max2 { return single }
        if let left, let right { return min(left, right) }
        if let ear = left ?? right { return ear }
        // Before either ear reports, the unused whole-device channel can
        // already read zero. A zero on a real ear remains a valid reading.
        if single == 0 && (isAirPods || model != nil) { return nil }
        return single
    }
    var airPodsModel: AirPodsModel? {
        // The current CoreAudio default output may be a speaker; the Bluetooth
        // PnP product ID still identifies the connected AirPods. Prefer it over
        // a generic CoreAudio model token (e.g. 2002) when both exist.
        if let productID, vendorID == nil || vendorID == 0x004C,
           let model = AirPodsModel.identify(productID: productID) {
            return model
        }
        return AirPodsModel.identify(modelUID: modelUID)
    }
    var symbol: String {
        if let model = airPodsModel {
            if NSImage(systemSymbolName: model.symbol, accessibilityDescription: nil) != nil {
                return model.symbol
            }
            return model.fallbackSymbol ?? "airpods"
        }
        return isAirPods ? "airpods" : "headphones"
    }
    var movie: String? {
        if airPodsModel == .max || airPodsModel == .max2 {
            return AirPodsMaxColor.identify(rawColorID: rawColorID).movie
        }
        return airPodsModel?.uncoloredMovie
    }
}

/// Valora music slice. Settings are read through the same draft dictionary as
/// the archived source; the native nine-page settings surface reads these
/// values, while only music/connection/calendar have real backends.
@MainActor
final class RevivalSettings: ObservableObject {
    let defaults: UserDefaults
    private var preferenceObservers: [NSObjectProtocol] = []
    @Published private(set) var musicPreferences: MusicPreferences
    @Published private(set) var connectivityPreferences: ConnectivityPreferences
    @Published private(set) var lockPreferences: LockMusicPreferences
    @Published private(set) var lockGlassIntensity: Double
    @Published private(set) var hideFromScreenCapture = false
    @Published private(set) var codexUsageEnabled: Bool
    @Published private(set) var selectedDisplay: String
    @Published private(set) var hideWhileInFullscreen = true
    @Published private(set) var hideWhileInMissionControl = true
    @Published private(set) var hideWhileGaming = false
    /// The expanded player's volume slider keeps the archived write timing
    /// (Smooth). The Sound page is out of this round's scope, so no UI writes it.
    let volumePreferences = VolumePreferences()
    @Published var showNotch: Bool { didSet { defaults.set(showNotch, forKey: "showNotch") } }
    @Published var hoverEnabled: Bool { didSet { defaults.set(hoverEnabled, forKey: "hoverEnabled") } }
    @Published var nowPlayingEnabled: Bool { didSet { defaults.set(nowPlayingEnabled, forKey: "enableNowPlaying") } }
    // SettingsDraft owns the slider value. Loading it never writes the legacy
    // top-level key or materializes unrelated feature defaults.
    @Published var hoverDelay: Double
    @Published var hideWhenIdle: Bool { didSet { defaults.set(hideWhenIdle, forKey: "hideWhenIdle") } }
    @Published var autoCollapse: Bool { didSet { defaults.set(autoCollapse, forKey: "autoCollapse") } }
    @Published var forceSimulatedNotch: Bool { didSet { defaults.set(forceSimulatedNotch, forKey: "forceSimulatedNotch") } }
    @Published var bluetoothEnabled: Bool { didSet { defaults.set(bluetoothEnabled, forKey: "bluetoothEnabled") } }
    @Published var showRemainingTime: Bool { didSet { defaults.set(showRemainingTime, forKey: "showRemainingTime") } }

    private(set) lazy var lockCardUpdates = PlaybackViewUpdates(
        $musicPreferences.viewUpdates(for: \.showsLockScreenLyrics),
        $lockGlassIntensity.viewUpdates()
    )

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = Preferences(SettingsDraft.storedValues(in: defaults))
        musicPreferences = saved.music
        connectivityPreferences = saved.connectivity
        lockPreferences = saved.lock
        lockGlassIntensity = saved.intensity
        codexUsageEnabled = saved.quota
        selectedDisplay = saved.display
        showNotch = defaults.object(forKey: "showNotch") as? Bool ?? true
        hoverEnabled = defaults.object(forKey: "hoverEnabled") as? Bool ?? false
        nowPlayingEnabled = defaults.object(forKey: "enableNowPlaying") as? Bool ?? true
        hoverDelay = saved.hoverDelay
        hideWhenIdle = defaults.object(forKey: "hideWhenIdle") as? Bool ?? false
        autoCollapse = defaults.object(forKey: "autoCollapse") as? Bool ?? true
        forceSimulatedNotch = defaults.bool(forKey: "forceSimulatedNotch")
        bluetoothEnabled = defaults.object(forKey: "bluetoothEnabled") as? Bool ?? false
        // 0x100348004 registers showRemainingTime with a true default.
        showRemainingTime = defaults.object(forKey: "showRemainingTime") as? Bool ?? true
        for name in [UserDefaults.didChangeNotification, SettingsDraft.changed, SettingsDraft.lockGlassIntensityChanged] {
            // Explicit edits can come from a second UserDefaults handle to
            // this suite. Never adopt the sender's dictionary.
            let sender = name == UserDefaults.didChangeNotification ? defaults : nil
            preferenceObservers.append(NotificationCenter.default.addObserver(forName: name, object: sender, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadPreferences() }
            })
        }
    }

    var quickPeekEnabled: Bool { musicPreferences.quickPeekEnabled }
    var peekWhenSongChanges: Bool { musicPreferences.whenSongChanges }
    var peekDuration: Double { musicPreferences.peekDuration }

    /// Cold launch and live edits must use identical defaults and clamps.
    private struct Preferences {
        let music: MusicPreferences
        let connectivity: ConnectivityPreferences
        let lock: LockMusicPreferences
        let intensity: Double
        let quota: Bool
        let display: String
        let hoverDelay: Double

        @MainActor init(_ values: [String: Any]) {
            music = MusicPreferences(values: RevivalSettings.sanitizedMusicValues(values))
            connectivity = ConnectivityPreferences(values: values)
            lock = LockMusicPreferences(values: values)
            intensity = LockGlassIntensity.normalized(values[LockGlassIntensity.key])
            quota = values["enableCodexUsage"] as? Bool ?? false
            display = values["showOnDisplay"] as? String ?? "Main display"
            let raw = (values["hoverDelay"] as? NSNumber)?.doubleValue ?? 0
            hoverDelay = raw.isFinite ? min(1, max(0, raw)) : 0
        }
    }

    func reloadPreferences() {
        let saved = Preferences(SettingsDraft.storedValues(in: defaults))
        if saved.music != musicPreferences { musicPreferences = saved.music }
        if saved.connectivity != connectivityPreferences { connectivityPreferences = saved.connectivity }
        if saved.lock != lockPreferences { lockPreferences = saved.lock }
        if saved.intensity != lockGlassIntensity { lockGlassIntensity = saved.intensity }
        if saved.quota != codexUsageEnabled { codexUsageEnabled = saved.quota }
        if saved.display != selectedDisplay { selectedDisplay = saved.display }
        if saved.hoverDelay != hoverDelay { hoverDelay = saved.hoverDelay }
    }

    /// Fixed product decisions for this round. Hidden/removed controls must not
    /// be overridden by old persisted values in the settings dictionary.
    private static func sanitizedMusicValues(_ values: [String: Any]) -> [String: Any] {
        var v = values
        v["idleDuration"] = 3.0
        v["disableWaveform"] = false
        v["disableAlbumArtFlip"] = false
        v["hideWhileSourceIsActive"] = false
        v["hideSongTitleExtras"] = false
        v["enableQuickPeek"] = true
        v["whenSongChanges"] = true
        v["peekDuration"] = 2.0
        return v
    }

    isolated deinit { preferenceObservers.forEach { NotificationCenter.default.removeObserver($0) } }

}

@MainActor
protocol TrackChangeReceiving: AnyObject {
    func handleTrackChanged(_ identity: String?)
}

/// A single synchronous layout evaluation. Never retain across view updates
/// or pointer events, including during a transition.
struct NotchSurfaceLayout {
    let size: CGSize
    let contour: NotchContour
}

@MainActor
final class AppModel: ObservableObject {
    let settings: RevivalSettings
    @Published var presentation = NotchTransitionState()
    @Published var screenHidden = false
    /// Whether the ordinary notch panel is actually ordered in. `screenHidden`
    /// only covers fullscreen/Mission Control; this also covers `showNotch`
    /// off, idle hiding and any other order-out. Continuous content uses it to
    /// stop animating an off-screen surface (the lock overlay has its own).
    @Published var notchSurfaceOnScreen = true
    var expanded: Bool { presentation.expanded }
    @Published var title = "暂无播放"
    var displayTitle: String {
        MusicTitleFormatting.displayTitle(title, hideExtras: settings.musicPreferences.hideSongTitleExtras)
    }
    @Published var artist = ""
    @Published var album = ""
    @Published var playing = false
    @Published var playbackRate: Double = 1
    /// The flip, waveform and lyric ink must all observe the same prepared cover.
    private struct ArtworkSnapshot {
        let image: NSImage
        let identity: String
        let colors: [NSColor]
        let progressColors: [Color]
        let lyricAccent: NSColor?
        let sourceDigest: SystemMediaSnapshot.ArtworkDigest?

        init(image: NSImage, identity: String, colors: [NSColor],
             sourceDigest: SystemMediaSnapshot.ArtworkDigest?) {
            self.image = image
            self.identity = identity
            self.colors = colors
            self.sourceDigest = sourceDigest
            // This palette is fixed sRGB. Derive the ink once per published
            // cover instead of filtering colors on each progress or drag tick.
            progressColors = colors.compactMap {
                ArtworkPalette.luminance($0) < 0.98 ? Color(nsColor: $0) : nil
            }
            if let color = colors.first, ArtworkPalette.luminance(color) < 0.22 {
                lyricAccent = NSColor(srgbRed: min(1, color.redComponent + 0.28),
                                      green: min(1, color.greenComponent + 0.28),
                                      blue: min(1, color.blueComponent + 0.28), alpha: 1)
            } else {
                lyricAccent = colors.first
            }
        }
    }
    @Published private var cover: ArtworkSnapshot?
    var artwork: NSImage? {
        get { cover?.image }
        set {
            guard let newValue else {
                if cover != nil { cover = nil }
                return
            }
            let palette = ArtworkPalette.extract(newValue)
            cover = ArtworkSnapshot(image: newValue, identity: palette.identity,
                                    colors: palette.colors, sourceDigest: nil)
        }
    }

    /// A position report can omit a cover that is still on screen. Compare
    /// with the displayed image, independently of the latest transport report.
    func applyArtwork(from frame: MediaFrame, trackChanged: Bool) {
        guard frame.artworkByteCount != nil, let digest = frame.snapshot.artworkDigest else {
            if trackChanged { artwork = nil }
            return
        }
        guard trackChanged || cover?.sourceDigest != digest else { return }
        guard let prepared = frame.artwork else { artwork = nil; return }
        let result = prepared.materialize()
        cover = ArtworkSnapshot(image: result.image, identity: result.identity,
                                colors: result.colors, sourceDigest: digest)
    }
    var artworkIdentity: String { cover?.identity ?? "" }
    var artworkColors: [NSColor] { cover?.colors ?? [] }
    var progressColors: [Color] { cover?.progressColors ?? [] }
    @Published var duration: Double = 0
    /// The 4Hz playback anchor lives outside AppModel so a pure progress tick
    /// does not invalidate every view that observes the broad model.
    let progress = PlaybackProgress()
    let lyricsDisplayPower = LyricsDisplayPower()
    var elapsed: Double {
        get { progress.elapsed }
        set { progress.set(newValue, sampledAt: Date()) }
    }
    var elapsedSampleDate: Date { progress.sampledAt }

    /// MediaController records the same wall-clock instant used to derive the
    /// elapsed sample, so a lyric view mounted later can account for its age.
    func setElapsed(_ value: Double, sampledAt date: Date, correctionHold: DateInterval? = nil,
                    lyrics: PlaybackProgress.LyricsAnchor? = nil) {
        progress.set(value, sampledAt: date, correctionHold: correctionHold, lyrics: lyrics)
    }

    func lyricsElapsed(at date: Date) -> TimeInterval {
        let sample = progress.snapshot
        return LyricsPlaybackClock(anchorElapsed: sample.lyrics.elapsed, anchorDate: sample.sampledAt,
                                  rate: playbackRate, playing: playing, correctionHold: sample.lyrics.correctionHold).elapsed(at: date)
    }
    let playbackSource = PlaybackSourceState()
    let connection = ConnectionPresentationState()
    let lockScreen = LockPresentationState()
    let audioOutputStore = AudioOutputStore()
    var output: AudioOutputState {
        get { audioOutputStore.state }
        set { audioOutputStore.set(newValue) }
    }
    // Expanding the row changes desktop player geometry. The level does not.
    @Published var showsOutputVolume = false
    @Published var isPointerInside = false
    @Published var expandedShowsMonitor = false
    @Published var mediaIdle = MediaIdleState()
    @Published var compactMusicRetraction: UUID?
    /// Every report still updates the peek identity and expiry token. Only a
    /// visibility edge affects the notch, in the presenter's animation transaction.
    var songPeek = SongPeekState() {
        willSet {
            if songPeek.visible != newValue.visible {
                objectWillChange.send()
                peekVisibilityChanged.send()
            }
        }
    }
    private let peekVisibilityChanged = PassthroughSubject<Void, Never>()
    /// Monotonic content revision for the native lyric adapter. It is not
    /// published separately; the existing lyrics publication already updates
    /// the owning view, and the revision must not create a second broadcast.
    private(set) var lyricsRevision: UInt64 = 0
    @Published var lyrics = LyricsDisplayState() {
        didSet {
            if oldValue != lyrics { lyricsRevision &+= 1 }
        }
    }
    @Published var pinned = false
    @Published var previewMode = false
    @Published var notchGeometry = NotchGeometry.calculate(screenWidth:1728,safeAreaTop:32,auxiliaryLeftWidth:771.5,auxiliaryRightWidth:771.5,menuBarHeight:32,simulated:false)
    var nativeNotchSize: CGSize { notchGeometry.compact }
    @Published var codexUsage: CodexUsageProvider?
    // A display-only model has no command targets. A running desktop session
    // owns its complete, non-optional set independently of these routes.
    var media: MediaController?
    var audio: AudioOutputController?
    var lyricsController: LyricsController?
    var bluetooth: ConnectivityController?
    /// Injected by AppDelegate; keeps the notch context menu on the existing
    /// settings window/controller instead of creating another UI.
    var showSettingsAction: (() -> Void)?
    var quitAction: (() -> Void)?
    var openMediaSourceAction: ((String) -> Void)?
    func openCurrentMediaSource() {
        guard settings.nowPlayingEnabled, hasTrack, !previewMode,
              !playbackSource.bundleIdentifier.isEmpty else { return }
        openMediaSourceAction?(playbackSource.bundleIdentifier)
    }
    /// Set by WindowCoordinator. The shared media controller reports a track
    /// change; the coordinator selects the interaction screen and forwards it.
    weak var trackChangeReceiver: (any TrackChangeReceiving)?
    /// While a media drag is active, panel activation must not steal it.
    private(set) var pointerInteractionActive = false
    func beginPointerInteraction() { pointerInteractionActive = true }
    func endPointerInteraction() { pointerInteractionActive = false }
    lazy var presenter = PresentationController(self)
    init(settings: RevivalSettings) { self.settings = settings }

    /// The notch and lyric demand use the same effective visibility edge,
    /// even if the active application changes while hiding is disabled.
    private(set) lazy var sourceVisibilityChanges = playbackSource.visibilityChanges(settings: settings)

    // The panel owns geometry, presentation and the compact strip. The
    // contents of an already visible lyric row update independently.
    private(set) lazy var notchUpdates = PlaybackViewUpdates(
        $presentation.viewUpdates(), $isPointerInside.viewUpdates(),
        $notchGeometry.viewUpdates(), $notchSurfaceOnScreen.viewUpdates(), $screenHidden.viewUpdates(),
        $expandedShowsMonitor.viewUpdates(), $showsOutputVolume.viewUpdates(),
        lockScreen.$isSessionLocked.viewUpdates(), lockScreen.$indicator.viewUpdates(), lockScreen.$notchGeometry.viewUpdates(),
        lockScreen.$notchMounted.viewUpdates(), lockScreen.$overlayReady.viewUpdates(),
        $mediaIdle.viewUpdates(for: \.visible), $compactMusicRetraction.viewUpdates(),
        peekVisibilityChanged.eraseToAnyPublisher(), $lyrics.viewUpdates(for: \.hasTimedLyrics),
        $title.viewUpdates(), $artist.viewUpdates(), $playing.viewUpdates(), $cover.viewUpdates(),
        playbackSource.$revisionIdentity.viewUpdates(), playbackSource.$bundleIdentifier.viewUpdates(),
        playbackSource.$canControl.viewUpdates(), $previewMode.viewUpdates(),
        sourceVisibilityChanges,
        connection.$toast.viewUpdates(), connection.$lowBattery.viewUpdates(),
        connection.$arrivalGeneration.viewUpdates(), connection.$devices.viewUpdates(), $codexUsage.viewUpdates(),
        settings.$showNotch.viewUpdates(), settings.$nowPlayingEnabled.viewUpdates(),
        settings.$forceSimulatedNotch.viewUpdates(), settings.$connectivityPreferences.viewUpdates(),
        settings.$bluetoothEnabled.viewUpdates(), settings.$codexUsageEnabled.viewUpdates(),
        settings.$musicPreferences.removeDuplicates {
            $0.showLyrics == $1.showLyrics && $0.disableArtworkFlip == $1.disableArtworkFlip
                && $0.disableWaveform == $1.disableWaveform && $0.hideSongTitleExtras == $1.hideSongTitleExtras
        }.viewUpdates()
    )

    private(set) lazy var playerUpdates = PlaybackViewUpdates(
        $title.viewUpdates(), $artist.viewUpdates(), $album.viewUpdates(), playbackSource.$bundleIdentifier.viewUpdates(),
        playbackSource.$revisionIdentity.viewUpdates(), $playing.viewUpdates(), $cover.viewUpdates(),
        $previewMode.viewUpdates(), playbackSource.$canControl.viewUpdates(), playbackSource.$canSkip.viewUpdates(),
        settings.$musicPreferences.removeDuplicates {
            $0.disableArtworkFlip == $1.disableArtworkFlip && $0.hideSongTitleExtras == $1.hideSongTitleExtras
        }.viewUpdates()
    )

    private(set) lazy var progressUpdates = PlaybackViewUpdates(
        $title.viewUpdates(), $duration.viewUpdates(), playbackSource.$canSeek.viewUpdates(), $previewMode.viewUpdates(),
        $cover.viewUpdates(), settings.$showRemainingTime.viewUpdates(),
        settings.$musicPreferences.viewUpdates(for: \.progressStyle)
    )

    private(set) lazy var lyricsUpdates = PlaybackViewUpdates(
        $title.viewUpdates(), $artist.viewUpdates(), $album.viewUpdates(), playbackSource.$bundleIdentifier.viewUpdates(),
        $duration.viewUpdates(), $playing.viewUpdates(), $playbackRate.viewUpdates(), $cover.viewUpdates(),
        $lyrics.viewUpdates(), $notchSurfaceOnScreen.viewUpdates()
    )

    var expandedSize: CGSize { notchGeometry.expanded }
    // The expanded lyric row is 32pt tall with 8pt of player stack spacing.
    var expandedLyricsHeightAddition: CGFloat { showsLyricsInExpanded ? 40 : 0 }

    var hasIdleStatusLocation: Bool {
        return !notchGeometry.hasPhysicalNotch && !lockScreen.isSessionLocked && !isLockStage
            && (settings.codexUsageEnabled || settings.bluetoothEnabled)
    }

    var expandedQuotaSnapshot: CodexUsageSnapshot? {
        guard settings.codexUsageEnabled,
              let snapshot = codexUsage?.snapshot, snapshot.hasMonitorDetail else { return nil }
        return snapshot
    }

    var expandedMonitorDevice: AudioDevice? {
        guard settings.bluetoothEnabled else { return nil }
        return DeviceBatteryRow.connectedHeadphones(connection.devices)
    }

    var hasExpandedMonitorContent: Bool {
        !lockScreen.isSessionLocked && !isLockStage && (expandedQuotaSnapshot != nil || expandedMonitorDevice != nil)
    }

    /// A newly exposed monitor-only notch can open while its first quota read is pending.
    var canOpenExpandedMonitor: Bool {
        if hasExpandedMonitorContent { return true }
        guard !lockScreen.isSessionLocked, !isLockStage, settings.codexUsageEnabled else { return false }
        guard let snapshot = codexUsage?.snapshot else { return true }
        return snapshot.status == .loading || (snapshot.status == .unavailable && snapshot.message == nil)
    }

    var requestedExpansionActivity: ExpandedActivity {
        settings.nowPlayingEnabled && hasTrack ? .nowPlaying : .none
    }
    var canExpandActivity: Bool {
        requestedExpansionActivity != .none || connection.toast != nil
    }
    var connectionStatusNotification: NotchNotification { connection.notification }
    var hasActiveNotification: Bool { connectionStatusNotification != .none }
    /// True only while multiple enabled displays share the music surface. It
    /// lets an external pill use the same peek path without changing the
    /// single-display/simulated-notch policy.
    var allowsMultiDisplayDynamic = false
    /// Set from actual reconciled music targets, never from the preference
    /// label alone (a named/absent screen can fall back to physical hardware).
    var inlineLyricsDisplayEligible = false

    // Single source of geometry for rendering and input hit testing.
    var visibleSize: CGSize {
        presentationSize(geometry: notchGeometry, simulated: settings.forceSimulatedNotch)
    }

    func presentationSize(geometry: NotchGeometry, simulated: Bool) -> CGSize {
        let neutral = isLockNeutralGeometry
        let lockStage = isLockTransitioning || neutral || showsLockActivity
        let expandedForMetrics = expanded && !neutral
        let size = PresentationMetrics.stationarySize(geometry: geometry, simulated: simulated,
            expanded: expandedForMetrics ? .nowPlaying : .none,
            hasOutput: !lockStage && showsOutputVolume,
            notification: lockStage ? .none : connectionStatusNotification,
            liveActivity: showsLockActivity ? .locked
                : (neutral ? .none : ((connection.toast == nil && showsMusicActivity) ? .playing : .none)),
            quickPeek: (showsLockActivity || isLockTransitioning || neutral) ? .none
                : ((connection.toast == nil && ((!settings.musicPreferences.showLyrics && songPeek.visible) || reservesCompactLyricsSlot)) ? .playing : .none),
            tuning: .zero)
        if expandedForMetrics {
            return CGSize(width: size.width, height: size.height + expandedLyricsHeightAddition)
        }
        if !lockStage, !expandedForMetrics, reservesInlineLyricsSlot {
            return CGSize(width: size.width + inlineLyricsWidthAddition, height: size.height)
        }
        return size
    }
    var hoverScale: CGSize {
        guard !lockScreen.isSessionLocked, !isLockStage else { return CGSize(width: 1, height: 1) }
        return NotchHoverMetrics.scale(inside:isPointerInside, expanded:expanded)
    }
    var contour: NotchContour { visibleLayout.contour }

    var visibleLayout: NotchSurfaceLayout {
        let size = visibleSize
        let neutral = isLockNeutralGeometry
        let contour = NotchContour.stationary(geometry: notchGeometry, simulated: settings.forceSimulatedNotch,
                    expanded: expanded && !neutral, expandedCorners: presentation.usesExpandedCornerRadius && !neutral,
                    active: !neutral && (showsMusicActivity || showsLockActivity || connection.toast != nil),
                    visibleHeight: size.height)
        return NotchSurfaceLayout(size: size, contour: contour)
    }
    var sourceActivityHidden: Bool {
        settings.musicPreferences.hidesActivity(source:playbackSource.bundleIdentifier,frontmost:playbackSource.frontmostBundleIdentifier)
    }

    var showsMusicActivity: Bool {
        // During the bounded lock-collapse stage the normal music surface stays
        // visible while it shrinks; only after locking completes does the badge
        // replace it.
        (!lockScreen.isSessionLocked || isLockTransitioning)
            && !showsLockActivity
            && settings.nowPlayingEnabled && hasTrack && mediaIdle.visible && !sourceActivityHidden
    }
    var showsCompactWaveform: Bool { showsMusicActivity && !settings.musicPreferences.disableWaveform }
    var lyricsAvailable: Bool {
        settings.nowPlayingEnabled && settings.musicPreferences.showLyrics
            && showsMusicActivity && lyrics.hasTimedLyrics
    }
    private var compactLyricsVisible: Bool {
        lyricsAvailable && (!lockScreen.isSessionLocked || isLockTransitioning)
            && !expanded
            && settings.showNotch && !screenHidden && connection.toast == nil
    }
    var usesInlineLyrics: Bool {
        inlineLyricsDisplayEligible && !notchGeometry.hasPhysicalNotch
    }
    var showsInlineLyrics: Bool { compactLyricsVisible && usesInlineLyrics }
    /// The compact/inline lyric slot is a presentation geometry decision, not
    /// a content-availability decision. It stays reserved while the lyrics
    /// master switch is on and the ordinary music surface is visible, even if
    /// lyrics are loading, missing, failed or between lines. Content remains
    /// gated by `showsCompactLyrics` / `showsInlineLyrics`.
    private var compactLyricsSlotVisible: Bool {
        settings.nowPlayingEnabled && settings.musicPreferences.showLyrics
            && showsMusicActivity
            && (!lockScreen.isSessionLocked || isLockTransitioning)
            && !expanded
            && settings.showNotch && !screenHidden && connection.toast == nil
    }
    var reservesCompactLyricsSlot: Bool { compactLyricsSlotVisible && !usesInlineLyrics }
    var reservesInlineLyricsSlot: Bool { compactLyricsSlotVisible && usesInlineLyrics }
    var inlineLyricsWidthAddition: CGFloat { reservesInlineLyricsSlot ? 16 : 0 }
    var showsCompactLyrics: Bool { compactLyricsVisible && !usesInlineLyrics }
    var showsLyricsInExpanded: Bool { lyricsAvailable && settings.showNotch && !screenHidden }
    var currentLyricLine: LyricLine? {
        guard lyricsAvailable, let timeline = lyrics.timeline else { return nil }
        return timeline.line(at: progress.snapshot.lyrics.elapsed)
    }
    var lyricsAccentColor: NSColor {
        cover?.lyricAccent ?? NSColor.gray.withAlphaComponent(0.9)
    }
    var showsLockActivity: Bool { lockScreen.showsActivity }
    var isLockTransitioning: Bool { lockScreen.indicator.isLocking }
    var isLockNeutralGeometry: Bool { lockScreen.indicator.isNeutralGeometry }
    var isLockStage: Bool { lockScreen.indicator.phase != .hidden }
    var hasTrack: Bool { title != "暂无播放" && !title.isEmpty }
    var displayDevices: [AudioDevice] {
        connection.devices.sorted { $0.active && !$1.active }
    }
}
