import Foundation

/// One observation of both clocks. Lyrics can compensate for a late counter
/// without shifting the scrubber or publishing a second wall-clock sample.
package struct PlaybackSample: Equatable, Sendable {
    package struct LyricsAnchor: Equatable, Sendable {
        package let elapsed: Double
        package let correctionHold: DateInterval?

        package init(elapsed: Double, correctionHold: DateInterval?) {
            self.elapsed = elapsed
            self.correctionHold = correctionHold
        }
    }

    package let elapsed: Double
    package let sampledAt: Date
    package let correctionHold: DateInterval?
    package let lyrics: LyricsAnchor

    package init(elapsed: Double, sampledAt: Date, correctionHold: DateInterval? = nil,
                 lyrics: LyricsAnchor? = nil) {
        self.elapsed = elapsed
        self.sampledAt = sampledAt
        self.correctionHold = correctionHold
        self.lyrics = lyrics ?? LyricsAnchor(elapsed: elapsed, correctionHold: correctionHold)
    }
}

/// Source reports, playback clocks and optimistic seeks have a single owner.
/// The caller supplies wall time for interpolation and uptime for timeouts.
package struct PlaybackSession: Sendable {
    package struct SeekID: Equatable, Sendable {
        fileprivate let value: UInt64
    }

    package struct Seek: Sendable {
        package let id: SeekID
        package let source: SystemMediaSnapshot
        package let sample: PlaybackSample
    }

    private struct PendingSeek: Sendable {
        let id: SeekID
        let identity: String
        let target: Double
        let startedAt: Date
        let deadline: TimeInterval
    }

    package private(set) var latest: SystemMediaSnapshot?
    package var hasSource: Bool { latest != nil }
    package var hasPendingSeek: Bool { pending != nil }

    private var transport = SystemMediaTimeline()
    private var lyrics = SystemMediaTimeline(for: .lyrics)
    private var pending: PendingSeek?
    private var nextID: UInt64 = 0
    private let confirmationWindow: TimeInterval
    private static let confirmationTolerance = 1.5

    package init(confirmationWindow: TimeInterval = 1.5) {
        self.confirmationWindow = max(0.1, confirmationWindow)
    }

    package mutating func reset() {
        latest = nil
        pending = nil
        transport = SystemMediaTimeline()
        lyrics = SystemMediaTimeline(for: .lyrics)
        // Preserve nextID. A prior command can return after the same song reopens.
    }

    /// A stale position still carries current metadata and is the best source
    /// for recovery. Compare the raw report before extrapolating either clock.
    package mutating func receive(_ snapshot: SystemMediaSnapshot, at date: Date) -> PlaybackSample? {
        latest = snapshot.withoutArtwork()
        if let pending, pending.identity == snapshot.identity,
           abs(snapshot.elapsed - pending.target) > Self.confirmationTolerance {
            return nil
        }
        let event: SystemMediaTimeline.SeekEvent? = pending == nil ? nil : .confirmed
        pending = nil
        return anchor(snapshot, at: date, seek: event)
    }

    /// The adapter layer validates and converts the clamped target before
    /// starting a seek. A successful send still needs a confirming report.
    package mutating func beginSeek(to target: Double, at date: Date, uptime: TimeInterval) -> Seek? {
        guard let latest, target.isFinite, target >= 0 else { return nil }
        nextID &+= 1
        let id = SeekID(value: nextID)
        pending = PendingSeek(id: id, identity: latest.identity, target: target,
                              startedAt: date, deadline: uptime + confirmationWindow)
        return Seek(id: id, source: latest, sample: PlaybackSample(elapsed: target, sampledAt: date))
    }

    package mutating func failSeek(_ id: SeekID, at date: Date) -> PlaybackSample? {
        guard pending?.id == id, let latest else { return nil }
        pending = nil
        return anchor(latest, at: date, seek: .restoreSource)
    }

    package mutating func expireSeek(at date: Date, uptime: TimeInterval) -> PlaybackSample? {
        guard let pending, uptime >= pending.deadline else { return nil }
        return failSeek(pending.id, at: date)
    }

    /// During a seek, use the live play/pause feedback and current duration.
    /// Paused ticks skip both publication and lyric interpolation when unchanged.
    package func sample(at date: Date, rate: Double, duration: Double,
                        ifChangedFrom previous: Double? = nil) -> PlaybackSample? {
        guard latest != nil else { return nil }
        if let pending {
            let delta = max(0, date.timeIntervalSince(pending.startedAt))
            let position = MediaProgressState.clamp(pending.target + delta * rate, duration: duration)
            guard position != previous else { return nil }
            return PlaybackSample(elapsed: position, sampledAt: date)
        }
        let position = transport.position(at: date.timeIntervalSince1970)
        guard position != previous else { return nil }
        return sourceSample(position: position, at: date)
    }

    private mutating func anchor(_ snapshot: SystemMediaSnapshot, at date: Date,
                                 seek: SystemMediaTimeline.SeekEvent?) -> PlaybackSample {
        let epoch = date.timeIntervalSince1970
        transport.update(snapshot, at: epoch, seek: seek)
        lyrics.update(snapshot, at: epoch, seek: seek)
        return sourceSample(position: transport.position(at: epoch), at: date)
    }

    private func sourceSample(position: Double, at date: Date) -> PlaybackSample {
        func active(_ hold: DateInterval?) -> DateInterval? {
            guard let hold, date < hold.end else { return nil }
            return hold
        }
        let lyric = PlaybackSample.LyricsAnchor(elapsed: lyrics.position(at: date.timeIntervalSince1970),
                                               correctionHold: active(lyrics.correctionHold))
        return PlaybackSample(elapsed: position, sampledAt: date, correctionHold: active(transport.correctionHold),
                              lyrics: lyric)
    }
}
