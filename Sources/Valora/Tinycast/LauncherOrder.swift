// Adapted from Tinycast, Copyright (C) 2026 Abue Ammar. SPDX-License-Identifier: AGPL-3.0-or-later
// The application-result path in HapiGo 2.23.1 (514) builds ordered buckets of
// folded names (0x1003a18fc). It applies the result limit after merging the buckets.
import Foundation

struct SearchProfile: Sendable {
    private let fields: Data

    init(names: Set<String>, settingsKeywords: Set<String>) {
        var forms: Set<String> = []
        for value in names.union(settingsKeywords) {
            let name = FuzzyMatch.normalized(value.replacingOccurrences(of: "‑", with: "-"))
            guard !name.isEmpty, !name.utf8.contains(0) else { continue }
            forms.insert(name)
            if name.contains(" ") {
                forms.insert(name.replacingOccurrences(of: " ", with: ""))
            }
            if name.contains("-") {
                forms.insert(name.replacingOccurrences(of: "-", with: ""))
                forms.insert(name.replacingOccurrences(of: "-", with: " "))
            }

            // Uppercase letters are a separate indexed name, e.g. Google Chrome → gc.
            let capitals = value.filter(\.isUppercase)
            if !capitals.isEmpty { forms.insert(FuzzyMatch.normalized(capitals)) }
            if capitals.count > 1, names.contains(value) {
                // Keep spaced keyboard input for existing CamelCase application names.
                let spaced = value.replacingOccurrences(of: "(?<=[a-z])(?=[A-Z])", with: " ", options: .regularExpression)
                forms.insert(FuzzyMatch.normalized(spaced))
            }
            if let reading = ScriptRomanization.latin(value) {
                let words = reading.split(separator: " ")
                forms.insert(reading)
                forms.insert(words.joined())
                forms.insert(String(words.compactMap(\.first)))
            }
        }
        forms.remove("")
        // Delimit each field. Four literal byte searches preserve field boundaries
        // while letting a settings page index hundreds of terms without per-key allocations.
        fields = Data(("\u{0}" + forms.joined(separator: "\u{0}") + "\u{0}").utf8)
    }

    fileprivate func match(_ query: LauncherOrder.Query) -> LauncherOrder.Match? {
        if fields.range(of: query.exact) != nil { return .exact }
        if fields.range(of: query.prefix) != nil { return .prefix }
        if fields.range(of: query.suffix) != nil { return .suffix }
        if fields.range(of: query.substring) != nil { return .substring }
        return nil
    }
}

enum LauncherOrder {
    struct Query: Sendable {
        fileprivate let typed: String
        fileprivate let exact: Data
        fileprivate let prefix: Data
        fileprivate let suffix: Data
        fileprivate let substring: Data

        init(_ raw: String) {
            let normalized = FuzzyMatch.normalized(raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            typed = normalized
            let field = normalized.allSatisfy { $0 == "-" }
                ? normalized : normalized.replacingOccurrences(of: "-", with: " ")
            exact = Data(("\u{0}" + field + "\u{0}").utf8)
            prefix = Data(("\u{0}" + field).utf8)
            suffix = Data((field + "\u{0}").utf8)
            substring = Data(field.utf8)
        }
    }

    fileprivate enum Match: Int, CaseIterable {
        case exactAlias, prefixAlias, substringAlias, exact, prefix, suffix, substring
    }

    static func ranked<Item>(
        _ items: [Item], query: Query, limit: Int, profile: (Item) -> SearchProfile, alias: (Item) -> String?
    ) -> [Item] {
        guard limit > 0, !query.typed.isEmpty, !query.typed.utf8.contains(0) else { return [] }
        var buckets = Array(repeating: [Item](), count: Match.allCases.count)
        for item in items {
            let match: Match?
            if let alias = alias(item), alias.contains(query.typed) {
                if alias == query.typed {
                    match = .exactAlias
                } else {
                    match = alias.hasPrefix(query.typed) ? .prefixAlias : .substringAlias
                }
            } else {
                match = profile(item).match(query)
            }
            guard let match else { continue }
            // Input is already ordered by last use, including ties with settings keywords.
            if buckets[match.rawValue].count < limit { buckets[match.rawValue].append(item) }
        }
        var result: [Item] = []
        for bucket in buckets {
            result.append(contentsOf: bucket.prefix(limit - result.count))
            if result.count == limit { break }
        }
        return result
    }
}
