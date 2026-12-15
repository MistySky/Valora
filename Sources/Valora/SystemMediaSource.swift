import Foundation
import ReferenceCore
import Synchronization

/// One ordered delivery. A missing byte count means the source omitted the
/// cover. Even a zero-length payload is a decode attempt that can clear it.
struct MediaFrame: Sendable {
    let snapshot: SystemMediaSnapshot
    let receivedAt: Date
    let artwork: PreparedArtwork?
    let artworkByteCount: Int?

    /// Owned by a single stream. Never carry an image across an empty event
    /// or a track change. The delivered snapshot drops its encoded Data.
    struct Builder {
        private var cached: (track: String, digest: SystemMediaSnapshot.ArtworkDigest,
                             artwork: PreparedArtwork)?

        mutating func frame(for snapshot: SystemMediaSnapshot?,
                            receivedAt: Date = Date(),
                            prepare: (Data) -> PreparedArtwork? = PreparedArtwork.prepare) -> MediaFrame? {
            guard let snapshot else { cached = nil; return nil }
            if cached?.track != snapshot.identity { cached = nil }
            let artwork: PreparedArtwork?
            if let data = snapshot.artwork, let digest = snapshot.artworkDigest {
                if let cached, cached.digest == digest {
                    artwork = cached.artwork
                } else {
                    artwork = prepare(data)
                    cached = artwork.map { (snapshot.identity, digest, $0) }
                }
            } else {
                artwork = nil
            }
            return MediaFrame(snapshot: snapshot.withoutArtwork(), receivedAt: receivedAt, artwork: artwork,
                              artworkByteCount: snapshot.artwork?.count)
        }
    }
}

typealias MediaFrameHandler = @MainActor (MediaFrame?) -> Void

/// Runs the bundled, source-built Perl + MediaRemote adapter. It reads the
/// system Now Playing session, not an app UI. The helper is scoped to this
/// application lifetime; no daemon or launch agent is installed.
///
/// The main actor owns the stream process and callbacks. The reader and
/// command queues only share a cancellation token with that actor. Each
/// command has a separate process and timeout on the command path.
final class SystemMediaSource: Sendable {
    @MainActor private var onFrame: MediaFrameHandler?
    @MainActor var onError: (@MainActor (String) -> Void)?

    @MainActor
    func setFrameHandler(_ handler: MediaFrameHandler?) {
        onFrame = handler
    }

    @MainActor private var process: Process?
    private let epoch = Mutex(UUID())
    private let reader = DispatchQueue(label: "valora.system-media.stream")
    private let commands = DispatchQueue(label: "valora.system-media.commands")

    private var script: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("MediaRemote/mediaremote-adapter.pl")
    }
    private var framework: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework")
    }

    private func currentEpoch() -> UUID {
        epoch.withLock { $0 }
    }
    private func beginEpoch() -> UUID {
        let value = UUID()
        epoch.withLock { $0 = value }
        return value
    }
    private func isCurrent(_ token: UUID) -> Bool {
        currentEpoch() == token
    }

    private func makeProcess(_ arguments: [String]) throws -> Process {
        guard let script, let framework,
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: framework.path) else {
            throw NSError(domain: "SystemMedia", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "应用内缺少系统媒体适配组件，请重新构建应用。"])
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        task.arguments = [script.path, framework.path] + arguments
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        return task
    }

    /// Reads the permanent adapter stream in bounded iterations. The caller's
    /// buffer survives chunks; every blocking read and its JSON/snapshot
    /// temporaries are inside one autoreleasepool so Foundation objects from
    /// this iteration are released before the next blocking read.
    static let streamBufferLimit = 16_000_000

    enum StreamEnd: Equatable {
        case eof
        case bufferLimit
    }

    /// Internal seam used by production and finite tests. It deliberately
    /// keeps the exact original parse/filter/eof/limit semantics while making
    /// the per-read autorelease boundary explicit.
    static func readStream(
        readChunk: () -> Data,
        bufferLimit: Int = streamBufferLimit,
        didExceedLimit: () -> Void = {},
        emit: (SystemMediaSnapshot?) -> Void
    ) -> StreamEnd {
        var partialLine = Data()
        var exceededLimit = false
        while true {
            let keepReading = autoreleasepool {
                let chunk = readChunk()
                if chunk.isEmpty { return false }
                if partialLine.count + chunk.count > bufferLimit {
                    exceededLimit = true
                    didExceedLimit()
                    return false
                }
                // Only the new bytes can contain an unseen newline. A line
                // wholly inside this read can go straight to the JSON parser.
                var remaining = chunk[...]
                while let newline = remaining.firstIndex(of: 10) {
                    let prefix = remaining[..<newline]
                    remaining = remaining[remaining.index(after: newline)...]
                    let line: Data
                    if partialLine.isEmpty {
                        line = prefix
                    } else {
                        partialLine.append(prefix)
                        line = partialLine
                        partialLine = Data()
                    }
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          event["type"] as? String == "data",
                          event["diff"] as? Bool == false,
                          let payload = event["payload"] as? [String: Any] else { continue }
                    // Optional snapshot is intentional: invalid payloads still
                    // emit a nil event in the original order.
                    emit(SystemMediaSnapshot(payload))
                }
                if !remaining.isEmpty { partialLine.append(remaining) }
                return true
            }
            if !keepReading { break }
        }
        return exceededLimit ? .bufferLimit : .eof
    }

    /// Keep preparation inside the read's autorelease pool. Serial preparation
    /// guarantees that progress and errors cannot overtake a cover change.
    static func readFrames(
        readChunk: () -> Data,
        didExceedLimit: () -> Void = {},
        isCurrent: () -> Bool = { true },
        prepare: (Data) -> PreparedArtwork? = PreparedArtwork.prepare,
        emit: (MediaFrame?) -> Void
    ) {
        var builder = MediaFrame.Builder()
        _ = readStream(readChunk: readChunk, didExceedLimit: didExceedLimit) { snapshot in
            guard isCurrent() else { return }
            emit(builder.frame(for: snapshot, prepare: prepare))
        }
    }

    @MainActor
    func start() {
        guard process == nil else { return }
        let token = beginEpoch()
        do {
            let task = try makeProcess(["stream", "--no-diff", "--micros", "--debounce=50"])
            let output = Pipe()
            task.standardOutput = output
            process = task
            try task.run()
            reader.async { [weak self] in
                // Never retain the owner across a blocking read. Stop or
                // deinit may need to terminate the adapter to unblock it.
                Self.readFrames(
                    readChunk: { output.fileHandleForReading.availableData },
                    didExceedLimit: { task.terminate() },
                    isCurrent: { self?.isCurrent(token) == true },
                    emit: { frame in
                        DispatchQueue.main.async { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.isCurrent(token) else { return }
                                self.onFrame?(frame)
                            }
                        }
                    }
                )
                task.waitUntilExit()
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.isCurrent(token) else { return }
                        self.process = nil
                        self.onError?("系统媒体连接已结束，请切换播放来源后重试。")
                    }
                }
            }
        } catch {
            process = nil
            MainActor.assumeIsolated { onError?(error.localizedDescription) }
        }
    }

    @MainActor
    func stop() {
        _ = beginEpoch()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    deinit {
        if let process, process.isRunning { process.terminate() }
    }

    // Validate the current system source immediately before dispatch. A source
    // change must not send an old panel's seek request to a different player.
    func perform(_ arguments: [String], expected: SystemMediaSnapshot, requireSameTrack: Bool,
                 completion: @escaping @MainActor (Bool) -> Void) {
        let token = currentEpoch()
        commands.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            var success = false
            do {
                let data = try self.run(["get", "--micros", "--no-artwork"])
                if let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let current = SystemMediaSnapshot(payload),
                   current.bundleIdentifier == expected.bundleIdentifier,
                   !requireSameTrack || current.identity == expected.identity {
                    guard self.isCurrent(token) else { return }
                    let command = arguments == ["send", "2"] ? ["send", current.playing ? "1" : "0"] : arguments
                    _ = try self.run(command)
                    success = true
                }
            } catch {
                success = false
            }
            let result = success
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isCurrent(token) else { return }
                    completion(result)
                }
            }
        }
    }

    private func run(_ arguments: [String]) throws -> Data {
        let task = try makeProcess(arguments)
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let timeout = DispatchWorkItem { @Sendable in if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        guard task.terminationStatus == 0 else {
            throw NSError(domain: "SystemMedia", code: Int(task.terminationStatus))
        }
        return data
    }
}
