import Cocoa
import UniformTypeIdentifiers

/// One row of the word list: word, pinyin and meaning, with a button that jumps to the video.
private final class WordCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("word")
    private let title = NSTextField(labelWithString: "")
    private let meaning = NSTextField(labelWithString: "")
    private let jump = NSButton(title: "", target: nil, action: nil)
    var onJump: (() -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        meaning.font = .systemFont(ofSize: 12)
        meaning.textColor = .secondaryLabelColor
        jump.bezelStyle = .inline
        jump.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        jump.refusesFirstResponder = true
        jump.toolTip = "Play from where this word first appears"
        jump.target = self
        jump.action = #selector(jumpPressed)

        for v in [title, meaning, jump] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        for label in [title, meaning] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        jump.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            title.trailingAnchor.constraint(lessThanOrEqualTo: jump.leadingAnchor, constant: -6),
            jump.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            jump.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            meaning.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            meaning.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            meaning.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ word: VocabularyWord, known: Bool) {
        alphaValue = known ? 0.45 : 1
        let text = NSMutableAttributedString(string: word.simplified, attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.labelColor,
        ])
        text.append(NSAttributedString(string: "  " + Pinyin.display(word.pinyin), attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.systemTeal,
        ]))
        if word.count > 1 {
            text.append(NSAttributedString(string: "  ×\(word.count)", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor,
            ]))
        }
        title.attributedStringValue = text
        meaning.stringValue = word.gloss
        toolTip = word.gloss
        jump.title = "▶ " + PlayerViewController.clock(word.firstTime)
    }

    @objc private func jumpPressed() { onJump?() }
}

/// The second sidebar tab: every word in the video's subtitles, and subtitle generation.
final class SubtitleWordsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let service: DictionaryService
    private let sourcePopup = NSPopUpButton()
    private var generateButton: NSButton!
    private var extractButton: NSButton!
    private let progressBar = NSProgressIndicator()
    private let progressLabel = NSTextField(wrappingLabelWithString: "")
    private let progressRow = NSStackView()
    private let sortControl = NSSegmentedControl(labels: ["Most used", "In order", "Rarest", "New first"],
                                                 trackingMode: .selectOne, target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()

    private(set) var videoURL: URL?
    private(set) var sources: [SubtitleSource] = []
    private(set) var selected: SubtitleSource?
    private(set) var words: [VocabularyWord] = []
    private var unsorted: [VocabularyWord] = []
    private var userChose = false          // stops automatic selection from overriding the user
    private var generation = 0
    private let queue: SubtitleQueue
    /// Words already studied (simplified forms).
    var knownWords: () -> Set<String> = { [] }
    private let onOpenPopup = NSPopUpButton()
    private var sourceLines: [Cue] = []       // lines of the selected subtitles

    /// The lines to show for the current video: those being made, or the selected file's.
    var lines: [Cue] {
        if let item = queue.current, item.video == videoURL { return item.lines }
        return sourceLines
    }
    var onLines: (([Cue]) -> Void)?
    var onJobStarted: (() -> Void)?
    var onJobStatus: ((_ text: String, _ otherVideo: String?) -> Void)?

    /// Speech being transcribed is not on screen anywhere yet, so the player shows it.
    func liveCaption(at time: Int64) -> String? {
        guard let item = queue.current, item.method == .audio, item.origin == .manual,
              item.video == videoURL else { return nil }
        return item.lines.last { $0.start <= time && time < $0.end }?.text
    }

    private func setSourceLines(_ new: [Cue]) {
        sourceLines = new
        onLines?(lines)
    }

    /// Whether subtitles are being made, from audio or from the picture.
    var isWorking: Bool { queue.current != nil }
    var statusText: String { status.stringValue }

    var onLookUp: ((String) -> Void)?
    var onSeek: ((Int64) -> Void)?
    var onSubtitleGenerated: ((URL) -> Void)?
    var onSelectArea: (() -> Void)?
    var videoDuration: () -> Double = { 0 }
    var audioTrackIndex: () -> Int = { 0 }

    init(service: DictionaryService, queue: SubtitleQueue) {
        self.service = service
        self.queue = queue
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 600))

        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChosen)
        sourcePopup.refusesFirstResponder = true

        generateButton = NSButton(title: "Generate Subtitles from Audio", target: self,
                                  action: #selector(generatePressed))
        generateButton.bezelStyle = .rounded
        generateButton.refusesFirstResponder = true

        extractButton = NSButton(title: "Extract Burned-in Subtitles…", target: self, action: #selector(extractPressed))
        extractButton.bezelStyle = .rounded
        extractButton.toolTip = "Read subtitles that are part of the picture"
        extractButton.refusesFirstResponder = true

        progressBar.isIndeterminate = false
        progressBar.maxValue = 1
        progressBar.controlSize = .small
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelGeneration))
        cancel.controlSize = .small
        cancel.bezelStyle = .rounded
        cancel.refusesFirstResponder = true
        progressLabel.font = .systemFont(ofSize: 11)
        let barRow = NSStackView(views: [progressBar, cancel])
        progressRow.orientation = .vertical
        progressRow.alignment = .leading
        progressRow.setViews([progressLabel, barRow], in: .leading)
        barRow.widthAnchor.constraint(equalTo: progressRow.widthAnchor).isActive = true
        progressRow.isHidden = true

        let onOpenLabel = NSTextField(wrappingLabelWithString:
            "When a video opens without Chinese subtitles, get them in the background:")
        onOpenLabel.font = .systemFont(ofSize: 11)
        onOpenLabel.textColor = .secondaryLabelColor
        onOpenPopup.addItems(withTitles: ["Don't", "From the picture (saved box)", "From the audio"])
        onOpenPopup.selectItem(at: BackgroundSubtitles.onOpen.rawValue)
        onOpenPopup.controlSize = .small
        onOpenPopup.target = self
        onOpenPopup.action = #selector(onOpenChanged)
        onOpenPopup.refusesFirstResponder = true

        sortControl.selectedSegment = 0
        sortControl.segmentDistribution = .fillEqually
        sortControl.controlSize = .small
        sortControl.target = self
        sortControl.action = #selector(sortChanged)
        sortControl.refusesFirstResponder = true

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: WordCell.identifier)
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 44
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        // A hidden progress row takes no space inside a stack view.
        let stack = NSStackView(views: [sourcePopup, generateButton, extractButton, onOpenLabel, onOpenPopup, progressRow, sortControl, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for v in stack.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for v in [stack, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
                                               name: Preferences.changed, object: nil)
        rebuildPopup()
        status.stringValue = "Open a video to see the words in its subtitles."
        updateButtons()
        queue.observe { [weak self] item, event in self?.queueChanged(item, event) }
    }

    /// A button is off only while the same thing is already queued for this video.
    private func updateButtons() {
        for (button, method) in [(generateButton!, SubtitleQueue.Method.audio), (extractButton!, .picture)] {
            button.isEnabled = videoURL.map { queue.activeItem(for: $0, method: method)?.origin != .manual } ?? false
        }
    }

    // MARK: - Sources

    func videoOpened(_ url: URL) {
        videoURL = url
        sources = []
        selected = nil
        userChose = false
        generation += 1
        showWords([])
        setSourceLines([])
        rebuildPopup()
        status.stringValue = "Looking for subtitles…"
        updateButtons()
        onLines?(lines)             // it may be being worked on already

        DispatchQueue.global(qos: .userInitiated).async {
            let found = SubtitleFiles.find(for: url).map { SubtitleSource.file($0) }
                + MediaTools.embeddedSubtitles(in: url)
            DispatchQueue.main.async {
                guard self.videoURL == url else { return }
                self.sources += found.filter { !self.sources.contains($0) }
                self.rebuildPopup()
                if !self.userChose {
                    self.autoSelect(from: 0) { hasChinese in
                        if !hasChinese { self.startInBackground(url) }
                    }
                }
            }
        }
    }

    /// Adds a subtitle file chosen by the user (or just generated) and lists its words.
    func add(_ url: URL) {
        let source = SubtitleSource.file(url)
        if !sources.contains(source) { sources.insert(source, at: 0) }
        userChose = true
        select(source)
    }

    /// Tries each source in turn until one contains Chinese words.
    private func autoSelect(from index: Int, done: @escaping (_ hasChinese: Bool) -> Void) {
        guard index < sources.count else {
            if sources.isEmpty {
                status.stringValue = MediaTools.find("ffprobe") == nil
                    ? "No subtitle file found. To read subtitles inside videos, install ffmpeg: brew install ffmpeg"
                    : "No subtitles found. Make them from the audio or the picture, or open a subtitle file."
            }
            return done(false)
        }
        select(sources[index]) { [weak self] count in
            guard let self = self else { return }
            if count == 0 { self.autoSelect(from: index + 1, done: done) } else { done(true) }
        }
    }

    private func select(_ source: SubtitleSource, then: ((Int) -> Void)? = nil) {
        selected = source
        rebuildPopup()
        generation += 1
        let current = generation
        showWords([])
        setSourceLines([])
        status.stringValue = "Reading subtitles…"

        if case .embedded(_, _, _, false) = source {
            status.stringValue = "These subtitles are pictures, so their words cannot be read. "
                + "Open a text subtitle file or generate one from the audio."
            then?(0)
            return
        }
        let chinese = Preferences.chineseDefinitions, traditional = Preferences.traditionalCharacters
        DispatchQueue.global(qos: .userInitiated).async {
            let data = MediaTools.read(source)
            self.service.perform({ [service = self.service] dictionary -> (lines: [Cue], words: [VocabularyWord])? in
                guard let data = data,
                      let text = SubtitleFile.decode(data, score: dictionary.naturalness) else { return nil }
                let cues = SubtitleFile.parse(text)
                var words = dictionary.vocabulary(of: cues)
                let definitions = chinese ? try service.chineseDefinitions() : nil
                for i in words.indices {
                    let reading = definitions.flatMap { definitions in
                        dictionary.lookUp(words[i].simplified).first.flatMap {
                            definitions.readings(traditional: $0.traditional, simplified: $0.simplified,
                                                 matching: [$0]).first
                        }
                    }
                    if let reading = reading {
                        let text = reading.definitions.prefix(3).map { $0.text }.joined(separator: " ")
                        words[i].gloss = traditional ? text : EntryFormatter.simplified(text)
                    } else {
                        words[i].gloss = EntryFormatter.readable(words[i].english)
                    }
                }
                return (cues, words)
            }, completion: { [weak self] result in
                guard let self = self, current == self.generation else { return }
                switch result {
                case .success(let found?):
                    self.showWords(found.words)
                    self.setSourceLines(found.lines)
                    if found.lines.isEmpty {
                        self.status.stringValue = "No subtitle lines were found in this file."
                    } else if found.words.isEmpty {
                        self.status.stringValue = "No Chinese words in these subtitles."
                    } else {
                        func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
                        self.status.stringValue = "\(count(found.words.count, "different word")) in "
                            + "\(count(found.lines.count, "line")). Click a word for its definition."
                    }
                    then?(found.words.count)
                case .success(.none):
                    self.status.stringValue = MediaTools.find("ffmpeg") == nil
                        ? MediaTools.installHint : "These subtitles could not be read."
                    then?(0)
                case .failure(let error):
                    self.status.stringValue = error.localizedDescription
                }
            })
        }
    }

    private func rebuildPopup() {
        let menu = NSMenu()
        for (i, source) in sources.enumerated() {
            let item = NSMenuItem(title: source.title, action: nil, keyEquivalent: "")
            item.tag = i
            menu.addItem(item)
        }
        if sources.isEmpty {
            let item = NSMenuItem(title: "No subtitles", action: nil, keyEquivalent: "")
            item.tag = -2
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Subtitle File…", action: nil, keyEquivalent: "")
        open.tag = -1
        menu.addItem(open)
        sourcePopup.menu = menu
        if let selected = selected, let i = sources.firstIndex(of: selected) {
            sourcePopup.selectItem(withTag: i)
        }
    }

    @objc private func sourceChosen() {
        let tag = sourcePopup.selectedTag()
        if tag >= 0 && tag < sources.count {
            userChose = true
            select(sources[tag])
        } else if tag == -1 {
            rebuildPopup()
            openFile()
        }
    }

    private func openFile() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SubtitleFile.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = videoURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // Showing it on the video also brings it back here through `add`.
            if self.videoURL != nil { self.onSubtitleGenerated?(url) }
            self.add(url)
        }
    }

    // MARK: - Corrections

    /// Replaces a line's text. The change is saved if this app made the subtitle file; other
    /// files are left as they are, and the correction lasts until the list is read again.
    func correct(_ line: Cue, to text: String) {
        let replaced = sourceLines.map { $0 == line ? Cue(start: $0.start, end: $0.end, text: text) : $0 }
        guard replaced != sourceLines else { return }
        if case .file(let url)? = selected,
           [SubtitleFiles.pictureTag, SubtitleFiles.audioTag].contains(where: { url.lastPathComponent.contains("." + $0) }),
           (try? Data(SubtitleFile.subRip(replaced).utf8).write(to: url, options: .atomic)) != nil {
            select(.file(url))              // lists the words again too
        } else {
            setSourceLines(replaced)
        }
    }

    // MARK: - Word list

    private func showWords(_ new: [VocabularyWord]) {
        unsorted = new
        sortChanged()
    }

    @objc private func sortChanged() {
        switch sortControl.selectedSegment {
        case 0: words = unsorted.sorted { ($0.count, $1.firstTime) > ($1.count, $0.firstTime) }
        case 2: words = unsorted.sorted { ($0.commonness, $0.firstTime) < ($1.commonness, $1.firstTime) }
        case 3:
            let known = knownWords()
            words = unsorted.sorted {
                let a = known.contains($0.simplified), b = known.contains($1.simplified)
                return a != b ? b : ($0.count, $1.firstTime) > ($1.count, $0.firstTime)
            }
        default: words = unsorted
        }
        table.reloadData()
        if !words.isEmpty { table.scrollRowToVisible(0) }
    }

    func knownWordsChanged() { sortChanged() }

    @objc private func preferencesChanged() {
        if let selected = selected { select(selected) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { words.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: WordCell.identifier, owner: self) as? WordCell ?? WordCell()
        let word = words[row]
        cell.show(word, known: knownWords().contains(word.simplified))
        cell.onJump = { [weak self] in self?.onSeek?(word.firstTime) }
        return cell
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        if words.indices.contains(row) { onLookUp?(words[row].simplified) }
    }

    // MARK: - Generating subtitles

    @objc private func generatePressed() {
        guard let window = view.window else { return }
        if !Transcriber.needsDownload { return generate() }
        let alert = NSAlert()
        alert.messageText = "Download the speech model?"
        alert.informativeText = "Generating subtitles needs a one-time download of about 575 MB. "
            + "Your video and audio stay on this Mac."
        alert.addButton(withTitle: "Download and Generate")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { self.generate() }
        }
    }

    /// Menu command; asks before the first download.
    func requestGeneration() {
        if generateButton.isEnabled { generatePressed() }
    }

    func generate() {
        guard let video = videoURL else { return }
        request(SubtitleQueue.Item(video: video, method: .audio, origin: .manual, audioTrack: audioTrackIndex()))
    }

    // MARK: - Subtitles in the picture

    @objc private func extractPressed() { onSelectArea?() }

    func extract(area: CGRect) {
        guard let video = videoURL else { return }
        request(SubtitleQueue.Item(video: video, method: .picture, origin: .manual, area: area,
                                   duration: videoDuration()))
    }

    private func request(_ item: SubtitleQueue.Item) {
        let queued = queue.add(item)
        updateButtons()
        if queued !== queue.current, let other = queue.current {
            status.stringValue = "Next in line, after \(other.video.lastPathComponent)."
        }
    }

    // MARK: - In the background

    @objc private func onOpenChanged() {
        BackgroundSubtitles.onOpen = BackgroundSubtitles(rawValue: onOpenPopup.indexOfSelectedItem) ?? .off
        if BackgroundSubtitles.onOpen == .off {
            queue.active.filter { $0.origin == .onOpen && $0 !== queue.current }.forEach(queue.cancel)
        } else if let video = videoURL, sourceLines.isEmpty {
            startInBackground(video)          // the video already open counts too
        }
    }

    /// Makes subtitles the chosen way without touching playback or the visible tab.
    func startInBackground(_ video: URL) {
        let setting = BackgroundSubtitles.onOpen
        guard setting != .off, video.isFileURL else { return }
        let method: SubtitleQueue.Method = setting == .picture ? .picture : .audio
        guard SubtitleFiles.made(for: video, tag: method.tag) == nil else { return }
        if method == .picture && BackgroundSubtitles.savedArea == nil {
            status.stringValue = "Draw the box once with “Extract Burned-in Subtitles…”. "
                + "It is then reused automatically."
            return
        }
        if method == .audio && Transcriber.needsDownload {
            status.stringValue = "Use “Generate Subtitles from Audio” once to download the speech model."
            return
        }
        let isOpen = video == videoURL
        queue.add(SubtitleQueue.Item(
            video: video, method: method, origin: .onOpen,
            area: method == .picture ? BackgroundSubtitles.savedArea : nil,
            audioTrack: isOpen && method == .audio ? audioTrackIndex() : nil,
            duration: isOpen ? videoDuration() : 0))
    }

    // MARK: - Progress

    private func queueChanged(_ item: SubtitleQueue.Item, _ event: SubtitleQueue.Event) {
        let isOpen = item.video == videoURL
        let name = item.video.lastPathComponent
        switch event {
        case .added:
            break
        case .started:
            progressRow.isHidden = false
            progressLabel.stringValue = name
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            if isOpen {
                // Replaces the "No subtitles found" advice while the work is under way.
                if words.isEmpty { status.stringValue = "Words appear here when the subtitles are ready." }
                onLines?(lines)
                if item.origin == .manual { onJobStarted?() }
            }
        case .progress:
            guard case .working(let stage, let fraction) = item.state else { return }
            let percent = fraction.map { " \(Int($0 * 100))%" } ?? ""
            progressLabel.stringValue = "\(name)\(percent)\n\(stage)"
            progressBar.isIndeterminate = fraction == nil
            if let fraction = fraction { progressBar.doubleValue = fraction }
            else { progressBar.startAnimation(nil) }
            // Recognised text is left out here; the lines themselves are listed.
            let summary = stage.components(separatedBy: "…").first.map { $0 + "…" } ?? stage
            onJobStatus?(summary + percent, isOpen ? nil : name)
        case .lines:
            if isOpen { onLines?(lines) }
        case .finished:
            if queue.current == nil || queue.current === item {
                progressRow.isHidden = true
                onJobStatus?("", nil)
            }
            if isOpen { finished(item) }
        }
        updateButtons()
    }

    /// The work for the open video has ended. (The batch window reports on other videos.)
    private func finished(_ item: SubtitleQueue.Item) {
        onLines?(lines)
        switch item.state {
        case .done(let url):
            // A transcription asked for here is also shown on the video; burned-in text is
            // already in the picture.
            if item.origin == .manual && item.method == .audio { onSubtitleGenerated?(url) }
            add(url)
        case .failed(let message):
            status.stringValue = message
        case .cancelled:
            status.stringValue = item.method == .audio
                ? "Subtitle generation cancelled." : "Subtitle extraction cancelled."
        case .alreadyDone, .waiting, .working:
            break
        }
    }

    /// The Cancel button stops the work in progress; anything else queued carries on.
    @objc func cancelGeneration() {
        if let item = queue.current { queue.cancel(item) }
    }
}
