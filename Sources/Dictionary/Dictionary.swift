import Foundation

// Offline Chinese-English lookup over CC-CEDICT. Word frequencies (from jieba)
// are used only to rank results and to split sentences into words.

struct DictEntry {
    let traditional: String
    let simplified: String
    let pinyin: String            // numbered, as in CC-CEDICT: "ni3 hao3"
    let definitions: [String]

    // Search keys, precomputed at load time.
    let key: [UInt8]              // toneless pinyin without spaces, ü written as "v"
    let syllableEnds: [Int]       // end offset of each syllable within `key`
    let tones: [UInt8]            // tone of each syllable, 5 = neutral
    let english: [UInt8]          // lowercased definitions joined with "/"
    var weight: Double = 0        // ranking weight, higher is more common
}

struct ResultSection {
    let title: String?
    let entries: [DictEntry]
}

enum SearchMode: Int {
    case auto, pinyin, english
}

final class ChineseDictionary {
    private(set) var entries: [DictEntry] = []
    private var byWord: [String: [Int]] = [:]
    private var frequency: [String: Double] = [:]
    private var totalFrequency: Double = 1

    /// Common words whose other readings would otherwise outrank real matches.
    private static let primaryReading = [
        "的": "de5", "了": "le5", "着": "zhe5", "得": "de5", "么": "me5", "个": "ge4", "那": "na4", "没": "mei2",
        "南": "nan2", "吗": "ma5", "啊": "a5", "吧": "ba5", "呀": "ya5", "啦": "la5", "重": "zhong4",
        "空": "kong1", "相": "xiang1", "嘛": "ma5",
    ]

    init(cedict: URL, frequencies: URL) throws {
        loadFrequencies(try Data(contentsOf: frequencies))
        let data = try Data(contentsOf: cedict)
        entries.reserveCapacity(130_000)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for line in bytes.split(separator: UInt8(ascii: "\n")) {
                if let entry = Self.parse(UnsafeRawBufferPointer(rebasing: line)) { entries.append(entry) }
            }
        }

        for (i, e) in entries.enumerated() {
            byWord[e.simplified, default: []].append(i)
            if e.traditional != e.simplified { byWord[e.traditional, default: []].append(i) }
        }
        for i in entries.indices { entries[i].weight = weight(of: entries[i]) }
    }

    // MARK: - Loading

    /// Format: `word count part-of-speech`
    private func loadFrequencies(_ data: Data) {
        var total = 0.0
        frequency.reserveCapacity(360_000)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for line in bytes.split(separator: UInt8(ascii: "\n")) {
                let parts = line.split(separator: UInt8(ascii: " "), maxSplits: 2)
                guard parts.count >= 2 else { continue }
                var n = 0.0
                for b in parts[1] where b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") {
                    n = n * 10 + Double(b - UInt8(ascii: "0"))
                }
                frequency[String(decoding: parts[0], as: UTF8.self)] = n
                total += n
            }
        }
        totalFrequency = max(total, 1)
    }

    /// Format: `Traditional Simplified [pin1 yin1] /definition/definition/`
    private static func parse(_ line: UnsafeRawBufferPointer) -> DictEntry? {
        guard line.first != UInt8(ascii: "#"),
              let space = line.firstIndex(of: UInt8(ascii: " ")),
              let open = line[space...].firstIndex(of: UInt8(ascii: "[")),
              let close = line[open...].firstIndex(of: UInt8(ascii: "]")),
              let slash = line[close...].firstIndex(of: UInt8(ascii: "/")),
              open > space + 1 else { return nil }
        func text<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
            String(decoding: Array(bytes), as: UTF8.self)
        }
        let definitions = line[slash...].split(separator: UInt8(ascii: "/"))
            .filter { !($0.count == 1 && $0.first == UInt8(ascii: "\r")) }
            .map { text($0) }
        guard !definitions.isEmpty else { return nil }

        // Build the search key: lowercase letters only, "u:" becomes "v".
        var key: [UInt8] = [], ends: [Int] = [], tones: [UInt8] = []
        for syllable in line[(open + 1)..<close].split(separator: UInt8(ascii: " ")) {
            let startCount = key.count
            var tone: UInt8 = 5
            for raw in syllable {
                let b = raw >= 65 && raw <= 90 ? raw + 32 : raw
                if b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z") {
                    key.append(b)
                } else if b == UInt8(ascii: ":"), key.last == UInt8(ascii: "u") {
                    key[key.count - 1] = UInt8(ascii: "v")
                } else if b >= UInt8(ascii: "1") && b <= UInt8(ascii: "5") {
                    tone = b - UInt8(ascii: "0")
                }
            }
            if key.count == startCount { continue }
            ends.append(key.count)
            tones.append(tone)
        }

        let english = line[(slash + 1)...].map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
        return DictEntry(traditional: text(line[..<space]), simplified: text(line[(space + 1)..<(open - 1)]),
                         pinyin: text(line[(open + 1)..<close]), definitions: definitions,
                         key: key, syllableEnds: ends, tones: tones, english: english)
    }

    // MARK: - Ranking

    /// A reading that only points elsewhere, so another reading of the same word should come first.
    private func isMinor(_ entry: DictEntry, siblings: [Int]) -> Bool {
        let prefixes = ["surname ", "variant of", "old variant", "(old) variant", "used in", "see "]
        if entry.definitions.allSatisfy({ d in prefixes.contains { d.hasPrefix($0) } }) { return true }
        // A proper-noun reading of a word that also has an ordinary reading.
        return entry.pinyin.first?.isUppercase == true
            && siblings.contains { entries[$0].pinyin.first?.isLowercase == true }
    }

    private func weight(of entry: DictEntry) -> Double {
        var w = (frequency[entry.simplified] ?? frequency[entry.traditional] ?? 0) + 1
        let siblings = byWord[entry.simplified] ?? []
        guard siblings.count > 1 else { return w }
        if isMinor(entry, siblings: siblings) { w *= 0.0005 }
        if let primary = Self.primaryReading[entry.simplified] {
            if entry.pinyin != primary { w *= 0.0005 }
        } else if entry.simplified.count == 1 {
            // Frequencies are per character, not per reading. Treat readings with fewer
            // definitions as the rarer ones (见 xiàn is much rarer than 见 jiàn).
            let most = siblings.map { entries[$0] }
                .filter { $0.simplified == entry.simplified }
                .map { $0.definitions.count }.max() ?? 1
            let share = Double(entry.definitions.count) / Double(max(most, 1))
            w *= share * share
        }
        return w
    }

    // MARK: - Search

    func search(_ rawQuery: String, mode: SearchMode = .auto) -> [ResultSection] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return [] }
        if query.unicodeScalars.contains(where: Self.isHan) { return searchChinese(query) }

        let parsed = mode == .english ? nil : Pinyin.parseQuery(query)
        let pinyin = parsed.map(searchPinyin) ?? (exact: [], prefix: [])
        // Tone marks or tone numbers mean the user is clearly typing pinyin.
        let toned = parsed?.constraints.isEmpty == false
        let english = mode == .pinyin || (mode == .auto && toned) ? [] : searchEnglish(query)

        let both = mode == .auto && !english.isEmpty && !(pinyin.exact.isEmpty && pinyin.prefix.isEmpty)
        let pinyinSection = ResultSection(title: both ? "Pinyin" : nil,
            entries: Array((pinyin.exact + pinyin.prefix).prefix(both ? 12 : 50)))
        let englishSection = ResultSection(title: both ? "English" : nil, entries: Array(english.prefix(50)))

        // With no exact pinyin reading ("hello", "water"), English is the likelier intent.
        let ordered = pinyin.exact.isEmpty && !english.isEmpty
            ? [englishSection, pinyinSection] : [pinyinSection, englishSection]
        return ordered.filter { !$0.entries.isEmpty }
    }

    private func searchChinese(_ query: String) -> [ResultSection] {
        var sections: [ResultSection] = []
        let word = query.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let exact = lookUp(word)

        if !exact.isEmpty {
            sections.append(ResultSection(title: nil, entries: exact))
            if word.count > 1 {
                let characters = characterEntries(word, readAs: exact[0])
                if !characters.isEmpty { sections.append(ResultSection(title: "Characters", entries: characters)) }
            }
        } else {
            var seen = Set<String>()
            let words = segment(query).filter { seen.insert($0).inserted }
            // Show only the likely readings of each word in a phrase.
            let breakdown = words.flatMap { word -> [DictEntry] in
                let found = lookUp(word)
                let best = found.first?.weight ?? 0
                return Array(found.filter { $0.weight >= best * 0.01 }.prefix(2))
            }
            if !breakdown.isEmpty {
                sections.append(ResultSection(title: "Words in this phrase", entries: breakdown))
            }
        }

        // Longer words, only meaningful for a short word-like query.
        if word.count <= 6 {
            var starting: [Int] = [], containing: [Int] = []
            for (i, e) in entries.enumerated() {
                if e.simplified == word || e.traditional == word { continue }
                if e.simplified.hasPrefix(word) || e.traditional.hasPrefix(word) { starting.append(i) }
                else if e.simplified.contains(word) || e.traditional.contains(word) { containing.append(i) }
            }
            if !starting.isEmpty {
                sections.append(ResultSection(title: "Words starting with \(word)", entries: top(starting, 20)))
            }
            if !containing.isEmpty {
                sections.append(ResultSection(title: "Words containing \(word)", entries: top(containing, 15)))
            }
        }
        return sections
    }

    /// All readings of a word (simplified or traditional), most common first.
    func lookUp(_ word: String) -> [DictEntry] {
        guard let ids = byWord[word] else { return [] }
        return top(ids, ids.count)
    }

    /// One entry per character, using the reading it has inside `entry` (行 is háng in 银行).
    private func characterEntries(_ word: String, readAs entry: DictEntry) -> [DictEntry] {
        let aligned = entry.syllableEnds.count == word.count
        return word.enumerated().compactMap { i, character in
            let found = lookUp(String(character))
            guard aligned else { return found.first }
            let syllable = entry.key[(i == 0 ? 0 : entry.syllableEnds[i - 1])..<entry.syllableEnds[i]]
            let sameSound = found.filter { $0.key.elementsEqual(syllable) }
            return sameSound.first { $0.tones.first == entry.tones[i] } ?? sameSound.first ?? found.first
        }
    }

    /// How often a word occurs in ordinary text; traditional forms count as their simplified ones.
    func count(of word: String) -> Double? {
        if let n = frequency[word] { return n }
        guard let id = byWord[word]?.first else { return nil }
        return frequency[entries[id].simplified]
    }

    private func top(_ ids: [Int], _ limit: Int) -> [DictEntry] {
        ids.sorted { a, b in
            let x = entries[a], y = entries[b]
            if x.weight != y.weight { return x.weight > y.weight }
            if x.simplified.count != y.simplified.count { return x.simplified.count < y.simplified.count }
            return a < b
        }.prefix(limit).map { entries[$0] }
    }

    /// Splits Chinese text into the most probable sequence of dictionary words.
    func segment(_ text: String) -> [String] {
        segmentRanges(text).map { String(text[$0]) }
    }

    func segmentRanges(_ text: String) -> [Range<String.Index>] {
        let runs = text.split { $0.isWhitespace || $0.isPunctuation || $0.isSymbol }
        var result: [Range<String.Index>] = []
        for run in runs {
            let starts = Array(run.indices) + [run.endIndex]
            let n = starts.count - 1
            var score = [Double](repeating: 0, count: n + 1)
            var next = [Int](repeating: n, count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                score[i] = -Double.infinity
                for j in i..<min(n, i + 16) {
                    let word = String(run[starts[i]..<starts[j + 1]])
                    let known = byWord[word] != nil
                    if !known && j > i { continue }
                    // Dictionary words that are rare or missing in the frequency list get a floor.
                    let f = max(count(of: word) ?? 1, known && j > i ? 20 : 1)
                    let s = log(f / totalFrequency) + score[j + 1]
                    if s > score[i] { score[i] = s; next[i] = j + 1 }
                }
            }
            var i = 0
            while i < n {
                let range = starts[i]..<starts[next[i]]
                let word = String(run[range])
                if byWord[word] != nil && word.unicodeScalars.contains(where: Self.isHan) { result.append(range) }
                i = next[i]
            }
        }
        return result
    }

    private func searchPinyin(_ query: Pinyin.Query) -> (exact: [DictEntry], prefix: [DictEntry]) {
        var exact: [Int] = [], prefix: [Int] = []
        let n = query.letters.count
        for (i, e) in entries.enumerated() {
            guard e.key.count >= n, e.key.starts(with: query.letters), query.matches(e) else { continue }
            if e.key.count == n { exact.append(i) } else { prefix.append(i) }
        }
        return (top(exact, 50), top(prefix, 50))
    }

    private func searchEnglish(_ query: String) -> [DictEntry] {
        var q = query.lowercased()
        if q.hasPrefix("to ") { q.removeFirst(3) }
        let needle = Array(q.utf8)
        guard needle.count >= 2 else { return [] }

        var hits: [(tier: Int, score: Double, index: Int)] = []
        for (i, e) in entries.enumerated() {
            let found = e.english.withUnsafeBytes { hay in
                needle.withUnsafeBytes { memmem(hay.baseAddress, hay.count, $0.baseAddress, $0.count) != nil }
            }
            if !found { continue }

            var best: (tier: Int, position: Int)?
            let senses = String(decoding: e.english, as: UTF8.self).split { $0 == "/" || $0 == ";" }
            for (position, sense) in senses.enumerated() {
                guard let tier = Self.matchTier(String(sense), q) else { continue }
                if best == nil || tier < best!.tier { best = (tier, position) }
            }
            if let best = best {
                hits.append((best.tier, log(e.weight + 1) - 0.8 * Double(best.position), i))
            }
        }
        hits.sort { $0.tier != $1.tier ? $0.tier < $1.tier : ($0.score != $1.score ? $0.score > $1.score : $0.index < $1.index) }
        return hits.prefix(50).map { entries[$0.index] }
    }

    /// 0 = the sense is the query, 1 = starts with it, 2 = contains the word, 3 = contains a word prefix.
    private static func matchTier(_ sense: String, _ q: String) -> Int? {
        var s = Substring(sense)
        while s.first == " " || s.first == "(" {
            if s.first == "(", let end = s.firstIndex(of: ")") { s = s[s.index(after: end)...] } else { s = s.dropFirst() }
        }
        for article in ["to ", "a ", "an ", "the "] where s.hasPrefix(article) {
            s = s.dropFirst(article.count)
            break
        }
        let core = s.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
        if core == q { return 0 }

        var tier: Int?
        var from = sense.startIndex
        while let range = sense.range(of: q, options: .literal, range: from..<sense.endIndex) {
            let startsWord = range.lowerBound == sense.startIndex || !sense[sense.index(before: range.lowerBound)].isLetter
            let endsWord = range.upperBound == sense.endIndex || !sense[range.upperBound].isLetter
            if startsWord && endsWord { return core.hasPrefix(q + " ") ? 1 : 2 }
            if startsWord && q.count >= 3 { tier = 3 }
            from = range.upperBound
        }
        return tier
    }

    static func isHan(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }
}
