import Foundation
import XCTest
@testable import Valora

@MainActor
final class LauncherSearchHistoryTests: XCTestCase {
    private func app(_ name: String) -> LauncherApplication {
        LauncherApplication(id: name, name: name, url: URL(fileURLWithPath: "/Apps/" + name + ".app"))
    }

    private func withHistory(_ body: (LauncherSearchHistory, UserDefaults) throws -> Void) throws {
        let suite = "ValoraTests.LauncherSearchHistory." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(LauncherSearchHistory(defaults: defaults), defaults)
    }

    func testLatestChoiceOfEligiblePathsWinsAcrossReopenWithAliasesFirst() throws {
        try withHistory { history, defaults in
            let browser = app("Browser"), chrome = app("Chrome"), chromium = app("Chromium")
            let exact = app("Exact alias"), prefix = app("Prefix alias"), outsideLimit = app("Not in matches")
            let matches = [exact, prefix, browser, chrome, chromium]
            history.record(query: "chrome", app: chrome)
            history.record(query: "chromium", app: chromium)
            history.record(query: "ch", app: browser)
            history.record(query: "chrome", app: chrome)
            history.record(query: "ch", app: outsideLimit)
            let reopened = LauncherSearchHistory(defaults: defaults)
            let aliases = [exact.id: "ch", prefix.id: "chx"]
            XCTAssertEqual(reopened.promote(matches, for: "CH", alias: { aliases[$0.id] }),
                           [exact, prefix, chrome, browser, chromium])
            XCTAssertEqual(reopened.promote([browser, chromium, chrome], for: "chro", alias: { _ in nil }),
                           [chrome, chromium, browser])
        }
    }

    func testStoredQueryIsVerbatimAndComparedWithTheLowercasedCurrentPrefix() throws {
        try withHistory { history, _ in
            let first = app("First"), next = app("Second")
            let matches = [first, next]
            history.record(query: "   ", app: next)
            history.record(query: "CHROME", app: next)
            XCTAssertEqual(history.promote(matches, for: "ch", alias: { _ in nil }), matches)
            history.record(query: "ch", app: next)
            XCTAssertEqual(history.promote(matches, for: "chrome", alias: { _ in nil }), matches)
            XCTAssertEqual(history.promote(matches, for: "", alias: { _ in nil }), matches)
            XCTAssertEqual(history.promote(matches, for: "CH", alias: { _ in nil }), [next, first])
        }
    }

    func testSettingsPageAndAppWithTheSameNameRememberDifferentPaths() throws {
        try withHistory { history, defaults in
            let passwords = app("密码")
            let pane = LauncherApplication(id: "settings:passwords", name: "密码",
                                          url: URL(fileURLWithPath: "/Settings/Passwords.appex"))
            history.record(query: "密码", app: pane)
            let reopened = LauncherSearchHistory(defaults: defaults)
            XCTAssertEqual(reopened.promote([passwords, pane], for: "密", alias: { _ in nil }), [pane, passwords])
        }
    }

    func testBoundDropsOldestPairAndNeverAddsAnAbsentCandidate() throws {
        try withHistory { history, defaults in
            let first = app("First"), oldest = app("Oldest"), touched = app("Touched")
            let key = "applicationLauncherSearchHistory"
            let seeded = (0..<255).map { ["query": "prefix\($0)", "path": "/Apps/\($0).app"] }
                + [["query": "prefix", "path": oldest.url.path]]
            defaults.set(try JSONEncoder().encode(seeded), forKey: key)
            history.record(query: "prefix", app: touched)
            let data = try XCTUnwrap(defaults.data(forKey: key))
            let saved = try JSONDecoder().decode([[String: String]].self, from: data)
            XCTAssertEqual(saved.count, 256)
            XCTAssertFalse(saved.contains { $0["path"] == oldest.url.path })
            XCTAssertEqual(history.promote([first, oldest], for: "pre", alias: { _ in nil }), [first, oldest])
        }
    }
}
