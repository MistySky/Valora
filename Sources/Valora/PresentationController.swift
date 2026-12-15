import AppKit
import SwiftUI
import ReferenceCore

@MainActor
enum CompactNotchMotion {
    static var appearance: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.12) : .spring(duration: 0.35, bounce: -0.2)
    }
}

/// Desktop music and the lock badge return to the base contour with the same spring.
@MainActor
protocol NotchRetractionAnimating {
    func animate(_ changes: @escaping @MainActor () -> Void,
                 completion: @escaping @MainActor () -> Void)
}

@MainActor
final class SwiftUINotchRetractionAnimator: NotchRetractionAnimating {
    func animate(_ changes: @escaping @MainActor () -> Void,
                 completion: @escaping @MainActor () -> Void) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(duration: 0.45, bounce: 0.2)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            changes()
        } completion: {
            MainActor.assumeIsolated { completion() }
        }
    }
}

/// All expansion entry points share one generation and cancellable task group.
/// Blur/luminance lifecycle is retained here; the original backdrop renderer is
/// still pending and is not approximated with a generic material.
@MainActor
final class PresentationController {
    unowned let model: AppModel
    private var idleTask: Task<Void, Never>?
    private var idleDeadline: Date?
    private var peekTask: Task<Void, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var collapseCompletions: [() -> Void] = []
    private let retractionAnimator: any NotchRetractionAnimating

    init(_ model: AppModel, retractionAnimator: any NotchRetractionAnimating = SwiftUINotchRetractionAnimator()) {
        self.model = model
        self.retractionAnimator = retractionAnimator
    }

    func trackChanged(identity: String?) {
        // Final V0012 behavior: with lyrics enabled the small row belongs to
        // lyrics only; no song-title prompt may compete with it.
        if model.settings.musicPreferences.showLyrics {
            model.songPeek.cancel()
            return
        }
        let eligible = model.settings.nowPlayingEnabled && model.settings.quickPeekEnabled && model.settings.peekWhenSongChanges
            && !model.sourceActivityHidden && !model.expanded && !model.screenHidden
            && (model.notchGeometry.hasPhysicalNotch || model.settings.forceSimulatedNotch || model.allowsMultiDisplayDynamic)
        var state = model.songPeek
        let reveal = state.observe(identity: identity, eligible: eligible)
        // With lyrics enabled the peek and lyric share one row. Swap without
        // SwiftUI's implicit transition so the two texts cannot overlap.
        if model.settings.musicPreferences.showLyrics {
            model.songPeek = state
        } else {
            withAnimation(peekAnimation) { model.songPeek = state }
        }
        guard reveal else { return }
        peekTask?.cancel()
        let token = state.generation, delay = model.settings.peekDuration
        peekTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if self.model.settings.musicPreferences.showLyrics {
                self.model.songPeek.expire(generation: token)
            } else {
                withAnimation(self.peekAnimation) { self.model.songPeek.expire(generation: token) }
            }
        }
    }

    /// 1.7.9: 100383384 → 100392c34 (idleDuration) → 100392da0.
    /// Changing the input invalidates the old task before starting another one.
    func mediaStateChanged() {
        let identity = model.hasTrack ? [model.playbackSource.bundleIdentifier,model.title,model.artist,model.album].joined(separator:"\u{0}") : nil
        updateMediaState(identity: identity, playing: model.playing)
    }

    /// Retire the visible wings while the old title and geometry still describe them.
    func mediaSessionWillEnd() {
        if showsCompactMusicWings {
            updateMediaState(identity: nil, playing: false, resetPeek: true)
        } else {
            cancelPeek(reset: true)
        }
    }

    private var showsCompactMusicWings: Bool {
        model.showsMusicActivity && model.presentation.phase == .collapsed
            && !model.isLockStage && model.connection.toast == nil && model.notchSurfaceOnScreen
    }

    private func updateMediaState(identity: String?, playing: Bool, resetPeek: Bool = false) {
        let input = MediaIdleState.Input(identity:identity,playing:playing,
            enabled:model.settings.nowPlayingEnabled,pointerInside:model.isPointerInside,
            outputNotification:false,duration:model.settings.musicPreferences.idleDuration)
        var state = model.mediaIdle
        guard state.update(input) else {
            if resetPeek { cancelPeek(reset: true) }
            // A screen/geometry reset may have canceled the task without
            // changing the shared media input. Re-arm only when no deadline is
            // running; identical metadata polls never move an active deadline.
            if state.pending, idleTask == nil {
                scheduleIdle(after: remainingIdleDuration(fallback: input.duration),
                             token: state.generation)
            }
            return
        }
        idleTask?.cancel(); idleTask = nil; idleDeadline = nil
        if state.visible {
            if model.compactMusicRetraction != nil { model.compactMusicRetraction = nil }
            withAnimation(CompactNotchMotion.appearance) { model.mediaIdle = state }
        } else {
            retireMusicActivity(state, resetPeek: resetPeek)
        }
        guard state.pending else { return }
        scheduleIdle(after: input.duration, token: state.generation)
    }

    private func remainingIdleDuration(fallback: Double) -> Double {
        guard let idleDeadline else { return max(0, fallback) }
        return max(0, idleDeadline.timeIntervalSinceNow)
    }

    private func scheduleIdle(after duration: Double, token: UInt64) {
        idleTask?.cancel()
        idleDeadline = Date().addingTimeInterval(max(0, duration))
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:UInt64(max(0, duration) * 1_000_000_000)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            // Reconcile again: an application event can precede its queued sink.
            self.mediaStateChanged()
            var current = self.model.mediaIdle
            guard current.expire(generation: token) else { return }
            self.idleDeadline = nil
            self.idleTask = nil
            self.retireMusicActivity(current, resetPeek: false)
        }
    }

    private func retireMusicActivity(_ state: MediaIdleState, resetPeek: Bool) {
        guard showsCompactMusicWings else {
            if resetPeek || model.songPeek.visible { cancelPeek(reset: resetPeek) }
            withAnimation(CompactNotchMotion.appearance) { model.mediaIdle = state }
            return
        }
        peekTask?.cancel()
        peekTask = nil
        let token = UUID()
        retractionAnimator.animate({ [model] in
            model.compactMusicRetraction = token
            if resetPeek { model.songPeek.reset() } else { model.songPeek.cancel() }
            model.mediaIdle = state
        }, completion: { [weak model] in
            guard let model, model.compactMusicRetraction == token else { return }
            model.compactMusicRetraction = nil
        })
    }

    func musicVisibilityChanged() {
        mediaStateChanged()
        reconcileExpandedPage()
        if model.sourceActivityHidden || !model.settings.nowPlayingEnabled {
            cancelPeek()
        } else if !model.settings.quickPeekEnabled || !model.settings.peekWhenSongChanges {
            cancelPeek()
        }
    }

    private var peekAnimation: Animation {
        reducedMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.45, bounce: 0.1)
    }

    func cancelPeek(reset: Bool = false) {
        peekTask?.cancel(); peekTask = nil
        if model.settings.musicPreferences.showLyrics {
            if reset { model.songPeek.reset() } else { model.songPeek.cancel() }
        } else {
            withAnimation(peekAnimation) {
                if reset { model.songPeek.reset() } else { model.songPeek.cancel() }
            }
        }
    }

    func pointerEntered(_ inside: Bool) {
        guard model.isPointerInside != inside else { return }
        let animation: Animation = reducedMotion ? .easeOut(duration:0.12)
            : .spring(duration:NotchHoverMetrics.duration,bounce:NotchHoverMetrics.bounce(entering:inside))
        withAnimation(animation) { model.isPointerInside = inside }
        mediaStateChanged()
    }

    func expand() {
        guard !model.expanded, !model.lockScreen.isSessionLocked, !model.isLockStage else { return }
        let canOpenMonitor = model.canOpenExpandedMonitor
        guard model.canExpandActivity || canOpenMonitor
                || (model.settings.nowPlayingEnabled && model.hasIdleStatusLocation) else { return }
        cancelPeek()
        let opensMonitor = !model.settings.nowPlayingEnabled && canOpenMonitor
        if model.expandedShowsMonitor != opensMonitor { model.expandedShowsMonitor = opensMonitor }
        setExpanded(true)
    }

    func expandOnHover() {
        guard model.canExpandActivity || model.canOpenExpandedMonitor else { return }
        expand()
    }

    func openExpandedMonitor() {
        guard model.expanded, !model.expandedShowsMonitor, model.hasExpandedMonitorContent else { return }
        model.expandedShowsMonitor = true
    }

    func reconcileExpandedPage() {
        guard model.expanded, !model.lockScreen.isSessionLocked, !model.isLockStage else { return }
        if model.expandedShowsMonitor && !model.canOpenExpandedMonitor {
            if model.settings.nowPlayingEnabled { model.expandedShowsMonitor = false }
            else { collapse() }
        } else if !model.settings.nowPlayingEnabled && !model.expandedShowsMonitor && model.canOpenExpandedMonitor {
            model.expandedShowsMonitor = true
        }
    }

    func collapse(completion: (() -> Void)? = nil) {
        model.pinned = false
        if !model.expanded { model.showsOutputVolume = false }
        if let completion {
            if model.presentation.phase == .collapsed { completion(); return }
            collapseCompletions.append(completion)
        }
        setExpanded(false)
    }

    /// Reset the active screen's interaction when it is removed/hidden or the
    /// display selection changes. Cancels scheduled callbacks for the old panel.
    func resetForScreenChange() {
        // Display/geometry changes cancel presentation callbacks, but must not
        // permanently strand the shared paused-media grace period. Preserve the
        // remaining deadline across the reset; a later identical metadata poll
        // sees the re-armed task and does not postpone it.
        let remaining = remainingIdleDuration(fallback: model.mediaIdle.input?.duration ?? 0)
        idleTask?.cancel(); idleTask = nil; idleDeadline = nil
        peekTask?.cancel(); peekTask = nil
        tasks.forEach { $0.cancel() }; tasks.removeAll()
        collapseCompletions.removeAll()
        model.pinned = false
        model.showsOutputVolume = false
        if model.compactMusicRetraction != nil { model.compactMusicRetraction = nil }
        model.presentation = NotchTransitionState()
        model.expandedShowsMonitor = false
        model.songPeek.reset()
        model.isPointerInside = false
        if model.mediaIdle.pending {
            scheduleIdle(after: remaining, token: model.mediaIdle.generation)
        } else if model.mediaIdle.input?.pointerInside == true {
            // The old screen's pointer ownership is gone. Re-evaluate the real
            // media input so a hovered-paused activity starts its normal grace
            // period instead of staying visible with pending=false forever.
            mediaStateChanged()
        }
    }

    private var reducedMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func schedule(after seconds: Double, _ action: @escaping @MainActor (PresentationController) -> Void) {
        tasks.append(Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            action(self)
        })
    }

    private func withoutAnimation(_ action: () -> Void) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction, action)
    }

    private func setExpanded(_ target: Bool) {
        guard target != model.expanded else { return }
        tasks.forEach { $0.cancel() }; tasks.removeAll()
        if target { collapseCompletions.removeAll() }
        let animation: Animation = reducedMotion ? .easeOut(duration: 0.12) : target
            ? .spring(duration: ExpansionTiming.duration, bounce: ExpansionTiming.bounce(hasNotification: false))
            : .spring(response: ExpansionTiming.collapseResponse(secondFlag: false), dampingFraction: 1)
        if target {
            withAnimation(animation) { _ = model.presentation.begin(expanding: true) }
            let token = model.presentation.generation
            schedule(after: reducedMotion ? 0 : ExpansionTiming.cornerDelay) { owner in
                withAnimation(animation) { owner.model.presentation.revealCorners(generation: token) }
            }
            withAnimation(.spring(response: ExpansionTiming.duration, dampingFraction: 1)) {
                model.presentation.setBlur(true, generation: token)
            }
            schedule(after: reducedMotion ? 0 : ExpansionTiming.backdropLumaDelay) { owner in
                owner.withoutAnimation { owner.model.presentation.setBackdrop(true, generation: token) }
            }
            schedule(after: reducedMotion ? 0.12 : ExpansionTiming.completionDelay) { owner in
                owner.withoutAnimation { owner.model.presentation.complete(generation: token) }
            }
        } else {
            // SwiftUI's logical completion determines cleanup, not a guessed timer.
            let token = model.presentation.generation &+ 1
            withAnimation(animation, completionCriteria: .logicallyComplete) {
                // 1.7.9 0x10022cd00 calls hasOutput(false) when collapse begins.
                // Reset now, not in completion: a rapid reopen must not inherit it.
                model.showsOutputVolume = false
                model.presentation.begin(expanding: false)
                model.presentation.setBlur(false, generation: token)
            } completion: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.model.presentation.generation == token else { return }
                    self.withoutAnimation {
                        self.model.presentation.complete(generation: token)
                        if self.model.expandedShowsMonitor { self.model.expandedShowsMonitor = false }
                    }
                    let callbacks = self.collapseCompletions
                    self.collapseCompletions.removeAll()
                    callbacks.forEach { $0() }
                }
            }
            schedule(after: reducedMotion ? 0.12 : ExpansionTiming.collapseResponse(secondFlag: false)) { owner in
                owner.withoutAnimation { owner.model.presentation.setBackdrop(false, generation: token) }
            }
        }
    }

    deinit { idleTask?.cancel(); peekTask?.cancel(); tasks.forEach { $0.cancel() } }
}
