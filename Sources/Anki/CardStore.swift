import CryptoKit
import Foundation

/// The cards saved while watching. They are kept, with their audio and pictures, until cleared,
/// so they can be exported later even if the video has moved.
final class CardStore {
    static let folder: URL = {
        if let path = ProcessInfo.processInfo.environment["MP_CARDS_FOLDER"] {   // used by tests
            return URL(fileURLWithPath: path)
        }
        return SubtitleJob.supportFolder.appendingPathComponent("cards")
    }()
    private static var list: URL { folder.appendingPathComponent("cards.json") }

    private let service: DictionaryService
    private(set) var cards: [AnkiCard] = []
    private var adding = Set<String>()
    /// Translates a sentence into English, calling back on the main thread.
    var translate: ((String, @escaping (Result<String, Error>) -> Void) -> Void)?

    init(service: DictionaryService) {
        self.service = service
        if let data = try? Data(contentsOf: Self.list) {
            cards = (try? JSONDecoder().decode([AnkiCard].self, from: data)) ?? []
        }
    }

    static func id(video: URL, start: Int64) -> String {
        let hash = SHA256.hash(data: Data("\(video.lastPathComponent)|\(start)".utf8))
        return hash.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    func contains(_ id: String) -> Bool { cards.contains { $0.id == id } }

    /// Cuts the audio and picture for one line and looks up its words. Calls back on the main thread;
    /// `cover` hides burned-in subtitles in the picture, which would give the answer away.
    func add(video: URL, line: Cue, audioTrack: Int, cover: CGRect?,
             completion: @escaping (Result<AnkiCard, Error>) -> Void) {
        let id = Self.id(video: video, start: line.start)
        guard !contains(id), !adding.contains(id) else { return }
        adding.insert(id)
        let finish = { (result: Result<AnkiCard, Error>) in
            self.adding.remove(id)
            if case .success(let card) = result {
                self.cards.append(card)
                self.save()
            }
            completion(result)
        }
        let card = AnkiCard(id: id, video: video.lastPathComponent, start: line.start, end: line.end,
                            text: line.text, pinyin: "", colored: "", meanings: "",
                            audio: "mp_\(id).mp3", image: "mp_\(id).jpg")
        build(card, video: video, audioTrack: audioTrack, cover: cover, annotate: true, completion: finish)
    }

    /// Corrects a saved card. The card keeps its identity; its audio and picture are made again
    /// under new names, and its pinyin, words and translation too if the sentence changed.
    func update(_ id: String, text: String, from: Int64, to: Int64, video: URL, audioTrack: Int, cover: CGRect?,
                completion: @escaping (Result<(card: AnkiCard, textChanged: Bool), Error>) -> Void) {
        guard let old = card(id), !adding.contains(id) else { return }
        adding.insert(id)
        let changed = text != old.text
        let version = (old.version ?? 1) + 1
        var next = AnkiCard(id: id, video: old.video, start: old.start, end: old.end, text: text,
                            pinyin: old.pinyin, colored: old.colored, meanings: old.meanings,
                            audio: "mp_\(id)_v\(version).mp3", image: "mp_\(id)_v\(version).jpg")
        next.english = changed ? nil : old.english
        next.noteID = old.noteID
        next.clipStart = from
        next.clipEnd = to
        next.version = version
        build(next, video: video, audioTrack: audioTrack, cover: cover, annotate: changed) { result in
            self.adding.remove(id)
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let made):
                guard let i = self.cards.firstIndex(where: { $0.id == id }) else { return }
                self.delete(self.cards[i])
                self.cards[i] = made
                self.save()
                completion(.success((made, changed)))
            }
        }
    }

    /// Fills in a card's pinyin and words if asked, and cuts its media. Calls back on the main thread.
    private func build(_ draft: AnkiCard, video: URL, audioTrack: Int, cover: CGRect?, annotate: Bool,
                       completion: @escaping (Result<AnkiCard, Error>) -> Void) {
        let chinese = Preferences.chineseDefinitions, traditional = Preferences.traditionalCharacters
        service.perform({ [service] dictionary -> AnkiCard in
            guard annotate else { return draft }
            let sentence = dictionary.toneMarked(draft.text)
            var seen = Set<String>()
            let definitions = chinese ? try service.chineseDefinitions() : nil
            let rows = dictionary.words(in: draft.text).filter { seen.insert($0.word).inserted }.map { word, entry in
                var gloss = entry.definitions.filter { !$0.hasPrefix("CL:") }.prefix(3)
                    .map(EntryFormatter.readable).joined(separator: "; ")
                if let reading = definitions?.readings(traditional: entry.traditional, simplified: entry.simplified,
                                                       matching: [entry]).first {
                    let text = reading.definitions.prefix(2).map { $0.text }.joined(separator: " ")
                    gloss = traditional ? text : EntryFormatter.simplified(text)
                }
                // Long Chinese definitions need to wrap.
                let cells = [word, Pinyin.display(entry.pinyin), gloss].map(AnkiPackage.escape)
                return "<tr><td>\(cells[0])</td><td>\(cells[1])</td>"
                    + "<td style=\"white-space: normal\">\(cells[2])</td></tr>"
            }
            let header = "<tr><th>Word</th><th>Pinyin</th><th>\(chinese ? "释义" : "English")</th></tr>"
            var card = AnkiCard(id: draft.id, video: draft.video, start: draft.start, end: draft.end,
                                text: draft.text, pinyin: sentence.pinyin, colored: sentence.html,
                                meanings: "<table>\(header)\(rows.joined())</table>",
                                audio: draft.audio, image: draft.image)
            card.english = draft.english
            card.noteID = draft.noteID
            card.clipStart = draft.clipStart
            card.clipEnd = draft.clipEnd
            card.version = draft.version
            return card
        }, completion: { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let card):
                DispatchQueue.global(qos: .userInitiated).async {
                    let made = Result { () -> AnkiCard in
                        try Self.makeMedia(card, video: video, audioTrack: audioTrack, cover: cover)
                        return card
                    }
                    DispatchQueue.main.async { completion(made) }
                }
            }
        })
    }

    private static func makeMedia(_ card: AnkiCard, video: URL, audioTrack: Int, cover: CGRect?) throws {
        guard let ffmpeg = MediaTools.find("ffmpeg") else {
            throw AnkiPackage.Failure(errorDescription: MediaTools.installHint)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func seconds(_ milliseconds: Int64) -> String { String(format: "%.3f", Double(max(0, milliseconds)) / 1000) }
        func run(_ arguments: [String], makes name: String, failure: String) throws {
            let file = folder.appendingPathComponent(name)
            let done = MediaTools.output(ffmpeg, ["-nostdin", "-v", "error", "-y"] + arguments + [file.path]) != nil
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if !done || size == 0 { throw AnkiPackage.Failure(errorDescription: failure) }
        }

        let clip = card.clip
        try run(["-ss", seconds(clip.from), "-t", seconds(clip.to - clip.from), "-i", video.path,
                 "-map", "0:a:\(audioTrack)", "-vn", "-ac", "1", "-c:a", "libmp3lame", "-q:a", "4"],
                makes: card.audio, failure: "The audio for this line could not be cut from the video.")

        var filters: [String] = []
        if let box = cover {
            filters.append(String(format: "drawbox=x=iw*%.4f:y=ih*%.4f:w=iw*%.4f:h=ih*%.4f:color=black:t=fill",
                                  box.minX, box.minY, box.width, box.height))
        }
        // Square pixels, at most 640 wide.
        filters += ["scale=w='trunc(iw*if(gt(sar,0),sar,1))':h=ih", "scale=w='min(640,iw)':h=-2", "setsar=1"]
        try run(["-ss", seconds((card.start + card.end) / 2), "-i", video.path, "-map", "0:v:0",
                 "-frames:v", "1", "-vf", filters.joined(separator: ","), "-q:v", "3"],
                makes: card.image, failure: "The picture for this line could not be taken from the video.")
    }

    var unsent: [AnkiCard] { cards.filter { !$0.isInAnki } }

    func card(_ id: String) -> AnkiCard? { cards.first { $0.id == id } }

    /// Translates the cards that lack it, then calls `done` with the number still without.
    /// It does not wait for ever, since macOS may be asking to download the languages.
    func translateMissing(_ wanted: [AnkiCard], timeout: Double = 20, done: @escaping (Int) -> Void) {
        let ids = wanted.filter { $0.english == nil }.map { $0.id }
        var remaining = ids.count, finished = false
        let finish = {
            if finished { return }
            finished = true
            done(ids.filter { self.card($0)?.english == nil && self.card($0) != nil }.count)
        }
        guard !ids.isEmpty, translate != nil else { return finish() }
        for id in ids {
            translateCard(id) { _ in
                remaining -= 1
                if remaining == 0 { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: finish)
    }

    func translateCard(_ id: String, completion: @escaping (Error?) -> Void) {
        guard let text = card(id)?.text, let translate = translate else { return completion(nil) }
        translate(EntryFormatter.simplified(text)) { result in
            switch result {
            case .success(let english):
                if let i = self.cards.firstIndex(where: { $0.id == id }) {
                    self.cards[i].english = english
                    self.save()
                }
                completion(nil)
            case .failure(let error):
                completion(error)
            }
        }
    }

    /// Records what Anki accepted. Cards it already had are marked too, so they are not sent again.
    func markSent(_ outcome: AnkiConnect.Outcome) {
        for i in cards.indices {
            if let note = outcome.added[cards[i].id] { cards[i].noteID = note }
            else if outcome.duplicates.contains(cards[i].id) { cards[i].noteID = 0 }
        }
        save()
    }

    func remove(_ id: String) {
        for card in cards where card.id == id { delete(card) }
        cards.removeAll { $0.id == id }
        save()
    }

    func removeAll() {
        cards.forEach(delete)
        cards = []
        save()
    }

    func export(to destination: URL) throws {
        try AnkiPackage.write(cards, mediaFolder: Self.folder, to: destination)
    }

    private func delete(_ card: AnkiCard) {
        for name in [card.audio, card.image] {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(name))
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(cards).write(to: Self.list, options: .atomic)
    }
}
