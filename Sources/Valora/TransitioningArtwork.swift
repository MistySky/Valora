import SwiftUI
import AppKit
import ReferenceCore

@MainActor
final class ArtworkTransitionController: ObservableObject {
    // Preserve a rendered placeholder as a transition origin after an artwork
    // gap. The previous cover is still released and never displayed as the
    // new song's artwork; late artwork can now animate instead of looking like
    // the first image mounted by this view.
    private static let placeholderIdentity = "valora-artwork-placeholder"
    @Published private(set) var state = ArtworkTransitionState()
    @Published private(set) var image: NSImage?
    @Published private(set) var progress = 0.0
    @Published private(set) var effectProgress = 0.0
    // The displayed image already owns the current frame. Keep just the
    // pending face and the newest request behind it, never a history of IDs.
    private var targetImage: NSImage?
    private var queuedImage: NSImage?
    private var task: Task<Void,Never>?
    func update(image next: NSImage?, identity: String, animated: Bool) {
        var candidate = state
        let missing = next == nil || identity.isEmpty
        let nextIdentity = missing
            ? (animated && state.current != nil ? Self.placeholderIdentity : nil)
            : identity
        candidate.set(nextIdentity, animated: animated && !missing)
        if candidate.generation == state.generation {
            if candidate.phase == .outgoing, candidate.target == identity { targetImage = next }
            queuedImage = candidate.queued == nil ? nil : next
            if candidate != state { state = candidate }
            return
        }
        task?.cancel(); task = nil
        queuedImage = nil
        state = candidate
        if state.phase == .idle {
            targetImage = nil
            withoutAnimation { image = missing ? nil : next; progress = 0; effectProgress = 0 }
        } else {
            targetImage = next
            runTransition()
        }
    }
    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction,body)
    }
    private func runTransition() {
        let token = state.generation
        withoutAnimation { progress = 0; effectProgress = 0 }
        withAnimation(.easeIn(duration:ArtworkFlipMetrics.outgoingDuration)) { progress = 1; effectProgress = 1 }
        task = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:150_000_000) } catch { return }
            guard !Task.isCancelled, self?.state.generation == token else { return }
            self?.swapFace(token)
            // Allow the incoming frame's compressed pose to reach SwiftUI first.
            do { try await Task.sleep(nanoseconds:16_000_000) } catch { return }
            guard !Task.isCancelled, self?.state.generation == token else { return }
            self?.animateIncoming()
            do { try await Task.sleep(nanoseconds:650_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.state.generation == token else { return }
            self.withoutAnimation { self.state.finishIncoming(token) }
            self.task = nil
            if self.state.phase == .outgoing {
                self.targetImage = self.queuedImage
                self.queuedImage = nil
                self.runTransition()
            } else {
                self.queuedImage = nil
                self.withoutAnimation { self.progress = 0; self.effectProgress = 0 }
            }
        }
    }
    private func swapFace(_ token: UInt64) {
        withoutAnimation {
            state.finishOutgoing(token)
            image = targetImage
            targetImage = nil
            progress = 0; effectProgress = 0
        }
    }
    private func animateIncoming() {
        withAnimation(.spring(duration:ArtworkFlipMetrics.incomingDuration,bounce:ArtworkFlipMetrics.incomingBounce)) { progress = 1 }
        withAnimation(.easeOut(duration:ArtworkFlipMetrics.effectDuration).delay(ArtworkFlipMetrics.effectDelay)) { effectProgress = 1 }
    }
    func stop() {
        task?.cancel(); task = nil
        targetImage = nil; queuedImage = nil
        state = ArtworkTransitionState(); image = nil
    }
    deinit { task?.cancel() }
}

struct TransitioningArtwork: View {
    let image: NSImage?
    let identity: String
    let size: CGFloat
    var cornerRadius: CGFloat? = nil
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @StateObject private var transition = ArtworkTransitionController()
    private var incoming: Bool { transition.state.phase == .incoming }
    private var moving: Bool { transition.state.phase != .idle }
    var body: some View {
        Artwork(image:transition.image,size:size,cornerRadius:cornerRadius)
            .brightness(moving && incoming ? (1-transition.effectProgress)*0.225:0)
            .blur(radius:moving ? (incoming ? (1-transition.effectProgress)*4.5:transition.effectProgress*2.5):0)
            .clipShape(RoundedRectangle(cornerRadius:cornerRadius ?? size*0.14,style:.continuous))
            .scaleEffect(x:moving ? ArtworkFlipMetrics.scale(progress:transition.progress,incoming:incoming):1,y:1)
            .onAppear { synchronize() }
            .onChange(of:identity) { _,_ in synchronize() }
            .onChange(of:enabled) { _,_ in synchronize() }
            .onChange(of:reducedMotion) { _,_ in synchronize() }
            .onDisappear { transition.stop() }
    }
    private func synchronize() { transition.update(image:image,identity:identity,animated:enabled && !reducedMotion) }
}
