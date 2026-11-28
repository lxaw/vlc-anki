import Foundation

/// Adds cards to a running Anki through the AnkiConnect add-on.
///
/// Cards go into a note type that has the fields in `fields`: the one named by the `ankiNoteType`
/// default if set, else an existing "MediaCard", else "Mandarin Player", which is created when
/// missing (see `AnkiNoteType`). Existing note types are never changed.
/// All methods block, so call them off the main thread.
struct AnkiConnect {
    static let fields = ["Hanzi", "Hanzi Colored", "Pinyin", "English", "Audio", "Image", "Extra Info"]

    // The IP address, because another server listening on "localhost" can shadow Anki.
    var url = URL(string: ProcessInfo.processInfo.environment["MP_ANKI_URL"] ?? "http://127.0.0.1:8765")!

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Outcome {
        var added: [String: Int] = [:]         // card id to Anki note id
        var duplicates: [String] = []          // card ids already in the deck
        var failures: [String] = []            // messages
    }

    func request(_ action: String, _ params: [String: Any] = [:], timeout: TimeInterval = 30) throws -> Any {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "action": action, "version": 6, "params": params,
        ])
        var (data, problem) = send(request)
        // Anki may close a connection that is being reused. Reading again is harmless; writing
        // twice might not be, so only reads are retried.
        let reads = ["version", "modelNames", "modelFieldNames", "deckNames", "findNotes", "notesInfo", "multi"]
        if data == nil && reads.contains(action) { (data, problem) = send(request) }
        guard let received = data,
              let reply = try JSONSerialization.jsonObject(with: received) as? [String: Any] else {
            let detail = problem.map { " (\(action): \($0.localizedDescription))" } ?? ""
            throw Failure("Anki could not be reached. Open Anki (with the AnkiConnect add-on) and try again." + detail)
        }
        if let error = reply["error"] as? String { throw Failure("Anki: \(error)") }
        return reply["result"] ?? NSNull()
    }

    private func send(_ request: URLRequest) -> (Data?, Error?) {
        let finished = DispatchSemaphore(value: 0)
        var result: (Data?, Error?) = (nil, nil)
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = (error == nil ? data : nil, error)
            finished.signal()
        }.resume()
        finished.wait()
        return result
    }

    /// The note type cards will use, and whether it has to be created first.
    func noteType() throws -> (name: String, isNew: Bool) {
        let present = Set(try request("modelNames") as? [String] ?? [])
        let preferred = UserDefaults.standard.string(forKey: "ankiNoteType")
        var incomplete: [String] = []
        for name in [preferred, "MediaCard", AnkiNoteType.name].compactMap({ $0 }) where present.contains(name) {
            let has = try request("modelFieldNames", ["modelName": name]) as? [String] ?? []
            let missing = Self.fields.filter { !has.contains($0) }
            if missing.isEmpty { return (name, false) }
            incomplete.append("“\(name)” lacks the fields: \(missing.joined(separator: ", ")).")
        }
        if present.contains(AnkiNoteType.name) { throw Failure(incomplete.joined(separator: " ")) }
        return (AnkiNoteType.name, true)
    }

    func decks() throws -> [String] {
        (try request("deckNames") as? [String] ?? []).sorted()
    }

    /// Where new cards go unless another deck was chosen. A deck marked 🇨🇳 just below the top
    /// level (such as "Languages::🇨🇳 Chinese") is used as the parent if there is one.
    static func suggestedDeck(existing: [String], name: String) -> String {
        let root = existing.first { $0.contains("🇨🇳") && $0.components(separatedBy: "::").count == 2 }
        return root.map { "\($0)::media::\(name)" } ?? "Mandarin Player::\(name)"
    }

    static func note(_ card: AnkiCard, deck: String, type: String) -> [String: Any] {
        [
            "deckName": deck,
            "modelName": type,
            "fields": [
                "Hanzi": AnkiPackage.escape(card.text),
                "Hanzi Colored": card.colored,
                "Pinyin": AnkiPackage.escape(card.pinyin),
                "English": AnkiPackage.escape(card.english ?? ""),
                "Audio": "[sound:\(card.audio)]",
                "Image": "<img src=\"\(card.image)\">",
                "Extra Info": card.meanings,
            ],
            "options": ["allowDuplicate": false, "duplicateScope": "deck"],
            "tags": ["mandarin-player"],
        ]
    }

    /// Why each card cannot be added (nil if it can). Changes nothing in Anki.
    func problems(adding cards: [AnkiCard], deck: String, type: String) throws -> [String?] {
        let notes = cards.map { Self.note($0, deck: deck, type: type) }
        let reply = try request("canAddNotesWithErrorDetail", ["notes": notes])
        guard let list = reply as? [[String: Any]], list.count == cards.count else {
            throw Failure("Anki sent an unexpected reply.")
        }
        return list.map { ($0["canAdd"] as? Bool) == true ? nil : ($0["error"] as? String ?? "cannot be added") }
    }

    /// Writes the translation into a note made earlier, only if its English field is still empty.
    /// Other fields and the review history are left alone.
    func fillEnglish(_ english: String, note: Int) throws -> Bool {
        let found = try request("notesInfo", ["notes": [note]]) as? [[String: Any]]
        guard let fields = found?.first?["fields"] as? [String: [String: Any]],
              (fields["English"]?["value"] as? String)?.isEmpty == true else { return false }
        _ = try request("updateNoteFields", ["note": ["id": note, "fields": ["English": AnkiPackage.escape(english)]]])
        return true
    }

    /// Writes a corrected card over its note, keeping the review history. Only the fields that
    /// the correction affects are written.
    func update(_ card: AnkiCard, textChanged: Bool, mediaFolder: URL) throws {
        guard let note = card.noteID, note > 0 else {
            throw Failure("This card was already in Anki before, so its note cannot be found from here.")
        }
        let found = try request("notesInfo", ["notes": [note]]) as? [[String: Any]]
        guard found?.first?["fields"] != nil else { throw Failure("The note is no longer in Anki.") }
        for name in [card.audio, card.image] {
            _ = try request("storeMediaFile", ["filename": name, "path": mediaFolder.appendingPathComponent(name).path])
        }
        let all = Self.note(card, deck: "", type: "")["fields"] as? [String: String] ?? [:]
        var wanted = ["Audio", "Image"]
        if textChanged { wanted += ["Hanzi", "Hanzi Colored", "Pinyin", "Extra Info", "English"] }
        let fields = all.filter { wanted.contains($0.key) }
        _ = try request("updateNoteFields", ["note": ["id": note, "fields": fields]])
    }

    func send(_ cards: [AnkiCard], mediaFolder: URL, deck: String) throws -> Outcome {
        let type = try noteType()
        if type.isNew { _ = try request("createModel", AnkiNoteType.definition) }
        _ = try request("createDeck", ["deck": deck])
        var outcome = Outcome()
        for (card, problem) in zip(cards, try problems(adding: cards, deck: deck, type: type.name)) {
            if let problem = problem {
                if problem.contains("duplicate") { outcome.duplicates.append(card.id) }
                else { outcome.failures.append("\(card.text): \(problem)") }
                continue
            }
            do {
                for name in [card.audio, card.image] {
                    _ = try request("storeMediaFile", [
                        "filename": name, "path": mediaFolder.appendingPathComponent(name).path,
                    ])
                }
                let id = try request("addNote", ["note": Self.note(card, deck: deck, type: type.name)])
                guard let number = id as? Int else { throw Failure("Anki did not add the note.") }
                outcome.added[card.id] = number
            } catch {
                outcome.failures.append("\(card.text): \(error.localizedDescription)")
            }
        }
        return outcome
    }
}
