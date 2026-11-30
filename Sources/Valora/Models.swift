import AppKit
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
    @Published var showNotch: Bool { didSet { save() } }
    @Published var hoverEnabled: Bool { didSet { save() } }
    @Published var nowPlayingEnabled: Bool { didSet { defaults.set(nowPlayingEnabled, forKey: "enableNowPlaying") } }
    @Published var hoverDelay: Double { didSet { save() } }
    @Published var hideWhenIdle: Bool { didSet { save() } }
    @Published var autoCollapse: Bool { didSet { save() } }
    @Published var forceSimulatedNotch: Bool { didSet { save() } }
    @Published var bluetoothEnabled: Bool { didSet { save() } }
    @Published var showRemainingTime: Bool { didSet { defaults.set(showRemainingTime, forKey: "showRemainingTime") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let values = defaults.dictionary(forKey: "referenceSettingsUI") ?? [:]
        musicPreferences = MusicPreferences(values: Self.sanitizedMusicValues(values))
        connectivityPreferences = ConnectivityPreferences(values: values)
        lockPreferences = LockMusicPreferences(values: values)
        lockGlassIntensity = LockGlassIntensity.normalized(values[LockGlassIntensity.key])
        codexUsageEnabled = values["enableCodexUsage"] as? Bool ?? false
        selectedDisplay = values["showOnDisplay"] as? String ?? "Main display"
        showNotch = defaults.object(forKey: "showNotch") as? Bool ?? true
        hoverEnabled = defaults.object(forKey: "hoverEnabled") as? Bool ?? false
        nowPlayingEnabled = defaults.object(forKey: "enableNowPlaying") as? Bool ?? true
        let rawHoverDelay = (values["hoverDelay"] as? NSNumber)?.doubleValue ?? 0
        hoverDelay = rawHoverDelay.isFinite ? min(1, max(0, rawHoverDelay)) : 0
        hideWhenIdle = defaults.object(forKey: "hideWhenIdle") as? Bool ?? false
        autoCollapse = defaults.object(forKey: "autoCollapse") as? Bool ?? true
        forceSimulatedNotch = defaults.bool(forKey: "forceSimulatedNotch")
        bluetoothEnabled = defaults.object(forKey: "bluetoothEnabled") as? Bool ?? false
        // 0x100348004 registers showRemainingTime with a true default.
        showRemainingTime = defaults.object(forKey: "showRemainingTime") as? Bool ?? true
        for name in [UserDefaults.didChangeNotification, Notification.Name("ValoraSettingsDraftChanged"),
                     SettingsDraft.lockGlassIntensityChanged] {
            preferenceObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadPreferences() }
            })
        }
    }

    var quickPeekEnabled: Bool { musicPreferences.quickPeekEnabled }
    var peekWhenSongChanges: Bool { musicPreferences.whenSongChanges }
    var peekDuration: Double { musicPreferences.peekDuration }

    /// Re-read the archived preference dictionary after a SettingsDraft edit.
    func reloadPreferences() {
        let values = defaults.dictionary(forKey: "referenceSettingsUI") ?? [:]
        let next = MusicPreferences(values: Self.sanitizedMusicValues(values))
        if next != musicPreferences { musicPreferences = next }
        let connection = ConnectivityPreferences(values: values)
        if connection != connectivityPreferences { connectivityPreferences = connection }
        let lock = LockMusicPreferences(values: values)
        if lock != lockPreferences { lockPreferences = lock }
        let intensity = LockGlassIntensity.normalized(values[LockGlassIntensity.key])
        if intensity != lockGlassIntensity { lockGlassIntensity = intensity }
        let quotaEnabled = values["enableCodexUsage"] as? Bool ?? false
        if codexUsageEnabled != quotaEnabled { codexUsageEnabled = quotaEnabled }
        let display = values["showOnDisplay"] as? String ?? "Main display"
        if display != selectedDisplay { selectedDisplay = display }
        let rawHoverDelay = (values["hoverDelay"] as? NSNumber)?.doubleValue ?? 0
        let nextHoverDelay = rawHoverDelay.isFinite ? min(1, max(0, rawHoverDelay)) : 0
        if nextHoverDelay != hoverDelay { hoverDelay = nextHoverDelay }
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

    private func save() {
        let d = defaults
        d.set(showNotch, forKey: "showNotch")
        d.set(hoverEnabled, forKey: "hoverEnabled")
        d.set(hoverDelay, forKey: "hoverDelay")
        d.set(hideWhenIdle, forKey: "hideWhenIdle")
        d.set(autoCollapse, forKey: "autoCollapse")
        d.set(forceSimulatedNotch, forKey: "forceSimulatedNotch")
        d.set(bluetoothEnabled, forKey: "bluetoothEnabled")
    }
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
    @Published var artwork: NSImage? {
        didSet {
            let result = ArtworkPalette.extract(artwork)
            artworkIdentity = result.identity
            artworkColors = result.colors
        }
    }
    @Published private(set) var artworkIdentity = ""
    @Published private(set) var artworkColors: [NSColor] = []
    @Published var duration: Double = 0
    /// The 4Hz playback anchor lives outside AppModel so a pure progress tick
    /// does not invalidate every view that observes the broad model.
    let progress = PlaybackProgress()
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
    @Published var source = "系统"
    @Published var mediaError: String?
    @Published var mediaBundleIdentifier = ""
    @Published var frontmostBundleIdentifier = ""
    @Published var mediaCanSeek = false
    @Published var mediaCanSkip = false
    @Published var mediaCanControl = false
    @Published var mediaRevisionIdentity = ""
    @Published var audioOutput = ""
    @Published var output = AudioOutputState()
    @Published var showsOutputVolume = false
    @Published var isPointerInside = false
    @Published var expandedShowsMonitor = false
    @Published var mediaIdle = MediaIdleState()
    @Published var compactMusicRetraction: UUID?
    @Published var songPeek = SongPeekState()
    /// Monotonic content revision for the native lyric adapter. It is not
    /// published separately; the existing lyrics publication already updates
    /// the owning view, and the revision must not create a second broadcast.
    private(set) var lyricsRevision: UInt64 = 0
    @Published var lyrics = LyricsDisplayState() {
        didSet {
            if oldValue != lyrics { lyricsRevision &+= 1 }
        }
    }
    @Published var devices: [AudioDevice] = []
    @Published var connectionToast: AudioDevice?
    @Published var connectionLowBattery = false
    @Published var isSessionLocked = false
    /// True while the real lock music card is on screen and would show lyrics.
    /// Lyrics demand is the notch OR this card, so a locked track change keeps
    /// requesting even though the desktop music surface is hidden.
    @Published var lockMusicCardVisible = false
    @Published var lockIndicator = LockIndicatorState()
    @Published var lockNotchMounted = false
    /// True only after the dedicated lock overlay is successfully attached to
    /// the owned presentation Space. Until then the primary notch stays visible
    /// as the known fallback.
    @Published var lockOverlayReady = false
    @Published var lockNotchGeometry: NotchGeometry?
    @Published var connectionArrivalGeneration = 0
    @Published var pinned = false
    @Published var previewMode = false
    @Published var notchGeometry = NotchGeometry.calculate(screenWidth:1728,safeAreaTop:32,auxiliaryLeftWidth:771.5,auxiliaryRightWidth:771.5,menuBarHeight:32,simulated:false)
    var nativeNotchSize: CGSize { notchGeometry.compact }
    @Published var codexUsage: CodexUsageProvider?
    var media: MediaController!
    var audio: AudioOutputController!
    var lyricsController: LyricsController?
    var bluetooth: ConnectivityController!
    /// Injected by AppDelegate; keeps the notch context menu on the existing
    /// settings window/controller instead of creating another UI.
    var showSettingsAction: (() -> Void)?
    var quitAction: (() -> Void)?
    var openMediaSourceAction: ((String) -> Void)?
    func openCurrentMediaSource() {
        guard settings.nowPlayingEnabled, hasTrack, !previewMode,
              !mediaBundleIdentifier.isEmpty else { return }
        openMediaSourceAction?(mediaBundleIdentifier)
    }
    /// Set by WindowCoordinator. The shared media controller reports a track
    /// change; the coordinator selects the interaction screen and forwards it.
    var trackChangedHandler: ((String?) -> Void)?
    /// While a media drag is active, panel activation must not steal it.
    private(set) var pointerInteractionActive = false
    func beginPointerInteraction() { pointerInteractionActive = true }
    func endPointerInteraction() { pointerInteractionActive = false }
    lazy var presenter = PresentationController(self)
    init(settings: RevivalSettings) { self.settings = settings }

    var expandedSize: CGSize { notchGeometry.expanded }
    // The expanded lyric row is 32pt tall with 8pt of player stack spacing.
    var expandedLyricsHeightAddition: CGFloat { showsLyricsInExpanded ? 40 : 0 }

    var hasIdleStatusLocation: Bool {
        return !notchGeometry.hasPhysicalNotch && !isSessionLocked && !isLockStage
            && (settings.codexUsageEnabled || settings.bluetoothEnabled)
    }

    var expandedQuotaSnapshot: CodexUsageSnapshot? {
        guard settings.codexUsageEnabled,
              let snapshot = codexUsage?.snapshot, snapshot.hasMonitorDetail else { return nil }
        return snapshot
    }

    var expandedMonitorDevice: AudioDevice? {
        guard settings.bluetoothEnabled else { return nil }
        return DeviceBatteryRow.connectedHeadphones(devices)
    }

    var hasExpandedMonitorContent: Bool {
        !isSessionLocked && !isLockStage && (expandedQuotaSnapshot != nil || expandedMonitorDevice != nil)
    }

    /// A newly exposed monitor-only notch can open while its first quota read is pending.
    var canOpenExpandedMonitor: Bool {
        if hasExpandedMonitorContent { return true }
        guard !isSessionLocked, !isLockStage, settings.codexUsageEnabled else { return false }
        guard let snapshot = codexUsage?.snapshot else { return true }
        return snapshot.status == .loading || (snapshot.status == .unavailable && snapshot.message == nil)
    }

    var requestedExpansionActivity: ExpandedActivity {
        settings.nowPlayingEnabled && hasTrack ? .nowPlaying : .none
    }
    var canExpandActivity: Bool {
        requestedExpansionActivity != .none || connectionToast != nil
    }
    var connectionStatusNotification: NotchNotification {
        guard connectionToast != nil else { return .none }
        return connectionLowBattery ? .lowAirPodsBattery : .connectedAirPods
    }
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
                : (neutral ? .none : ((connectionToast == nil && showsMusicActivity) ? .playing : .none)),
            quickPeek: (showsLockActivity || isLockTransitioning || neutral) ? .none
                : ((connectionToast == nil && ((!settings.musicPreferences.showLyrics && songPeek.visible) || reservesCompactLyricsSlot)) ? .playing : .none),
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
        guard !isSessionLocked, !isLockStage else { return CGSize(width: 1, height: 1) }
        return NotchHoverMetrics.scale(inside:isPointerInside, expanded:expanded)
    }
    var contour: NotchContour {
        let neutral = isLockNeutralGeometry
        return .stationary(geometry: notchGeometry, simulated: settings.forceSimulatedNotch,
                    expanded: expanded && !neutral, expandedCorners: presentation.usesExpandedCornerRadius && !neutral,
                    active: !neutral && (showsMusicActivity || showsLockActivity || connectionToast != nil),
                    visibleHeight: visibleSize.height)
    }
    var sourceActivityHidden: Bool {
        settings.musicPreferences.hidesActivity(source:mediaBundleIdentifier,frontmost:frontmostBundleIdentifier)
    }

    var showsMusicActivity: Bool {
        // During the bounded lock-collapse stage the normal music surface stays
        // visible while it shrinks; only after locking completes does the badge
        // replace it.
        (!isSessionLocked || isLockTransitioning)
            && !showsLockActivity
            && settings.nowPlayingEnabled && hasTrack && mediaIdle.visible && !sourceActivityHidden
    }
    var showsCompactWaveform: Bool { showsMusicActivity && !settings.musicPreferences.disableWaveform }
    var lyricsAvailable: Bool {
        settings.nowPlayingEnabled && settings.musicPreferences.showLyrics
            && showsMusicActivity && lyrics.hasTimedLyrics
    }
    private var compactLyricsVisible: Bool {
        lyricsAvailable && (!isSessionLocked || isLockTransitioning)
            && !expanded
            && settings.showNotch && !screenHidden && connectionToast == nil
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
            && (!isSessionLocked || isLockTransitioning)
            && !expanded
            && settings.showNotch && !screenHidden && connectionToast == nil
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
        guard let color = artworkColors.first else { return NSColor.gray.withAlphaComponent(0.9) }
        let lum = ArtworkPalette.luminance(color)
        if lum < 0.22 {
            return NSColor(srgbRed: min(1, color.redComponent + 0.28),
                           green: min(1, color.greenComponent + 0.28),
                           blue: min(1, color.blueComponent + 0.28), alpha: 1)
        }
        return color
    }
    var showsLockActivity: Bool {
        (lockNotchMounted || lockOverlayReady) && lockIndicator.showsBadge
    }
    var isLockTransitioning: Bool { lockIndicator.isLocking }
    var isLockNeutralGeometry: Bool { lockIndicator.isNeutralGeometry }
    var isLockStage: Bool { lockIndicator.phase != .hidden }
    var hasTrack: Bool { title != "暂无播放" && !title.isEmpty }
    var displayDevices: [AudioDevice] {
        devices.sorted { $0.active && !$1.active }
    }
}
