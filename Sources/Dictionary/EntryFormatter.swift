import Cocoa

/// Turns search results into styled text.
enum EntryFormatter {
    static func format(_ sections: [ResultSection]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for section in sections {
            if let title = section.title {
                append(out, title.uppercased() + "\n", font: .systemFont(ofSize: 11, weight: .semibold),
                       color: .secondaryLabelColor, spacingBefore: 6, spacingAfter: 8)
            }
            for entry in section.entries { format(entry, into: out) }
        }
        return out
    }

    // MARK: - Chinese definitions

    private static let chineseTitles = [
        "Characters": "单字", "Words in this phrase": "句中词语", "Pinyin": "拼音", "English": "英语",
    ]

    /// Chinese-Chinese results: one block per word, with definitions in Chinese.
    /// `query` is shown first if only the Chinese dictionary knows it.
    static func formatChinese(_ sections: [ResultSection], query: String, definitions: ChineseDefinitions,
                              dictionary: ChineseDictionary, traditional: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let listed = sections.contains { $0.entries.contains { $0.simplified == query || $0.traditional == query } }
        let direct = listed ? [] : definitions.readings(traditional: query, simplified: query)
        if let first = direct.first {
            chineseBlock(first.traditional, first.simplified, entries: [], readings: direct,
                         dictionary: dictionary, traditional: traditional, into: out)
        }
        for section in sections {
            if let title = section.title {
                var heading = chineseTitles[title] ?? title
                if title.hasPrefix("Words starting with") { heading = "开头为“\(query)”的词" }
                if title.hasPrefix("Words containing") { heading = "含有“\(query)”的词" }
                append(out, heading + "\n", font: .systemFont(ofSize: 11, weight: .semibold),
                       color: .secondaryLabelColor, spacingBefore: 6, spacingAfter: 8)
            }
            // Group the readings of each word, keeping the ranking order.
            var order: [String] = [], groups: [String: [DictEntry]] = [:]
            for entry in section.entries {
                if groups[entry.traditional] == nil { order.append(entry.traditional) }
                groups[entry.traditional, default: []].append(entry)
            }
            for word in order {
                let entries = groups[word]!
                let readings = definitions.readings(traditional: word, simplified: entries[0].simplified,
                                                    matching: entries)
                chineseBlock(word, entries[0].simplified, entries: entries, readings: readings,
                             dictionary: dictionary, traditional: traditional, into: out)
            }
        }
        return out
    }

    private static func chineseBlock(_ traditionalWord: String, _ simplifiedWord: String, entries: [DictEntry],
                                     readings: [ChineseReading], dictionary: ChineseDictionary,
                                     traditional: Bool, into out: NSMutableAttributedString) {
        func script(_ s: String) -> String { traditional ? s : simplified(s) }
        let word = traditional || simplifiedWord.isEmpty ? script(traditionalWord) : simplifiedWord
        append(out, word, font: .systemFont(ofSize: 24, weight: .medium), color: .labelColor, link: word)
        append(out, "\n", font: .systemFont(ofSize: 17), color: .labelColor)

        if readings.isEmpty {
            // In neither Chinese dictionary: fall back to English rather than show nothing.
            for entry in entries.prefix(2) {
                append(out, Pinyin.display(entry.pinyin) + "\n", font: .systemFont(ofSize: 14), color: .systemTeal)
                let english = entry.definitions.map(readable).joined(separator: "; ")
                append(out, "暂无中文释义。英：\(english)\n", font: .systemFont(ofSize: 13),
                       color: .secondaryLabelColor, spacingAfter: 18)
            }
            return
        }

        for reading in readings {
            append(out, script(reading.pinyin), font: .systemFont(ofSize: 14), color: .systemTeal)
            append(out, "   \(reading.sourceName)\n", font: .systemFont(ofSize: 10), color: .tertiaryLabelColor,
                   spacingAfter: 3)
            let numbered = reading.definitions.count > 1
            for (i, definition) in reading.definitions.enumerated() {
                let isLast = i == reading.definitions.count - 1
                let line = NSMutableAttributedString()
                if numbered { append(line, "\(i + 1).\t", font: .systemFont(ofSize: 13), color: .secondaryLabelColor) }
                line.append(clickable(script(definition.text) + "\n", dictionary: dictionary, color: .labelColor))
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = definition.example == nil ? (isLast ? 18 : 4) : 1
                if numbered {
                    style.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
                    style.headIndent = 22
                }
                line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
                out.append(line)

                if let example = definition.example {
                    let text = NSMutableAttributedString(attributedString: clickable(
                        "例：" + script(example) + "\n", dictionary: dictionary, color: .secondaryLabelColor))
                    let indent = NSMutableParagraphStyle()
                    indent.firstLineHeadIndent = numbered ? 22 : 0
                    indent.headIndent = numbered ? 22 : 0
                    indent.paragraphSpacing = isLast ? 18 : 6
                    text.addAttribute(.paragraphStyle, value: indent, range: NSRange(location: 0, length: text.length))
                    out.append(text)
                }
            }
        }
    }

    static func simplified(_ traditional: String) -> String {
        // The system conversion sometimes misses a character on its first pass (銀髮 -> 銀发).
        let transform = StringTransform("Hant-Hans")
        let once = traditional.applyingTransform(transform, reverse: false) ?? traditional
        return once.applyingTransform(transform, reverse: false) ?? once
    }

    /// Text in which every word can be clicked to look it up, without looking like a link.
    private static func clickable(_ text: String, dictionary: ChineseDictionary,
                                  color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: color,
        ])
        for range in dictionary.segmentRanges(text) {
            result.addAttribute(.link, value: String(text[range]), range: NSRange(range, in: text))
        }
        return result
    }

    // MARK: - English definitions

    private static func format(_ e: DictEntry, into out: NSMutableAttributedString) {
        append(out, e.simplified, font: .systemFont(ofSize: 24, weight: .medium), color: .labelColor, link: e.simplified)
        if e.traditional != e.simplified {
            append(out, "  \(e.traditional)", font: .systemFont(ofSize: 17), color: .secondaryLabelColor)
        }
        append(out, "\n", font: .systemFont(ofSize: 17), color: .labelColor)
        append(out, Pinyin.display(e.pinyin) + "\n", font: .systemFont(ofSize: 14), color: .systemTeal, spacingAfter: 3)

        for (i, definition) in e.definitions.enumerated() {
            let number = e.definitions.count > 1 ? "\(i + 1).\t" : ""
            let line = NSMutableAttributedString()
            append(line, number + readable(definition) + "\n", font: .systemFont(ofSize: 13), color: .labelColor)

            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = i == e.definitions.count - 1 ? 18 : 2
            if !number.isEmpty {
                style.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
                style.headIndent = 22
            }
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            linkChinese(line)
            out.append(line)
        }
    }

    /// Rewrites CC-CEDICT notation: "CL:個|个[ge4]" becomes "Measure word: 个 [gè]".
    static func readable(_ definition: String) -> String {
        var s = definition
        if s.hasPrefix("CL:") { s = "Measure word: " + s.dropFirst(3).replacingOccurrences(of: ",", with: ", ") }
        // Keep the simplified half of "traditional|simplified".
        s = s.replacingOccurrences(of: "[\\p{Han}A-Za-z0-9·]+\\|(?=\\p{Han}|[A-Za-z0-9])", with: "",
                                   options: .regularExpression)
        let regex = try! NSRegularExpression(pattern: "\\[+([A-Za-z0-9:,· ]+)\\]+")
        let source = s as NSString
        var result = "", last = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: source.length)) {
            let before = source.substring(with: NSRange(location: last, length: m.range.location - last))
            result += before
            if let c = (result.last), c != " " { result += " " }
            result += "[" + Pinyin.display(source.substring(with: m.range(at: 1))) + "]"
            last = m.range.location + m.range.length
        }
        return result + source.substring(from: last)
    }

    private static func linkChinese(_ text: NSMutableAttributedString) {
        let regex = try! NSRegularExpression(pattern: "\\p{Han}+")
        let source = text.string as NSString
        for m in regex.matches(in: text.string, range: NSRange(location: 0, length: source.length)) {
            text.addAttributes([.link: source.substring(with: m.range), .foregroundColor: NSColor.linkColor],
                               range: m.range)
        }
    }

    private static func append(_ out: NSMutableAttributedString, _ string: String, font: NSFont, color: NSColor,
                               link: String? = nil, spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 0) {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let link = link { attributes[.link] = link }
        if spacingBefore > 0 || spacingAfter > 0 {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = spacingBefore
            style.paragraphSpacing = spacingAfter
            attributes[.paragraphStyle] = style
        }
        out.append(NSAttributedString(string: string, attributes: attributes))
    }
}
