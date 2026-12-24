import Foundation
import ReferenceCore

enum AlternateTiming {
    // Read only the flat lines/words records emitted by LRCLIB. Unsupported
    // YAML is rejected so the caller can use syncedLyrics without guessing.
    private struct Token {
        var text: String
        var start: Int?
        var end: Int?
    }

    static func lyricsfile(_ raw: String) -> LyricTimeline? {
        var output = [LyricLine]()
        var line: Token?
        var words = [Token]()
        var inWords = false
        var inLines = false
        func finish() -> Bool {
            guard let line else { return true }
            guard let start = line.start, start >= 0, start < 86_400_000 else { return false }
            var tokens = [LyricWord]()
            for (i, word) in words.enumerated() {
                let next = i + 1 < words.count ? words[i + 1].start : line.end
                guard let at = word.start, at >= start,
                      let end = word.end ?? next, end > at, end <= 86_400_000,
                      !word.text.isEmpty else { return false }
                tokens.append(LyricWord(text: word.text, start: Double(at) / 1000,
                                        duration: Double(end - at) / 1000))
            }
            guard tokens.isEmpty || tokens.map(\.text).joined() == line.text else { return false }
            output.append(LyricLine(start: Double(start) / 1000, text: line.text, words: tokens))
            return true
        }
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let field = rawLine.trimmingCharacters(in: .whitespaces)
            if !inLines { inLines = field == "lines:"; continue }
            if rawLine.hasPrefix("plain:") { break }
            if field.hasPrefix("- text: ") {
                var text = String(field.dropFirst(8))
                if text.first == "'", text.last == "'" {
                    text = String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
                } else if text.first == "\"" {
                    guard let decoded = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) else { return nil }
                    text = decoded
                } else if text == "|" || text == ">" { return nil }
                if inWords && rawLine.hasPrefix("  ") {
                    words.append(Token(text: text))
                } else {
                    guard finish() else { return nil }
                    line = Token(text: text)
                    words.removeAll(keepingCapacity: true)
                    inWords = false
                }
            } else if field == "words:" {
                inWords = true
            } else if field.hasPrefix("start_ms: ") || field.hasPrefix("end_ms: ") {
                let start = field.hasPrefix("start")
                guard let ms = Int(field.dropFirst(start ? 10 : 8)) else { return nil }
                if inWords {
                    guard !words.isEmpty else { return nil }
                    if start { words[words.count - 1].start = ms } else { words[words.count - 1].end = ms }
                } else if start { line?.start = ms } else { line?.end = ms }
            } else { return nil }
        }
        guard finish(), output.contains(where: { !$0.words.isEmpty }) else { return nil }
        return LyricTimeline(lines: output)
    }

    static func yrc(_ raw: String) -> LyricTimeline? {
        var lines = [LyricLine]()
        for line in raw.split(whereSeparator: \.isNewline) {
            guard let header = line.prefixMatch(of: /\[([0-9]+),[0-9]+\]/),
                  let start = Int(header.1), start < 86_400_000 else { continue }
            var rest = line[header.range.upperBound...]
            var words = [LyricWord]()
            while !rest.isEmpty {
                guard let mark = rest.prefixMatch(of: /\(([0-9]+),([0-9]+),[0-9]+\)/),
                      let at = Int(mark.1), at >= start, at < 86_400_000,
                      let length = Int(mark.2), (1...86_400_000).contains(length) else { return nil }
                rest = rest[mark.range.upperBound...]
                let next = rest.firstRange(of: /\([0-9]+,[0-9]+,[0-9]+\)/)?.lowerBound ?? rest.endIndex
                guard next != rest.startIndex else { return nil }
                words.append(LyricWord(text: String(rest[..<next]), start: Double(at) / 1000,
                                       duration: Double(length) / 1000))
                rest = rest[next...]
            }
            if !words.isEmpty {
                lines.append(LyricLine(start: Double(start) / 1000, text: words.map(\.text).joined(), words: words))
            }
        }
        return lines.isEmpty ? nil : LyricTimeline(lines: lines)
    }
}

extension AlternateTiming {
    /// LRCLIB may call entire phrases "words". Count Han characters and
    /// whitespace-delimited words only to rank sources, never to invent times.
    static func isWordLevel(_ timeline: LyricTimeline) -> Bool {
        var units = 0
        var marks = 0
        for line in timeline.lines {
            var count = 0
            var inWord = false
            for scalar in line.text.unicodeScalars {
                if scalar.properties.isIdeographic {
                    count += 1
                    inWord = false
                } else if CharacterSet.alphanumerics.contains(scalar) {
                    if !inWord { count += 1 }
                    inWord = true
                } else if scalar.properties.isWhitespace {
                    inWord = false
                }
            }
            units += count
            marks += min(count, line.words.count)
        }
        return marks > 0 && marks * 2 >= units
    }
}
