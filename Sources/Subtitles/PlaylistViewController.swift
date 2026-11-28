import Cocoa

/// A table whose selected rows can be removed with the Delete key.
private final class QueueTable: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
    }
}

/// The Playlist tab: the videos in the order they play, which one is playing, and the progress of
/// their subtitles. Drag rows to reorder them.
final class PlaylistViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static let rowType = NSPasteboard.PasteboardType("local.mandarin-player.playlist-row")

    private let list: Playlist
    private let heading = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let methodPopup = NSPopUpButton()
    private let boxButton = NSButton(title: "Set Box…", target: nil, action: nil)
    private let boxLabel = NSTextField(wrappingLabelWithString: "")
    private let startsBox = NSButton(checkboxWithTitle: "Make subtitles as videos are added", target: nil, action: nil)
    private let nowLabel = NSTextField(labelWithString: "")
    private let table = QueueTable()
    private let placeholder = NSTextField(wrappingLabelWithString: "Drop videos or folders here to play them one after another")
    private let startButton = NSButton(title: "Start", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop All", target: nil, action: nil)

    /// Plays a video.
    var onPlay: ((URL) -> Void)?
    /// Told of the videos just added or dropped here.
    var onAdded: (([URL]) -> Void)?
    /// Asks the user to draw the subtitle box on a video.
    var onSetBox: ((URL) -> Void)?
    /// The video in the player, if any.
    var playingVideo: () -> URL? = { nil }

    init(list: Playlist) {
        self.list = list
        super.init(nibName: nil, bundle: nil)
        list.observe { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = DropView(frame: NSRect(x: 0, y: 0, width: 340, height: 560))
        root.onDrop = { [weak self] in self?.add($0) }

        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        for label in [summary, nowLabel, boxLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        for label in [heading, summary, nowLabel] {
            label.lineBreakMode = .byTruncatingMiddle
        }
        boxLabel.isSelectable = false

        methodPopup.addItems(withTitles: ["The picture", "The audio"])
        methodPopup.toolTip = "Read subtitles burned into the picture, or write down what is said"
        for (control, action) in [(methodPopup, #selector(methodChanged)), (boxButton, #selector(setBox)),
                                  (startsBox, #selector(startsChanged)), (startButton, #selector(startPressed)),
                                  (stopButton, #selector(stopPressed))] as [(NSButton, Selector)] {
            control.target = self
            control.action = action
            control.refusesFirstResponder = true
        }
        let addButton = NSButton(title: "Add Files…", target: self, action: #selector(chooseFiles))
        addButton.refusesFirstResponder = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("video"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 6)
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.onDelete = { [weak self] in self?.removeSelected() }
        // Rows are dragged to reorder; files dragged onto the list go in where they are dropped.
        table.registerForDraggedTypes([Self.rowType, .fileURL])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        table.backgroundColor = .clear
        placeholder.alignment = .center
        placeholder.textColor = .tertiaryLabelColor
        placeholder.isSelectable = false

        func row(_ views: [NSView]) -> NSStackView {
            let s = NSStackView(views: views)
            s.spacing = 8
            return s
        }
        let method = row([NSTextField(labelWithString: "Subtitles from"), methodPopup])
        let box = row([boxButton, boxLabel])
        let top = NSStackView(views: [heading, summary, method, box, startsBox, nowLabel])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 6
        let buttons = row([addButton, startButton, stopButton])

        for v in [top, scroll, placeholder, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        for v in [heading, summary, nowLabel, boxLabel, methodPopup, startsBox] as [NSView] {
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            heading.widthAnchor.constraint(lessThanOrEqualTo: top.widthAnchor),
            summary.widthAnchor.constraint(lessThanOrEqualTo: top.widthAnchor),
            nowLabel.widthAnchor.constraint(lessThanOrEqualTo: top.widthAnchor),
            box.widthAnchor.constraint(lessThanOrEqualTo: top.widthAnchor),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -8),
            placeholder.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -30),
            buttons.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
        refresh()
    }

    // MARK: - List

    /// Adds videos, or the videos inside folders, and starts on their subtitles if so chosen.
    func add(_ urls: [URL], at position: Int? = nil) {
        let found = list.add(urls, at: position)
        guard !found.isEmpty else { return }
        if list.startsWhenAdded { list.start(found, asking: view.window) }
        onAdded?(found)
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let count = list.entries.count, playing = list.playingIndex
        heading.stringValue = count == 0 ? "The playlist is empty"
            : playing.map { "Playing \($0 + 1) of \(count)" } ?? "\(count) video\(count == 1 ? "" : "s")"
        let states = [(list.remaining, "to make"), (list.doneCount, "ready"), (list.stoppedCount, "stopped"),
                      (list.failedCount, "failed")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        summary.stringValue = states.isEmpty ? "Add videos to play them in turn."
            : "Subtitles: " + states.joined(separator: " · ")
        methodPopup.selectItem(at: list.method.rawValue)
        boxButton.superview?.isHidden = list.method != .picture
        boxLabel.stringValue = list.needsBox ? "Draw the box around the subtitles to start." : "Uses the box drawn last."
        boxLabel.textColor = list.needsBox && !list.entries.isEmpty ? .systemOrange : .secondaryLabelColor
        startsBox.state = list.startsWhenAdded ? .on : .off
        let other = list.otherWork
        nowLabel.isHidden = other == nil
        nowLabel.stringValue = other.map { "Now, asked for in the player: \($0.video.lastPathComponent)" } ?? ""
        nowLabel.toolTip = other?.video.path
        placeholder.isHidden = !list.entries.isEmpty
        startButton.isEnabled = list.entries.contains(where: list.canStart)
        stopButton.isEnabled = list.activeCount > 0

        let selected = Set(table.selectedRowIndexes.compactMap { rowVideos.indices.contains($0) ? rowVideos[$0] : nil })
        rowVideos = list.videos
        table.reloadData()
        table.selectRowIndexes(IndexSet(rowVideos.indices.filter { selected.contains(rowVideos[$0]) }),
                               byExtendingSelection: false)
        // Brings a newly playing video into sight, without pulling the list about otherwise.
        if playing != shownPlaying, let row = playing { table.scrollRowToVisible(row) }
        shownPlaying = playing
    }

    private var shownPlaying: Int?

    /// The videos of the rows now shown, so a selection stays on its files when the list changes.
    private var rowVideos: [URL] = []

    func numberOfRows(in tableView: NSTableView) -> Int { list.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = list.entries[row], status = list.status(entry)
        let isPlaying = row == list.playingIndex
        let name = NSTextField(labelWithString: (isPlaying ? "▶ " : "") + entry.video.lastPathComponent)
        name.lineBreakMode = .byTruncatingMiddle
        if isPlaying {
            name.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            name.textColor = .controlAccentColor
        }
        let detail = NSTextField(labelWithString: status)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let cell = NSStackView(views: [name, detail])
        cell.orientation = .vertical
        cell.alignment = .leading
        cell.spacing = 1
        cell.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        for label in [name, detail] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        cell.toolTip = "\(entry.video.path)\n\(status)"
        return cell
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // A right click acts on the row under it, or on the selection if it is part of it.
        let row = table.clickedRow
        if row >= 0 && !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if row >= 0 {
            add("Play", #selector(openClicked))
            add("Remove from Playlist", #selector(removeSelected))
            menu.addItem(.separator())
        }
        add("Clear Playlist", #selector(clearList))
    }

    // MARK: - Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowType)
        return item
    }

    private func droppedFiles(_ pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(row, dropOperation: .above)
        if info.draggingSource as? NSTableView === tableView { return .move }
        return droppedFiles(info.draggingPasteboard).isEmpty ? [] : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        drop(info.draggingPasteboard, own: info.draggingSource as? NSTableView === tableView, at: row)
    }

    /// Reorders the rows dragged from this list, or inserts the files dragged from elsewhere.
    @discardableResult
    func drop(_ pasteboard: NSPasteboard, own: Bool, at row: Int) -> Bool {
        if own {
            let rows = pasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.rowType).flatMap { Int($0) } }
            guard let moved = rows, !moved.isEmpty else { return false }
            list.move(IndexSet(moved), to: row)
        } else {
            let files = droppedFiles(pasteboard)
            guard !files.isEmpty else { return false }
            add(files, at: row)
        }
        return true
    }

    // MARK: - Actions

    @objc private func methodChanged() {
        list.method = SubtitleQueue.Method(rawValue: methodPopup.indexOfSelectedItem) ?? .picture
    }

    @objc private func startsChanged() { list.startsWhenAdded = startsBox.state == .on }
    @objc private func startPressed() {
        list.start(asking: view.window)
        if list.needsBox { setBox() }
    }
    @objc private func stopPressed() { list.stopAll() }
    @objc private func clearList() { list.clear() }
    @objc private func removeSelected() { list.remove(table.selectedRowIndexes) }
    @objc private func openClicked() { open(row: table.clickedRow) }

    func open(row: Int) {
        if list.entries.indices.contains(row) { onPlay?(list.entries[row].video) }
    }

    @objc private func chooseFiles() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose videos, or folders of them, to add to the playlist"
        panel.prompt = "Add"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.add(panel.urls) }
        }
    }

    @objc private func setBox() {
        // The selected video, else the one being watched if it is listed, else the first.
        let videos = list.videos
        let video = videos.indices.contains(table.selectedRow) ? videos[table.selectedRow]
            : videos.first { $0 == playingVideo() } ?? videos.first ?? playingVideo()
        guard let chosen = video else {
            boxLabel.stringValue = "Add a video first, then draw the box on it."
            return
        }
        onSetBox?(chosen)
    }
}
