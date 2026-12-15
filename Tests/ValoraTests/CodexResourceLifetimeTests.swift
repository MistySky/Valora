import Foundation
import Synchronization
import XCTest
@testable import Valora

/// Only the generated scripts below are launched. No engine discovery or
/// system account data is used.
@MainActor
final class CodexResourceLifetimeTests: XCTestCase {
    private final class Child: Sendable {
        private struct State {
            weak var process: Process?
            var didExit = false
        }

        private let state = Mutex(State())

        func makeProcess() -> Process {
            let process = Process()
            state.withLock { $0.process = process }
            process.terminationHandler = { [weak self] _ in
                self?.state.withLock { $0.didExit = true }
            }
            return process
        }

        var releasedAfterExit: Bool {
            state.withLock { $0.didExit && $0.process == nil }
        }
    }

    private let reply = #"{"id":2,"result":{"rateLimitResetCredits":{"availableCount":3}}}"#

    private func script(_ body: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("valora-quota-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture")
        let source = """
        #!/bin/sh
        IFS= read -r a
        IFS= read -r b
        IFS= read -r c
        \(body)

        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath,
                         line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testLiveChildReplyIsDeliveredAndProcessReleasedWithoutAnotherRead() async throws {
        let child = Child()
        let executable = try script("""
            trap '' TERM
            printf '%s\\n' 'ignored diagnostic' >&2
            printf '%s\\n' '\(reply)'
            exec /bin/sleep 6
            """)
        let client = CodexAppServerClient(executable: executable, timeout: 3,
                                          makeProcess: { child.makeProcess() })
        let limits = try await client.readRateLimits()
        XCTAssertEqual(limits.resetAvailableCount, 3)
        try await waitFor { child.releasedAfterExit }
    }

    func testCancellationDisposesOfUnfinishedLineAndTermIgnoringChild() async throws {
        let child = Child()
        let executable = try script("""
            trap '' TERM
            printf '%8192s' '{'
            : > "$0.ready"
            exec /bin/sleep 6
            """)
        let ready = executable.appendingPathExtension("ready")
        let client = CodexAppServerClient(executable: executable, timeout: 5,
                                          makeProcess: { child.makeProcess() })
        let task = Task { try await client.readRateLimits() }
        defer { task.cancel() }
        try await waitFor { FileManager.default.fileExists(atPath: ready.path) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled quota read returned data")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        try await waitFor { child.releasedAfterExit }
    }

    func testOldGracePeriodCannotInterruptNextChildOrItsFinalBufferedReply() async throws {
        let first = try script("""
            trap '' TERM
            printf '%s\\n' '\(reply)'
            exec /bin/sleep 6
            """)
        let next = try script("""
            /bin/sleep 0.8
            printf '%s' '\(reply)'
            """)
        _ = try await CodexAppServerClient(executable: first, timeout: 3).readRateLimits()
        let child = Child()
        let client = CodexAppServerClient(executable: next, timeout: 3, makeProcess: { child.makeProcess() })
        let limits = try await client.readRateLimits()
        XCTAssertEqual(limits.resetAvailableCount, 3)
        try await waitFor { child.releasedAfterExit }
    }

    func testLimitIsPerLineAndExcludesTheNextReply() async throws {
        let executable = try script("""
            printf '%\(CodexAppServerClient.stdoutLimit)s\\n' '{}'
            printf '%s\\n' '\(reply)'
            """)
        let limits = try await CodexAppServerClient(executable: executable, timeout: 3).readRateLimits()
        XCTAssertEqual(limits.resetAvailableCount, 3)
    }

    func testOversizedUnterminatedLineEndsReadAndReleasesProcess() async throws {
        let child = Child()
        let executable = try script("""
            printf '%\(CodexAppServerClient.stdoutLimit + 1)s' '{'
            exec /bin/sleep 6
            """)
        let client = CodexAppServerClient(executable: executable, timeout: 3,
                                          makeProcess: { child.makeProcess() })
        do {
            _ = try await client.readRateLimits()
            XCTFail("The output ceiling was not enforced")
        } catch {
            XCTAssertEqual(error as? CodexUsageError, .outputLimit)
        }
        try await waitFor { child.releasedAfterExit }
    }

    func testMissingExecutableDoesNotInstallReaderOrStartProcess() async {
        let process = Process()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let client = CodexAppServerClient(executable: missing, makeProcess: { process })
        do {
            _ = try await client.readRateLimits()
            XCTFail("Unexpectedly launched an absent executable")
        } catch {
            XCTAssertEqual(error as? CodexUsageError, .missingEngine)
        }
        XCTAssertFalse(process.isRunning)
        XCTAssertNil((process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler)
    }
}
