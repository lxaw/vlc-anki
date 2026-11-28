import Foundation

enum Pinyin {
    /// A typed query such as "nihao", "ni3 hao3" or "nǐ hǎo".
    struct Query {
        struct Constraint {
            let offset: Int       // index into `letters`
            let tone: UInt8
            let atEnd: Bool       // true for tone numbers, which close a syllable
        }
        let letters: [UInt8]
        let constraints: [Constraint]
        let boundaries: [Int]     // offsets where a space or apostrophe ends a syllable

        /// Checks the typed tones and syllable breaks; the letters are compared separately.
        func matches(_ entry: DictEntry) -> Bool {
            boundaries.allSatisfy { entry.syllableEnds.contains($0) } && constraints.allSatisfy { c in
                guard let i = entry.syllableEnds.firstIndex(where: { $0 > c.offset }) else { return false }
                if c.atEnd && entry.syllableEnds[i] != c.offset + 1 { return false }
                return entry.tones[i] == c.tone
            }
        }
    }

    private static let marked: [Character: (Character, UInt8)] = {
        var map: [Character: (Character, UInt8)] = [:]
        let rows: [(Character, String)] = [
            ("a", "āáǎà"), ("e", "ēéěè"), ("i", "īíǐì"), ("o", "ōóǒò"), ("u", "ūúǔù"), ("v", "ǖǘǚǜ"),
        ]
        for (base, forms) in rows {
            for (i, form) in forms.enumerated() { map[form] = (base, UInt8(i + 1)) }
        }
        return map
    }()

    /// Returns nil when the text cannot be pinyin.
    static func parseQuery(_ text: String) -> Query? {
        var letters: [UInt8] = []
        var constraints: [Query.Constraint] = []
        var boundaries: [Int] = []
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "u:", with: "v")
        for ch in normalized {
            if let (base, tone) = marked[ch] {
                constraints.append(.init(offset: letters.count, tone: tone, atEnd: false))
                letters.append(base.asciiValue!)
            } else if ch == "ü" {
                letters.append(UInt8(ascii: "v"))
            } else if ch.isASCII && ch.isLetter {
                letters.append(ch.asciiValue!)
            } else if ch.isASCII, let digit = ch.wholeNumberValue, digit <= 5, !letters.isEmpty {
                constraints.append(.init(offset: letters.count - 1, tone: digit == 0 ? 5 : UInt8(digit), atEnd: true))
            } else if ch == " " || ch == "'" || ch == "’" || ch == "-" {
                if !letters.isEmpty { boundaries.append(letters.count) }
            } else {
                return nil
            }
        }
        if letters.isEmpty { return nil }
        // A trailing space is just typing in progress.
        return Query(letters: letters, constraints: constraints,
                     boundaries: boundaries.filter { $0 < letters.count })
    }

    /// "ni3 hao3" -> "nǐ hǎo"
    static func display(_ numbered: String) -> String {
        numbered.split(separator: " ").map { syllable(String($0)) }.joined(separator: " ")
    }

    private static func syllable(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "u:", with: "ü").replacingOccurrences(of: "U:", with: "Ü")
        guard let last = s.last, let tone = last.wholeNumberValue, (1...5).contains(tone) else { return s }
        s.removeLast()
        if tone == 5 { return s }

        var chars = Array(s)
        let lower = chars.map { Character($0.lowercased()) }
        // The mark goes on a or e, on the o of "ou", and otherwise on the last vowel.
        var target = lower.firstIndex { $0 == "a" || $0 == "e" }
        if target == nil, let o = lower.firstIndex(of: "o"), o + 1 < lower.count, lower[o + 1] == "u" { target = o }
        if target == nil { target = lower.lastIndex { "iouü".contains($0) } }
        guard let t = target else { return s }

        let combining = ["\u{0304}", "\u{0301}", "\u{030C}", "\u{0300}"][tone - 1]
        chars[t] = Character((String(chars[t]) + combining).precomposedStringWithCanonicalMapping)
        return String(chars)
    }
}
