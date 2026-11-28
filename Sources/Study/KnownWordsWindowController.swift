import Cocoa

/// Imports known words from Anki deck by deck, showing how far each deck has been studied.
final class KnownWordsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let known: KnownWords
    private let service: DictionaryService
    private let summary = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let chineseOnly = NSButton(checkboxWithTitle: "Only Chinese decks", target: nil, action: nil)
    private let table = NSTableView()
    private let levelPopup = NSPopUpButton()
    private var importButton: NSButton!
    private var removeButton: NSButton!
    private var updateButton: NSButton!
    private var progress: [KnownWords.Progress] = []
    private(set) var isBusy = false

    private(set) var rows: [KnownWords.Progress] = []
    var messageText: String { message.stringValue }

    init(known: KnownWords, service: DictionaryService) {
        self.known = known
        self.service = service
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 440),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Known Words"
        window.contentMinSize = NSSize(width: 640, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent()
        window.center()
        window.setFrameAutosaveName("KnownWindow")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func buildContent() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 440))
        summary.font = .systemFont(ofSize: 15, weight: .semibold)
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        chineseOnly.state = .on
        chineseOnly.target = self
        chineseOnly.action = #selector(filterChanged)

        for (title, width) in [("Deck", 290.0), ("Studied", 150.0), ("Mature", 110.0), ("Imported", 220.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        levelPopup.addItems(withTitles: KnownWords.Level.allCases.map { $0.title })
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        importButton = button("Import Selected", #selector(importSelected))
        importButton.keyEquivalent = "\r"
        removeButton = button("Remove Import", #selector(removeSelected))
        updateButton = button("Update All", #selector(updateAll))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [NSTextField(labelWithString: "Count:"), levelPopup, importButton, spacer,
                                         removeButton, updateButton])
        for v in [summary, chineseOnly, scroll, message, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            summary.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            summary.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            chineseOnly.centerYAnchor.constraint(equalTo: summary.centerYAnchor),
            chineseOnly.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: summary.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: chineseOnly.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: message.topAnchor, constant: -8),
            message.leadingAnchor.constraint(equalTo: summary.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: chineseOnly.trailingAnchor),
            message.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: summary.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: chineseOnly.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        window?.contentView = root
        refresh()
    }

    // MARK: - Reading Anki

    /// Reads the decks and their completion. Only Chinese decks are counted unless all are asked
    /// for, since counting a large collection is slow.
    func reload() {
        guard !isBusy else { return }
        let everything = chineseOnly.state == .off
        busy(everything ? "Counting all your decks. This can take a minute…" : "Reading your decks…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> [KnownWords.Progress] in
                let anki = AnkiConnect()
                let all = try anki.decks()
                let chinese = KnownWords.suggestedDecks(all)
                let wanted = everything || chinese.isEmpty ? all : all.filter { deck in
                    chinese.contains { deck == $0 || deck.hasPrefix($0 + "::") }
                }
                return try KnownWords.progress(of: wanted, anki: anki)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let progress):
                    self.progress = progress
                    self.finish("Select decks, choose which cards count, then Import. A deck includes its subdecks.")
                case .failure(let error):
                    // Earlier imports can still be seen and removed.
                    self.progress = []
                    self.finish(error.localizedDescription + " Words imported earlier are still used.")
                }
            }
        }
    }

    @objc func importSelected() {
        let level = KnownWords.Level.allCases[levelPopup.indexOfSelectedItem]
        let decks = table.selectedRowIndexes.map { (deck: rows[$0].deck, level: level) }
        guard !decks.isEmpty, !isBusy else { return }
        busy("Importing…")
        let before = known.words.count
        known.add(decks, service: service) { [weak self] error in
            guard let self = self else { return }
            self.finish(error?.localizedDescription
                ?? "Imported \(decks.count) deck\(decks.count == 1 ? "" : "s"): "
                    + "\(self.known.words.count - before >= 0 ? "+" : "")\(self.known.words.count - before) known words.")
        }
    }

    @objc private func updateAll() {
        guard !known.imports.isEmpty, !isBusy else { return }
        busy("Updating…")
        known.refresh(service: service) { [weak self] error in
            self?.finish(error?.localizedDescription ?? "Imports are up to date.")
        }
    }

    @objc private func removeSelected() {
        known.remove(table.selectedRowIndexes.map { rows[$0].deck })
        finish("Removed.")
    }

    func select(decks: [String], level: KnownWords.Level) {
        table.selectRowIndexes(IndexSet(rows.indices.filter { decks.contains(rows[$0].deck) }),
                               byExtendingSelection: false)
        levelPopup.selectItem(at: KnownWords.Level.allCases.firstIndex(of: level)!)
        updateButtons()
    }

    // MARK: - Display

    private func busy(_ text: String) {
        isBusy = true
        message.stringValue = text
        updateButtons()
    }

    private func finish(_ text: String) {
        isBusy = false
        message.stringValue = text
        refresh()
    }

    @objc private func filterChanged() {
        refresh()
        reload()
    }

    private func refresh() {
        let chosen = Set(table.selectedRowIndexes.map { rows[$0].deck })
        // Imported decks stay listed even when Anki is closed or the filter would hide them.
        let listed = Set(progress.map { $0.deck })
        let all = progress + known.imports.filter { !listed.contains($0.deck) }
            .map { KnownWords.Progress(deck: $0.deck, total: 0, studied: 0, mature: 0) }
        let chinese = KnownWords.suggestedDecks(all.map { $0.deck })
        let imported = Set(known.imports.map { $0.deck })
        rows = all.filter { row in
            chineseOnly.state == .off || chinese.isEmpty || imported.contains(row.deck)
                || chinese.contains { row.deck == $0 || row.deck.hasPrefix($0 + "::") }
        }.sorted { $0.deck < $1.deck }
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { chosen.contains(rows[$0].deck) }),
                               byExtendingSelection: false)
        summary.stringValue = known.imports.isEmpty ? "No words imported yet"
            : "\(known.words.count) known words from \(known.imports.count) deck\(known.imports.count == 1 ? "" : "s")"
        updateButtons()
    }

    private func updateButtons() {
        let selected = table.selectedRowIndexes.map { rows[$0].deck }
        importButton.isEnabled = !isBusy && !selected.isEmpty && !progress.isEmpty
        removeButton.isEnabled = !isBusy && known.imports.contains { selected.contains($0.deck) }
        updateButton.isEnabled = !isBusy && !known.imports.isEmpty && !progress.isEmpty
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let deck = rows[row]
        func share(_ n: Int) -> String { deck.total == 0 ? "–" : "\(n) of \(deck.total) (\(n * 100 / deck.total)%)" }
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "Studied": text = share(deck.studied)
        case "Mature": text = deck.total == 0 ? "–" : "\(deck.mature * 100 / deck.total)%"
        case "Imported":
            text = known.imports.first { $0.deck == deck.deck }.map {
                let level = $0.level == .all ? "every card" : $0.level.rawValue
                return "\($0.words.count) words (\(level))"
            } ?? ""
        default: text = deck.deck
        }
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text
        return label
    }
}
