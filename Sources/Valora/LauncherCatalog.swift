import Combine
import CoreServices
import Foundation

struct LauncherApplication: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
    var bundleIdentifier: String? = nil
    var openURL: URL? = nil
}

private struct LauncherIndexEntry: Sendable {
    let app: LauncherApplication
    let modificationDate: Date?
    let search: SearchProfile
    var lastUsed: Date?

    init?(url: URL, modificationDate: Date?) {
        let names: Set<String>
        let settingsKeywords: Set<String>
        if url.pathExtension.lowercased() == "app" {
            guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
                  info["CFBundlePackageType"] as? String == "APPL" || info["CFBundleExecutable"] is String,
                  info["LSBackgroundOnly"] as? Bool != true else { return nil }
            let localized = LauncherLocalizedName(bundle: bundle, filename: url.deletingPathExtension().lastPathComponent)
            let identifier = bundle.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            app = LauncherApplication(id: identifier?.lowercased() ?? url.resolvingSymlinksInPath().path,
                                      name: localized.display, url: url, bundleIdentifier: identifier)
            names = localized.searchNames
            settingsKeywords = []
        } else {
            guard let pane = LauncherSettingsPane.read(at: url) else { return nil }
            app = LauncherApplication(id: "settings:" + pane.bundleIdentifier.lowercased(), name: pane.name, url: url,
                                      bundleIdentifier: pane.bundleIdentifier, openURL: pane.openURL)
            names = pane.alternateNames.union([pane.name])
            settingsKeywords = pane.keywords
        }
        self.modificationDate = modificationDate

        search = SearchProfile(names: names.union(names.flatMap(Self.readings)), settingsKeywords: settingsKeywords)
    }

    private static func abbreviation(_ word: Substring) -> String {
        word.allSatisfy { $0.isUppercase || $0.isNumber } ? String(word) : String(word.prefix(1))
    }

    private static func readings(for name: String) -> [String] {
        let han = #"\p{Han}"#
        guard name.range(of: han, options: .regularExpression) != nil else { return [] }
        // The word tokenizer distinguishes the readings of 乐 in 音乐 and 娱乐.
        // A character-by-character Latin transform alone would index QQ音乐 as QQyinle.
        let string = name as NSString
        let range = CFRange(location: 0, length: string.length)
        guard let tokenizer = CFStringTokenizerCreate(nil, string, range, kCFStringTokenizerUnitWord,
                                                       Locale(identifier: "zh_CN") as CFLocale) else { return [] }
        var full = ""
        var initials = ""
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let token = string.substring(with: NSRange(location: range.location, length: range.length))
            guard token.range(of: han, options: .regularExpression) != nil else {
                full += token
                initials += abbreviation(token[...])
                continue
            }
            let contextual = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
            let pronunciation = contextual ?? token.applyingTransform(.toLatin, reverse: false) ?? token
            full += pronunciation.filter(\.isLetter)
            // Tone numbers mark the syllable boundaries in words such as yīn yuè.
            let numbered = pronunciation.applyingTransform(StringTransform(rawValue: "Latin-NumericPinyin"), reverse: false)
            var syllables = (numbered ?? pronunciation).split { !$0.isLetter }
            if syllables.count != token.count, let separated = token.applyingTransform(.toLatin, reverse: false) {
                syllables = separated.split { !$0.isLetter }
            }
            initials += syllables.map { String($0.prefix(1)) }.joined()
        }
        return [full, initials]
    }
}

@MainActor
final class LauncherCatalog: ObservableObject {
    private static let aliasesKey = "applicationLauncherAliases"
    private let defaults: UserDefaults
    private let roots: [URL]
    private let settingsRoots: [URL]
    private let freshness: Duration
    private let readLastUsed: @Sendable (URL) -> Date?
    private let searchHistory: LauncherSearchHistory
    // HapiGo's application search uses a session open time when present, then the indexed date.
    private var sessionLastUsed: [String: Date] = [:]
    @Published private(set) var aliases: [String: String]
    private var aliasKeys: [String: String]
    private var entries: [LauncherIndexEntry] = []
    private var lastRefresh: ContinuousClock.Instant?
    private var refreshTask: Task<Void, Never>?

    func installedApplications(limit: Int = .max) -> [LauncherApplication] {
        entries.prefix(max(0, limit)).map(\.app)
    }

    func recentApplications(limit: Int) -> [LauncherApplication] {
        entries.lazy.filter { $0.app.openURL == nil }.prefix(max(0, limit)).map(\.app)
    }

    func didOpenApplication(_ app: LauncherApplication, for query: String = "") {
        guard let index = entries.firstIndex(where: { $0.app.id == app.id }) else { return }
        let date = Date.now
        sessionLastUsed[app.id] = date
        entries[index].lastUsed = date
        entries.sort(by: Self.precedes)
        searchHistory.record(query: query, app: app)
    }

    init(defaults: UserDefaults, roots: [URL]? = nil, settingsRoots: [URL]? = nil, freshness: Duration = .seconds(60),
         readLastUsed: @escaping @Sendable (URL) -> Date? = LauncherCatalog.spotlightLastUsed) {
        self.defaults = defaults
        searchHistory = LauncherSearchHistory(defaults: defaults)
        self.readLastUsed = readLastUsed
        self.roots = roots ?? [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/AddPrinter.app", isDirectory: true)
        ]
        self.settingsRoots = settingsRoots ?? (roots == nil ? LauncherSettingsPane.roots : [])
        self.freshness = freshness
        let aliases = defaults.dictionary(forKey: Self.aliasesKey) as? [String: String] ?? [:]
        self.aliases = aliases
        aliasKeys = aliases.mapValues(FuzzyMatch.normalized)
    }

    func refresh() async {
        guard !Task.isCancelled else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        if let lastRefresh, lastRefresh.duration(to: .now) < freshness { return }

        let task = Task { [roots, settingsRoots, entries, readLastUsed] in
            guard !Task.isCancelled else { return }
            let scan = Task.detached(priority: .userInitiated) {
                Self.discover(in: roots, settingsRoots: settingsRoots, reusing: entries, readLastUsed: readLastUsed)
            }
            var discovered = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            guard !Task.isCancelled else { return }
            // Include launches which completed while the background scan was in flight.
            var retained: [String: Date] = [:]
            for index in discovered.indices {
                let id = discovered[index].app.id
                if let date = sessionLastUsed[id] {
                    retained[id] = date
                    discovered[index].lastUsed = date
                }
            }
            sessionLastUsed = retained
            self.entries = discovered.sorted(by: Self.precedes)
            self.lastRefresh = .now
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    func discardIndex() {
        refreshTask?.cancel()
        refreshTask = nil
        entries.removeAll()
        sessionLastUsed.removeAll()
        lastRefresh = nil
    }

    func results(for query: String, limit: Int = .max) -> [LauncherApplication] {
        guard limit > 0 else { return [] }
        let matches = LauncherOrder.ranked(entries, query: .init(query), limit: limit, profile: \.search,
                                           alias: { aliasKeys[$0.app.id] }).map(\.app)
        return searchHistory.promote(matches, for: query, alias: { aliasKeys[$0.id] })
    }

    func setAlias(_ alias: String, for app: LauncherApplication) {
        setAlias(alias, forID: app.id)
    }

    func setAlias(_ alias: String, forID id: String) {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let newValue = trimmed.isEmpty ? nil : trimmed
        guard aliases[id] != newValue else { return }
        aliasKeys[id] = newValue.map(FuzzyMatch.normalized)
        aliases[id] = newValue
        defaults.set(aliases, forKey: Self.aliasesKey)
    }

    func alias(for app: LauncherApplication) -> String {
        aliases[app.id] ?? ""
    }

    nonisolated static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url.resolvingSymlinksInPath() as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private nonisolated static func precedes(_ lhs: LauncherIndexEntry, _ rhs: LauncherIndexEntry) -> Bool {
        let left = lhs.lastUsed ?? .distantPast
        let right = rhs.lastUsed ?? .distantPast
        if left != right { return left > right }
        let order = lhs.app.name.localizedStandardCompare(rhs.app.name)
        return order == .orderedSame ? lhs.app.id < rhs.app.id : order == .orderedAscending
    }

    private nonisolated static func discover(in roots: [URL], settingsRoots: [URL], reusing previous: [LauncherIndexEntry],
                                             readLastUsed: @Sendable (URL) -> Date?) -> [LauncherIndexEntry] {
        let cached = Dictionary(uniqueKeysWithValues: previous.map { ($0.app.url, $0) })
        let properties: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var found: [String: LauncherIndexEntry] = [:]
        let manager = FileManager.default

        func addBundle(_ url: URL, values: URLResourceValues?) -> LauncherIndexEntry? {
            let date = values?.contentModificationDate
            let entry: LauncherIndexEntry?
            if let previous = cached[url], let date, previous.modificationDate == date,
               values?.isSymbolicLink != true {
                entry = previous
            } else {
                entry = autoreleasepool { LauncherIndexEntry(url: url, modificationDate: date) }
            }
            if let entry, found[entry.app.id] == nil { found[entry.app.id] = entry }
            return entry
        }

        func visit(_ url: URL) {
            guard !Task.isCancelled else { return }
            let values = try? url.resourceValues(forKeys: properties)
            if url.pathExtension.lowercased() == "app" {
                if let entry = addBundle(url, values: values), entry.app.id == "com.apple.dt.xcode" {
                    // Xcode has shipped its launchable developer tools in both locations.
                    for path in ["Contents/Applications", "Contents/Developer/Applications"] {
                        let directory = url.appendingPathComponent(path, isDirectory: true)
                        let apps = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(properties),
                                                                     options: [.skipsHiddenFiles])) ?? []
                        for app in apps where !Task.isCancelled && app.pathExtension.lowercased() == "app" {
                            _ = addBundle(app, values: try? app.resourceValues(forKeys: properties))
                        }
                    }
                }
                return
            }

            // Only traverse actual installation folders. Never follow a directory symlink or enter a package.
            guard values?.isDirectory == true, values?.isPackage != true,
                  values?.isSymbolicLink != true,
                  let children = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(properties),
                                                                  options: [.skipsHiddenFiles]) else { return }
            for child in children.sorted(by: { $0.path < $1.path }) {
                if Task.isCancelled { return }
                visit(child)
            }
        }
        for root in roots { visit(root) }
        for directory in settingsRoots {
            guard !Task.isCancelled else { return [] }
            // macOS's built-in panes live on the sealed system volume. Keep their localized
            // keywords while the catalog is active, without reopening unrelated extensions.
            if directory.path.hasPrefix("/System/") {
                let panes = previous.filter { $0.app.openURL != nil && $0.app.url.deletingLastPathComponent().path == directory.path }
                if !panes.isEmpty {
                    for pane in panes { found[pane.app.id] = pane }
                    continue
                }
            }
            let children = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(properties),
                                                             options: [.skipsHiddenFiles])) ?? []
            for url in children.sorted(by: { $0.path < $1.path }) {
                guard !Task.isCancelled else { return [] }
                if ["appex", "prefpane"].contains(url.pathExtension.lowercased()) {
                    _ = addBundle(url, values: try? url.resourceValues(forKeys: properties))
                }
            }
        }
        return found.values.compactMap { entry in
            guard !Task.isCancelled else { return nil }
            var current = entry
            current.lastUsed = entry.app.openURL == nil ? readLastUsed(entry.app.url) : nil
            return current
        }
    }
}
