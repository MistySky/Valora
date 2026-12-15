import Combine
import Foundation
import ReferenceCore

/// High-frequency playback anchor kept separate from `AppModel`'s broad
/// observable state. A single snapshot publishes elapsed and the matching
/// wall-clock sample together, so no subscriber can observe a torn pair.
@MainActor
final class PlaybackProgress: ObservableObject {
    typealias Snapshot = PlaybackSample
    typealias LyricsAnchor = PlaybackSample.LyricsAnchor

    @Published private(set) var snapshot: Snapshot

    init(elapsed: Double = 0, sampledAt: Date = Date()) {
        snapshot = Snapshot(elapsed: elapsed, sampledAt: sampledAt)
    }

    var elapsed: Double { snapshot.elapsed }
    var sampledAt: Date { snapshot.sampledAt }

    func set(_ elapsed: Double, sampledAt: Date, correctionHold: DateInterval? = nil,
             lyrics: LyricsAnchor? = nil) {
        set(Snapshot(elapsed: elapsed, sampledAt: sampledAt, correctionHold: correctionHold, lyrics: lyrics))
    }

    func set(_ next: Snapshot) {
        guard next != snapshot else { return }
        snapshot = next
    }
}
