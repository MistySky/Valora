import Foundation
import Synchronization

/// Minimal read-only client for the locally installed Codex engine.
///
/// It speaks the app-server stdio protocol and is deliberately restricted to
/// the three calls needed to read the rate-limit snapshot:
/// `initialize`, `initialized` and `account/rateLimits/read`. It never reads
/// `auth.json`, tokens, sessions, transcripts or account identity, never sends a
/// model request and never consumes a reset credit. The allowlist is a constant
/// in this type, so the restriction is visible and testable.
///
/// A readability handler drains stdout independently of the deadline. Stderr
/// goes to the null device. Cancellation requests termination of the direct
/// child before returning, with a bounded grace period for asynchronous exit.
final class CodexAppServerClient: Sendable {
    /// The complete set of methods this client may send.
    static let allowedMethods = ["initialize", "initialized", "account/rateLimits/read"]

    /// Buffer ceiling for a single response line; beyond it the read fails
    /// instead of growing without bound.
    static let stdoutLimit = 256 * 1024

    let executable: URL
    let timeout: TimeInterval
    private let makeProcess: @Sendable () -> Process

    init(executable: URL, timeout: TimeInterval = 8,
         makeProcess: @escaping @Sendable () -> Process = { Process() }) {
        self.executable = executable
        self.timeout = max(0.5, timeout)
        self.makeProcess = makeProcess
        Self.ignoreBrokenPipeOnce
    }

    /// Writing to a child that already exited would otherwise raise SIGPIPE and
    /// kill the app; the client never wants that failure mode.
    private static let ignoreBrokenPipeOnce: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    /// Locates a trusted local Codex engine. No network, no shell expansion.
    static func locate() -> URL? {
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            NSHomeDirectory() + "/.local/bin/codex",
            NSHomeDirectory() + "/.codex/bin/codex"
        ]
        let manager = FileManager.default
        for path in candidates where manager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// One bounded, cancellable read. Never blocks the caller's executor.
    func readRateLimits() async throws -> CodexRateLimits {
        let run = Run(executable: executable, timeout: timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.start(continuation, makeProcess: makeProcess)
            }
        } onCancel: {
            run.abort(CancellationError())
        }
    }

    /// One process, one continuation, one terminal outcome.
    private final class Run: Sendable {
        private let executable: URL
        private let timeout: TimeInterval
        private let state = Mutex(State())

        /// The continuation, streams and deadline change ownership together.
        /// No callback may borrow a handle while finish owns its cleanup.
        private struct State {
            var continuation: CheckedContinuation<CodexRateLimits, Error>?
            var finished = false
            var pendingError: Error?
            var process: Process?
            var stdinHandle: FileHandle?
            var stdoutHandle: FileHandle?
            var stdoutBuffer = Data()
            var deadline: DispatchWorkItem?

            mutating func append(_ bytes: Data, complete: Bool) throws -> Data? {
                guard !finished else { return nil }
                guard bytes.count <= CodexAppServerClient.stdoutLimit - stdoutBuffer.count else {
                    throw CodexUsageError.outputLimit
                }
                stdoutBuffer.append(bytes)
                guard complete else { return nil }
                defer { stdoutBuffer = Data() }
                return stdoutBuffer
            }
        }

        init(executable: URL, timeout: TimeInterval) {
            self.executable = executable
            self.timeout = timeout
        }

        func start(_ continuation: CheckedContinuation<CodexRateLimits, Error>,
                   makeProcess: () -> Process) {
            let cancelled = state.withLock { state -> Error? in
                guard !state.finished else { return state.pendingError ?? CancellationError() }
                state.continuation = continuation
                return nil
            }
            if let cancelled {
                continuation.resume(throwing: cancelled)
                return
            }

            Self.reapPreviousChildren()
            let process = makeProcess()
            process.executableURL = executable
            process.arguments = ["app-server"]

            do {
                guard try launch(process) else { return }
            } catch {
                finish(.failure(CodexUsageError.missingEngine))
                return
            }

            // A child can close stdin after buffering a final reply. Only
            // stdout or the absolute deadline decides the result of the read.
            let payload = [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"valora","version":"0"}}}"#,
                #"{"jsonrpc":"2.0","method":"initialized","params":{}}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}"#
            ]
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.writeRequest(Data((payload.joined(separator: "\n") + "\n").utf8))
            }
        }

        /// Cancellation during process preparation prevents launch. After
        /// launch the same lock makes the child, pipes and deadline visible
        /// in one step. A quick exit may still have a buffered final reply.
        private func launch(_ process: Process) throws -> Bool {
            try state.withLock { state in
                guard !state.finished else { return false }
                let stdin = Pipe(), stdout = Pipe()
                process.standardInput = stdin
                process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice
                let previousHandler = process.terminationHandler
                process.terminationHandler = { child in
                    Self.unregisterChild(child)
                    previousHandler?(child)
                }
                state.process = process
                state.stdinHandle = stdin.fileHandleForWriting
                state.stdoutHandle = stdout.fileHandleForReading
                do {
                    try process.run()
                } catch {
                    // Foundation closes the child ends on successful launch only.
                    try? stdin.fileHandleForReading.close()
                    try? stdout.fileHandleForWriting.close()
                    throw error
                }

                stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
                    self?.drain(handle)
                }

                let work = DispatchWorkItem { @Sendable [weak self] in
                    self?.finish(.failure(CodexUsageError.timeout))
                }
                state.deadline = work
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: work)
                return true
            }
        }

        private func writeRequest(_ request: Data) {
            // The one fixed request fits in a fresh pipe. Serialize its write
            // with finish taking ownership of the handle for closure.
            state.withLock { state in
                guard !state.finished, let input = state.stdinHandle else { return }
                do {
                    try input.write(contentsOf: request)
                } catch {
                    state.stdinHandle = nil
                    try? input.close()
                }
            }
        }

        private func drain(_ handle: FileHandle) {
            // A live app-server keeps stdout open between lines. A fixed-length
            // read can wait for more bytes even after a whole reply arrived.
            // Own the handle during availableData so cancellation can finish
            // immediately without closing it underneath a queued callback.
            let claimed = state.withLock { state in
                guard !state.finished, state.stdoutHandle === handle else { return false }
                state.stdoutHandle = nil
                return true
            }
            guard claimed else { return }
            let chunk = handle.availableData
            let returned = state.withLock { state in
                guard !state.finished else { return false }
                state.stdoutHandle = handle
                return true
            }
            guard returned else {
                handle.readabilityHandler = nil
                try? handle.close()
                return
            }
            consume(chunk)
        }

        private func consume(_ data: Data) {
            // Keep one incomplete line. Parse each completed line before
            // taking the next, without a second array of copied responses.
            var cursor = data.startIndex
            repeat {
                let newline = data[cursor...].firstIndex(of: 0x0A)
                let end = newline ?? data.endIndex
                let line: Data?
                do {
                    line = try state.withLock {
                        try $0.append(data[cursor..<end], complete: newline != nil || data.isEmpty)
                    }
                } catch {
                    finish(.failure(error))
                    return
                }
                guard let line else { return }

                // At EOF the last JSON object may have no trailing newline.
                if !line.isEmpty,
                   let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   (object["id"] as? NSNumber)?.intValue == 2 {
                    guard object["error"] == nil, let result = object["result"] else {
                        finish(.failure(CodexUsageError.protocolError("额度接口暂不兼容")))
                        return
                    }
                    do {
                        finish(.success(try CodexRateLimitsParser.parse(object: result)))
                    } catch {
                        finish(.failure(CodexUsageError.protocolError("额度接口暂不兼容")))
                    }
                    return
                }
                guard let newline else {
                    finish(.failure(CodexUsageError.processExited))
                    return
                }
                cursor = data.index(after: newline)
            } while cursor < data.endIndex
        }

        // MARK: - Direct child cleanup
        //
        // A cancelled read returns to the caller before the child is necessarily
        // gone (TERM is asynchronous and an engine may ignore it). The registry
        // lets the next read force termination of that specific child and
        // wait briefly for exit before launching its own process.

        private static let registrations = Mutex<[ObjectIdentifier: Process]>([:])

        private static func registerChild(_ process: Process) -> Bool {
            registrations.withLock { children in
                // The exit handler may have already run before finish.
                guard process.isRunning else { return false }
                children[ObjectIdentifier(process)] = process
                return true
            }
        }

        private static func unregisterChild(_ process: Process) {
            registrations.withLock { children in
                children[ObjectIdentifier(process)] = nil
            }
        }

        private static func forceExitIfRegistered(_ process: Process) {
            registrations.withLock { children in
                guard children[ObjectIdentifier(process)] === process,
                      process.isRunning, process.processIdentifier > 0 else { return }
                kill(process.processIdentifier, SIGKILL)
            }
        }

        private static func reapPreviousChildren() {
            let live = registrations.withLock { Array($0.values) }
            guard !live.isEmpty else { return }
            for process in live { forceExitIfRegistered(process) }
            // Bounded wait so ownership is unambiguous before a new child starts.
            let deadline = Date().addingTimeInterval(0.25)
            while Date() < deadline, live.contains(where: { $0.isRunning }) {
                usleep(10_000)
            }
        }

        /// Cancellation path: terminate the real child immediately and resume
        /// the caller with `CancellationError`.
        func abort(_ error: Error) {
            finish(.failure(error))
        }

        private func finish(_ result: Result<CodexRateLimits, Error>) {
            let retired = state.withLock { state -> State? in
                guard !state.finished else { return nil }
                var terminal = State(finished: true)
                if state.continuation == nil, case .failure(let error) = result {
                    // Cancellation can win even before the caller registers.
                    terminal.pendingError = error
                }
                swap(&terminal, &state)
                return terminal
            }
            // Teardown can invoke external callbacks. It runs only after the
            // caller has exclusively claimed the old state and left the lock.
            guard let retired else { return }
            retired.deadline?.cancel()
            retired.stdoutHandle?.readabilityHandler = nil
            try? retired.stdinHandle?.close()
            try? retired.stdoutHandle?.close()

            if let process = retired.process, Self.registerChild(process) {
                process.terminate()
                // Bounded grace, then SIGKILL on a background queue. The caller
                // is not blocked on exit and a completed child is not retained.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak process] in
                    if let process { Self.forceExitIfRegistered(process) }
                }
            }

            retired.continuation?.resume(with: result)
        }
    }
}
