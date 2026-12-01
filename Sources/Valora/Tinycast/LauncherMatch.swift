// Tinycast, Copyright (C) 2026 Abue Ammar.
// SPDX-License-Identifier: AGPL-3.0-or-later
// Upstream: https://github.com/abue-ammar/tinycast/tree/ea30b309809b1337a7716c4239a28a119d831fc5/Tinycast/Features/Launcher/Model/
// Normalization from SearchRelevance.swift. Shared by launcher fields, queries and aliases.
import Foundation

enum FuzzyMatch {
    static func normalized(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0.value >= 0xAD }) else {
            return value.lowercased()
        }
        // Composed first, so a Korean or Vietnamese IME's decomposed input folds like typed text.
        let composed = value.precomposedStringWithCanonicalMapping
        let scalars = composed.unicodeScalars.filter { $0.properties.generalCategory != .format }
        return String(String.UnicodeScalarView(scalars)).folding(options: folding, locale: nil)
    }

    /// Locale-independent: a Turkish fold maps "I" to "ı" and orphans every stored key.
    static let folding: String.CompareOptions = [
        .caseInsensitive, .diacriticInsensitive, .widthInsensitive
    ]
}
