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

    func show(_ cue: Cue, saved: AnkiCard?) {
        time.title = PlayerViewController.clock(cue.start)
        line.stringValue = cue.text
        let name: String, tip: String, colour: NSColor
        switch saved?.isInAnki {
        case true?: (name, tip, colour) = ("paperplane.circle.fill", "In Anki", .systemBlue)
        case false?: (name, tip, colour) = ("checkmark.circle.fill", "Card saved, not sent yet. Click to remove.",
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
    private let table = NSTableView()
    private let cardCount = NSTextField(labelWithString: "")
    private var sendButton: NSButton!
    private var isSending = false
    private var clearButton: NSButton!

    private(set) var lines: [Cue] = []
    private(set) var currentRow: Int?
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
        for box in [follow, cover] {
            box.controlSize = .small
            box.font = .systemFont(ofSize: 11)
            box.refusesFirstResponder = true
        }
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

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
        for button in [sendButton!, clearButton!] {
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
        let bottom = NSStackView(views: [cardCount, spacer, clearButton, sendButton])

        for v in [follow, cover, status, scroll, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        for v in [follow, cover, status] as [NSView] {
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            ])
        }
        NSLayoutConstraint.activate([
            follow.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            cover.topAnchor.constraint(equalTo: follow.bottomAnchor, constant: 4),
            status.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 6),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -6),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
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
            table.reloadData()
        }
        refreshLabels()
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
        let row = lines.lastIndex { $0.start <= time + 100 }
        guard row != currentRow else { return }
        currentRow = row
        guard let current = row else { return table.deselectAll(nil) }
        table.selectRowIndexes([current], byExtendingSelection: false)
        if follow.state == .on && Date().timeIntervalSince(userScrolled) > 4 {
            // Keep a couple of lines visible below the current one.
            table.scrollRowToVisible(min(current + 3, lines.count - 1))
            table.scrollRowToVisible(max(current - 2, 0))
            table.scrollRowToVisible(current)
        }
    }

    @objc private func scrolledByUser() { userScrolled = Date() }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: LineCell.identifier, owner: self) as? LineCell ?? LineCell()
        let line = lines[row]
        let id = video.map { CardStore.id(video: $0, start: line.start) } ?? ""
        cell.show(line, saved: store.card(id))
        cell.onJump = { [weak self] in self?.onSeek?(line.start) }
        cell.onLookUp = { [weak self] in self?.onLookUp?(line.text) }
        cell.onCard = { [weak self] in
            guard let self = self else { return }
            if self.store.card(id)?.isInAnki == true {
                self.onMessage?("Already in Anki. Delete it there if you no longer want it.")
            } else if self.store.contains(id) {
                self.store.remove(id)
                self.cardsChanged()
            } else {
                self.addCard(line)
            }
        }
        return cell
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard lines.indices.contains(row) else { return }
        userScrolled = Date()          // keep the list where it is
        currentRow = nil
        onSeek?(lines[row].start)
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

    private func cardsChanged() {
        table.reloadData()
        if let row = currentRow { table.selectRowIndexes([row], byExtendingSelection: false) }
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
        if !notice.isEmpty {
            status.stringValue = notice
        } else if !jobStatus.isEmpty, let other = jobName {
            status.stringValue = "In the background: \(other). \(jobStatus)"
        } else if !jobStatus.isEmpty {
            status.stringValue = "\(jobStatus) New lines appear as they are found."
        } else if lines.isEmpty {
            status.stringValue = "No subtitle lines yet. Choose subtitles, or make them, in the Words tab."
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
