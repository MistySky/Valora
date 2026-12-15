import ReferenceCore

extension LyricsTrackIdentity {
    /// The disk cache is shared across players. A mounted row also belongs
    /// to its source, including when that source is the empty string.
    var cacheKey: String { key(source: nil) }

    func presentationKey(source: String) -> String { key(source: source) }

    private func key(source: String?) -> String {
        // Keep the persisted field order and separator byte-for-byte.
        var fields: [String] = []
        fields.reserveCapacity(5)
        if let source { fields.append(source) }
        fields.append(title)
        fields.append(artist)
        fields.append(album)
        fields.append(String(durationSeconds))
        return fields.joined(separator: "\u{0}")
    }
}
