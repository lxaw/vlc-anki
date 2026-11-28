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

    func show(_ word: VocabularyWord) {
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
    private let sortControl = NSSegmentedControl(labels: ["Most used", "In order", "Rarest"],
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
    private var job: SubtitleJob?
    private var jobVideo: URL?
    private var jobIsQuiet = false             // started by itself, in the background
    private var queue: [URL] = []              // videos waiting for background subtitles
    private let onOpenPopup = NSPopUpButton()
    private var sourceLines: [Cue] = []       // lines of the selected subtitles
    private var liveLines: [Cue] = []         // lines found so far by the running job

    /// The lines to show for the current video: those being made, or the selected file's.
    var lines: [Cue] { job != nil && jobVideo == videoURL ? liveLines : sourceLines }
    var onLines: (([Cue]) -> Void)?
    var onJobStarted: (() -> Void)?
    var onJobStatus: ((_ text: String, _ otherVideo: String?) -> Void)?

    /// Speech being transcribed is not on screen anywhere yet, so the player shows it.
    func liveCaption(at time: Int64) -> String? {
        guard job is Transcriber, !jobIsQuiet, jobVideo == videoURL else { return nil }
        return liveLines.last { $0.start <= time && time < $0.end }?.text
    }

    private func setSourceLines(_ new: [Cue]) {
        sourceLines = new
        onLines?(lines)
    }

    /// Whether subtitles are being made, from audio or from the picture.
    var isWorking: Bool { job != nil }
    var statusText: String { status.stringValue }

    var onLookUp: ((String) -> Void)?
    var onSeek: ((Int64) -> Void)?
    var onSubtitleGenerated: ((URL) -> Void)?
    var onSelectArea: (() -> Void)?
    var videoDuration: () -> Double = { 0 }
    var audioTrackIndex: () -> Int = { 0 }

    init(service: DictionaryService) {
        self.service = service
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
    }

    private func updateButtons() {
        generateButton.isEnabled = videoURL != nil && job == nil
        extractButton.isEnabled = videoURL != nil && job == nil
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

        DispatchQueue.global(qos: .userInitiated).async {
            let found = MediaTools.sidecarSubtitles(for: url).map { SubtitleSource.file($0) }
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

    // MARK: - Word list

    private func showWords(_ new: [VocabularyWord]) {
        unsorted = new
        sortChanged()
    }

    @objc private func sortChanged() {
        switch sortControl.selectedSegment {
        case 0: words = unsorted.sorted { ($0.count, $1.firstTime) > ($1.count, $0.firstTime) }
        case 2: words = unsorted.sorted { ($0.commonness, $0.firstTime) < ($1.commonness, $1.firstTime) }
        default: words = unsorted
        }
        table.reloadData()
        if !words.isEmpty { table.scrollRowToVisible(0) }
    }

    @objc private func preferencesChanged() {
        if let selected = selected { select(selected) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { words.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: WordCell.identifier, owner: self) as? WordCell ?? WordCell()
        let word = words[row]
        cell.show(word)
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
        if videoURL != nil && job == nil { generatePressed() }
    }

    func generate() {
        guard let video = videoURL else { return }
        // The new subtitles are also shown on the video.
        start(Transcriber(audioTrack: audioTrackIndex()), video: video, showOnVideo: true)
    }

    // MARK: - Subtitles in the picture

    @objc private func extractPressed() { onSelectArea?() }

    func extract(area: CGRect) {
        guard let video = videoURL else { return }
        // Not shown on the video: the picture already has them.
        start(BurnedSubtitleExtractor(area: area, duration: videoDuration()), video: video, showOnVideo: false)
    }

    // MARK: - In the background

    @objc private func onOpenChanged() {
        BackgroundSubtitles.onOpen = BackgroundSubtitles(rawValue: onOpenPopup.indexOfSelectedItem) ?? .off
        if BackgroundSubtitles.onOpen == .off {
            queue = []
        } else if let video = videoURL, sourceLines.isEmpty {
            startInBackground(video)          // the video already open counts too
        }
    }

    /// Makes subtitles the chosen way without touching playback or the visible tab.
    /// One video is worked on at a time; others wait their turn.
    func startInBackground(_ video: URL) {
        let method = BackgroundSubtitles.onOpen
        guard method != .off, video.isFileURL, !hasMadeSubtitles(video, method) else { return }
        if job != nil {
            if jobVideo != video && !queue.contains(video) { queue.append(video) }
            return
        }
        switch method {
        case .picture:
            guard let area = BackgroundSubtitles.savedArea else {
                status.stringValue = "Draw the box once with “Extract Burned-in Subtitles…”. "
                    + "It is then reused automatically."
                return
            }
            let duration = video == videoURL ? videoDuration() : 0
            start(BurnedSubtitleExtractor(area: area, duration: duration), video: video,
                  showOnVideo: false, quiet: true)
        case .audio:
            guard !Transcriber.needsDownload else {
                status.stringValue = "Use “Generate Subtitles from Audio” once to download the speech model."
                return
            }
            let track = video == videoURL ? audioTrackIndex() : 0
            start(Transcriber(audioTrack: track), video: video, showOnVideo: false, quiet: true)
        case .off:
            break
        }
    }

    /// Whether subtitles made this way were saved for the video before.
    private func hasMadeSubtitles(_ video: URL, _ method: BackgroundSubtitles) -> Bool {
        let name = video.deletingPathExtension().lastPathComponent
            + (method == .picture ? ".zh.ocr" : ".zh.generated")
        let folders = [video.deletingLastPathComponent(), SubtitleJob.supportFolder.appendingPathComponent("subtitles")]
        return folders.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(name + ".srt").path)
        }
    }

    private func start(_ new: SubtitleJob, video: URL, showOnVideo: Bool, quiet: Bool = false) {
        guard job == nil else { return }
        job = new
        jobVideo = video
        jobIsQuiet = quiet
        liveLines = []
        new.onLines = { [weak self] found in
            guard let self = self, self.job === new else { return }
            self.liveLines = found
            self.onLines?(self.lines)
        }
        onLines?(lines)
        if !quiet { onJobStarted?() }
        updateButtons()
        progressRow.isHidden = false
        // Replaces the "No subtitles found" advice while the work is under way.
        if words.isEmpty && video == videoURL {
            status.stringValue = "Words appear here when the subtitles are ready."
        }
        let name = video.lastPathComponent
        new.start(video: video, progress: { [weak self] stage, fraction in
            guard let self = self, self.job === new else { return }
            let percent = fraction.map { " \(Int($0 * 100))%" } ?? ""
            self.progressLabel.stringValue = "\(name)\(percent)\n\(stage)"
            self.progressBar.isIndeterminate = fraction == nil
            if let fraction = fraction { self.progressBar.doubleValue = fraction }
            else { self.progressBar.startAnimation(nil) }
            // Recognised text is left out here; the lines themselves are listed.
            let summary = stage.components(separatedBy: "…").first.map { $0 + "…" } ?? stage
            self.onJobStatus?(summary + percent, video == self.videoURL ? nil : name)
        }, completion: { [weak self] result in
            guard let self = self else { return }
            self.job = nil
            self.jobVideo = nil
            self.progressRow.isHidden = true
            self.updateButtons()
            self.onJobStatus?("", nil)
            self.onLines?(self.lines)
            switch result {
            case .success(let url)?:
                if self.videoURL == video {
                    if showOnVideo { self.onSubtitleGenerated?(url) }
                    self.add(url)
                } else {
                    self.status.stringValue = "Saved \(url.lastPathComponent) for \(name)."
                }
            case .failure(let error)?:
                self.status.stringValue = error.localizedDescription
            case nil:
                self.status.stringValue = new is Transcriber
                    ? "Subtitle generation cancelled." : "Subtitle extraction cancelled."
            }
            if !self.queue.isEmpty { self.startInBackground(self.queue.removeFirst()) }
        })
    }

    @objc func cancelGeneration() {
        queue = []
        job?.cancel()
    }
}
