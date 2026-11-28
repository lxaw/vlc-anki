import Foundation

struct Cue: Equatable {
    let start: Int64      // milliseconds
    let end: Int64
    let text: String
}

/// A word that occurs in a set of subtitles.
struct VocabularyWord {
    let simplified: String
    let pinyin: String
    let english: String
    let count: Int
    let firstTime: Int64
    let commonness: Double     // occurrences in ordinary text; higher is more common
    var gloss = ""             // the short definition to display
}

enum SubtitleFile {
    static let extensions: Set<String> = ["srt", "ass", "ssa", "vtt"]

    /// Decodes a subtitle file of unknown encoding. Chinese subtitles are often GB18030 or Big5;
    /// `score` rates how natural a decoding looks so the right one can be chosen.
    static func decode(_ data: Data, score: (String) -> Double) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }
        let candidates: [CFStringEncodings] = [.GB_18030_2000, .big5_HKSCS_1999, .dosChineseTrad]
        let decoded = candidates.compactMap { candidate -> String? in
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(candidate.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: encoding))
        }
        return decoded.map { ($0, score($0)) }.max { $0.1 < $1.1 }?.0
    }

    /// Reads SubRip, WebVTT and (Advanced) SubStation Alpha.
    static func parse(_ text: String) -> [Cue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var cues: [Cue] = []

        if lines.contains(where: { $0.hasPrefix("[Events]") }) {
            for line in lines where line.hasPrefix("Dialogue:") {
                // Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
                let fields = line.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                guard fields.count == 10, let start = time(String(fields[1])),
                      let end = time(String(fields[2])) else { continue }
                let body = clean(String(fields[9]))
                if !body.isEmpty { cues.append(Cue(start: start, end: end, text: body)) }
            }
        } else {
            var i = 0
            while i < lines.count {
                guard let arrow = lines[i].range(of: "-->"),
                      let start = time(String(lines[i][..<arrow.lowerBound])),
                      // WebVTT may put positioning words after the end time.
                      let end = time(String(lines[i][arrow.upperBound...].split(separator: " ").first ?? ""))
                else { i += 1; continue }
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                      !lines[i].contains("-->") {
                    body.append(lines[i])
                    i += 1
                }
                let joined = clean(body.joined(separator: " "))
                if !joined.isEmpty { cues.append(Cue(start: start, end: end, text: joined)) }
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// "01:02:03,450" or "02:03.450" in milliseconds.
    fileprivate static func time(_ text: String) -> Int64? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return Int64((seconds * 1000).rounded())
    }

    /// Removes styling tags and line break codes.
    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\\{[^}]*\\}|<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\\\[Nnh]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Subtitle lines from speech recognition

extension SubtitleFile {
    /// A fragment of recognised speech. A character may be split between two fragments.
    struct Token {
        let start: Int64, end: Int64      // milliseconds
        let bytes: [UInt8]
    }

    /// Reads SubRip text byte by byte, because single fragments need not be valid UTF-8.
    static func tokens(fromSubRip data: Data) -> [Token] {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        var tokens: [Token] = []
        var i = lines.startIndex
        while i < lines.endIndex {
            let parts = String(decoding: lines[i], as: UTF8.self).components(separatedBy: "-->")
            i += 1
            guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1]) else { continue }
            var bytes: [UInt8] = []
            while i < lines.endIndex && !lines[i].isEmpty {
                bytes += lines[i]
                i += 1
            }
            tokens.append(Token(start: start, end: end, bytes: bytes))
        }
        return tokens
    }

    /// One line printed by whisper-cli while it works: "[00:00:03.970 --> 00:00:04.140]  我".
    static func token(fromProgressLine line: Data) -> Token? {
        guard line.first == UInt8(ascii: "["), let close = line.firstIndex(of: UInt8(ascii: "]")) else { return nil }
        let parts = String(decoding: line[line.index(after: line.startIndex)..<close], as: UTF8.self)
            .components(separatedBy: "-->")
        guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1]) else { return nil }
        return Token(start: start, end: end, bytes: Array(line[line.index(after: close)...].dropFirst(2)))
    }

    /// Joins fragments into subtitle lines, breaking at punctuation, pauses and long lines.
    static func lines(from tokens: [Token]) -> [Cue] {
        // A fragment this long has swallowed a silence.
        let pause: Int64 = 1500
        let sentenceEnds: Set<Character> = ["。", "！", "？", "!", "?", "…"]
        let clauseEnds: Set<Character> = ["，", ",", "、", "；", ";"]
        var result: [Cue] = []
        var current: [Token] = []
        var text: String? = ""            // nil while a character is incomplete

        func isPunctuation(_ token: Token) -> Bool {
            String(bytes: token.bytes, encoding: .utf8)?
                .allSatisfy { $0.isPunctuation || $0.isWhitespace } ?? false
        }
        func flush() {
            defer { current = []; text = "" }
            guard let first = current.first,
                  let last = current.last(where: { !isPunctuation($0) }) else { return }
            let start = first.end - first.start > pause ? first.end - 500 : first.start
            let end = last.end - last.start > pause ? last.start + 500 : last.end
            var line = String(decoding: current.flatMap { $0.bytes }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            // Use Chinese punctuation after Chinese characters.
            for (western, chinese) in [(",", "，"), ("?", "？"), ("!", "！")] {
                line = line.replacingOccurrences(of: "(?<=\\p{Han})\\\(western)", with: chinese,
                                                 options: .regularExpression)
            }
            result.append(Cue(start: start, end: max(end, start + 500), text: line))
        }

        for token in tokens {
            if let last = current.last, text != nil, !isPunctuation(token),
               token.start - last.end > 1000 || token.end - token.start > pause {
                flush()
            }
            current.append(token)
            text = String(bytes: current.flatMap { $0.bytes }, encoding: .utf8)
            guard let line = text, let end = line.last else { continue }
            if sentenceEnds.contains(end) || (clauseEnds.contains(end) && line.count > 8) || line.count >= 28 {
                flush()
            }
        }
        flush()
        return result
    }

    static func subRip(_ lines: [Cue]) -> String {
        func stamp(_ t: Int64) -> String {
            String(format: "%02d:%02d:%02d,%03d", Int(t / 3_600_000), Int(t / 60_000 % 60),
                   Int(t / 1000 % 60), Int(t % 1000))
        }
        return lines.enumerated().map { i, line in
            "\(i + 1)\n\(stamp(line.start)) --> \(stamp(line.end))\n\(line.text)\n"
        }.joined(separator: "\n")
    }
}

// MARK: - Subtitle lines from text recognised in video frames

extension SubtitleFile {
    /// Whether recognised text can be a Chinese subtitle. Kana means Japanese (credits, signs).
    static func isChineseLine(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: ChineseDictionary.isHan)
            && !text.unicodeScalars.contains { (0x3041...0x30FA).contains($0.value) }
    }

    /// A character or two at the far left or right of the box is a logo cut off by its edge;
    /// subtitles are centred. `centre` runs from 0 (left edge of the box) to 1.
    static func isEdgeScrap(_ text: String, centre: Double) -> Bool {
        text.count <= 3 && (centre < 0.1 || centre > 0.9)
    }

    /// Combines the text read from frames taken every `step` milliseconds ("" where there is none)
    /// into subtitle lines. Recognition varies from frame to frame, so near-identical readings
    /// are one line, spelled the way it was read most often.
    static func lines(fromFrames texts: [String], step: Int64) -> [Cue] {
        struct Line {
            var first: Int, last: Int, frames: Int
            var spellings: [String: Int]
            var text: String {
                spellings.max { ($0.value, $0.key.count, $1.key) < ($1.value, $1.key.count, $0.key) }!.key
            }
        }
        var lines: [Line] = []
        var current: Line?

        func close() {
            guard let line = current else { return }
            current = nil
            if line.frames < 2 { return }        // too brief to be a subtitle
            // Rejoin a line interrupted by a misread frame.
            if var previous = lines.last, line.first - previous.last <= 3, similar(previous.text, line.text) {
                previous.last = line.last
                previous.frames += line.frames
                previous.spellings.merge(line.spellings, uniquingKeysWith: +)
                lines[lines.count - 1] = previous
            } else {
                lines.append(line)
            }
        }

        for (i, text) in texts.enumerated() {
            if text.isEmpty {
                if let line = current, i - line.last > 1 { close() }
            } else if var line = current, similar(line.text, text) {
                line.last = i
                line.frames += 1
                line.spellings[text, default: 0] += 1
                current = line
            } else {
                close()
                current = Line(first: i, last: i, frames: 1, spellings: [text: 1])
            }
        }
        close()
        // Text changes somewhere between two frames, so times are placed halfway.
        return lines.map {
            Cue(start: max(0, Int64($0.first) * step - step / 2), end: Int64($0.last + 1) * step - step / 2,
                text: $0.text)
        }
    }

    /// At least 60% of the characters agree, ignoring spaces and punctuation.
    static func similar(_ a: String, _ b: String) -> Bool {
        let x = a.filter { $0.isLetter || $0.isNumber }, y = Array(b.filter { $0.isLetter || $0.isNumber })
        if x.isEmpty || y.isEmpty { return a == b }
        // Edit distance, one row at a time.
        var row = Array(0...y.count)
        for (i, c) in x.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (c == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return Double(row[y.count]) <= 0.4 * Double(max(x.count, y.count))
    }
}

extension ChineseDictionary {
    /// Rates how much a text looks like real Chinese, to choose between text encodings.
    func naturalness(of text: String) -> Double {
        var total = 0.0, characters = 0
        for scalar in text.unicodeScalars where scalar.value > 127 {
            if Self.isHan(scalar) { total += log((count(of: String(scalar)) ?? 0) + 1) }
            characters += 1
            if characters == 2000 { break }
        }
        return characters == 0 ? 0 : total / Double(characters)
    }

    /// The words of a sentence, each with its most common reading.
    func words(in sentence: String) -> [(word: String, entry: DictEntry)] {
        segment(sentence).compactMap { word in lookUp(word).first.map { (word, $0) } }
    }

    /// A sentence as HTML with every character coloured by its tone (the `mcg-` classes of the
    /// MediaCard note type), and its pinyin. Each character is read as in the word around it.
    func toneMarked(_ sentence: String) -> (html: String, pinyin: String) {
        var syllables: [String.Index: String] = [:]          // numbered pinyin per character
        for range in segmentRanges(sentence) {
            let word = String(sentence[range])
            guard let entry = lookUp(word).first else { continue }
            let parts = entry.pinyin.split(separator: " ").map(String.init)
            guard parts.count == word.count else { continue }
            for (offset, index) in sentence[range].indices.enumerated() { syllables[index] = parts[offset] }
        }
        var html = "", spoken: [String] = []
        for index in sentence.indices {
            let character = String(sentence[index])
            let numbered = syllables[index]
                ?? (character.unicodeScalars.allSatisfy(Self.isHan) ? lookUp(character).first?.pinyin : nil)
            guard let reading = numbered else {
                html += character.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                continue
            }
            let marked = Pinyin.display(reading)
            let tone = reading.last.flatMap { "1234".contains($0) ? " mcg-tone\($0)" : nil } ?? ""
            html += "<span class=\"mcg-char\(tone)\" data-py=\"\(marked)\">\(character)</span>"
            spoken.append(marked)
        }
        return (html, spoken.joined(separator: " "))
    }

    /// The words of a sentence that are not among `known` (simplified forms), as written there.
    /// Names do not count: they are not vocabulary to learn.
    func newWords(in sentence: String, known: Set<String>) -> [String] {
        var seen = Set<String>()
        return words(in: sentence).filter { word, entry in
            !known.contains(entry.simplified) && entry.pinyin.first?.isUppercase != true && seen.insert(word).inserted
        }.map { $0.word }
    }

    /// Every dictionary word in the subtitles, in order of first appearance.
    func vocabulary(of cues: [Cue]) -> [VocabularyWord] {
        var order: [String] = []
        var seen: [String: (entry: DictEntry, count: Int, first: Int64)] = [:]
        for cue in cues {
            for word in segment(cue.text) {
                guard let entry = lookUp(word).first else { continue }
                // Keyed by simplified form, so both scripts count as the same word.
                let key = entry.simplified
                if seen[key] == nil {
                    order.append(key)
                    seen[key] = (entry, 0, cue.start)
                }
                seen[key]!.count += 1
            }
        }
        return order.map { key in
            let (entry, count, first) = seen[key]!
            let meanings = entry.definitions.filter { !$0.hasPrefix("CL:") }     // not measure words
            return VocabularyWord(simplified: key, pinyin: entry.pinyin,
                                  english: meanings.prefix(4).joined(separator: "; "),
                                  count: count, firstTime: first, commonness: self.count(of: key) ?? 0)
        }
    }
}
