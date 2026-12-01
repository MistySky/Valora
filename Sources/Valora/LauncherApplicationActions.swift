// Adapted from Tinycast/Features/Launcher/Service/AppLauncher.swift.
// Copyright (C) 2026 Abue Ammar. SPDX-License-Identifier: AGPL-3.0-or-later
// Valora additions, 2026-11-30: action availability and system settings support.
import AppKit

@MainActor
protocol LauncherRunningInstance {
    var bundleURL: URL? { get }
    var processIdentifier: pid_t { get }
    var activationPolicy: NSApplication.ActivationPolicy { get }
    var isTerminated: Bool { get }
    func terminate() -> Bool
}

extension NSRunningApplication: LauncherRunningInstance {}

@MainActor
protocol LauncherActionSystem {
    func runningApplications(identifier: String?) -> [any LauncherRunningInstance]
    func open(_ url: URL, allowsRunningApplicationSubstitution: Bool) async throws
    func openSettingsPane(_ destination: URL) async throws
    func reveal(_ url: URL)
    func showInfo(_ url: URL) throws
}

@MainActor
private final class WorkspaceActionSystem: LauncherActionSystem {
    func runningApplications(identifier: String?) -> [any LauncherRunningInstance] {
        let running = NSWorkspace.shared.runningApplications
        guard let identifier else { return running }
        return running.filter { $0.bundleIdentifier == identifier }
    }

    func open(_ url: URL, allowsRunningApplicationSubstitution: Bool) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = allowsRunningApplicationSubstitution
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    func openSettingsPane(_ destination: URL) async throws {
        guard let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences")
        else { throw LauncherApplicationActions.Failure.unavailable }
        _ = try await NSWorkspace.shared.open([destination], withApplicationAt: settings, configuration: .init())
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func showInfo(_ url: URL) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // Finder advertises this filenames format for its Show Info service.
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        board.declareTypes([filenames], owner: nil)
        guard board.setPropertyList([url.path], forType: filenames),
              NSPerformService("Finder/Show Info", board) else {
            throw LauncherApplicationActions.Failure.unavailable
        }
    }
}

@MainActor
final class LauncherApplicationActions {
    enum Failure: Error { case unavailable, quitRefused, quitTimedOut }

    private let system: any LauncherActionSystem
    private let exitGrace: Duration
    private var pendingTermination: Set<URL> = []
    private static let baseActions: Set<LauncherAction> = [
        .open, .editAlias, .showInfo, .revealInFinder
    ]

    convenience init() { self.init(system: WorkspaceActionSystem()) }

    init(system: any LauncherActionSystem, exitGrace: Duration = .seconds(5)) {
        self.system = system
        self.exitGrace = exitGrace
    }

    func enabledActions(for app: LauncherApplication) -> Set<LauncherAction> {
        guard app.openURL == nil, !terminableInstances(at: app.url, identifier: app.bundleIdentifier).isEmpty else {
            return Self.baseActions
        }
        return Self.baseActions.union([.quit, .restart])
    }

    func perform(_ action: LauncherAction, for app: LauncherApplication) async throws {
        try Task.checkCancellation()
        if let destination = app.openURL {
            guard Self.baseActions.contains(action) else { throw Failure.unavailable }
            if action == .open { return try await system.openSettingsPane(destination) }
        }
        let url = app.url
        switch action {
        case .open: try await system.open(url, allowsRunningApplicationSubstitution: true)
        case .revealInFinder: system.reveal(url)
        case .showInfo: try system.showInfo(url)
        case .quit, .restart:
            try await terminate(app, restart: action == .restart)
        case .editAlias: throw Failure.unavailable
        }
    }

    private func terminableInstances(at target: URL, identifier: String?) -> [any LauncherRunningInstance] {
        // Finder respawns on quit. Other macOS session services must also stay outside lifecycle actions.
        let protected = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver"]
        if let id = identifier?.lowercased(),
           id == Bundle.main.bundleIdentifier?.lowercased() || protected.contains(id) { return [] }
        if !pendingTermination.isEmpty,
           pendingTermination.contains(target.resolvingSymlinksInPath().standardizedFileURL) { return [] }
        let instances = runningInstances(at: target, identifier: identifier)
        guard instances.allSatisfy({
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy != .prohibited
        }) else { return [] }
        return instances
    }

    private func runningInstances(at target: URL, identifier: String?) -> [any LauncherRunningInstance] {
        let instances = system.runningApplications(identifier: identifier)
        guard !instances.isEmpty else { return [] }
        let canonicalPath = target.resolvingSymlinksInPath().standardizedFileURL.path
        return instances.filter {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == canonicalPath
        }
    }

    private func terminate(_ app: LauncherApplication, restart: Bool) async throws {
        let target = app.url.resolvingSymlinksInPath().standardizedFileURL
        let identifier = app.bundleIdentifier
        let instances = terminableInstances(at: target, identifier: identifier)
        guard !instances.isEmpty else { throw Failure.unavailable }
        pendingTermination.insert(target)
        defer { pendingTermination.remove(target) }
        for instance in instances {
            guard instance.terminate() else { throw Failure.quitRefused }
        }
        guard restart else { return }
        let deadline = ContinuousClock.now + exitGrace
        while instances.contains(where: { !$0.isTerminated }) {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.quitTimedOut }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard runningInstances(at: target, identifier: identifier).isEmpty else { throw Failure.unavailable }
        try await system.open(target, allowsRunningApplicationSubstitution: false)
    }
}
