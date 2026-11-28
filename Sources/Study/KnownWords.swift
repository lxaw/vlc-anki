import Foundation

/// The words you know, imported deck by deck from Anki. Each import counts the notes of a deck
/// according to how far you have got with them. Anki is only read. Imports are kept on disk, so
/// they also work while Anki is closed.
final class KnownWords {
    static let changed = Notification.Name("KnownWordsChanged")

    /// Which of a deck's notes count.
    enum Level: String, Codable, CaseIterable {
        case studied, mature, all

        /// Anki search terms: a card past "new", a card with a three-week interval, or any note.
        var terms: String {
            switch self {
            case .studied: return " -is:new"
            case .mature: return " prop:ivl>=21"
            case .all: return ""
            }
        }

        var title: String {
            switch self {
            case .studied: return "Studied cards"
            case .mature: return "Mature cards (3 weeks or more)"
            case .all: return "Every card (I know this deck)"
            }
        }
    }

    struct Import: Codable {
        let deck: String
        let level: Level
        let words: [String]
        let notes: Int
        let date: Date
    }

    /// How far a deck has been studied, in notes.
    struct Progress {
        let deck: String
        let total: Int, studied: Int, mature: Int
    }

    private(set) var imports: [Import] = []
    private(set) var words = Set<String>()      // simplified forms from all imports
    private let file: URL

    /// When something was last imported; nil if nothing has been.
    var updated: Date? { imports.map { $0.date }.max() }

    init(file: URL? = nil) {
        self.file = file
            ?? ProcessInfo.processInfo.environment["MP_KNOWN_FILE"].map { URL(fileURLWithPath: $0) }   // tests
            ?? SubtitleFiles.supportFolder.appendingPathComponent("known-words.json")
        if let data = try? Data(contentsOf: self.file),
           let saved = try? JSONDecoder().decode([Import].self, from: data) {
            imports = saved
            combine()
        }
    }

    /// Decks offered as a first choice: Chinese ones, without repeating the subdecks of one chosen.
    static func suggestedDecks(_ all: [String]) -> [String] {
        let marks = ["🇨🇳", "chinese", "中文", "mandarin", "汉语", "漢語"]
        let matching = all.filter { deck in marks.contains { deck.lowercased().contains($0) } }
        return matching.filter { deck in !matching.contains { deck.hasPrefix($0 + "::") } }
    }

    /// An Anki search for the notes of a deck and its subdecks that count at a level.
    static func query(deck: String, level: Level) -> String {
        var escaped = ""
        for c in deck {
            if "\\\"*_".contains(c) { escaped.append("\\") }
            escaped.append(c)
        }
        return "deck:\"\(escaped)\"" + level.terms
    }

    /// The field of a note type that holds the Chinese text: one with a usual name, else the first
    /// that contains Chinese. `samples` are notes of the type, as field name and value in order.
    static func textField(_ samples: [[(name: String, value: String)]]) -> String? {
        guard let first = samples.first else { return nil }
        let hasChinese = { (name: String) in
            samples.contains { note in
                note.contains { $0.name == name && $0.value.unicodeScalars.contains(where: ChineseDictionary.isHan) }
            }
        }
        let usual = ["hanzi", "simplified", "traditional", "chinese", "expression", "sentence", "word", "front", "text"]
        for wanted in usual {
            if let field = first.first(where: { $0.name.lowercased() == wanted }), hasChinese(field.name) {
                return field.name
            }
        }
        return first.map { $0.name }.first(where: hasChinese)
    }

    /// Removes markup from a field: HTML, sounds, entities, and cloze brackets (keeping the answer).
    static func plainText(_ field: String) -> String {
        var s = field
        for (pattern, replacement) in [
            ("\\[sound:[^\\]]*\\]", " "), ("<[^>]*>", ""), ("\\{\\{c\\d+::(.*?)(::[^}]*)?\\}\\}", "$1"),
            ("&#?\\w+;", " "),
        ] {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return s
    }

    /// The completion of each deck that has notes. Call off the main thread.
    static func progress(of decks: [String], anki: AnkiConnect = AnkiConnect()) throws -> [Progress] {
        let levels: [Level] = [.all, .studied, .mature]
        let searches: [[String: Any]] = decks.flatMap { deck in
            levels.map { ["action": "findNotes", "params": ["query": query(deck: deck, level: $0)]] }
        }
        // Counting every deck of a large collection can take half a minute.
        let replies = try anki.request("multi", ["actions": searches], timeout: 300) as? [Any] ?? []
        guard replies.count == searches.count else { throw AnkiConnect.Failure("Anki sent an unexpected reply.") }
        // Each reply is the list itself or, from some versions, wrapped with an error field.
        let counts = replies.map { (($0 as? [String: Any])?["result"] as? [Any] ?? $0 as? [Any])?.count ?? 0 }
        return decks.enumerated().compactMap { i, deck in
            counts[i * 3] == 0 ? nil
                : Progress(deck: deck, total: counts[i * 3], studied: counts[i * 3 + 1], mature: counts[i * 3 + 2])
        }
    }

    /// Imports (or imports again) the words of some decks. `completion` is called on the main thread.
    func add(_ wanted: [(deck: String, level: Level)], service: DictionaryService,
             anki: AnkiConnect = AnkiConnect(), completion: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let read = Result { try wanted.map { ($0.deck, $0.level, try Self.texts($0.deck, $0.level, anki)) } }
            DispatchQueue.main.async {
                switch read {
                case .failure(let error):
                    completion(error)
                case .success(let decks):
                    service.perform({ dictionary in
                        decks.map { deck, level, texts in
                            let words = Set(texts.flatMap { dictionary.words(in: $0).map { $0.entry.simplified } })
                            return Import(deck: deck, level: level, words: words.sorted(), notes: texts.count,
                                          date: Date())
                        }
                    }, completion: { result in
                        switch result {
                        case .failure(let error):
                            completion(error)
                        case .success(let made):
                            for new in made {
                                self.imports.removeAll { $0.deck == new.deck }
                                self.imports.append(new)
                            }
                            self.changedImports()
                            completion(nil)
                        }
                    })
                }
            }
        }
    }

    /// Reads every imported deck again, at the level chosen for it.
    func refresh(service: DictionaryService, completion: @escaping (Error?) -> Void) {
        add(imports.map { ($0.deck, $0.level) }, service: service, completion: completion)
    }

    func remove(_ decks: [String]) {
        imports.removeAll { decks.contains($0.deck) }
        changedImports()
    }

    /// The Chinese text of every note that counts.
    private static func texts(_ deck: String, _ level: Level, _ anki: AnkiConnect) throws -> [String] {
        let ids = try anki.request("findNotes", ["query": query(deck: deck, level: level)]) as? [Int] ?? []
        var byType: [String: [[(name: String, value: String)]]] = [:]
        for start in stride(from: 0, to: ids.count, by: 500) {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            for note in try anki.request("notesInfo", ["notes": batch]) as? [[String: Any]] ?? [] {
                guard let type = note["modelName"] as? String,
                      let fields = note["fields"] as? [String: [String: Any]] else { continue }
                let ordered = fields.sorted { ($0.value["order"] as? Int ?? 0) < ($1.value["order"] as? Int ?? 0) }
                byType[type, default: []].append(ordered.map { ($0.key, $0.value["value"] as? String ?? "") })
            }
        }
        return byType.values.flatMap { notes -> [String] in
            guard let field = textField(Array(notes.prefix(50))) else { return [] }
            return notes.compactMap { note in note.first { $0.name == field }.map { plainText($0.value) } }
        }
    }

    private func combine() {
        words = Set(imports.flatMap { $0.words })
    }

    private func changedImports() {
        combine()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(imports).write(to: file, options: .atomic)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
