import Foundation

/// One pronunciation of a word, defined in Chinese.
struct ChineseReading {
    struct Definition {
        let text: String
        let example: String?
    }
    let traditional: String
    let simplified: String          // empty when the source does not give one
    let isCrossStrait: Bool         // otherwise the Ministry of Education Revised Dictionary
    let pinyin: String
    let definitions: [Definition]

    var sourceName: String { isCrossStrait ? "两岸词典" : "重编国语辞典" }

    /// Whether this reading is pronounced like a CC-CEDICT entry.
    func isPronounced(like entry: DictEntry) -> Bool {
        pinyin.components(separatedBy: " · ").contains { variant in
            var text = variant.replacingOccurrences(of: "（[^）]*）|\\([^)]*\\)", with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "ɑ", with: "a").replacingOccurrences(of: "ɡ", with: "g")
            let letters = text.precomposedStringWithCanonicalMapping.filter {
                ($0.isLetter && !$0.unicodeScalars.contains(where: ChineseDictionary.isHan)) || $0 == " " || $0 == "'"
            }
            guard let query = Pinyin.parseQuery(letters) else { return false }
            return query.letters == entry.key && query.matches(entry)
                && query.constraints.count == entry.tones.filter { $0 != 5 }.count
        }
    }
}

/// Chinese-Chinese definitions, read from the table made by tools/convert_moedict.py.
/// Lines are only decoded when a word is looked up.
final class ChineseDefinitions {
    private let data: Data
    private var byTraditional: [String: [Range<Int>]] = [:]
    private var bySimplified: [String: [Range<Int>]] = [:]

    init(url: URL) throws {
        data = try Data(contentsOf: url)
        byTraditional.reserveCapacity(220_000)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for line in bytes.split(separator: UInt8(ascii: "\n")) {
                let fields = line.split(separator: UInt8(ascii: "\t"), maxSplits: 2, omittingEmptySubsequences: false)
                guard fields.count == 3 else { continue }
                let range = line.startIndex..<line.endIndex
                byTraditional[String(decoding: fields[0], as: UTF8.self), default: []].append(range)
                if !fields[1].isEmpty {
                    bySimplified[String(decoding: fields[1], as: UTF8.self), default: []].append(range)
                }
            }
        }
    }

    /// Readings of a word. When `entries` give pronunciations, matching readings are preferred.
    /// The cross-strait dictionary comes first because it covers modern usage.
    func readings(traditional: String, simplified: String, matching entries: [DictEntry] = []) -> [ChineseReading] {
        var ranges = byTraditional[traditional] ?? []
        if ranges.isEmpty { ranges = bySimplified[simplified] ?? byTraditional[simplified] ?? [] }
        let all = ranges.compactMap(decode)
        let crossStrait = all.filter { $0.isCrossStrait }, revised = all.filter { !$0.isCrossStrait }

        if !entries.isEmpty {
            for group in [crossStrait, revised] {
                let matched = group.filter { reading in entries.contains { reading.isPronounced(like: $0) } }
                if !matched.isEmpty { return matched }
            }
        }
        return crossStrait.isEmpty ? revised : crossStrait
    }

    private func decode(_ range: Range<Int>) -> ChineseReading? {
        let fields = String(decoding: data[range], as: UTF8.self)
            .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5 else { return nil }
        let definitions = fields[4].split(separator: "\u{1F}").map { item -> ChineseReading.Definition in
            let parts = item.split(separator: "\u{1E}", maxSplits: 1).map(String.init)
            return .init(text: parts.first ?? "", example: parts.count > 1 ? parts[1] : nil)
        }
        return ChineseReading(traditional: fields[0], simplified: fields[1], isCrossStrait: fields[2] == "c",
                              pinyin: fields[3], definitions: definitions)
    }
}
