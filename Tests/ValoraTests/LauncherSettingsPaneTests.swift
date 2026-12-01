import Foundation
import XCTest
@testable import Valora

final class LauncherSettingsPaneTests: XCTestCase {
    private func write(_ object: Any, at file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0).write(to: file)
    }

    private func pane(in root: URL, filename: String, extensionPoint: String = "com.apple.Settings.extension.ui",
                      allowsRoute: Bool? = true, identifier: String = "example.Pane") throws -> URL {
        let url = root.appendingPathComponent(filename, isDirectory: true)
        var settings: [String: Any] = ["searchTermsFileName": "PageKeywords"]
        settings["allowsXAppleSystemPreferencesURLScheme"] = allowsRoute
        try write(["CFBundleIdentifier": identifier, "CFBundleName": "InternalName", "CFBundlePackageType": "XPC!",
                   "CFBundleDevelopmentRegion": "en", "EXAppExtensionAttributes": [
                    "EXExtensionPointIdentifier": extensionPoint, "SettingsExtensionAttributes": settings
                   ]], at: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    func testLocalizedPageIndexesShippedTermsAndOpensThePageURL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try pane(in: root, filename: "Display.appex")
        let resources = url.appendingPathComponent("Contents/Resources")
        try write(["CFBundleDisplayName": "显示器"], at: resources.appendingPathComponent("zh_CN.lproj/InfoPlist.strings"))
        try write(["CFBundleDisplayName": "Displays"], at: resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
        try write(["ambienceSection": ["localizableStrings": [["title": "原彩显示", "index": "  白平衡，中国，  "]]]],
                  at: resources.appendingPathComponent("zh_CN.lproj/PageKeywords.searchTerms"))
        try write(["ambienceSection": ["localizableStrings": [["title": "True Tone", "index": "  White BALANCE "]]]],
                  at: resources.appendingPathComponent("en.lproj/PageKeywords.searchTerms"))
        let page = try XCTUnwrap(LauncherSettingsPane.read(at: url, preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertEqual(page.name, "显示器")
        XCTAssertEqual(page.openURL.absoluteString, "x-apple.systempreferences:example.Pane")
        XCTAssertEqual(page.bundleIdentifier, "example.Pane")
        XCTAssertTrue(page.alternateNames.isSuperset(of: ["显示器", "Displays"]))
        XCTAssertEqual(page.keywords, ["原彩显示", "白平衡", "中国", "true tone", "white balance"])
        XCTAssertEqual(LauncherSettingsPane.normalizedKeyword("  WHITE   ＢＡＬＡＮＣＥ "), "white balance")
    }

    func testOnlyExplicitlyRoutableSettingsUIExtensionsAreIndexed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for url in [try pane(in: root, filename: "Widget.appex", extensionPoint: "com.apple.widgetkit-extension"),
                    try pane(in: root, filename: "Private.appex", allowsRoute: nil),
                    try pane(in: root, filename: "Disabled.appex", allowsRoute: false),
                    try pane(in: root, filename: "Invalid.appex", identifier: "example.Pane?anchor")] {
            XCTAssertNil(LauncherSettingsPane.read(at: url))
        }
    }

    func testHomePrivacyUsesTheVerifiedParentAnchor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try pane(in: root, filename: "HomePrivacySettingsExtension.appex", allowsRoute: nil,
                           identifier: "com.apple.Home.PrivacySettingsExtension")
        let home = try XCTUnwrap(LauncherSettingsPane.read(at: url))
        XCTAssertEqual(home.openURL.absoluteString,
                       "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_HomeKit")
        let other = try pane(in: root, filename: "Private.appex", allowsRoute: nil, identifier: "com.apple.Other.PrivacySettingsExtension")
        XCTAssertNil(LauncherSettingsPane.read(at: other))
    }

    func testBatteryAndSoundUseTheirLocalizedSettingsTitlesAndSearchNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let power = try pane(in: root, filename: "PowerPreferences.appex", identifier: "com.apple.Battery-Settings.extension")
        let resources = power.appendingPathComponent("Contents/Resources")
        try write(["BATTERY_PREF_TITLE": "电池"], at: resources.appendingPathComponent("zh_CN.lproj/Localizable.strings"))
        try write(["BATTERY_PREF_TITLE": "Battery"], at: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        let battery = try XCTUnwrap(LauncherSettingsPane.read(at: power, preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertEqual(battery.name, "电池")
        XCTAssertTrue(battery.alternateNames.isSuperset(of: ["电池", "Battery"]))

        let sound = try pane(in: root, filename: "Sound.appex", identifier: "com.apple.Sound-Settings.extension")
        let chinese = sound.appendingPathComponent("Contents/Resources/zh_CN.lproj")
        try write(["CFBundleDisplayName": "声效"], at: chinese.appendingPathComponent("InfoPlist.strings"))
        try write(["input": ["localizableStrings": [
            ["title": "声音输入", "index": "音频、麦克风， line‑in"],
            ["index": "不应被收录"]
        ]]], at: chinese.appendingPathComponent("Extra/Sound.searchTerms"))
        let soundPage = try XCTUnwrap(LauncherSettingsPane.read(at: sound, preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertEqual(soundPage.name, "声效")
        XCTAssertEqual(soundPage.keywords, ["声音输入", "音频", "麦克风", "line-in"])
    }

    func testOnlyTheVisibleTitleInEachLanguageBecomesASettingsName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (bundleName, title, internalTitle, englishTitle) in [
            ("DesktopSettings", "桌面与程序坞", "桌面设置", "Desktop & Dock"),
            ("CDsAndDVDs", "CD与DVD", "CD与DVD设置扩展", "CDs & DVDs")
        ] {
            let url = try pane(in: root, filename: bundleName + ".appex")
            try write(["CFBundleDisplayName": title, "CFBundleName": internalTitle],
                      at: url.appendingPathComponent("Contents/Resources/zh_CN.lproj/InfoPlist.strings"))
            try write(["CFBundleName": englishTitle],
                      at: url.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings"))
            let page = try XCTUnwrap(LauncherSettingsPane.read(at: url, preferredLanguages: ["zh-Hans-CN"]))
            XCTAssertEqual(page.name, title)
            XCTAssertTrue(page.alternateNames.isSuperset(of: [title, englishTitle]))
            XCTAssertFalse(page.alternateNames.contains(bundleName))
            XCTAssertFalse(page.alternateNames.contains("InternalName"))
            XCTAssertFalse(page.alternateNames.contains(where: { $0.contains("设置") }))
        }
    }

    func testThirdPartyPreferencePaneUsesItsFileAndAppleCompatibilityPaneIsSkipped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for identifier in ["example.Controls", "com.apple.preference.controls"] {
            let file = root.appendingPathComponent(identifier + ".prefPane", isDirectory: true)
            let contents = file.appendingPathComponent("Contents")
            try write(["CFBundleIdentifier": identifier, "CFBundleDisplayName": "Controls", "NSPrincipalClass": "ControlsPane",
                       "CFBundlePackageType": "BNDL", "CFBundleExecutable": "Controls"],
                      at: contents.appendingPathComponent("Info.plist"))
            let bin = contents.appendingPathComponent("MacOS", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data().write(to: bin.appendingPathComponent("Controls"))
            let page = LauncherSettingsPane.read(at: file)
            if identifier.hasPrefix("com.apple.") { XCTAssertNil(page) }
            else { XCTAssertEqual(page?.openURL, file) }
        }
    }

    @MainActor func testCatalogOffersSettingsKeywordsAfterNameOrAliasMatches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ValoraTests.LauncherPane." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let url = try pane(in: root, filename: "Displays.appex")
        let resources = url.appendingPathComponent("Contents/Resources")
        try write(["CFBundleDisplayName": "Displays"], at: resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
        try write(["section": ["localizableStrings": [["title": "True Tone"]]]],
                  at: resources.appendingPathComponent("en.lproj/PageKeywords.searchTerms"))
        let app = root.appendingPathComponent("Screen.app/Contents/Info.plist")
        try write(["CFBundleName": "Screen", "CFBundleIdentifier": "example.Screen", "CFBundlePackageType": "APPL"], at: app)
        let catalog = LauncherCatalog(defaults: defaults, roots: [root], settingsRoots: [root])
        await catalog.refresh()
        let paneID = "settings:example.pane"
        XCTAssertEqual(catalog.results(for: "displays").map(\.id), [paneID])
        XCTAssertEqual(catalog.results(for: "  TRUE   Tone ").map(\.id), [paneID])
        catalog.setAlias("true tone", forID: "example.screen")
        XCTAssertEqual(catalog.results(for: "true tone").map(\.id), ["example.screen", paneID])
        XCTAssertEqual(catalog.results(for: "true tone", limit: 1).map(\.id), ["example.screen"])
    }
}
