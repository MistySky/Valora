import Combine
import ReferenceCore

/// The view-specific publishers subscribe to these fields directly. Do not
/// relay them through AppModel.objectWillChange or hop queues on delivery.
@MainActor
final class PlaybackSourceState {
    @Published var name = "系统"
    @Published var error: String?
    @Published var bundleIdentifier = ""
    @Published var frontmostBundleIdentifier = ""
    @Published var canSeek = false
    @Published var canSkip = false
    @Published var canControl = false
    @Published var revisionIdentity = ""

    func clear(error: String?) {
        if name != "系统" { name = "系统" }
        if !bundleIdentifier.isEmpty { bundleIdentifier = "" }
        if canSeek { canSeek = false }
        if canSkip { canSkip = false }
        if canControl { canControl = false }
        if !revisionIdentity.isEmpty { revisionIdentity = "" }
        if self.error != error { self.error = error }
    }

    func apply(_ snapshot: SystemMediaSnapshot) {
        if name != "系统" { name = "系统" }
        if bundleIdentifier != snapshot.bundleIdentifier { bundleIdentifier = snapshot.bundleIdentifier }
        if revisionIdentity != snapshot.revisionIdentity { revisionIdentity = snapshot.revisionIdentity }
        if canSeek != (snapshot.duration > 0) { canSeek = snapshot.duration > 0 }
        if canSkip != !snapshot.prohibitsSkip { canSkip = !snapshot.prohibitsSkip }
        if !canControl { canControl = true }
        if error != nil { error = nil }
    }

    func visibilityChanges(settings: RevivalSettings) -> AnyPublisher<Void, Never> {
        $bundleIdentifier.combineLatest($frontmostBundleIdentifier, settings.$musicPreferences)
            .map { source, frontmost, preferences in
                preferences.hidesActivity(source: source, frontmost: frontmost)
            }
            .removeDuplicates().viewUpdates().share().eraseToAnyPublisher()
    }
}

@MainActor
final class ConnectionPresentationState {
    @Published var devices: [AudioDevice] = []
    @Published var toast: AudioDevice?
    @Published var lowBattery = false
    @Published var arrivalGeneration = 0
    @Published var outputName = ""

    var notification: NotchNotification {
        guard toast != nil else { return .none }
        return lowBattery ? .lowAirPodsBattery : .connectedAirPods
    }
}

/// The desktop fallback stays mounted until the dedicated overlay owns the
/// presentation Space. Lyric demand follows actual card visibility separately.
@MainActor
final class LockPresentationState {
    @Published var isSessionLocked = false
    @Published var musicCardVisible = false
    @Published var indicator = LockIndicatorState()
    @Published var notchMounted = false
    @Published var overlayReady = false
    @Published var notchGeometry: NotchGeometry?

    var showsActivity: Bool { (notchMounted || overlayReady) && indicator.showsBadge }
}
