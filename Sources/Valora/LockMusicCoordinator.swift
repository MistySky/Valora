import AppKit
import Combine
import Foundation
import NativeBridge
import ReferenceCore
import SwiftUI

@MainActor
protocol LockSoundPlaying: AnyObject {
    func playLock()
    func playUnlock()
    func stop()
}

@MainActor
final class AppKitLockSound: LockSoundPlaying {
    private var current: NSSound?
    func playLock() { play(named: "lock") }
    func playUnlock() { play(named: "unlock") }
    func stop() { current?.stop(); current = nil }
    private func play(named name: String) {
        stop()
        guard let url = Bundle.main.url(forResource: name, withExtension: "caf", subdirectory: "Sounds"),
              let sound = NSSound(contentsOf: url, byReference: true) else { return }
        current = sound
        sound.play()
    }
}

@MainActor
protocol LockPresentationSpace: AnyObject {
    func attachWindowNumber(_ number: Int) -> Bool
    func detachWindowNumber(_ number: Int)
    func windowSpaceIDs(_ number: Int) -> [NSNumber]?
    func migrateWindowNumberToOwnedSpace(_ number: Int) -> Bool
    /// Move the window into the owned Space only. The default keeps the previous
    /// add-only meaning for injected fakes; production forwards to the native
    /// exclusive migration that reports the real captured memberships.
    func migrateWindowNumberExclusively(_ number: Int) -> [String: Any]
    var spaceID: UInt64 { get }
    func diagnostic() -> [AnyHashable: Any]
}
extension LockPresentationSpace {
    func migrateWindowNumberExclusively(_ number: Int) -> [String: Any] {
        ["ok": migrateWindowNumberToOwnedSpace(number), "reason": "default-migration"]
    }
}
extension ARLockPresentationSpace: LockPresentationSpace {
    func migrateWindowNumberToOwnedSpace(_ number: Int) -> Bool {
        ARLockSpaceMigrateWindow(self, number)
    }
    func migrateWindowNumberExclusively(_ number: Int) -> [String: Any] {
        ARLockSpaceMigrateWindowExclusive(self, number)
    }
    var spaceID: UInt64 { ARLockSpaceOwnedID(self) }
}

/// Selected lock-screen music/device experience. All native-facing resources
/// (windows, notifications, Space, sound and scheduler) are injected seams so
/// isolated tests never create a real panel, register a system observer, create
/// a Space, play a sound or wait ten minutes.
@MainActor
final class LockMusicCoordinator: ObservableObject {
    /// Host window height: the card's tallest state plus transition room. The
    /// window keeps this size in every state so its top edge cannot move.
    static let canvasHeight: CGFloat = CGFloat(LockCardLayout.canvasHeight)

    unowned let model: AppModel
    private let windowFactory: any LockPresentationWindowFactory
    private let overlayWindowFactory: any LockPresentationWindowFactory
    private let overlayFrameProvider: (@MainActor () -> CGRect?)?
    private let displayProvider: @MainActor () -> [DisplayDescriptor]
    private var targetDisplay: DisplayDescriptor?
    /// Extra lock screens share this coordinator's one session, media source and
    /// animation driver. Their windows exist only for the active lock session.
    private var additionalScreens: [String: LockScreenWindows] = [:]
    private let spaceFactory: () -> (any LockPresentationSpace)?
    private let eventSource: any LockSystemEventSource
    private let scheduler: any LockScheduling
    private let collapsePresentation: (@escaping () -> Void) -> Void
    private let geometryAnimator: any NotchRetractionAnimating
    private let clock: () -> TimeInterval
    private let notchWindowProvider: @MainActor () -> (any LockNotchWindow)?
    private let notchWindowUpdates: AnyPublisher<Int?, Never>
    private let sound: any LockSoundPlaying
    private let usePresentationSpace: Bool
    private let sessionLocked: () -> Bool

    private(set) var panel: (any LockPresentationWindow)!
    private(set) var informationPanel: (any LockPresentationWindow)!
    /// Published explicitly: LockInformationView reads this property and must
    /// repaint when nil→device, battery/model changes or device→nil happens.
    @Published private(set) var informationAirPods: AudioDevice?
    @Published private(set) var visible = false
    @Published private(set) var appeared = false
    /// Independent lock-row presentation state: true through the card's
    /// entrance/exit, false only after the panel is actually removed.
    @Published private(set) var lyricsActive = false
    @Published var showsVolume = false

    // The two windows have independent lifetimes and content. Battery
    // updates don't affect the player, and its entrance doesn't change ink.
    private(set) lazy var informationUpdates = PlaybackViewUpdates($informationAirPods.viewUpdates())
    private(set) lazy var cardUpdates = PlaybackViewUpdates(
        $visible.viewUpdates(), $appeared.viewUpdates(), $lyricsActive.viewUpdates(), $showsVolume.viewUpdates()
    )

    private var state = LockMusicState()
    private var lockSpace: (any LockPresentationSpace)?
    private var notchSurface: LockNotchSurface?
    private var sleeping = false
    private var lastLocked: Bool?
    private var lastInformationIdentity: String?
    private var deadlineTask: (any LockScheduledTask)?
    private var hideTask: (any LockScheduledTask)?
    private var appearanceTask: (any LockScheduledTask)?
    private var unlockTask: (any LockScheduledTask)?
    private var neutralTask: (any LockScheduledTask)?
    private var subscriptions = Set<AnyCancellable>()
    private var desktopRefreshPending = false
    private var started = false
    private var sessionEpoch: UInt64 = 0

    init(_ model: AppModel,
         notchWindowProvider: @escaping @MainActor () -> (any LockNotchWindow)? = { nil },
         notchWindowUpdates: AnyPublisher<Int?, Never> = Empty<Int?, Never>(completeImmediately: false).eraseToAnyPublisher(),
         windowFactory: any LockPresentationWindowFactory = LockAppKitWindowFactory(),
         overlayWindowFactory: any LockPresentationWindowFactory = LockNotchOverlayWindowFactory(),
         overlayFrameProvider: (@MainActor () -> CGRect?)? = nil,
         displayProvider: @escaping @MainActor () -> [DisplayDescriptor] = { LockDisplayPolicy.availableDisplays() },
         usePresentationSpace: Bool = true,
         spaceFactory: @escaping () -> (any LockPresentationSpace)? = {
             ARLockPresentationSpace.create()
         },
         eventSource: any LockSystemEventSource = LockAppKitEventSource(),
         scheduler: any LockScheduling = LockAsyncScheduler(),
         collapsePresentation: ((@escaping () -> Void) -> Void)? = nil,
         geometryAnimator: any NotchRetractionAnimating = SwiftUINotchRetractionAnimator(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         sessionLocked: @escaping () -> Bool = {
             (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
         },
         sound: any LockSoundPlaying = AppKitLockSound()) {
        self.model = model
        self.notchWindowProvider = notchWindowProvider
        self.notchWindowUpdates = notchWindowUpdates
        self.windowFactory = windowFactory
        self.overlayWindowFactory = overlayWindowFactory
        self.overlayFrameProvider = overlayFrameProvider
        self.displayProvider = displayProvider
        self.usePresentationSpace = usePresentationSpace
        self.spaceFactory = spaceFactory
        self.eventSource = eventSource
        self.scheduler = scheduler
        self.collapsePresentation = collapsePresentation ?? { completion in
            model.presenter.collapse(completion: completion)
        }
        self.geometryAnimator = geometryAnimator
        self.clock = clock
        self.sessionLocked = sessionLocked
        self.sound = sound
    }

    var enabled: Bool { started }
    private func isCurrent(_ epoch: UInt64) -> Bool { started && epoch == sessionEpoch }
    func setEnabled(_ enabled: Bool) {
        if enabled { startIfNeeded() } else { stop() }
    }

    private func startIfNeeded() {
        guard !started, model.settings.lockPreferences.enabled else { return }
        started = true
        sessionEpoch &+= 1
        let epoch = sessionEpoch
        state = LockMusicState()
        sleeping = false
        lastLocked = nil
        lastInformationIdentity = nil
        showsVolume = false
        createPanels()
        bindModel(epoch: epoch)
        wireEvents(epoch: epoch)
        eventSource.start()
        let locked = sessionLocked()
        lastLocked = locked
        model.lockScreen.isSessionLocked = locked
        var indicator = model.lockScreen.indicator
        if locked { indicator.forceLocked() } else { indicator.forceHidden() }
        model.lockScreen.indicator = indicator
        // Preserve early placement of the active lock surfaces on a locked launch.
        if locked { place() }
        refresh(epoch: epoch)
    }

    private func createPanels() {
        (panel, informationPanel) = makeCardWindows()
        if usePresentationSpace { lockSpace = spaceFactory() }
        notchSurface = LockNotchSurface(
            model: model, overlayWindowFactory: overlayWindowFactory,
            notchWindowProvider: notchWindowProvider,
            displayFrame: { [weak self] in self?.lockDisplayFrame },
            scheduler: scheduler, lockSpace: lockSpace, usePresentationSpace: usePresentationSpace)
        applySharingType()
    }

    private func makeCardWindows() -> (any LockPresentationWindow, any LockPresentationWindow) {
        let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        let music = windowFactory.makeWindow(size: CGSize(width: 385, height: Self.canvasHeight),
                                             level: level, ignoresMouseEvents: false)
        music.setRootView(AnyView(LockMusicView(model: model, settings: model.settings, coordinator: self)))
        let information = windowFactory.makeWindow(size: CGSize(width: 360, height: 94),
                                                   level: level, ignoresMouseEvents: true)
        information.setRootView(AnyView(LockInformationView(coordinator: self)))
        return (music, information)
    }

    private var musicWindows: [any LockPresentationWindow] {
        [panel].compactMap { $0 } + additionalScreens.values.map(\.music)
    }

    private var informationWindows: [any LockPresentationWindow] {
        [informationPanel].compactMap { $0 } + additionalScreens.values.map(\.information)
    }

    private func hideMusicWindows() {
        for window in musicWindows {
            window.orderOut()
            lockSpace?.detachWindowNumber(window.windowNumber)
        }
    }

    private func bindModel(epoch: UInt64) {
        model.settings.$hideFromScreenCapture.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(epoch) else { return }
                self.applySharingType()
            }
        }.store(in: &subscriptions)
        Publishers.MergeMany(
            model.$playing.map { _ in () }.eraseToAnyPublisher(),
            model.$title.map { _ in () }.eraseToAnyPublisher(),
            model.$artist.map { _ in () }.eraseToAnyPublisher(),
            model.$album.map { _ in () }.eraseToAnyPublisher(),
            model.connection.$devices.map { _ in () }.eraseToAnyPublisher(),
            model.playbackSource.$bundleIdentifier.map { _ in () }.eraseToAnyPublisher(),
            model.settings.$nowPlayingEnabled.map { _ in () }.eraseToAnyPublisher(),
            model.settings.$bluetoothEnabled.map { _ in () }.eraseToAnyPublisher(),
            model.settings.$lockPreferences.map { _ in () }.eraseToAnyPublisher(),
            model.settings.$musicPreferences.map { _ in () }.eraseToAnyPublisher()
        ).sink { [weak self] _ in
            guard let self, self.isCurrent(epoch) else { return }
            // Only merge on a settled desktop. During startup and lock transitions
            // each notification can retry a card that failed to attach to its Space.
            let desktop = self.lastLocked == false && !self.sleeping && !self.model.lockScreen.isSessionLocked
                && self.model.lockScreen.indicator.phase == .hidden
            if desktop {
                guard !self.desktopRefreshPending else { return }
                self.desktopRefreshPending = true
            }
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(epoch) else { return }
                if desktop { self.desktopRefreshPending = false }
                self.refresh(epoch: epoch)
            }
        }.store(in: &subscriptions)
        notchWindowUpdates.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh(epoch: epoch) }
        }.store(in: &subscriptions)
    }

    private func wireEvents(epoch: UInt64) {
        eventSource.onLocked = { [weak self] locked in
            self?.receiveLocked(locked, epoch: epoch)
        }
        eventSource.onSleep = { [weak self] in
            self?.receiveSleep(epoch: epoch)
        }
        eventSource.onWake = { [weak self] in
            self?.receiveWake(epoch: epoch)
        }
        eventSource.onScreensChanged = { [weak self] in
            self?.receiveScreensChanged(epoch: epoch)
        }
    }

    private func receiveLocked(_ value: Bool, epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        NotchWindowDiagnostic.shared.recordSystemEvent(locked: value,
            phase: String(describing: model.lockScreen.indicator.phase))
        let changed = lastLocked != value
        lastLocked = value
        if changed, value { notchSurface?.allowOverlayRetry() }
        if changed {
            let preferences = model.settings.lockPreferences
            if value, preferences.soundOnLock { sound.playLock() }
            if !value, preferences.soundOnUnlock { sound.playUnlock() }
        }

        guard value else {
            beginUnlock(epoch: epoch)
            return
        }

        // A relock while the open glyph is still visible should return to the
        // settled badge directly; normal content has already been removed.
        if model.lockScreen.indicator.phase == .unlocking || model.lockScreen.indicator.phase == .restoring {
            unlockTask?.cancel(); unlockTask = nil
            neutralTask?.cancel(); neutralTask = nil
            var indicator = model.lockScreen.indicator
            indicator.forceLocked()
            model.lockScreen.indicator = indicator
            model.lockScreen.isSessionLocked = true
            refresh(epoch: epoch)
            return
        }

        // Lock: keep ordinary music on screen while the existing presentation
        // collapse shrinks it. The badge is committed only after that bounded
        // collapse completes. No expanded/peek height survives into the badge.
        var indicator = model.lockScreen.indicator
        model.lockScreen.isSessionLocked = true
        if indicator.phase == .locked || indicator.phase == .locking
            || indicator.phase == .neutralizing { return }
        let token = indicator.beginLocking()
        model.lockScreen.indicator = indicator
        model.presenter.cancelPeek()
        unlockTask?.cancel(); unlockTask = nil
        let complete: () -> Void = { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            let current = self.model.lockScreen.indicator
            guard current.phase == .locking, current.generation == token else { return }
            // The production collapsed-player completion can be synchronous
            // for compact music. Defer the neutral geometry to the next run
            // loop so the actual locking phase is observable and so the compact
            // side wings are retracted by a real stage rather than an enum jump.
            self.neutralTask?.cancel()
            self.neutralTask = self.scheduler.schedule(after: 0) { [weak self] in
                guard let self, self.isCurrent(epoch) else { return }
                var neutral = self.model.lockScreen.indicator
                guard neutral.phase == .locking, neutral.generation == token else { return }
                guard neutral.beginNeutralizing() != 0 else { return }
                let neutralToken = neutral.generation
                self.neutralTask = nil
                self.geometryAnimator.animate({ [weak self] in
                    guard let self, self.isCurrent(epoch) else { return }
                    self.model.lockScreen.indicator = neutral
                    self.refresh(epoch: epoch)
                }, completion: { [weak self] in
                    guard let self, self.isCurrent(epoch) else { return }
                    var locked = self.model.lockScreen.indicator
                    guard locked.completeLocking(token: neutralToken) else { return }
                    withAnimation(CompactNotchMotion.appearance) {
                        self.model.lockScreen.indicator = locked
                        self.refresh(epoch: epoch)
                    }
                })
            }
        }
        // If already collapsed this runs synchronously; otherwise the existing
        // PresentationController completion (or the isolated test seam) owns
        // the collapse sequence.
        collapsePresentation(complete)
    }

    private func beginUnlock(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        switch model.lockScreen.indicator.phase {
        case .locking, .neutralizing:
            // An early unlock cancels the pending collapse and badge. The
            // existing generation checks still reject their late completions.
            neutralTask?.cancel(); neutralTask = nil
            var indicator = model.lockScreen.indicator
            indicator.forceHidden()
            model.lockScreen.indicator = indicator
            model.lockScreen.isSessionLocked = false
            removeUnlockCard(epoch: epoch)
        case .locked:
            var indicator = model.lockScreen.indicator
            let token = indicator.beginUnlocking()
            model.lockScreen.indicator = indicator
            // The login-only music card is a hard boundary: remove/detach it
            // immediately while the notch badge remains for the unlock glyph.
            removeUnlockCard(epoch: epoch)
            unlockTask?.cancel()
            unlockTask = scheduler.schedule(after: 0.8) { [weak self] in
                guard let self, self.isCurrent(epoch) else { return }
                var current = self.model.lockScreen.indicator
                guard current.finishUnlockToRestoring(token: token) else { return }
                // Keep the actual session locked and music blocked while the
                // badge retracts to the neutral base notch.
                self.unlockTask = nil
                self.neutralTask?.cancel()
                let restoreToken = current.generation
                self.geometryAnimator.animate({ [weak self] in
                    guard let self, self.isCurrent(epoch) else { return }
                    self.model.lockScreen.indicator = current
                    self.refresh(epoch: epoch)
                }, completion: { [weak self] in
                    guard let self, self.isCurrent(epoch) else { return }
                    var restored = self.model.lockScreen.indicator
                    guard restored.finishRestoring(token: restoreToken) else { return }
                    withAnimation(CompactNotchMotion.appearance) {
                        self.model.lockScreen.indicator = restored
                        self.model.lockScreen.isSessionLocked = false
                        self.refresh(epoch: epoch)
                    }
                })
            }
        case .unlocking:
            // Duplicate unlock notification: preserve the already-running
            // staged animation rather than restarting it.
            break
        case .restoring:
            // Keep the short restore completion; do not reintroduce a lock.
            break
        case .hidden:
            // An unlock during sleep may arrive while the badge is hidden.
            // Reconcile the actual session flag without replaying a lock edge.
            model.lockScreen.isSessionLocked = false
            refresh(epoch: epoch)
        }
    }

    private func removeUnlockCard(epoch: UInt64) {
        cancelHideAndAppearance()
        visible = false
        appeared = false
        lyricsActive = false
        showsVolume = false
        hideMusicWindows()
        refresh(epoch: epoch)
    }

    private func receiveSleep(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        var indicator = model.lockScreen.indicator
        indicator.forceHidden()
        model.lockScreen.indicator = indicator
        sleeping = true
        unlockTask?.cancel(); unlockTask = nil
        neutralTask?.cancel(); neutralTask = nil
        notchSurface?.releaseOverlay()
        refresh(epoch: epoch)
    }

    private func receiveWake(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        sleeping = false
        notchSurface?.allowOverlayRetry()
        // Wake is reconciliation, not a replay of the animated lock edge.
        model.lockScreen.isSessionLocked = lastLocked == true
        var indicator = model.lockScreen.indicator
        if lastLocked == true { indicator.forceLocked() } else { indicator.forceHidden() }
        model.lockScreen.indicator = indicator
        refresh(epoch: epoch)
    }

    private func receiveScreensChanged(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        notchSurface?.allowOverlayRetry()
        for screen in additionalScreens.values { screen.failedOverlayFrame = nil }
        refresh(epoch: epoch)
    }

    /// Kept for narrow compatibility with existing callers/tests that inject a
    /// lock edge directly. Notification delivery always uses receiveLocked with
    /// its captured epoch instead.
    func setLocked(_ value: Bool) {
        receiveLocked(value, epoch: sessionEpoch)
    }

    func refresh() { refresh(epoch: sessionEpoch) }

    private func refresh(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        let preferences = model.settings.lockPreferences
        let now = clock()
        let previous = state.generation
        var musicPreferences = preferences
        musicPreferences.musicEnabled = model.settings.nowPlayingEnabled
        // The music card belongs to the settled locked stage only; during
        // locking/unlocking/restoring the normal or badge surface owns the
        // transition and must not be covered by a stale lock-only card.
        state.update(locked: model.lockScreen.isSessionLocked && model.lockScreen.indicator.phase == .locked,
                     sleeping: sleeping,
                     hasTrack: model.hasTrack, playing: model.playing,
                     identity: model.playbackSource.bundleIdentifier + "\u{0}" + model.title + "\u{0}" + model.artist + "\u{0}" + model.album,
                     preferences: musicPreferences, now: now)
        place()
        notchSurface?.sync()
        refreshInformation()
        if previous != state.generation {
            deadlineTask?.cancel()
            deadlineTask = nil
            if let deadline = state.deadline {
                let token = state.generation
                deadlineTask = scheduler.schedule(after: max(0, deadline - now)) { [weak self] in
                    guard let self, self.isCurrent(epoch) else { return }
                    self.state.expire(token: token, now: self.clock())
                    self.applyVisibility(epoch: epoch)
                }
            }
        }
        applyVisibility(epoch: epoch)
    }

    private func refreshInformation() {
        guard started else { return }
        let preferences = model.settings.lockPreferences
        let eligible = lockDisplayFrame != nil && model.lockScreen.isSessionLocked && model.lockScreen.indicator.phase == .locked
            && preferences.enabled
        // The device module's own switch is the only source. When it is off the
        // cached device list is not consulted at all, so the lock card cannot
        // keep showing a stale AirPods entry.
        let next = (eligible && model.settings.bluetoothEnabled)
            ? model.displayDevices.first(where: { $0.isAirPods }) : nil
        if next != informationAirPods { informationAirPods = next }
        let wanted = eligible && !sleeping && next != nil
        let identity = next.map { $0.id + "\u{0}" + $0.name + "\u{0}" + $0.modelUID + "\u{0}" + ($0.battery.map(String.init) ?? "") }
        let changed = identity != lastInformationIdentity
        lastInformationIdentity = identity
        for window in informationWindows {
            if wanted, !usePresentationSpace || lockSpace?.attachWindowNumber(window.windowNumber) == true {
                if changed || !window.isVisible { window.orderFrontRegardless() }
            } else if window.isVisible || window === informationPanel {
                window.orderOut()
                lockSpace?.detachWindowNumber(window.windowNumber)
            }
        }
    }

    private func applySharingType() {
        let type: NSWindow.SharingType = model.settings.hideFromScreenCapture ? .none : .readOnly
        for window in musicWindows + informationWindows { window.setSharingType(type) }
    }

    private func place() {
        let targets = LockDisplayPolicy.targets(from: displayProvider(), preference: model.settings.lockPreferences.display)
        let target = targets.first
        targetDisplay = target
        let geometry = target.map {
            LockDisplayPolicy.geometry(for: $0, simulated: model.settings.forceSimulatedNotch)
        }
        if model.lockScreen.notchGeometry != geometry { model.lockScreen.notchGeometry = geometry }
        let showAdditional = model.lockScreen.isSessionLocked && !sleeping && model.lockScreen.indicator.phase != .hidden
            && model.lockScreen.indicator.phase != .locking
        reconcileAdditionalScreens(showAdditional ? Array(targets.dropFirst()) : [])
        guard let frame = lockDisplayFrame, panel != nil else {
            panel?.orderOut()
            informationPanel?.orderOut()
            notchSurface?.releaseOverlay()
            return
        }
        positionCards(music: panel, information: informationPanel, frame: frame, builtIn: target?.isBuiltIn ?? false)
    }

    private func reconcileAdditionalScreens(_ displays: [DisplayDescriptor]) {
        if displays.isEmpty && additionalScreens.isEmpty { return }
        let wanted = Set(displays.map(\.id))
        for id in additionalScreens.keys.filter({ !wanted.contains($0) }) {
            additionalScreens.removeValue(forKey: id)?.close(in: lockSpace)
        }
        for display in displays {
            let geometry = LockDisplayPolicy.geometry(for: display, simulated: model.settings.forceSimulatedNotch)
            let screen: LockScreenWindows
            if let current = additionalScreens[display.id] {
                screen = current
                if current.geometry != geometry { current.geometry = geometry }
            } else {
                let (music, information) = makeCardWindows()
                screen = LockScreenWindows(music: music, information: information, geometry: geometry)
                additionalScreens[display.id] = screen
                let sharing: NSWindow.SharingType = model.settings.hideFromScreenCapture ? .none : .readOnly
                music.setSharingType(sharing)
                information.setSharingType(sharing)
            }
            positionCards(music: screen.music, information: screen.information, frame: display.frame, builtIn: display.isBuiltIn)
            placeAdditionalOverlay(screen, frame: display.frame)
        }
    }

    private func placeAdditionalOverlay(_ screen: LockScreenWindows, frame: CGRect) {
        if let overlay = screen.overlay {
            let origin = NotchDisplayLayout.canvas(on: frame).origin
            if overlay.frame.origin != origin { overlay.setFrameOrigin(origin) }
            return
        }
        guard let lockSpace, screen.failedOverlayFrame != frame else { return }
        let contents = AdditionalLockNotch(model: model, screen: screen)
        let (window, migration) = overlayWindowFactory.prepareLockOverlay(frame: frame, contents: AnyView(contents), space: lockSpace)
        let exclusive = migration["ok"] as? Bool == true
        guard exclusive || lockSpace.attachWindowNumber(window.windowNumber) else {
            screen.failedOverlayFrame = frame
            window.orderOut()
            lockSpace.detachWindowNumber(window.windowNumber)
            window.clearRootView()
            window.close()
            return
        }
        screen.overlay = window
        window.setAlphaValue(1)
        window.orderFrontRegardless()
        if exclusive {
            screen.compositingCheck = scheduler.schedule(after: 0.25) { [weak self, weak screen] in
                guard let screen, let overlay = screen.overlay, let space = self?.lockSpace,
                      NotchWindowDiagnostic.isWindowComposited(overlay.windowNumber) == false else { return }
                space.detachWindowNumber(overlay.windowNumber)
                if !space.attachWindowNumber(overlay.windowNumber) {
                    screen.failedOverlayFrame = frame
                    overlay.orderOut()
                    overlay.clearRootView()
                    overlay.close()
                    screen.overlay = nil
                }
            }
        }
    }

    private func positionCards(music: any LockPresentationWindow, information: any LockPresentationWindow,
                               frame: CGRect, builtIn: Bool) {
        let informationOrigin = NSPoint(x: frame.midX - 180,
                                        y: frame.maxY - frame.height * 0.265 - 94)
        if information.frame.origin != informationOrigin {
            information.setFrameOrigin(informationOrigin)
        }
        // Fixed top edge from the shared layout model: the host window keeps its
        // size, so the card's top and all existing content stay put while the
        // optional volume/lyrics blocks extend it downwards.
        //
        // The external/clamshell reserve must be decided here, from the real
        // selected target: an unknown target reserves too (safer than silently
        // using the built-in anchor on a screen we could not identify).
        let layout = LockCardLayout(screenMinY: frame.minY,
                                    screenHeight: frame.height,
                                    verticalOffset: model.settings.lockPreferences.offset,
                                    reserveFullExpansion: !builtIn,
                                    showsLockLyrics: model.settings.musicPreferences.showsLockScreenLyrics)
        let musicOrigin = NSPoint(x: frame.midX - 192.5, y: CGFloat(layout.panelOriginY))
        // Compare the real frame, so a WindowServer/Space move is still
        // corrected on refresh instead of being hidden by a cached target.
        if music.frame.origin != musicOrigin { music.setFrameOrigin(musicOrigin) }
    }

    private var lockDisplayFrame: CGRect? {
        if let overlayFrameProvider { return overlayFrameProvider() }
        return targetDisplay?.frame
    }

    /// The desired card can outlive its display or fail to attach to the lock
    /// Space. Only an ordered card needs lyrics and the visible progress cadence.
    private func updateCardDemand() {
        let needed = state.visible && (panel.isVisible || additionalScreens.values.contains { $0.music.isVisible })
        if model.lockScreen.musicCardVisible != needed { model.lockScreen.musicCardVisible = needed }
        // A display can disappear and return without a new entrance. During a
        // normal exit, appeared is already false and the hide task owns the row.
        if appeared, lyricsActive != needed { lyricsActive = needed }
    }

    private func applyVisibility(epoch: UInt64) {
        guard isCurrent(epoch) else { return }
        let next = state.visible
        defer { updateCardDemand() }
        guard next != visible else {
            if next, !panel.isVisible || additionalScreens.values.contains(where: { !$0.music.isVisible }) {
                present(onlyHidden: true)
                if !appeared, appearanceTask == nil { scheduleAppearance(epoch: epoch) }
            }
            return
        }
        hideTask?.cancel()
        hideTask = nil
        if next {
            showsVolume = false
            appearanceTask?.cancel()
            appeared = false
            lyricsActive = false
            present()
            visible = true
            scheduleAppearance(epoch: epoch)
        } else {
            appearanceTask?.cancel()
            appearanceTask = nil
            appeared = false
            visible = false
            hideTask = scheduler.schedule(after: 0.85) { [weak self] in
                guard let self, self.isCurrent(epoch), !self.visible else { return }
                self.hideMusicWindows()
                self.showsVolume = false
                self.lyricsActive = false
            }
        }
    }

    private func scheduleAppearance(epoch: UInt64) {
        appearanceTask = scheduler.schedule(after: 0.032) { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            self.appearanceTask = nil
            guard self.state.visible, self.model.lockScreen.isSessionLocked else { return }
            self.updateCardDemand()
            guard self.model.lockScreen.musicCardVisible else { return }
            self.appeared = true
            self.lyricsActive = true
        }
    }

    private func present(onlyHidden: Bool = false) {
        guard state.visible, model.lockScreen.isSessionLocked, !sleeping, lockDisplayFrame != nil else { return }
        for window in musicWindows where !onlyHidden || !window.isVisible {
            guard !usePresentationSpace || lockSpace?.attachWindowNumber(window.windowNumber) == true else {
                window.orderOut()
                continue
            }
            window.orderFrontRegardless()
        }
        // Ordering the cards preserves keyboard focus in the login window.
    }

    private func cancelHideAndAppearance() {
        hideTask?.cancel(); hideTask = nil
        appearanceTask?.cancel(); appearanceTask = nil
    }

    private func cancelSessionWork() {
        eventSource.onLocked = nil
        eventSource.onSleep = nil
        eventSource.onWake = nil
        eventSource.onScreensChanged = nil
        eventSource.stop()
        deadlineTask?.cancel(); deadlineTask = nil
        cancelHideAndAppearance()
        unlockTask?.cancel(); unlockTask = nil
        neutralTask?.cancel(); neutralTask = nil
        notchSurface?.retireChecks()
        subscriptions.removeAll()
        desktopRefreshPending = false
    }

    private func closeWindow(_ window: (any LockPresentationWindow)?) {
        guard let window else { return }
        window.orderOut()
        lockSpace?.detachWindowNumber(window.windowNumber)
        window.clearRootView()
        window.close()
    }

    func stop() {
        guard started else { return }
        started = false
        sessionEpoch &+= 1
        cancelSessionWork()
        state.hide()
        sleeping = false
        lastLocked = nil
        lastInformationIdentity = nil
        informationAirPods = nil
        sound.stop()
        reconcileAdditionalScreens([])
        closeWindow(informationPanel)
        notchSurface?.unmount()
        notchSurface = nil
        closeWindow(panel)
        lockSpace = nil
        visible = false
        appeared = false
        lyricsActive = false
        showsVolume = false
        model.lockScreen.musicCardVisible = false
        model.lockScreen.isSessionLocked = false
        var indicator = model.lockScreen.indicator
        indicator.forceHidden()
        model.lockScreen.indicator = indicator
        informationPanel = nil
        panel = nil
    }

    isolated deinit {
        // A dropped session must release its native resources even if stop()
        // was missed. Only explicit stop may reset the shared, unowned model.
        if started {
            cancelSessionWork()
            sound.stop()
            for screen in additionalScreens.values { screen.close(in: lockSpace) }
            closeWindow(informationPanel)
            notchSurface = nil
            closeWindow(panel)
        }
    }
}

/// Per-screen window ownership only. Playback commands, lock phases, sounds and
/// appearance transitions continue to have exactly one owner.
@MainActor
private final class LockScreenWindows: ObservableObject {
    let music: any LockPresentationWindow
    let information: any LockPresentationWindow
    var overlay: (any LockPresentationWindow)?
    var compositingCheck: (any LockScheduledTask)?
    var failedOverlayFrame: CGRect?
    @Published var geometry: NotchGeometry

    init(music: any LockPresentationWindow, information: any LockPresentationWindow, geometry: NotchGeometry) {
        self.music = music
        self.information = information
        self.geometry = geometry
    }

    func close(in space: (any LockPresentationSpace)?) {
        compositingCheck?.cancel()
        compositingCheck = nil
        for window in [music, information] + [overlay].compactMap({ $0 }) {
            window.orderOut()
            space?.detachWindowNumber(window.windowNumber)
            window.clearRootView()
            window.close()
        }
        overlay = nil
    }
}

private struct AdditionalLockNotch: View {
    let model: AppModel
    @ObservedObject var screen: LockScreenWindows
    var body: some View {
        NotchView(model: model, settings: model.settings, compactOnly: true,
                  geometryOverride: screen.geometry, allowsDynamic: false, lockSurface: true)
    }
}
