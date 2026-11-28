import Cocoa
import UniformTypeIdentifiers

/// One subtitle line: its time, its text and a button for making an Anki card.
private final class LineCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("line")
    private let time = NSButton(title: "", target: nil, action: nil)
    private let line = NSTextField(wrappingLabelWithString: "")
    private let card = NSButton(title: "", target: nil, action: nil)
    private let lookUp = NSButton(title: "", target: nil, action: nil)
    var onLookUp: (() -> Void)?
    var onJump: (() -> Void)?
    var onCard: (() -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        time.bezelStyle = .inline
        time.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        time.toolTip = "Play from here"
        line.font = .systemFont(ofSize: 15)
        line.isSelectable = false
        card.isBordered = false
        lookUp.isBordered = false
        lookUp.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "Look up")
        lookUp.contentTintColor = .secondaryLabelColor
        lookUp.toolTip = "Look up the words in this line"
        for (button, action) in [(time, #selector(jump)), (card, #selector(toggleCard)),
                                 (lookUp, #selector(lookUpPressed))] {
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [time, line, lookUp, card] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            time.firstBaselineAnchor.constraint(equalTo: line.firstBaselineAnchor),
            time.widthAnchor.constraint(equalToConstant: 54),
            line.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 6),
            line.trailingAnchor.constraint(equalTo: lookUp.leadingAnchor, constant: -4),
            lookUp.trailingAnchor.constraint(equalTo: card.leadingAnchor, constant: -2),
            lookUp.centerYAnchor.constraint(equalTo: centerYAnchor),
            lookUp.widthAnchor.constraint(equalToConstant: 22),
            line.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ cue: Cue, saved: AnkiCard?, hidden: Bool, new: [String]) {
        time.title = PlayerViewController.clock(cue.start)
        let text = NSMutableAttributedString(string: hidden ? "• • •" : cue.text, attributes: [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor,
        ])
        if !hidden && !new.isEmpty {
            for word in new {
                var from = cue.text.startIndex
                while let range = cue.text.range(of: word, range: from..<cue.text.endIndex) {
                    text.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: NSRange(range, in: cue.text))
                    from = range.upperBound
                }
            }
            text.append(NSAttributedString(string: "  \(new.count) new", attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.systemOrange,
            ]))
        }
        line.attributedStringValue = text
        lookUp.isHidden = hidden
        let name: String, tip: String, colour: NSColor
        switch saved?.isInAnki {
        case true?: (name, tip, colour) = ("paperplane.circle.fill", "In Anki. Click to correct it.", .systemBlue)
        case false?: (name, tip, colour) = ("checkmark.circle.fill", "Card saved, not sent yet. Click to edit or remove.",
                                            .systemGreen)
        case nil: (name, tip, colour) = ("plus.circle", "Make an Anki card (C for the current line)",
                                         .secondaryLabelColor)
        }
        card.image = NSImage(systemSymbolName: name, accessibilityDescription: name)
        card.contentTintColor = colour
        card.toolTip = tip
    }

    @objc private func jump() { onJump?() }
    @objc private func toggleCard() { onCard?() }
    @objc private func lookUpPressed() { onLookUp?() }
}

/// The third sidebar tab: the subtitle lines in time order, following the video, and Anki cards.
final class LinesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let store: CardStore
    private let follow = NSButton(checkboxWithTitle: "Follow the video", target: nil, action: nil)
    private let cover = NSButton(checkboxWithTitle: "Hide burned-in subtitles on card pictures",
                                 target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let pauseBox = NSButton(checkboxWithTitle: "Pause after each line (P)", target: nil, action: nil)
    private let listenBox = NSButton(checkboxWithTitle: "Listening: hide subtitles (L)", target: nil, action: nil)
    private var textHidden = false
    private var shownLine: Int64?
    var onTogglePause: (() -> Void)?
    var onToggleListening: (() -> Void)?
    private let table = NSTableView()
    private let cardCount = NSTextField(labelWithString: "")
    private var sendButton: NSButton!
    private var isSending = false
    private var clearButton: NSButton!
    private var currentButton: NSButton!
    private var playbackTime: Int64 = 0

    private(set) var lines: [Cue] = []
    private(set) var currentRow: Int?           // index in `lines` of the line being spoken
    private(set) var visible: [Int] = []        // indices of the lines listed, after filtering
    private let filter = NSSegmentedControl(labels: ["All lines", "New words", "1 new word"],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private var knownButton: NSButton!
    private(set) var newWords: [Int64: [String]] = [:]      // by line start; empty until set up
    private var annotation = 0
    /// Finds the unknown words of each line; gives nothing if known words are not set up.
    var annotate: (([Cue], @escaping ([Int64: [String]]?) -> Void) -> Void)?
    var onKnownWords: (() -> Void)?
    private var hasKnownWords = false
    private var video: URL?
    private var jobStatus = ""
    private var jobName: String?           // set when the work is for another video
    private var notice = ""
    private var userScrolled = Date.distantPast

    var onLookUp: ((String) -> Void)?
    var onSeek: ((Int64) -> Void)?
    var onMessage: ((String) -> Void)?
    var audioTrackIndex: () -> Int = { 0 }
    /// Asks the user to mark the burned-in subtitles of the current video.
    var onMarkSubtitles: (() -> Void)?

    var statusText: String { status.stringValue }

    init(store: CardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        follow.state = .on
        cover.target = self
        cover.action = #selector(coverChanged)
        cover.toolTip = "For videos with subtitles in the picture, so a card does not show its answer"
        pauseBox.target = self
        pauseBox.action = #selector(pauseChanged)
        listenBox.target = self
        listenBox.action = #selector(listenChanged)
        for box in [follow, pauseBox, listenBox, cover] {
            box.controlSize = .small
            box.font = .systemFont(ofSize: 11)
            box.refusesFirstResponder = true
        }
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        filter.selectedSegment = 0
        filter.controlSize = .small
        filter.segmentDistribution = .fillEqually
        filter.target = self
        filter.action = #selector(filterChanged)
        filter.refusesFirstResponder = true
        knownButton = NSButton(title: "Known Words…", target: self, action: #selector(knownPressed))
        knownButton.bezelStyle = .rounded
        knownButton.controlSize = .small
        knownButton.refusesFirstResponder = true

        table.addTableColumn(NSTableColumn(identifier: LineCell.identifier))
        table.headerView = nil
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        NotificationCenter.default.addObserver(self, selector: #selector(scrolledByUser),
                                               name: NSScrollView.didLiveScrollNotification, object: scroll)

        sendButton = NSButton(title: "Send to Anki…", target: self, action: #selector(sendPressed))
        clearButton = NSButton(title: "Clear", target: self, action: #selector(clearPressed))
        currentButton = NSButton(title: "Current", target: self, action: #selector(showCurrentLine))
        currentButton.image = NSImage(systemSymbolName: "scope", accessibilityDescription: "Current line")
        currentButton.imagePosition = .imageLeading
        currentButton.toolTip = "Go to the line the video is at. Playback carries on."
        for button in [sendButton!, clearButton!, currentButton!] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.refusesFirstResponder = true
        }
        cardCount.font = .systemFont(ofSize: 11)
        cardCount.textColor = .secondaryLabelColor
        cardCount.lineBreakMode = .byTruncatingTail
        cardCount.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, currentButton, clearButton, sendButton])
        buttons.spacing = 6
        let bottom = NSStackView(views: [cardCount, buttons])
        bottom.orientation = .vertical
        bottom.alignment = .leading
        bottom.spacing = 4

        for v in [follow, pauseBox, listenBox, cover, filter, knownButton!, status, scroll, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        for v in [follow, pauseBox, listenBox, cover, status] as [NSView] {
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            ])
        }
        NSLayoutConstraint.activate([
            follow.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            pauseBox.topAnchor.constraint(equalTo: follow.bottomAnchor, constant: 4),
            listenBox.topAnchor.constraint(equalTo: pauseBox.bottomAnchor, constant: 4),
            cover.topAnchor.constraint(equalTo: listenBox.bottomAnchor, constant: 4),
            filter.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 8),
            filter.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            filter.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            knownButton.topAnchor.constraint(equalTo: filter.bottomAnchor, constant: 6),
            knownButton.leadingAnchor.constraint(equalTo: filter.leadingAnchor),
            status.topAnchor.constraint(equalTo: knownButton.bottomAnchor, constant: 6),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -6),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            buttons.widthAnchor.constraint(equalTo: bottom.widthAnchor),
        ])
        view = root
        refreshLabels()
    }

    // MARK: - Lines

    func show(_ new: [Cue], video: URL?) {
        if video != self.video {
            self.video = video
            currentRow = nil
        }
        if new != lines {
            lines = new
            currentRow = nil
            refilter()
            findNewWords()
        }
        refreshLabels()
    }

    // MARK: - Known words

    /// Looks again for the unknown words, after the lines or the known words changed.
    func findNewWords() {
        annotation += 1
        let current = annotation
        annotate?(lines) { [weak self] found in
            guard let self = self, current == self.annotation else { return }
            self.hasKnownWords = found != nil
            self.newWords = found ?? [:]
            self.refilter()
            self.refreshLabels()
        }
    }

    private func refilter() {
        let wanted = hasKnownWords ? filter.selectedSegment : 0
        visible = lines.indices.filter { i in
            let count = newWords[lines[i].start]?.count ?? 0
            return wanted == 0 || (wanted == 1 && count > 0) || (wanted == 2 && count == 1)
        }
        table.reloadData()
        highlight()
    }

    func select(filter index: Int) {
        filter.selectedSegment = index
        filterChanged()
    }

    @objc private func filterChanged() {
        if filter.selectedSegment > 0 && !hasKnownWords { onMessage?("Import your decks with Known Words… first") }
        refilter()
        refreshLabels()
    }

    @objc private func knownPressed() { onKnownWords?() }

    private func highlight() {
        if let current = currentRow, let row = visible.firstIndex(of: current) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    func showModes(pausing: Bool, listening: Bool) {
        _ = view
        pauseBox.state = pausing ? .on : .off
        listenBox.state = listening ? .on : .off
    }

    /// While listening, the lines are not written out, except the one being peeked at.
    func hideText(_ hidden: Bool, except start: Int64?) {
        guard hidden != textHidden || start != shownLine else { return }
        textHidden = hidden
        shownLine = start
        cardsChanged()
    }

    @objc private func pauseChanged() { onTogglePause?() }
    @objc private func listenChanged() {
        listenBox.state = listenBox.state == .on ? .off : .on        // set again once it happens
        onToggleListening?()
    }

    func showJobStatus(_ text: String, otherVideo: String? = nil) {
        jobStatus = text
        jobName = otherVideo
        refreshLabels()
    }

    /// A problem worth keeping on screen for a while.
    private func showNotice(_ text: String) {
        notice = text
        refreshLabels()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.notice = ""
            self?.refreshLabels()
        }
    }

    /// Highlights the line being spoken, scrolling to it unless the user is reading elsewhere.
    func playbackMoved(to time: Int64) {
        playbackTime = time
        let current = line(spokenBy: time)
        guard current != currentRow else { return }
        currentRow = current
        highlight()
        guard let line = current, let row = visible.firstIndex(of: line) else { return }
        if follow.state == .on && Date().timeIntervalSince(userScrolled) > 4 {
            // Keep a couple of lines visible below the current one.
            table.scrollRowToVisible(min(row + 3, visible.count - 1))
            table.scrollRowToVisible(max(row - 2, 0))
            table.scrollRowToVisible(row)
        }
    }

    private func line(spokenBy time: Int64) -> Int? {
        lines.lastIndex { $0.start <= time + 100 }
    }

    /// Brings the list to the line the video is at, leaving playback alone, and lets the list
    /// follow again straight away.
    @objc func showCurrentLine() {
        userScrolled = .distantPast
        currentRow = line(spokenBy: playbackTime)
        highlight()
        // That line if it is listed; otherwise the listed one before it, or else the first.
        guard let row = visible.lastIndex(where: { $0 <= currentRow ?? 0 }) ?? visible.indices.first else {
            onMessage?("No lines match this filter")
            return
        }
        if let current = currentRow, visible[row] != current {
            onMessage?("Filtered out: showing the nearest line")
        }
        centre(row)
        // Rows find their true heights once on screen, so settle the position again.
        DispatchQueue.main.async { [weak self] in self?.centre(row) }
    }

    private func centre(_ row: Int) {
        guard row < table.numberOfRows, let height = table.enclosingScrollView?.contentView.bounds.height
        else { return }
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        var area = table.rect(ofRow: row)
        area.origin.y = area.midY - height / 2
        area.size.height = height
        table.scrollToVisible(area)
    }

    @objc private func scrolledByUser() { userScrolled = Date() }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: LineCell.identifier, owner: self) as? LineCell ?? LineCell()
        let line = lines[visible[row]]
        let id = video.map { CardStore.id(video: $0, start: line.start) } ?? ""
        cell.show(line, saved: store.card(id), hidden: textHidden && line.start != shownLine,
                  new: newWords[line.start] ?? [])
        cell.onJump = { [weak self] in self?.onSeek?(line.start) }
        cell.onLookUp = { [weak self] in self?.onLookUp?(line.text) }
        cell.onCard = { [weak self, weak cell] in
            guard let self = self, let cell = cell else { return }
            if self.store.contains(id) {
                self.edit(line, from: cell)
            } else {
                self.addCard(line)
            }
        }
        return cell
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard visible.indices.contains(row) else { return }
        userScrolled = Date()          // keep the list where it is
        currentRow = nil
        onSeek?(lines[visible[row]].start)
    }

    // MARK: - Cards

    /// The line being spoken at `time`, or the one that has just ended.
    func line(at time: Int64) -> Cue? {
        lines.last { $0.start <= time && time < $0.end + 3000 }
    }

    func addCard(at time: Int64) {
        if let line = line(at: time) {
            addCard(line)
        } else {
            onMessage?("No subtitle line here yet")
        }
    }

    private func addCard(_ line: Cue) {
        guard let video = video, video.isFileURL else { return }
        if store.contains(CardStore.id(video: video, start: line.start)) {
            onMessage?("This line already has a card")
            return
        }
        onMessage?("Making card…")
        store.add(video: video, line: line, audioTrack: audioTrackIndex(),
                  cover: CoverAreas.area(for: video)) { [weak self] result in
            switch result {
            case .success(let card):
                self?.onMessage?("Card saved: \(card.text)")
                self?.store.translateCard(card.id) { error in
                    if let error = error { self?.showNotice(error.localizedDescription) }
                    else if let english = self?.store.card(card.id)?.english { self?.onMessage?(english) }
                }
            case .failure(let error): self?.onMessage?(error.localizedDescription)
            }
            self?.cardsChanged()
        }
    }

    // MARK: - Correcting cards

    private(set) var editor: CardEditorViewController?
    private var popover: NSPopover?
    var onPlayClip: ((Int64, Int64) -> Void)?
    var onCorrectLine: ((Cue, String) -> Void)?

    /// Opens the editor for the line's card beside `anchor`.
    func edit(_ line: Cue, from anchor: NSView) {
        guard let video = video, let card = store.card(CardStore.id(video: video, start: line.start)) else { return }
        closeEditor()
        let editor = CardEditorViewController(card: card)
        let popover = NSPopover()
        popover.contentViewController = editor
        popover.behavior = .semitransient
        editor.onPlay = { [weak self] in self?.onPlayClip?($0, $1) }
        editor.onCancel = { [weak self] in self?.closeEditor() }
        editor.onRemove = { [weak self] in
            self?.closeEditor()
            self?.store.remove(card.id)
            self?.cardsChanged()
        }
        editor.onSave = { [weak self] text, from, to in
            guard let self = self else { return }
            self.closeEditor()
            if card.isInAnki { self.confirmAnkiChange { self.save(card, line, video, text, from, to) } }
            else { self.save(card, line, video, text, from, to) }
        }
        self.editor = editor
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minX)
    }

    func closeEditor() {
        popover?.close()
        popover = nil
        editor = nil
    }

    private func confirmAnkiChange(_ change: @escaping () -> Void) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Change this card in Anki?"
        alert.informativeText = "Its audio and picture, and the text fields if you edited the sentence, are "
            + "overwritten. The review history is kept."
        alert.addButton(withTitle: "Change It")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { change() } }
    }

    private func save(_ card: AnkiCard, _ line: Cue, _ video: URL, _ text: String, _ from: Int64, _ to: Int64) {
        onMessage?("Saving the card…")
        store.update(card.id, text: text, from: from, to: to, video: video, audioTrack: audioTrackIndex(),
                     cover: CoverAreas.area(for: video)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.onMessage?(error.localizedDescription)
            case .success(let saved):
                if saved.textChanged { self.onCorrectLine?(line, text) }
                let finish = {
                    if saved.card.isInAnki { self.writeToAnki(card.id, textChanged: saved.textChanged) }
                    else { self.onMessage?("Card corrected") }
                    self.cardsChanged()
                }
                if saved.textChanged { self.store.translateCard(card.id) { _ in finish() } }
                else { finish() }
            }
        }
    }

    private func writeToAnki(_ id: String, textChanged: Bool) {
        guard let card = store.card(id) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AnkiConnect().update(card, textChanged: textChanged, mediaFolder: CardStore.folder) }
            DispatchQueue.main.async {
                switch result {
                case .success: self.onMessage?("Card changed in Anki")
                case .failure(let error): self.showNotice(error.localizedDescription)
                }
            }
        }
    }

    private func cardsChanged() {
        table.reloadData()
        highlight()
        refreshLabels()
    }

    func refreshLabels() {
        guard isViewLoaded else { return }
        let area = video.flatMap(CoverAreas.area)
        cover.state = area == nil ? .off : .on
        cover.isEnabled = video != nil
        let count = store.cards.count
        let waiting = store.unsent.count
        cardCount.stringValue = "\(count) card\(count == 1 ? "" : "s"), \(waiting) to send"
        sendButton.isEnabled = waiting > 0 && !isSending
        clearButton.isEnabled = count > 0
        currentButton.isEnabled = !lines.isEmpty
        if !notice.isEmpty {
            status.stringValue = notice
        } else if !jobStatus.isEmpty, let other = jobName {
            status.stringValue = "In the background: \(other). \(jobStatus)"
        } else if !jobStatus.isEmpty {
            status.stringValue = "\(jobStatus) New lines appear as they are found."
        } else if lines.isEmpty {
            status.stringValue = "No subtitle lines yet. Choose subtitles, or make them, in the Words tab."
        } else if filter.selectedSegment > 0 && !hasKnownWords {
            status.stringValue = "To filter by new words, import your decks with Known Words…"
        } else if filter.selectedSegment > 0 {
            status.stringValue = "\(visible.count) of \(lines.count) lines. New words are orange."
        } else {
            status.stringValue = "Click a line to play it. 📖 looks up its words. ＋ or C makes an Anki card."
        }
    }

    @objc private func coverChanged() {
        guard let video = video else { return }
        if cover.state == .on {
            cover.state = .off          // turned on once the box is chosen
            onMarkSubtitles?()
        } else {
            CoverAreas.set(nil, for: video)
        }
    }

    // MARK: - Sending to Anki

    private static let deckKey = "ankiDeck"

    @objc func sendPressed() {
        guard !isSending, let first = store.unsent.first else {
            onMessage?(store.cards.isEmpty ? "Make a card first" : "All cards are in Anki already")
            return
        }
        isSending = true
        refreshLabels()
        let anki = AnkiConnect()
        store.translateMissing(store.unsent) { _ in
            DispatchQueue.global(qos: .userInitiated).async {
            let found = Result { (decks: try anki.decks(), type: try anki.noteType()) }
            DispatchQueue.main.async {
                switch found {
                case .failure(let error): self.finishSending("Not sent", error.localizedDescription)
                case .success((let existing, let type)):
                    let name = (first.video as NSString).deletingPathExtension
                    let last = UserDefaults.standard.string(forKey: Self.deckKey)
                    let suggestion = last ?? AnkiConnect.suggestedDeck(existing: existing, name: name)
                    self.askForDeck(existing, suggestion: suggestion,
                                    noteType: type.isNew ? "\(type.name) (will be created)" : type.name)
                }
            }
            }
        }
    }

    /// Adds translations to cards sent before they had one. Only empty English fields are written.
    func fillTranslationsInAnki(done: ((String) -> Void)? = nil) {
        let sent = store.cards.filter { ($0.noteID ?? 0) > 0 }
        guard !isSending, !sent.isEmpty else {
            onMessage?("No cards sent from this list need a translation")
            return
        }
        isSending = true
        refreshLabels()
        store.translateMissing(sent) { _ in
            let ready = self.store.cards.filter { ($0.noteID ?? 0) > 0 && $0.english != nil }
            let untranslated = sent.count - ready.count
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { () -> Int in
                    try ready.filter { try AnkiConnect().fillEnglish($0.english!, note: $0.noteID!) }.count
                }
                DispatchQueue.main.async {
                    var report: String
                    switch result {
                    case .success(let n): report = "Added a translation to \(n) note\(n == 1 ? "" : "s") in Anki."
                    case .failure(let error): report = error.localizedDescription
                    }
                    if untranslated > 0 { report += " " + (Translator.Unavailable().errorDescription ?? "") }
                    self.finishSending(done == nil ? "Translations" : nil, report)
                    done?(report)
                }
            }
        }
    }

    private func askForDeck(_ existing: [String], suggestion: String, noteType: String) {
        guard let window = view.window else { return finishSending(nil, "") }
        let count = store.unsent.count
        let alert = NSAlert()
        alert.messageText = "Send \(count) card\(count == 1 ? "" : "s") to Anki"
        let untranslated = store.unsent.filter { $0.english == nil }.count
        alert.informativeText = "Note type: \(noteType). Choose a deck or type a new name."
            + (untranslated > 0 ? "\n\n\(untranslated) without a translation. "
                + (Translator.Unavailable().errorDescription ?? "") : "")
        let deck = NSComboBox(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
        deck.addItems(withObjectValues: existing)
        deck.stringValue = suggestion
        alert.accessoryView = deck
        alert.addButton(withTitle: "Send")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { choice in
            let name = deck.stringValue.trimmingCharacters(in: .whitespaces)
            guard choice == .alertFirstButtonReturn, !name.isEmpty else { return self.finishSending(nil, "") }
            self.send(to: name)
        }
    }

    /// Sends every card not yet in Anki to the named deck.
    func send(to deck: String, done: ((Result<AnkiConnect.Outcome, Error>) -> Void)? = nil) {
        isSending = true
        refreshLabels()
        let cards = store.unsent, anki = AnkiConnect()      // read after any translations arrived
        UserDefaults.standard.set(deck, forKey: Self.deckKey)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try anki.send(cards, mediaFolder: CardStore.folder, deck: deck) }
            DispatchQueue.main.async {
                switch result {
                case .success(let outcome):
                    self.store.markSent(outcome)
                    var report = "\(outcome.added.count) added to \(deck)."
                    if !outcome.duplicates.isEmpty { report += " \(outcome.duplicates.count) were already there." }
                    if !outcome.failures.isEmpty { report += "\n" + outcome.failures.joined(separator: "\n") }
                    // A caller that wants the result handles the report itself.
                    self.finishSending(done == nil ? "Sent to Anki" : nil, report)
                case .failure(let error):
                    self.finishSending(done == nil ? "Not sent" : nil, error.localizedDescription)
                }
                done?(result)
            }
        }
    }

    private func finishSending(_ title: String?, _ message: String) {
        isSending = false
        cardsChanged()
        guard let title = title, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        // Any earlier sheet must close before the next one can open.
        DispatchQueue.main.async { alert.beginSheetModal(for: window) }
    }

    /// Saves the cards as a file instead, for importing by hand.
    func exportPressed() {
        guard let window = view.window, !store.cards.isEmpty else {
            onMessage?("Make a card first")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mandarin Player cards.apkg"
        panel.allowedContentTypes = [UTType(filenameExtension: "apkg")].compactMap { $0 }
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try self.store.export(to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                self.onMessage?(error.localizedDescription)
            }
        }
    }

    @objc private func clearPressed() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove all \(store.cards.count) saved cards?"
        alert.informativeText = "Cards already imported into Anki stay there."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { choice in
            guard choice == .alertFirstButtonReturn else { return }
            self.store.removeAll()
            self.cardsChanged()
        }
    }
}
