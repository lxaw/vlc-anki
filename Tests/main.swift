import AVFoundation
import Foundation

// Dictionary and subtitle tests against the real data. Run with ./test.sh

var failures = 0
func check(_ condition: Bool, _ label: String) {
    if !condition { failures += 1 }
    print("\(condition ? "ok  " : "FAIL")  \(label)")
}

var start = Date()
let dictionary = try ChineseDictionary(cedict: URL(fileURLWithPath: "vendor/data/cedict_ts.u8"),
                                       frequencies: URL(fileURLWithPath: "vendor/data/frequency.txt"))
print(String(format: "Loaded %d entries in %.2f s", dictionary.entries.count, -start.timeIntervalSinceNow))
check(dictionary.entries.count > 100_000, "dictionary is complete")

var slowest = 0.0
func results(_ query: String, _ mode: SearchMode = .auto) -> [DictEntry] {
    start = Date()
    let sections = dictionary.search(query, mode: mode)
    slowest = max(slowest, -start.timeIntervalSinceNow)
    return sections.flatMap { $0.entries }
}
func words(_ query: String, _ mode: SearchMode = .auto, _ n: Int = 6) -> [String] {
    let found = results(query, mode).prefix(n).map { $0.simplified }
    print("      \(query) -> \(found.joined(separator: " "))")
    return found
}

for query in ["你好", "nihao", "ni3hao3", "ni3 hao3", "nǐhǎo", "nǐ hǎo", "Ni Hao"] {
    check(words(query).first == "你好", "\(query) finds 你好 first")
}
check(words("銀行").first == "银行", "traditional characters")
check(words("yinhang").first == "银行", "multi-syllable pinyin")
check(words("shi").first == "是", "common homophone ranks first")
check(words("de").first == "的", "的 ranks first for de")
check(words("di").first != "的", "rare reading of 的 does not lead")
check(words("shì").first == "是", "single tone mark")
check(!words("shi4", .auto, 50).contains("十"), "tone number filters other tones")
for query in ["lv4", "lü4", "lu:4", "lǜ"] { check(words(query).contains("绿"), "\(query) finds 绿") }
check(words("xi'an", .auto, 10).contains("西安"), "apostrophe in pinyin")
check(words("hello").contains("你好"), "English: hello")
check(words("water").contains("水"), "English: water")
check(words("to study").contains("学习"), "English verb")
check(words("bank").contains("银行"), "English: bank")
check(words("long", .english).contains("长"), "English mode")
check(words("long", .pinyin).contains("龙"), "Pinyin mode")
check(results("好").first?.pinyin == "hao3", "hǎo is the primary reading of 好")
check(words("好").first == "好", "single character")

let sentence = "我昨天去银行取钱，但是它关门了。"
let segments = dictionary.segment(sentence)
print("      segments: \(segments.joined(separator: " | "))")
for w in ["昨天", "银行", "取钱", "但是", "关门"] { check(segments.contains(w), "sentence splits out \(w)") }
check(dictionary.segment("研究生命起源") == ["研究", "生命", "起源"], "ambiguous split resolves by frequency")
check(words(sentence, .auto, 20).contains("银行"), "pasted sentence shows its words")

check(results("").isEmpty && results("   ").isEmpty, "blank query")
check(results("qqqqzzzz").isEmpty, "nonsense query")
check(results("，。！").isEmpty, "punctuation only")
_ = results("。我"); _ = results("abc你def"); _ = results("🙂"); _ = results("123"); _ = results("(")
_ = results(String(repeating: sentence, count: 20))
check(true, "odd input does not crash")

check(Pinyin.display("ni3 hao3") == "nǐ hǎo", "tone marks")
check(Pinyin.display("lu:4 liu2 gui4 dou1 xue2 ma5 Ai4") == "lǜ liú guì dōu xué ma Ài", "tone mark placement")
check(EntryFormatter.readable("CL:個|个[ge4],位[wei4]") == "Measure word: 个 [gè], 位 [wèi]", "measure words")
check(EntryFormatter.readable("variant of 綠帽子|绿帽子[lu:4 mao4 zi5]") == "variant of 绿帽子 [lǜ mào zi]", "cross reference")

// Characters inside a word keep the reading they have there.
let characters = dictionary.search("银行").first { $0.title == "Characters" }?.entries ?? []
check(characters.map { $0.pinyin.lowercased() } == ["yin2", "hang2"], "行 is háng inside 银行")

// Chinese-Chinese definitions.
start = Date()
let chinese = try ChineseDefinitions(url: URL(fileURLWithPath: "vendor/data/chinese.tsv"))
print(String(format: "Loaded Chinese definitions in %.2f s", -start.timeIntervalSinceNow))
func readings(_ word: String, _ pinyin: String? = nil) -> [ChineseReading] {
    let entries = dictionary.lookUp(word).filter { pinyin == nil || $0.pinyin.lowercased() == pinyin }
    let found = chinese.readings(traditional: entries.first?.traditional ?? word,
                                 simplified: entries.first?.simplified ?? word, matching: entries)
    print("      \(word) \(pinyin ?? "") -> \(found.map { "\($0.pinyin) [\($0.sourceName)] \($0.definitions.first?.text.prefix(24) ?? "")" })")
    return found
}
for w in ["手机", "微信", "取钱", "银行", "打算", "昨天", "高铁"] { check(!readings(w).isEmpty, "Chinese definition of \(w)") }
// A reading may list a Taiwan and a mainland pronunciation; one of them has to match.
check(readings("行", "hang2").allSatisfy { $0.pinyin.contains("háng") }, "only háng senses of 行")
check(readings("行", "xing2").allSatisfy { $0.pinyin.contains("xíng") }, "only xíng senses of 行")
check(readings("好", "hao4").allSatisfy { $0.pinyin.hasPrefix("hào") }, "only the hào sense of 好")
check(readings("了", "le5").first?.pinyin.hasPrefix("le") == true, "neutral tone 了")
check(EntryFormatter.simplified("漢語銀行裡看著") == "汉语银行里看着", "conversion to simplified")
check(EntryFormatter.simplified("「銀髮」著名") == "「银发」著名", "conversion needs two passes")
func chineseText(_ query: String, traditional: Bool = false) -> String {
    EntryFormatter.formatChinese(dictionary.search(query), query: query, definitions: chinese,
                                 dictionary: dictionary, traditional: traditional).string
}
check(chineseText("银行").contains("金融机构"), "simplified Chinese definition")
check(chineseText("银行", traditional: true).contains("金融機構"), "traditional Chinese definition")
check(chineseText("手机").contains("无线电"), "modern word")
check(!chineseText("bank").isEmpty && !chineseText("yinhang").isEmpty, "English and pinyin queries")
check(chineseText("qqqqzzzz").isEmpty, "no results stay empty")

// Subtitle files.
let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>我昨天去银行取钱，</i>\r\n\r\n2\r\n00:01:02,000 --> 00:01:04,000\r\n{\\an8}银行关门了。\r\n"
let cues = SubtitleFile.parse(srt)
check(cues == [Cue(start: 1500, end: 3000, text: "我昨天去银行取钱，"),
                Cue(start: 62000, end: 64000, text: "银行关门了。")], "SubRip")
check(SubtitleFile.parse("WEBVTT\n\n00:02.250 --> 00:04.000 align:start\n你好\n") == [Cue(start: 2250, end: 4000, text: "你好")], "WebVTT")
let ass = "[Script Info]\nTitle: x\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:05.50,0:00:07.00,Default,,0,0,0,,{\\pos(1,2)}你好,世界\\N再见\n"
check(SubtitleFile.parse(ass) == [Cue(start: 5500, end: 7000, text: "你好,世界 再见")], "SubStation Alpha")
check(SubtitleFile.parse("not a subtitle file").isEmpty, "unrelated text")

let vocabulary = dictionary.vocabulary(of: cues)
print("      words: \(vocabulary.map { "\($0.simplified)×\($0.count)" }.joined(separator: " "))")
check(vocabulary.first { $0.simplified == "银行" }.map { $0.count == 2 && $0.firstTime == 1500 } == true, "word count and first time")
check(vocabulary.allSatisfy { !$0.english.contains("CL:") }, "meanings leave out measure words")
check(["昨天", "取钱", "关门"].allSatisfy { w in vocabulary.contains { $0.simplified == w } }, "subtitle words")
let traditionalWords = dictionary.vocabulary(of: [Cue(start: 0, end: 1000, text: "我昨天去銀行取錢，但是它關門了。")]).map { $0.simplified }
check(["银行", "取钱", "关门"].allSatisfy(traditionalWords.contains), "traditional subtitles: \(traditionalWords.joined(separator: " "))")

let sample = "1\n00:00:00,000 --> 00:00:02,000\n我們昨天說好了，今天一起去學校看書。\n"
func decoded(_ text: String, _ encoding: CFStringEncodings) -> String? {
    let e = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    return text.data(using: e).flatMap { SubtitleFile.decode($0, score: dictionary.naturalness) }
}
check(decoded(sample, .GB_18030_2000) == sample, "GB18030 subtitles")
check(decoded(sample, .dosChineseTrad) == sample, "Big5 subtitles")
check(decoded(EntryFormatter.simplified(sample), .GB_18030_2000) == EntryFormatter.simplified(sample), "simplified GB18030")
check(SubtitleFile.decode(Data(("\u{FEFF}" + sample).utf8), score: dictionary.naturalness) == sample, "UTF-8 with BOM")
check(SubtitleFile.decode(sample.data(using: .utf16)!, score: dictionary.naturalness) == sample, "UTF-16")

// Subtitle lines made from recognised fragments (times as reported by whisper).
let raw: [(Int64, Int64, String)] = [
    (3970, 4140, "我"), (4140, 4310, "昨"), (4310, 4510, "天"), (4510, 4650, "去"), (4650, 5160, "银"),
    (5160, 5330, "行"), (5330, 5510, "取"), (5510, 5670, "钱"), (5670, 6030, ","), (6030, 6470, "但是"),
    (6470, 6830, "银"), (6830, 6970, "行"), (6970, 7260, "已经"), (7260, 7400, "关"), (7400, 7830, "门"),
    (7830, 7970, "了"), (7970, 10380, ","), (10380, 12880, "明"), (12880, 13500, "天"), (13500, 13860, "见"),
    (13860, 14000, "。"),
]
var fragments = Data()
for (start, end, word) in raw {
    var bytes = [Array(word.utf8)]
    if word == "银" { bytes = [Array(bytes[0][0..<1]), Array(bytes[0][1...])] }   // a split character
    for part in bytes {
        fragments += Data(SubtitleFile.subRip([Cue(start: start, end: end, text: "")]).dropLast(1).utf8) + Data(part) + Data("\n\n".utf8)
    }
}
let made = SubtitleFile.lines(from: SubtitleFile.tokens(fromSubRip: fragments))
made.forEach { print("      \($0.start)-\($0.end) \($0.text)") }
check(made.map { $0.text } == ["我昨天去银行取钱，", "但是银行已经关门了，", "明天见。"], "lines break at punctuation")
check(made.map { $0.start } == [3970, 6030, 12380] && made[1].end == 7970, "line timing skips the silence")
check(SubtitleFile.parse(SubtitleFile.subRip(made)).map { $0.start } == [3970, 6030, 12380], "written file reads back")
check(SubtitleFile.lines(from: []).isEmpty, "no speech, no lines")

// Subtitle lines from text recognised frame by frame (here every 200 ms).
let frames = ["", "我跟小兰却亲眼目击", "我跟小兰却亲眼目击", "我跟小兰却亲眼日击", "", "我跟小兰却亲眼目击",
              "我跟小兰却亲眼目击", "还会洗衣服", "还会洗衣服", "名", "", "", "好的", "好的", "好啊", "好啊"]
let read = SubtitleFile.lines(fromFrames: frames, step: 200)
read.forEach { print("      \($0.start)-\($0.end) \($0.text)") }
check(read.map { $0.text } == ["我跟小兰却亲眼目击", "还会洗衣服", "好的", "好啊"], "frames combine into lines")
check(read.first.map { $0.start == 100 && $0.end == 1300 } == true, "a missed frame does not split a line")
check(SubtitleFile.lines(fromFrames: ["", "你好", ""], step: 200).isEmpty, "single-frame noise is dropped")
check(SubtitleFile.lines(fromFrames: [], step: 200).isEmpty, "no frames")
check(SubtitleFile.isEdgeScrap("名", centre: 0.98) && !SubtitleFile.isEdgeScrap("好的", centre: 0.5)
      && !SubtitleFile.isEdgeScrap("还会洗衣服", centre: 0.93), "logo scraps at the edges are dropped")
check(SubtitleFile.isChineseLine("还会洗衣服") && !SubtitleFile.isChineseLine("考えてた君の事")
      && !SubtitleFile.isChineseLine("bilibili"), "only Chinese lines count")

// Lines printed by whisper while it works, and the words of a line.
let printed = SubtitleFile.token(fromProgressLine: Data("[00:00:03.970 --> 00:00:04.140]   iPhone".utf8))
check(printed.map { $0.start == 3970 && $0.end == 4140 && $0.bytes == Array(" iPhone".utf8) } == true, "progress line")
check(SubtitleFile.token(fromProgressLine: Data("whisper_init: loading".utf8)) == nil, "other output ignored")
let spoken = dictionary.words(in: "他跑得很快。")
check(spoken.map { $0.word } == ["他", "跑", "得", "很快"] || spoken.contains { $0.word == "得" && $0.entry.pinyin == "de5" },
      "words of a line: \(spoken.map { "\($0.word) \($0.entry.pinyin)" })")

// Cards for the MediaCard note type.
let marked = dictionary.toneMarked("银行的<a>")
check(marked.pinyin == "yín háng de", "sentence pinyin: \(marked.pinyin)")
check(marked.html.hasPrefix("<span class=\"mcg-char mcg-tone2\" data-py=\"yín\">银</span>")
      && marked.html.contains("<span class=\"mcg-char\" data-py=\"de\">的</span>")
      && marked.html.hasSuffix("&lt;a&gt;"), "tone colours, neutral tone and escaping")
check(AnkiConnect.suggestedDeck(existing: ["Default", "Languages::🇨🇳 Chinese", "Languages::🇨🇳 Chinese::Names"],
                                name: "ep1") == "Languages::🇨🇳 Chinese::media::ep1", "deck under an existing Chinese deck")
check(AnkiConnect.suggestedDeck(existing: ["Default"], name: "ep1") == "Mandarin Player::ep1", "deck for a new user")

for (character, reading) in ["那": "na4", "没": "mei2", "南": "nan2", "吗": "ma5", "啊": "a5", "吧": "ba5",
                             "呀": "ya5", "啦": "la5", "重": "zhong4", "空": "kong1", "相": "xiang1", "得": "de5", "嘛": "ma5"] {
    let first = dictionary.lookUp(character).first?.pinyin
    check(first == reading, "usual reading of \(character): \(first ?? "none")")
}

// Finding saved subtitles again.
check(SubtitleFiles.name("ep1.zh.ocr", belongsTo: "ep1") && SubtitleFiles.name("ep1", belongsTo: "ep1")
      && SubtitleFiles.name("ep1中文", belongsTo: "ep1") && !SubtitleFiles.name("ep10.zh.ocr", belongsTo: "ep1")
      && !SubtitleFiles.name("232.zh.ocr", belongsTo: "23"), "ep1 does not claim ep10's subtitles")
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("mp-test-\(UUID().uuidString)")
let shows = scratch.appendingPathComponent("shows"), spare = scratch.appendingPathComponent("spare")
for folder in [shows, spare] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
func touch(_ folder: URL, _ name: String) { FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data()) }
for name in ["ep10.mkv", "ep2.mp4", "ep1.mkv", "notes.txt", "ep1.zh.generated.srt", "ep1.zh.ocr.srt", "ep1.en.srt",
             "ep10.zh.ocr.srt", "ep1.chs.srt"] { touch(shows, name) }
let first = shows.appendingPathComponent("ep1.mkv")
let spot = SubtitleFiles.places(for: first, fallback: spare)
touch(spare, spot[1].stem + ".zh.ocr 2.srt")
let elsewhere = SubtitleFiles.places(for: scratch.appendingPathComponent("other/ep1.mkv"), fallback: spare)
touch(spare, elsewhere[1].stem + ".zh.ocr.srt")
let listed = SubtitleFiles.find(for: first, in: spot).map { $0.lastPathComponent }
check(listed.first == "ep1.chs.srt" && listed.last == "ep1.en.srt" && listed[3] == "ep1.zh.generated.srt",
      "own files, then picture, then audio, then others: \(listed)")
check(listed.contains(spot[1].stem + ".zh.ocr 2.srt") && !listed.contains(elsewhere[1].stem + ".zh.ocr.srt")
      && !listed.contains("ep10.zh.ocr.srt") && listed.count == 5, "fallback folder, without other videos' files")
check(SubtitleFiles.videos(in: [shows]).map { $0.lastPathComponent } == ["ep1.mkv", "ep2.mp4", "ep10.mkv"], "folder videos in order")
check(SubtitleFiles.videos(in: [first, first, shows.appendingPathComponent("notes.txt")]).count == 1, "no repeats or other files")
try? FileManager.default.removeItem(at: scratch)

// Moving between lines.
let spoken3 = [Cue(start: 1000, end: 3000, text: "一"), Cue(start: 3000, end: 5000, text: "二"), Cue(start: 8000, end: 9000, text: "三")]
check(LineNavigation.current(spoken3, at: 500) == nil && LineNavigation.current(spoken3, at: 800) == 0
      && LineNavigation.current(spoken3, at: 6000) == 1, "current line, allowing for the lead-in")
check(LineNavigation.previous(spoken3, at: 4000) == 0 && LineNavigation.previous(spoken3, at: 1500) == nil
      && LineNavigation.next(spoken3, at: 4000) == 2 && LineNavigation.next(spoken3, at: 8500) == nil, "previous and next")
check(LineNavigation.finished(spoken3, from: 3000, to: 3200, playFrom: 0)?.text == "一", "line end passed")
check(LineNavigation.finished(spoken3, from: 3000, to: 3200, playFrom: 2800) == nil, "replaying line 2 does not stop at line 1's end")
check(LineNavigation.finished(spoken3, from: 1000, to: 9500, playFrom: 0) == nil
      && LineNavigation.finished(spoken3, from: 5200, to: 5000, playFrom: 0) == nil, "jumps are not playback")

// Resuming and the next episode.
let place = FileManager.default.temporaryDirectory.appendingPathComponent("mp-resume-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
for name in ["e1.mkv", "e2.mkv", "e10.mkv"] { FileManager.default.createFile(atPath: place.appendingPathComponent(name).path, contents: Data(name.utf8)) }
let e1 = place.appendingPathComponent("e1.mkv"), store = place.appendingPathComponent("positions.json")
ResumeStore(file: store).record(e1, position: 600_000, duration: 1_400_000)
check(ResumeStore(file: store).position(for: e1) == 600_000, "position remembered")
ResumeStore(file: store).record(e1, position: 10_000, duration: 1_400_000)
check(ResumeStore(file: store).position(for: e1) == 600_000, "the first seconds do not overwrite it")
ResumeStore(file: store).record(e1, position: 1_390_000, duration: 1_400_000)
check(ResumeStore(file: store).position(for: e1) == nil, "finished videos start over")
check(SubtitleFiles.next(after: e1)?.lastPathComponent == "e2.mkv"
      && SubtitleFiles.next(after: place.appendingPathComponent("e2.mkv"))?.lastPathComponent == "e10.mkv"
      && SubtitleFiles.next(after: place.appendingPathComponent("e10.mkv")) == nil, "next episode")
try? FileManager.default.removeItem(at: place)

// Known words from Anki fields.
let studied = KnownWords.plainText("<div>我昨天去銀行{{c1::取錢::hint}}</div>&nbsp;[sound:a.mp3]")
check(studied.trimmingCharacters(in: .whitespaces) == "我昨天去銀行取錢", "field markup removed: \(studied)")
let learned = Set(dictionary.words(in: studied).map { $0.entry.simplified })
check(["银行", "取钱", "昨天"].allSatisfy(learned.contains), "traditional notes make simplified words known: \(learned)")
check(dictionary.newWords(in: "我昨天去银行取钱", known: learned).isEmpty, "all known")
check(dictionary.newWords(in: "银行关门了，银行关门了", known: learned.union(["了"])) == ["关门"], "one new word, listed once")
check(!dictionary.newWords(in: "我昨天去北京", known: learned).contains("北京"), "names are not new words")
check(KnownWords.textField([[("English", "hi"), ("Pinyin", ""), ("Hanzi", "好"), ("Extra Info", "好")]]) == "Hanzi"
      && KnownWords.textField([[("Map", "x"), ("Name in simplified Chinese", "河北")]]) == "Name in simplified Chinese"
      && KnownWords.textField([[("Front", "cat")]]) == nil, "which field holds the Chinese")
check(KnownWords.query(deck: "a_b::\"c\"", level: .studied) == "deck:\"a\\_b::\\\"c\\\"\" -is:new", "deck names are escaped")
check(KnownWords.query(deck: "d", level: .mature) == "deck:\"d\" prop:ivl>=21"
      && KnownWords.query(deck: "d", level: .all) == "deck:\"d\"", "import levels")
check(KnownWords.suggestedDecks(["Default", "Languages::中文", "Languages::中文::Names", "Mandarin"])
      == ["Languages::中文", "Mandarin"], "suggested decks")

// Timed watching.
var box = Timebox(plan: .init(watch: 1200, rest: 20, rounds: 3), now: 100)
check(box.advance(to: 1299) == nil && box.remaining(at: 1299) == 1, "still watching")
check(box.advance(to: 1300) == .resting && box.round == 1 && box.remaining(at: 1300) == 20, "rest after a round")
check(box.advance(to: 1320) == .watching && box.round == 2 && box.remaining(at: 1320) == 1200, "next round")
box.pause(at: 1400)
check(box.isPaused && box.advance(to: 9000) == nil && box.remaining(at: 9000) == 1120, "a paused timer stands still")
box.resume(at: 9000)
check(!box.isPaused && box.remaining(at: 9000) == 1120, "and carries on where it was")
check(box.advance(to: 20000) == .resting && box.remaining(at: 20000) == 20, "a long delay does not swallow the rest")
check(box.skipRest(at: 20005) == .watching && box.round == 3, "rest skipped")
check(box.skipRest(at: 20006) == nil, "nothing to skip while watching")
check(box.advance(to: 21205) == .finished && box.remaining(at: 21205) == 0, "no rest after the last round")
check(box.advance(to: 99999) == nil, "finished stays finished")
var single = Timebox(plan: .init(watch: 60, rest: 5, rounds: 1), now: 0)
check(single.advance(to: 60) == .finished, "one round ends without a rest")
let suite = "mp-focus-\(UUID().uuidString)", store2 = UserDefaults(suiteName: suite)!
check(Timebox.Plan.saved(in: store2) == .init(watch: 1200, rest: 20, rounds: 3), "20 minutes, 20 seconds, 3 rounds")
Timebox.Plan(watch: 25 * 60, rest: 90, rounds: 4).save(in: store2)
check(Timebox.Plan.saved(in: store2) == .init(watch: 1500, rest: 90, rounds: 4), "plan remembered")
Timebox.Plan(watch: 0, rest: 100_000, rounds: 0).save(in: store2)
check(Timebox.Plan.saved(in: store2) == .init(watch: 60, rest: 1800, rounds: 1), "plan kept within limits")

// Background sounds: audible, never clipping, and joining up when they repeat.
for kind in BackgroundSound.Kind.allCases where kind != .ownAudio {
    let began = Date()
    let loop = kind.make()!
    let took = Date().timeIntervalSince(began)
    var peak: Float = 0, jump: Float = 0, energy = 0.0
    for channel in [loop.left, loop.right] {
        for i in 0..<channel.count {
            peak = max(peak, abs(channel[i]))
            energy += Double(channel[i] * channel[i])
            if i > 0 { jump = max(jump, abs(channel[i] - channel[i - 1])) }
        }
        let seam = abs(channel[0] - channel[channel.count - 1])
        check(seam <= jump, "\(kind) joins up: \(seam) against \(jump)")
    }
    let level = (energy / Double(loop.count * 2)).squareRoot()
    check(peak < 0.96 && level > 0.05 && level < 0.15, "\(kind) loudness: peak \(peak), level \(level)")
    let file = SoundSynth.wav(loop)
    let decoded = try? AVAudioPlayer(data: file)
    let length = Double(loop.count) / SoundSynth.sampleRate
    check(length >= 30 && abs((decoded?.duration ?? 0) - length) < 0.01, "\(kind) is a playable file of \(length) s")
    print(String(format: "%@: %.0f s made in %.2f s, peak %.2f, level %.3f", kind.rawValue, length, took, peak, level))
    if let folder = ProcessInfo.processInfo.environment["MP_SOUND_SAMPLES"] {
        try file.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(kind.rawValue).wav"))
    }
}
let tracks = FileManager.default.temporaryDirectory.appendingPathComponent("mp-tracks-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
for name in ["b10.mp3", "b2.m4a", "cover.jpg", "notes.txt"] {
    FileManager.default.createFile(atPath: tracks.appendingPathComponent(name).path, contents: Data())
}
check(BackgroundSound.audioFiles(in: [tracks]).map(\.lastPathComponent) == ["b2.m4a", "b10.mp3"], "a folder of tracks")
check(BackgroundSound.audioFiles(in: [tracks.appendingPathComponent("notes.txt")]).isEmpty, "only audio")
try? FileManager.default.removeItem(at: tracks)
check(BackgroundSound(defaults: store2).kind == .stream && BackgroundSound(defaults: store2).volume == 0.35, "sound defaults")
store2.removePersistentDomain(forName: suite)

print(String(format: "Slowest search: %.0f ms", slowest * 1000))
print(failures == 0 ? "All dictionary tests passed." : "\(failures) test(s) failed.")
exit(failures == 0 ? 0 : 1)
