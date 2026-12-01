import Foundation
import XCTest
@testable import Valora

@MainActor
final class LauncherCatalogTests: XCTestCase {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "ValoraTests.LauncherCatalog." + UUID().uuidString
        let defaults: UserDefaults

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        @discardableResult
        func app(_ path: String, id: String, name: String, localized: String? = nil, background: Bool = false) throws -> URL {
            let app = root.appendingPathComponent(path, isDirectory: true)
            let contents = app.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": id,
                                       "CFBundleName": name, "LSBackgroundOnly": background]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            if let localized {
                let translation = contents.appendingPathComponent("Resources/zh-Hans.lproj", isDirectory: true)
                try FileManager.default.createDirectory(at: translation, withIntermediateDirectories: true)
                let strings = try PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": localized],
                                                                 format: .binary, options: 0)
                try strings.write(to: translation.appendingPathComponent("InfoPlist.strings"))
            }
            return app
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testLocalizedNamesPinyinInitialsAndCaseFolding() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.app("WeChat.app", id: "test.wechat", name: "WeChat", localized: "微信")
        try fixture.app("Work Chat.app", id: "test.work", name: "企业微信")
        try fixture.app("QQ Music.app", id: "test.qqmusic", name: "QQ音乐")
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        await catalog.refresh()

        for query in ["微信", "WE CHAT", "wēixìn", "ＷＸ"] {
            XCTAssertEqual(catalog.results(for: query).first?.id, "test.wechat", query)
        }
        XCTAssertEqual(catalog.results(for: "qywx").first?.id, "test.work")
        for query in ["qqyy", "QQyinyue"] {
            XCTAssertEqual(catalog.results(for: query).first?.id, "test.qqmusic", query)
        }
        XCTAssertTrue(catalog.results(for: " ").isEmpty)
        XCTAssertTrue(catalog.results(for: "no such app").isEmpty)
    }

    func testAliasOutranksAnExactNamePersistsAfterMoveAndCanBeCleared() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try fixture.app("Work Chat.app", id: "test.work", name: "企业微信")
        try fixture.app("QW.app", id: "test.qw", name: "QW")
        let first = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        await first.refresh()
        let work = try XCTUnwrap(first.results(for: "企业微信").first)
        first.setAlias("  Qw ", for: work)
        XCTAssertEqual(first.alias(for: work), "Qw")
        XCTAssertEqual(first.results(for: "qw").map(\.id), ["test.work", "test.qw"])

        let moved = fixture.root.appendingPathComponent("Renamed.app", isDirectory: true)
        try FileManager.default.moveItem(at: original, to: moved)
        let reopened = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        await reopened.refresh()
        let result = try XCTUnwrap(reopened.results(for: "qw").first)
        XCTAssertEqual(result.url.lastPathComponent, "Renamed.app")
        XCTAssertEqual(reopened.alias(for: result), "Qw")
        reopened.setAlias("  ", for: result)
        XCTAssertNil(reopened.aliases[result.id])
        XCTAssertEqual(reopened.results(for: "qw").first?.id, "test.qw")
    }

    func testApplicationSearchUsesExactPrefixSuffixAndSubstringInOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.app("PhotoStudioCore.app", id: "test.humps", name: "PhotoStudioCore")
        try fixture.app("pscode.app", id: "test.prefix", name: "pscode")
        try fixture.app("mapspsc.app", id: "test.suffix", name: "mapspsc")
        try fixture.app("appspscpro.app", id: "test.contains", name: "appspscpro")
        try fixture.app("Hipxsycz.app", id: "test.sparse", name: "Hipxsycz")
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        await catalog.refresh()

        let buckets = ["test.humps", "test.prefix", "test.suffix", "test.contains"]
        XCTAssertEqual(catalog.results(for: "psc").map(\.id), buckets)
        XCTAssertEqual(catalog.results(for: "photo studio").first?.id, "test.humps")
        catalog.setAlias("psc", forID: "test.sparse")
        XCTAssertEqual(catalog.results(for: "psc").map(\.id), ["test.sparse"] + buckets)
    }

    func testDiscardReleasesCatalogAndPreservesSettingsForUninstalledApps() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.defaults.set(["test.gone": "formerly"], forKey: "applicationLauncherAliases")
        try fixture.app("Found.app", id: "test.found", name: "Found")
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        XCTAssertTrue(catalog.installedApplications().isEmpty)
        XCTAssertEqual(catalog.aliases["test.gone"], "formerly")
        await catalog.refresh()
        XCTAssertEqual(catalog.installedApplications().map(\.id), ["test.found"])
        catalog.setAlias("f", forID: "test.found")
        catalog.discardIndex()
        XCTAssertTrue(catalog.results(for: "f").isEmpty)
        XCTAssertTrue(catalog.installedApplications().isEmpty)
        XCTAssertEqual(catalog.aliases["test.found"], "f")
        let pendingPresentation = Task { @MainActor in await catalog.refresh() }
        pendingPresentation.cancel()
        await pendingPresentation.value
        XCTAssertTrue(catalog.installedApplications().isEmpty)
        catalog.setAlias("", forID: "test.gone")
        await catalog.refresh()
        XCTAssertEqual(catalog.results(for: "f").first?.id, "test.found")
        let reopened = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        XCTAssertEqual(reopened.aliases, ["test.found": "f"])
    }

    func testScansUtilityFoldersAndLinkedAppsButSkipsHelpersAndDuplicates() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let root = fixture.root.appendingPathComponent("Apps", isDirectory: true)
        try fixture.app("Apps/Utilities/Test Tool.app", id: "test.tool", name: "Test Tool")
        let linked = try fixture.app("Elsewhere/Link Target.app", id: "test.link", name: "Test Link")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Test Link.app"), withDestinationURL: linked)
        try fixture.app("Apps/Utilities/Test Tool.app/Contents/Helper.app", id: "test.helper", name: "Test Helper")
        try fixture.app("Other/Test Copy.app", id: "test.tool", name: "Test Copy")
        try fixture.app("Apps/Test Daemon.app", id: "test.daemon", name: "Test Daemon", background: true)
        try fixture.app("Apps/.hidden/Test Hidden.app", id: "test.hidden", name: "Test Hidden")
        try fixture.app("Apps/1/2/3/Test Deep.app", id: "test.deep", name: "Test Deep")
        try fixture.app("Elsewhere/Test Private.app", id: "test.private", name: "Test Private")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Linked Folder"),
                                                   withDestinationURL: fixture.root.appendingPathComponent("Elsewhere"))
        let other = fixture.root.appendingPathComponent("Other", isDirectory: true)
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [root, other])
        await catalog.refresh()
        XCTAssertEqual(Set(catalog.results(for: "test").map(\.id)), ["test.deep", "test.link", "test.tool"])
        XCTAssertEqual(catalog.results(for: "tool").first?.url.lastPathComponent, "Test Tool.app")
    }

    func testXcodeCompanionApplicationsAreSearchableAcrossBothInstallLayouts() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.app("Xcode.app", id: "com.apple.dt.Xcode", name: "Xcode")
        try fixture.app("Xcode.app/Contents/Applications/Instruments.app", id: "tools.instruments", name: "Instruments")
        try fixture.app("Xcode.app/Contents/Developer/Applications/Simulator.app", id: "tools.simulator", name: "Simulator")
        try fixture.app("Xcode.app/Contents/Frameworks/Private.app", id: "tools.private", name: "Private")
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        await catalog.refresh()
        XCTAssertEqual(Set(catalog.installedApplications().map(\.id)), ["com.apple.dt.xcode", "tools.instruments", "tools.simulator"])
    }

    func testWarmRefreshReusesResultsAndANewScanReflectsInstallsAndUninstalls() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.app("First.app", id: "test.first", name: "First")
        let warm = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root])
        let fresh = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root], freshness: .zero)
        async let one: Void = warm.refresh()
        async let two: Void = warm.refresh()
        _ = await (one, two)
        await fresh.refresh()
        try FileManager.default.removeItem(at: first)
        try fixture.app("Second.app", id: "test.second", name: "Second")
        await warm.refresh()
        XCTAssertEqual(warm.results(for: "first").count, 1)
        XCTAssertTrue(warm.results(for: "second").isEmpty)
        await fresh.refresh()
        XCTAssertTrue(fresh.results(for: "first").isEmpty)
        XCTAssertEqual(fresh.results(for: "second").map(\.id), ["test.second"])
    }

    func testRecentApplicationsUseSpotlightDatesAndReflectAnOpenBeforeSpotlightCatchesUp() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for name in ["Alpha", "Bravo", "Charlie", "Delta", "Echo"] {
            try fixture.app(name + ".app", id: "test." + name.lowercased(), name: name)
        }
        let dates: [String: TimeInterval] = ["Charlie.app": 8, "Delta.app": 9, "Echo.app": 8]
        let catalog = LauncherCatalog(defaults: fixture.defaults, roots: [fixture.root], freshness: .zero) { url in
            dates[url.lastPathComponent].map(Date.init(timeIntervalSince1970:))
        }
        await catalog.refresh()
        XCTAssertEqual(catalog.recentApplications(limit: 4).map(\.name), ["Delta", "Charlie", "Echo", "Alpha"])
        let bravo = try XCTUnwrap(catalog.results(for: "Bravo").first)
        catalog.didOpenApplication(bravo)
        XCTAssertEqual(catalog.recentApplications(limit: 2).map(\.name), ["Bravo", "Delta"])
        await catalog.refresh()
        XCTAssertEqual(catalog.recentApplications(limit: 2).map(\.name), ["Bravo", "Delta"])
        catalog.discardIndex()
        await catalog.refresh()
        XCTAssertEqual(catalog.recentApplications(limit: 1).first?.name, "Delta")
    }
}
