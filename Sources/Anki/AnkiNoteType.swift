/// The note type created in Anki for people who do not have a suitable one yet.
/// It makes two cards per line: reading (picture and sentence) and listening (audio only).
enum AnkiNoteType {
    static let name = "Mandarin Player"

    private static let answer = """
    <div class="mcg-pinyin">{{Pinyin}}</div>
    <div class="mcg-english">{{English}}</div>
    <div class="mcg-lookup"><a href="https://www.mdbg.net/chinese/dictionary?page=worddict&wdqb={{text:Hanzi}}">MDBG</a></div>
    {{#Extra Info}}<div class="mcg-extra">{{Extra Info}}</div>{{/Extra Info}}
    """

    private static var templates: [[String: String]] {
        [
            [
                "Name": "Reading",
                "Front": "{{Image}}\n<div class=\"mcg-hanzi\">{{Hanzi Colored}}</div>",
                "Back": "{{Image}}\n<div class=\"mcg-hanzi\">{{Hanzi Colored}}</div>\n<hr>\n"
                    + "<div>{{Audio}}</div>\n" + answer,
            ],
            [
                "Name": "Listening",
                "Front": "<div>{{Audio}}</div>",
                "Back": "{{Image}}\n<hr>\n<div class=\"mcg-hanzi\">{{Hanzi Colored}}</div>\n" + answer,
            ],
        ]
    }

    // The mcg- classes colour characters by tone and show pinyin when hovered.
    private static let css = """
    .card { font-family: -apple-system, "PingFang SC", sans-serif; font-size: 20px; text-align: center; }
    img { max-width: 100%; border-radius: 8px; }
    .mcg-hanzi { font-family: "Kaiti SC", "STKaiti", serif; font-size: 46px; margin: 16px 0; }
    .mcg-pinyin { font-size: 22px; color: #4a6fa5; margin: 8px 0; }
    .mcg-english { margin: 10px 0; }
    .mcg-lookup a { font-size: 13px; color: #999; }
    .mcg-extra table { border-collapse: collapse; margin: 14px auto 0; font-size: 15px; }
    .mcg-extra th, .mcg-extra td { border: 1px solid #8886; padding: 5px 10px; }
    .mcg-tone1 { color: #e03131; }
    .mcg-tone2 { color: #e8830c; }
    .mcg-tone3 { color: #2f9e44; }
    .mcg-tone4 { color: #1971c2; }
    .mcg-char { position: relative; }
    .mcg-char:hover::after { content: attr(data-py); position: absolute; bottom: 100%; left: 50%;
        transform: translateX(-50%); background: #333; color: #fff; font: 14px -apple-system, sans-serif;
        padding: 3px 7px; border-radius: 4px; white-space: nowrap; }
    """

    /// Parameters for AnkiConnect's `createModel`.
    static var definition: [String: Any] {
        ["modelName": name, "inOrderFields": AnkiConnect.fields, "css": css, "isCloze": false,
         "cardTemplates": templates]
    }
}
