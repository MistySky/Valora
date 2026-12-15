import SwiftUI
import ReferenceCore

/// Drives the two content faces. The outer notch has its own geometry animation.
@MainActor
@Observable
final class ExpandedPageFlip {
    private(set) var scale = 1.0
    private(set) var blur = 0.0
    private(set) var brightness = 0.0
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(animated: Bool, changePage: @escaping @MainActor () -> Void) {
        guard !isRunning else { return }
        guard animated else { changePage(); return }
        isRunning = true
        withAnimation(.easeIn(duration: ArtworkFlipMetrics.outgoingDuration)) {
            scale = ArtworkFlipMetrics.scale(progress: 1, incoming: false)
            blur = 2.5
        }
        task = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(ArtworkFlipMetrics.outgoingDuration)) } catch { return }
            guard self != nil, !Task.isCancelled else { return }
            var midpoint = Transaction(animation: nil)
            midpoint.disablesAnimations = true
            withTransaction(midpoint) {
                changePage()
                self?.brightness = 0.225
                self?.blur = 4.5
            }
            // As on a song change, present one compressed frame of the new face first.
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard self != nil, !Task.isCancelled else { return }
            withAnimation(.spring(duration: ArtworkFlipMetrics.incomingDuration,
                                  bounce: ArtworkFlipMetrics.incomingBounce)) {
                self?.scale = 1
            }
            withAnimation(.easeOut(duration: ArtworkFlipMetrics.effectDuration)
                .delay(ArtworkFlipMetrics.effectDelay)) {
                self?.brightness = 0
                self?.blur = 0
            }
            // The new face accepts its controls as soon as it unfolds. The
            // brief highlight continues to settle independently.
            do { try await Task.sleep(for: .seconds(ArtworkFlipMetrics.incomingDuration)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.isRunning = false
            self?.task = nil
        }
    }

    deinit { task?.cancel() }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        var reset = Transaction(animation: nil)
        reset.disablesAnimations = true
        withTransaction(reset) {
            scale = 1
            blur = 0
            brightness = 0
            isRunning = false
        }
    }
}
