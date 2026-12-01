import Foundation

@MainActor
final class LauncherSearchHistory {
    private struct Entry: Codable, Equatable {
        let query: String
        let path: String
    }

    private static let key = "applicationLauncherSearchHistory"
    private static let capacity = 256
    private let defaults: UserDefaults
    private lazy var entries: [Entry] = {
        guard let data = defaults.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(saved.prefix(Self.capacity))
    }()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func record(query: String, app: LauncherApplication) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = Entry(query: query, path: app.url.path)
        guard entries.first != entry else { return }
        entries.removeAll { $0 == entry }
        entries.insert(entry, at: 0)
        if entries.count > Self.capacity { entries.removeLast() }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }

    func promote(_ matches: [LauncherApplication], for query: String,
                 alias: (LauncherApplication) -> String?) -> [LauncherApplication] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard matches.count > 1, !keyword.isEmpty, !entries.isEmpty else { return matches }
        // HapiGo stores the field as typed. A shorter current query can recall a previous choice.
        var recentPaths: [String: Int] = [:]
        for (position, entry) in entries.enumerated() where entry.query.hasPrefix(keyword) {
            if recentPaths[entry.path] == nil { recentPaths[entry.path] = position }
        }
        guard !recentPaths.isEmpty else { return matches }

        let aliasTerm = FuzzyMatch.normalized(query.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        var aliased: [LauncherApplication] = []
        var recent: [(Int, LauncherApplication)] = []
        var remaining: [LauncherApplication] = []
        for app in matches {
            if let alias = alias(app), FuzzyMatch.normalized(alias).contains(aliasTerm), !aliasTerm.isEmpty {
                aliased.append(app)
            } else if let position = recentPaths[app.url.path] {
                recent.append((position, app))
            } else {
                remaining.append(app)
            }
        }
        guard !recent.isEmpty else { return matches }
        return aliased + recent.sorted { $0.0 < $1.0 }.map(\.1) + remaining
    }
}
