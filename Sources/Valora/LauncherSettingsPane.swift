import Foundation

struct LauncherSettingsPane: Sendable {
    static let roots = [
        URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications/System Settings.app/Contents/PlugIns", isDirectory: true),
        URL(fileURLWithPath: "/System/Cryptexes/App/System/Library/CoreServices", isDirectory: true),
        URL(fileURLWithPath: "/Library/PreferencePanes", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/PreferencePanes", isDirectory: true)
    ]

    let name: String
    let bundleIdentifier: String
    let openURL: URL
    let alternateNames: Set<String>
    let keywords: Set<String>

    static func read(at url: URL, preferredLanguages: [String] = Locale.preferredLanguages) -> Self? {
        guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty else { return nil }
        let route: URL
        let keywords: Set<String>
        switch url.pathExtension.lowercased() {
        case "appex":
            guard let metadata = info["EXAppExtensionAttributes"] as? [String: Any],
                  metadata["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui",
                  let attributes = metadata["SettingsExtensionAttributes"] as? [String: Any] else { return nil }
            if identifier == "com.apple.Home.PrivacySettingsExtension" {
                // Home is a child of Privacy & Security. Its own extension has no URL handler.
                route = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_HomeKit")!
            } else {
                guard attributes["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true,
                      identifier.utf8.allSatisfy({ byte in
                          (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 46
                      }),
                      let destination = URL(string: "x-apple.systempreferences:" + identifier) else { return nil }
                route = destination
            }
            keywords = searchTerms(in: bundle, languages: preferredLanguages)
        case "prefpane":
            guard !identifier.lowercased().hasPrefix("com.apple."),
                  ["BNDL", "pref"].contains(info["CFBundlePackageType"] as? String ?? ""),
                  let principal = info["NSPrincipalClass"] as? String, !principal.isEmpty,
                  bundle.executableURL != nil else { return nil }
            // System Settings is the registered viewer for installed third-party preference pane files.
            route = url
            keywords = []
        default: return nil
        }
        // The Battery pane's InfoPlist contains only its internal name. Apple ships the
        // user-facing title in Localizable, under the battery sidebar representation's key.
        let sidebarTitleKey = identifier == "com.apple.Battery-Settings.extension" ? "BATTERY_PREF_TITLE" : nil
        // Each localization supplies one visible title. Lower-priority InfoPlist keys
        // can contain extension implementation names such as “CD与DVD设置扩展”.
        let names = LauncherLocalizedName(bundle: bundle, filename: url.deletingPathExtension().lastPathComponent,
                                          preferredLanguages: preferredLanguages, localizedTitleKey: sidebarTitleKey,
                                          includeAllBundleNames: false)
        return Self(name: names.display, bundleIdentifier: identifier, openURL: route,
                    alternateNames: names.searchNames, keywords: keywords)
    }

    static func normalizedKeyword(_ value: String) -> String {
        FuzzyMatch.normalized(value.replacingOccurrences(of: "\u{2011}", with: "-")
            .split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    private static func searchTerms(in bundle: Bundle, languages: [String]) -> Set<String> {
        var visited: Set<String> = []
        var files: [URL] = []
        for preferences in [languages, ["en"], ["zh-Hans"]] {
            guard let locale = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: preferences).first,
                  visited.insert(locale).inserted,
                  let directory = bundle.url(forResource: locale, withExtension: "lproj"),
                  let contents = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [],
                                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in contents where file.pathExtension == "searchTerms" { files.append(file) }
        }

        var terms: Set<String> = []
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let groups = plist as? [String: Any] else { continue }
            for case let group as [String: Any] in groups.values {
                for row in group["localizableStrings"] as? [[String: Any]] ?? [] {
                    guard let title = row["title"] as? String, !title.isEmpty else { continue }
                    terms.insert(normalizedKeyword(title))
                    if let index = row["index"] as? String {
                        for term in index.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" }) {
                            terms.insert(normalizedKeyword(String(term)))
                        }
                    }
                }
            }
        }
        terms.remove("")
        return terms
    }
}
