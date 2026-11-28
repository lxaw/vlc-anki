import Foundation
import SQLite3

/// A listening card: one line of a show.
struct AnkiCard: Codable, Equatable {
    let id: String             // stays the same for the same line, so re-importing updates the note
    let video: String
    let start: Int64, end: Int64
    let text: String
    let pinyin: String
    let colored: String        // the sentence as HTML, coloured by tone
    let meanings: String       // an HTML table of the words
    let audio: String          // media file names
    let image: String
    var english: String? = nil // translation of the whole sentence; optional so older lists still load
    var noteID: Int? = nil     // set once the card is in Anki
    var clipStart: Int64? = nil, clipEnd: Int64? = nil      // the audio, if adjusted by hand
    var version: Int? = nil    // counts corrections, which need new media file names
    var isInAnki: Bool { noteID != nil }

    /// The stretch of audio on the card: a little more than the line, since subtitle times are
    /// not exact.
    var clip: (from: Int64, to: Int64) { (clipStart ?? max(0, start - 250), clipEnd ?? end + 300) }
}

/// Writes an .apkg file that Anki can import: a zip of an SQLite collection and the media.
/// The database layout follows the genanki library (MIT).
enum AnkiPackage {
    // Fixed, so that every export goes to the same deck and note type.
    private static let modelID = 1_795_000_000_003
    private static let deckID = 1_795_000_000_002
    static let deckName = "Mandarin Player"

    private static let fields = ["Text", "Pinyin", "English", "Meanings", "Audio", "Screenshot", "Source"]

    // The front tests listening: picture and sound only. The back gives the answer.
    private static let front = """
    <div>{{Screenshot}}</div>
    <div>{{Audio}}</div>
    <div class="ask">What did they say, and what does it mean?</div>
    """
    private static let back = """
    {{FrontSide}}
    <hr id=answer>
    <div class="zh">{{Text}}</div>
    <div class="py">{{Pinyin}}</div>
    <div class="en">{{English}}</div>
    <div class="words">{{Meanings}}</div>
    <div class="src">{{Source}}</div>
    """
    private static let css = """
    .card { font-family: -apple-system, "PingFang SC", sans-serif; text-align: center; font-size: 18px; }
    img { max-width: 100%; border-radius: 8px; }
    .ask { opacity: 0.6; font-size: 14px; margin-top: 8px; }
    .zh { font-size: 32px; margin: 8px 0; }
    .py { color: #1f8a8a; margin-bottom: 14px; }
    .en { font-size: 20px; margin-bottom: 14px; }
    .words { text-align: left; display: inline-block; font-size: 16px; line-height: 1.6; }
    .src { opacity: 0.5; font-size: 12px; margin-top: 16px; }
    """

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func write(_ cards: [AnkiCard], mediaFolder: URL, to destination: URL) throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("apkg-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        try writeCollection(cards, to: work.appendingPathComponent("collection.anki2"))

        // Media files are stored as 0, 1, 2… with a JSON table of their real names.
        var names: [String: String] = [:]
        for name in cards.flatMap({ [$0.audio, $0.image] }) {
            let number = String(names.count)
            try files.copyItem(at: mediaFolder.appendingPathComponent(name), to: work.appendingPathComponent(number))
            names[number] = name
        }
        try JSONSerialization.data(withJSONObject: names).write(to: work.appendingPathComponent("media"))

        let archive = work.appendingPathComponent("deck.apkg")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-j", "-q", archive.path, work.appendingPathComponent("collection.anki2").path,
                         work.appendingPathComponent("media").path]
            + names.keys.map { work.appendingPathComponent($0).path }
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw Failure(errorDescription: "The deck could not be zipped.") }

        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.moveItem(at: archive, to: destination)
    }

    private static func writeCollection(_ cards: [AnkiCard], to url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            throw Failure(errorDescription: "The deck database could not be created.")
        }
        defer { sqlite3_close(db) }

        /// Runs one statement with text or integer values for its "?" placeholders.
        func run(_ sql: String, _ values: [Any] = []) throws {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                throw Failure(errorDescription: String(cString: sqlite3_errmsg(db)))
            }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (i, value) in values.enumerated() {
                if let number = value as? Int {
                    sqlite3_bind_int64(statement, Int32(i + 1), Int64(number))
                } else {
                    sqlite3_bind_text(statement, Int32(i + 1), "\(value)", -1, transient)
                }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw Failure(errorDescription: String(cString: sqlite3_errmsg(db)))
            }
        }
        func json(_ object: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }

        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw Failure(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
        let now = Int(Date().timeIntervalSince1970)

        let model: [String: Any] = [
            "id": String(modelID), "name": "Mandarin Player Listening", "did": deckID, "mod": now, "usn": -1,
            "type": 0, "sortf": 0, "tags": [String](), "vers": [String](), "css": css, "latexsvg": false,
            "latexPre": "\\documentclass[12pt]{article}\n\\special{papersize=3in,5in}\n\\usepackage[utf8]{inputenc}\n"
                + "\\usepackage{amssymb,amsmath}\n\\pagestyle{empty}\n\\setlength{\\parindent}{0in}\n\\begin{document}\n",
            "latexPost": "\\end{document}",
            // The front needs the audio or the screenshot.
            "req": [[0, "any", [4, 5]] as [Any]],
            "flds": fields.enumerated().map { i, name -> [String: Any] in
                ["name": name, "ord": i, "font": "Liberation Sans", "media": [String](), "rtl": false,
                 "size": 20, "sticky": false]
            },
            "tmpls": [["name": "Listening", "ord": 0, "qfmt": front, "afmt": back, "bqfmt": "", "bafmt": "",
                       "bfont": "", "bsize": 0, "did": NSNull()] as [String: Any]],
        ]
        func deck(_ id: Int, _ name: String) -> [String: Any] {
            ["id": id, "name": name, "desc": "", "conf": 1, "dyn": 0, "collapsed": false, "extendNew": 0,
             "extendRev": 50, "mod": now, "usn": -1, "lrnToday": [0, 0], "newToday": [0, 0],
             "revToday": [0, 0], "timeToday": [0, 0]]
        }
        try run("INSERT INTO col VALUES(null, 1411124400, ?, ?, 11, 0, 0, 0, ?, ?, ?, ?, '{}')", [
            now * 1000, now * 1000, collectionSettings,
            try json([String(modelID): model]),
            try json(["1": deck(1, "Default"), String(deckID): deck(deckID, deckName)]),
            deckSettings,
        ])

        let firstID = now * 1000
        for (i, card) in cards.enumerated() {
            let time = String(format: "%d:%02d", Int(card.start / 60000), Int(card.start / 1000 % 60))
            let values = [escape(card.text), escape(card.pinyin), escape(card.english ?? ""), card.meanings,
                          "[sound:\(card.audio)]",
                          "<img src=\"\(card.image)\">", escape("\(card.video) · \(time)")]
            try run("INSERT INTO notes VALUES(?, ?, ?, ?, -1, ' mandarin-player ', ?, ?, 0, 0, '')",
                    [firstID + i, card.id, modelID, now, values.joined(separator: "\u{1F}"), values[0]])
            try run("INSERT INTO cards VALUES(?, ?, ?, 0, ?, -1, 0, 0, ?, 0, 0, 0, 0, 0, 0, 0, 0, '')",
                    [firstID + cards.count + i, firstID + i, deckID, now, i + 1])
        }
    }

    private static let schema = """
    CREATE TABLE col (id integer primary key, crt integer not null, mod integer not null, scm integer not null,
        ver integer not null, dty integer not null, usn integer not null, ls integer not null, conf text not null,
        models text not null, decks text not null, dconf text not null, tags text not null);
    CREATE TABLE notes (id integer primary key, guid text not null, mid integer not null, mod integer not null,
        usn integer not null, tags text not null, flds text not null, sfld integer not null, csum integer not null,
        flags integer not null, data text not null);
    CREATE TABLE cards (id integer primary key, nid integer not null, did integer not null, ord integer not null,
        mod integer not null, usn integer not null, type integer not null, queue integer not null,
        due integer not null, ivl integer not null, factor integer not null, reps integer not null,
        lapses integer not null, left integer not null, odue integer not null, odid integer not null,
        flags integer not null, data text not null);
    CREATE TABLE revlog (id integer primary key, cid integer not null, usn integer not null, ease integer not null,
        ivl integer not null, lastIvl integer not null, factor integer not null, time integer not null,
        type integer not null);
    CREATE TABLE graves (usn integer not null, oid integer not null, type integer not null);
    CREATE INDEX ix_notes_usn on notes (usn);
    CREATE INDEX ix_cards_usn on cards (usn);
    CREATE INDEX ix_revlog_usn on revlog (usn);
    CREATE INDEX ix_cards_nid on cards (nid);
    CREATE INDEX ix_cards_sched on cards (did, queue, due);
    CREATE INDEX ix_revlog_cid on revlog (cid);
    CREATE INDEX ix_notes_csum on notes (csum);
    """

    private static let collectionSettings = """
    {"activeDecks": [1], "addToCur": true, "collapseTime": 1200, "curDeck": 1, "curModel": "\(modelID)",
     "dueCounts": true, "estTimes": true, "newBury": true, "newSpread": 0, "nextPos": 1, "sortBackwards": false,
     "sortType": "noteFld", "timeLim": 0}
    """

    private static let deckSettings = """
    {"1": {"autoplay": true, "id": 1, "lapse": {"delays": [10], "leechAction": 0, "leechFails": 8, "minInt": 1,
     "mult": 0}, "maxTaken": 60, "mod": 0, "name": "Default", "new": {"bury": true, "delays": [1, 10],
     "initialFactor": 2500, "ints": [1, 4, 7], "order": 1, "perDay": 20, "separate": true}, "replayq": true,
     "rev": {"bury": true, "ease4": 1.3, "fuzz": 0.05, "ivlFct": 1, "maxIvl": 36500, "minSpace": 1,
     "perDay": 100}, "timer": 0, "usn": 0}}
    """
}
