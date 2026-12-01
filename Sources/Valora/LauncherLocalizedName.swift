import Foundation

struct LauncherLocalizedName {
    let display: String
    let searchNames: Set<String>

    init(bundle: Bundle, filename: String, preferredLanguages: [String] = Locale.preferredLanguages,
         localizedTitleKey: String? = nil, includeAllBundleNames: Bool = true) {
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        let rawNames = keys.compactMap { bundle.infoDictionary?[$0] as? String }.filter { !$0.isEmpty }

        func localizedNames(in languages: [String]) -> [String] {
            let choices = languages.map { Locale.Language(identifier: $0) }
            var names = keys.compactMap { key in
                let name = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist", localizations: choices)
                return name.isEmpty || name == key ? nil : name
            }
            if let key = localizedTitleKey {
                let title = bundle.localizedString(forKey: key, value: nil, table: "Localizable", localizations: choices)
                if !title.isEmpty && title != key { names.insert(title, at: 0) }
            }
            return includeAllBundleNames ? names : Array(names.prefix(1))
        }

        // Implicit bundle lookups can inherit Valora's development language even when the Mac uses Chinese.
        // Let Foundation match the user's languages against the target app's .strings or compiled .loctable.
        let preferredNames = localizedNames(in: preferredLanguages)
        display = preferredNames.first ?? rawNames.first ?? filename
        var names = includeAllBundleNames ? Set(rawNames + preferredNames + [filename]) : [display]
        let searchableLanguages = Set(preferredLanguages + ["en", "zh-Hans", "zh-Hant"])
        for language in searchableLanguages where [language] != preferredLanguages {
            names.formUnion(localizedNames(in: [language]))
        }
        searchNames = names
    }
}
