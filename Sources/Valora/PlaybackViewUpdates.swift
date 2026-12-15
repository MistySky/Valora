import Combine

/// Sleep affects drawing only. Keep it independent of lyric demand, the
/// desktop panel's visibility and the lock card's entrance/exit state.
@MainActor
final class LyricsDisplayPower: ObservableObject {
    @Published private(set) var asleep = false

    func setAsleep(_ value: Bool) {
        guard asleep != value else { return }
        asleep = value
    }
}

/// A mounted view observes just its inputs. Values and actions still come from
/// the original model. Each host needs its own subscription. Desktop and lock
/// hosts can overlap during a handoff. With a shared publisher here, removing
/// one host could silence the surviving view while its window kept resizing.
final class PlaybackViewUpdates: ObservableObject {
    let objectWillChange: AnyPublisher<Void, Never>

    @MainActor init(_ inputs: AnyPublisher<Void, Never>...) {
        // Published sends synchronously before assignment. Keep the originating
        // SwiftUI transaction, including its animation and completion handlers.
        objectWillChange = Publishers.MergeMany(inputs).eraseToAnyPublisher()
    }
}

extension Publisher where Failure == Never {
    /// A newly mounted view reads the current value directly in its body.
    /// No notification is needed for the initial replay of a Published input.
    func viewUpdates() -> AnyPublisher<Void, Never> {
        dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    func viewUpdates<Value: Equatable>(for field: KeyPath<Output, Value>) -> AnyPublisher<Void, Never> {
        map(field).removeDuplicates().viewUpdates()
    }
}
