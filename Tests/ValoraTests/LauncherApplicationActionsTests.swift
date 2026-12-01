import AppKit
import XCTest
@testable import Valora

@MainActor
private final class ActionProcess: LauncherRunningInstance {
    let bundleURL: URL?
    var processIdentifier: pid_t = 999
    var activationPolicy: NSApplication.ActivationPolicy = .regular
    var isTerminated = false
    var acceptsQuit = true
    var exitsImmediately = true
    var quitRequests = 0

    init(at url: URL) { bundleURL = url }

    func terminate() -> Bool {
        quitRequests += 1
        if acceptsQuit && exitsImmediately { isTerminated = true }
        return acceptsQuit
    }
}

@MainActor
private final class ActionSystem: LauncherActionSystem {
    var processes: [ActionProcess] = []
    var opened: [URL] = []
    var settingsDestinations: [URL] = []
    var allowedSubstitutions: [Bool] = []
    var revealed: [URL] = []
    var inspected: [URL] = []

    func runningApplications(identifier: String?) -> [any LauncherRunningInstance] { processes }
    func open(_ url: URL, allowsRunningApplicationSubstitution: Bool) async throws {
        opened.append(url)
        allowedSubstitutions.append(allowsRunningApplicationSubstitution)
    }
    func reveal(_ url: URL) { revealed.append(url) }
    func showInfo(_ url: URL) throws { inspected.append(url) }
    func openSettingsPane(_ destination: URL) async throws { settingsDestinations.append(destination) }
}

@MainActor
final class LauncherApplicationActionsTests: XCTestCase {
    func testSettingsPagesOpenInSettingsWithOnlyApplicableActions() async throws {
        let system = ActionSystem()
        let service = LauncherApplicationActions(system: system)
        let file = URL(fileURLWithPath: "/fixture/Display.appex", isDirectory: true)
        let destination = try XCTUnwrap(URL(string: "x-apple.systempreferences:example.Display"))
        let app = LauncherApplication(id: "settings:example.display", name: "显示器", url: file,
                                      bundleIdentifier: "example.Display", openURL: destination)
        system.processes = [ActionProcess(at: file)]
        XCTAssertEqual(service.enabledActions(for: app), [.open, .editAlias, .showInfo, .revealInFinder])
        try await service.perform(.open, for: app)
        XCTAssertEqual(system.settingsDestinations, [destination])
        XCTAssertTrue(system.opened.isEmpty)
        for action in [LauncherAction.quit, .restart] {
            do {
                try await service.perform(action, for: app)
                XCTFail("Unexpected settings action: \(action)")
            } catch LauncherApplicationActions.Failure.unavailable {}
        }
        XCTAssertEqual(system.processes.first?.quitRequests, 0)
        try await service.perform(.revealInFinder, for: app)
        XCTAssertEqual(system.revealed, [file])
        try await service.perform(.showInfo, for: app)
        XCTAssertEqual(system.inspected, [file])
    }

    private func withApp(identifier: String? = "Example.MixedCase",
                         _ run: (LauncherApplication, ActionSystem, LauncherApplicationActions) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Example.app", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info = ["CFBundleName": "Example", "CFBundlePackageType": "APPL"]
        info["CFBundleIdentifier"] = identifier
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let app = LauncherApplication(id: identifier?.lowercased() ?? url.path, name: "示例", url: url,
                                      bundleIdentifier: identifier)
        let system = ActionSystem()
        try await run(app, system, LauncherApplicationActions(system: system, exitGrace: .zero))
    }

    func testFinderActionsAndOpenUseTheSelectedApplication() async throws {
        try await withApp { app, system, actions in
            XCTAssertEqual(actions.enabledActions(for: app), [.open, .revealInFinder, .editAlias, .showInfo])
            try await actions.perform(.open, for: app)
            try await actions.perform(.revealInFinder, for: app)
            try await actions.perform(.showInfo, for: app)
            XCTAssertEqual(system.opened, [app.url])
            XCTAssertEqual(system.allowedSubstitutions, [true])
            XCTAssertEqual(system.revealed, [app.url])
            XCTAssertEqual(system.inspected, [app.url])
        }
    }

    func testApplicationWithoutAnIdentifierUsesItsBundlePathForRunningState() async throws {
        try await withApp(identifier: nil) { app, system, actions in
            let differentURL = app.url.deletingLastPathComponent().appendingPathComponent("Different.app")
            let other = ActionProcess(at: differentURL)
            system.processes = [other]
            XCTAssertFalse(actions.enabledActions(for: app).contains(.quit))
            let match = ActionProcess(at: app.url)
            system.processes.append(match)
            XCTAssertTrue(actions.enabledActions(for: app).contains(.quit))
            try await actions.perform(.quit, for: app)
            XCTAssertEqual(match.quitRequests, 1)
            XCTAssertEqual(other.quitRequests, 0)
        }
    }

    func testRestartClosesOnlyInstancesOfTheSelectedBundlePath() async throws {
        try await withApp { app, system, actions in
            let target = ActionProcess(at: app.url)
            let other = ActionProcess(at: app.url.deletingLastPathComponent().appendingPathComponent("Other.app"))
            system.processes = [other]
            XCTAssertFalse(actions.enabledActions(for: app).contains(.restart))
            system.processes.append(target)
            XCTAssertTrue(actions.enabledActions(for: app).isSuperset(of: [.quit, .restart]))
            try await actions.perform(.restart, for: app)
            XCTAssertEqual(target.quitRequests, 1)
            XCTAssertEqual(other.quitRequests, 0)
            XCTAssertEqual(system.opened.map(\.path), [app.url.resolvingSymlinksInPath().path])
            XCTAssertEqual(system.allowedSubstitutions, [false])
            XCTAssertFalse(actions.enabledActions(for: app).contains(.quit))
        }
    }

    func testRefusedQuitAndSaveSheetPreventRelaunch() async throws {
        try await withApp { app, system, actions in
            let target = ActionProcess(at: app.url)
            system.processes = [target]
            target.acceptsQuit = false
            do {
                try await actions.perform(.restart, for: app)
                XCTFail("A refused quit cannot relaunch")
            } catch LauncherApplicationActions.Failure.quitRefused {}
            target.acceptsQuit = true
            target.exitsImmediately = false
            do {
                try await actions.perform(.restart, for: app)
                XCTFail("A still running app cannot relaunch")
            } catch LauncherApplicationActions.Failure.quitTimedOut {}
            try await actions.perform(.quit, for: app)
            XCTAssertEqual(target.quitRequests, 3)
            XCTAssertTrue(system.opened.isEmpty)
        }
    }

    func testFinderCurrentProcessAndProhibitedServicesCannotBeTerminated() async throws {
        try await withApp(identifier: "com.apple.finder") { app, system, actions in
            system.processes = [ActionProcess(at: app.url)]
            XCTAssertFalse(actions.enabledActions(for: app).contains(.quit))
            do {
                try await actions.perform(.restart, for: app)
                XCTFail("Finder cannot be restarted")
            } catch LauncherApplicationActions.Failure.unavailable {}
            XCTAssertEqual(system.processes.first?.quitRequests, 0)
        }
        try await withApp { app, system, actions in
            let process = ActionProcess(at: app.url)
            system.processes = [process]
            process.activationPolicy = .prohibited
            XCTAssertFalse(actions.enabledActions(for: app).contains(.restart))
            process.activationPolicy = .regular
            process.processIdentifier = ProcessInfo.processInfo.processIdentifier
            XCTAssertFalse(actions.enabledActions(for: app).contains(.quit))
        }
    }
}
