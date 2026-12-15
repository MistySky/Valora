import AppKit
import SwiftUI
import ReferenceCore

/// The lock music card on its own. Shared by the real lock surface and the
/// `--lock-card-preview` inspection path, so what is checked there is exactly
/// what the lock shows.
struct LockMusicCard: View {
    let model: AppModel
    let settings: RevivalSettings
    @ObservedObject private var updates: PlaybackViewUpdates
    var active: Bool
    /// Whether the lock row is actually presenting. Kept separate from the
    /// desktop notch flag so the native lyrics clock has one clear owner.
    var lyricsActive: Bool = true
    @Binding var showsVolume: Bool
    /// White ink shared by the lock card materials.
    var palette: LockCardPalette = .standard
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    /// The row stays mounted while paused (user-confirmed: keep it expanded).
    /// It only disappears when the lyrics switch is off.
    private var showsLyricRow: Bool { settings.musicPreferences.showsLockScreenLyrics }

    init(model: AppModel, settings: RevivalSettings, active: Bool, lyricsActive: Bool = true,
         showsVolume: Binding<Bool>, palette: LockCardPalette = .standard) {
        self.model = model
        self.settings = settings
        self.updates = settings.lockCardUpdates
        self.active = active
        self.lyricsActive = lyricsActive
        self._showsVolume = showsVolume
        self.palette = palette
    }

    var body: some View {
        // Player first, then the optional lyric row, both inside one stack: the
        // glass is only a background and receives the exact content size, so the
        // visible frame grows downwards from the card's fixed top.
        VStack(spacing: 8) {
            MusicPlayerContent(model: model, settings: settings, width: 345,
                               compensatesForNotch: false, active: active,
                               translucent: true, palette: palette,
                               showsVolume: $showsVolume)
            // Paused keeps this row expanded. With no lyric timeline, or a gap
            // between lines, CompactLyricsView renders only the note, centered
            // (centersNoteWhenEmpty) instead of the left-aligned blank row.
            if showsLyricRow {
                LockLyricsRow(model: model, width: max(1, 345 - 36),
                              active: lyricsActive)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 14)
        .frame(width: 345)
        // ExpansionTiming.duration / a restrained bounce: the notch's compact
        // row grows and shrinks with this spring; a bare layout change looked
        // abrupt by comparison.
        .animation(reducedMotion ? .easeOut(duration: 0.12)
                   : .spring(duration: ExpansionTiming.duration, bounce: 0.2),
                   value: showsLyricRow)
        .foregroundStyle(palette.primary)
        .background {
            LockGlassSurface(intensity: settings.lockGlassIntensity)
        }
    }
}

/// Lock-card lyric row. Reuses the same native experiment renderer as the
/// desktop row when that experiment is compiled, with its own presentation
/// active flag; normal Release uses the shipped CompactLyricsView.
private struct LockLyricsRow: View {
    let model: AppModel
    let width: CGFloat
    let active: Bool

    var body: some View {
        #if VALORA_LYRICS_EXPERIMENT
        ExperimentalDesktopLyricsView(model: model, width: width, rowHeight: 32,
                                      centersNoteWhenEmpty: true,
                                      auditRole: "lock", active: active,
                                      transitionStrategy: .legacyTimer)
        #else
        CompactLyricsView(model: model, width: width,
                          centersNoteWhenEmpty: true, active: active)
        #endif
    }
}

struct LockMusicView: View {
    let model: AppModel
    let settings: RevivalSettings
    // The coordinator owns the hosting windows. A retained root or a copied
    // volume binding must not keep that entire session alive.
    private weak var coordinator: LockMusicCoordinator?
    @ObservedObject private var updates: PlaybackViewUpdates
    let volumeBinding: Binding<Bool>
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    init(model: AppModel, settings: RevivalSettings, coordinator: LockMusicCoordinator) {
        self.model = model
        self.settings = settings
        self.coordinator = coordinator
        self.updates = coordinator.cardUpdates
        self.volumeBinding = Binding(
            get: { [weak coordinator] in coordinator?.showsVolume ?? false },
            set: { [weak coordinator] in coordinator?.showsVolume = $0 })
    }

    private var card: some View {
        LockMusicCard(model: model, settings: settings,
                      active: coordinator?.appeared ?? false,
                      lyricsActive: coordinator?.lyricsActive ?? false,
                      showsVolume: volumeBinding)
    }

    var body: some View {
        let appeared = coordinator?.appeared ?? false
        let visible = coordinator?.visible ?? false
        VStack(spacing: 0) {
            if appeared {
                card
                    .transition(reducedMotion ? .opacity : .asymmetric(
                        // The original slides the lock card up from below; a
                        // scale-in from 25% read as a two-stage pop.
                        insertion: .modifier(active: LockSlideAndFade(offset: 32, opacity: 0),
                                             identity: LockSlideAndFade(offset: 0, opacity: 1)),
                        removal: .modifier(active: LockScaleAndFade(scale: 0.95, opacity: 0),
                                           identity: LockScaleAndFade(scale: 1, opacity: 1))))
                    .allowsHitTesting(visible)
            }
        }
        // Top-aligned inside a fixed-height panel: the card's top never moves,
        // content (volume bar, lyric row) extends downwards only.
        .frame(width: 385, height: LockMusicCoordinator.canvasHeight, alignment: .top)
        .animation(reducedMotion ? .easeOut(duration: 0.12)
                   : .spring(duration: 0.6, bounce: 0.3).delay(0.075),
                   value: appeared)
        .accessibilityHidden(!visible)
    }
}

private struct LockScaleAndFade: ViewModifier {
    var scale: CGFloat
    var opacity: Double
    func body(content: Content) -> some View {
        content.scaleEffect(scale, anchor: .center).opacity(opacity)
    }
}

/// Upward slide used when the lock card appears: the card rises from below the
/// notch instead of growing out of a small copy of itself.
private struct LockSlideAndFade: ViewModifier {
    var offset: CGFloat
    var opacity: Double
    func body(content: Content) -> some View {
        content.offset(y: offset).opacity(opacity)
    }
}
