import Foundation
import XCTest
@testable import Valora

@MainActor
final class LauncherLocalizedNameTests: XCTestCase {
    func testActivityMonitorUsesThePreferredTranslationAndKeepsOtherSearchNames() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Activity Monitor.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        // Apple ships the Chinese names in InfoPlist.loctable under region-based locale identifiers.
        let strings = [
            "en": ["CFBundleDisplayName": "Activity Monitor"],
            "zh_CN": ["CFBundleName": "活动监视器"],
            "zh_TW": ["CFBundleName": "活動監視器"],
            "de": ["CFBundleDisplayName": "Aktivitätsanzeige"]
        ]
        for locale in strings.keys {
            try FileManager.default.createDirectory(at: resources.appendingPathComponent("\(locale).lproj"),
                                                    withIntermediateDirectories: true)
        }
        let id = "test.launcher.activity-monitor"
        let info = ["CFBundleDisplayName": "Activity Monitor", "CFBundleName": "Activity Monitor",
                    "CFBundlePackageType": "APPL", "CFBundleIdentifier": id, "CFBundleDevelopmentRegion": "en"]
        try write(info, to: contents.appendingPathComponent("Info.plist"))
        try write(strings, to: resources.appendingPathComponent("InfoPlist.loctable"))
        let bundle = try XCTUnwrap(Bundle(url: app))
        let names = LauncherLocalizedName(bundle: bundle, filename: "Activity Monitor", preferredLanguages: ["zh-Hans-CN", "de-DE"])
        XCTAssertEqual(names.display, "活动监视器")
        XCTAssertTrue(names.searchNames.isSuperset(of: ["活动监视器", "活動監視器", "Activity Monitor", "Aktivitätsanzeige"]))
        for (languages, expected) in [(["zh-Hant-TW"], "活動監視器"), (["en-GB"], "Activity Monitor"),
                                      (["it-IT", "de-DE"], "Aktivitätsanzeige")] {
            XCTAssertEqual(LauncherLocalizedName(bundle: bundle, filename: "Activity Monitor", preferredLanguages: languages).display, expected)
        }

        let suite = "ValoraTests.LauncherLocalizedName." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = LauncherCatalog(defaults: defaults, roots: [root])
        await catalog.refresh()
        for query in ["活动监视器", "活動監視器", "Activity Monitor", "huodongjianshiqi", "hdjsq"] {
            XCTAssertEqual(catalog.results(for: query).map(\.id), [id], query)
        }
    }

    func testUntranslatedAppUsesBundleDisplayNameAndSearchesItsFilename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("My Tool.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try write(["CFBundlePackageType": "APPL", "CFBundleName": "InternalName", "CFBundleDisplayName": "Visible Name"],
                  to: contents.appendingPathComponent("Info.plist"))
        let names = LauncherLocalizedName(bundle: try XCTUnwrap(Bundle(url: app)), filename: "My Tool", preferredLanguages: ["zh-Hans-CN"])
        XCTAssertEqual(names.display, "Visible Name")
        XCTAssertEqual(names.searchNames, ["My Tool", "InternalName", "Visible Name"])
    }

    private func write(_ plist: Any, to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: url)
    }
}
