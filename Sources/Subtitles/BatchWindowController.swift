import Cocoa

/// Accepts videos and folders dragged anywhere onto it.
final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        onDrop?(urls)
        return !urls.isEmpty
    }
}

/// A list of videos to make subtitles for, one after another. Finished ones open in the player,
/// where their lines are ready for Anki cards.
final class BatchWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let list: Playlist
    private let methodPopup = NSPopUpButton()
    private let boxLabel = NSTextField(labelWithString: "")
    private var boxButton: NSButton!
    private let table = NSTableView()
    private let placeholder = NSTextField(labelWithString: "Drop videos or folders here")
    private let summary = NSTextField(labelWithString: "")
    private var openButton: NSButton!
    private var removeButton: NSButton!
    private var stopButton: NSButton!
    private var startButton: NSButton!

    /// Opens a video in the player with its subtitle lines.
    var onOpenVideo: ((URL) -> Void)?
    /// Asks the user to draw the subtitle box on a video.
    var onSetBox: ((URL) -> Void)?
    /// The video in the player, if any.
    var playingVideo: () -> URL? = { nil }

    var videos: [URL] { list.videos }
    var statuses: [String] { list.statuses }

    init(list: Playlist) {
        self.list = list
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 440),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Batch Subtitles"
        window.contentMinSize = NSSize(width: 560, height: 280)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent()
        window.center()
        window.setFrameAutosaveName("BatchWindow")
        list.observe { [weak self] in self?.show() }
        list.refresh()
        show()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func buildContent() {
        let root = DropView(frame: NSRect(x: 0, y: 0, width: 720, height: 440))
        root.onDrop = { [weak self] in self?.add($0) }

        methodPopup.addItems(withTitles: ["The picture (burned-in subtitles)", "The audio (speech recognition)"])
        methodPopup.target = self
        methodPopup.action = #selector(methodChanged)
        boxLabel.font = .systemFont(ofSize: 11)
        boxLabel.textColor = .secondaryLabelColor
        boxLabel.lineBreakMode = .byTruncatingTail
        boxLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            return b
        }
        boxButton = button("Set Box…", #selector(setBox))
        openButton = button("Open for Cards", #selector(openSelected))
        removeButton = button("Remove", #selector(removeSelected))
        stopButton = button("Stop All", #selector(stopAll))
        startButton = button("Start", #selector(start))
        startButton.keyEquivalent = "\r"
        let addButton = button("Add Videos…", #selector(chooseVideos))

        for (title, width) in [("Video", 300.0), ("Status", 360.0)] {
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
        table.target = self
        table.doubleAction = #selector(openClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        placeholder.font = .systemFont(ofSize: 16)
        placeholder.textColor = .tertiaryLabelColor
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func spacer() -> NSView {
            let v = NSView()
            v.setContentHuggingPriority(.init(1), for: .horizontal)
            return v
        }
        let top = NSStackView(views: [NSTextField(labelWithString: "Make subtitles from:"), methodPopup,
                                      boxButton, boxLabel, spacer()])
        let bottom = NSStackView(views: [addButton, removeButton, openButton, spacer(), stopButton, startButton])
        for v in [top, scroll, placeholder, summary, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: summary.topAnchor, constant: -8),
            placeholder.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            summary.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            summary.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            summary.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        window?.contentView = root
    }

    // MARK: - List

    /// Adds videos, or the videos inside folders. They wait for the Start button.
    func add(_ urls: [URL]) {
        list.add(urls)
    }

    /// Looks at the files again, as the window is brought up.
    func refresh() {
        list.refresh()
    }

    private func show() {
        let selection = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(selection, byExtendingSelection: false)
        placeholder.isHidden = !list.entries.isEmpty
        methodPopup.selectItem(at: list.method.rawValue)
        let picture = list.method == .picture
        boxButton.isHidden = !picture
        boxLabel.stringValue = !picture ? ""
            : list.needsBox ? "Draw the box around the subtitles before starting."
            : "Uses the box drawn last."
        let count = list.entries.count, working = list.activeCount
        summary.stringValue = count == 0 ? ""
            : "\(count) video\(count == 1 ? "" : "s"), \(list.doneCount) with subtitles"
                + (working > 0 ? ", \(working) to go" : "")
        startButton.isEnabled = list.entries.contains(where: list.canStart)
        stopButton.isEnabled = working > 0
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        openButton.isEnabled = table.selectedRowIndexes.count == 1
    }

    func numberOfRows(in tableView: NSTableView) -> Int { list.entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let isName = tableColumn?.identifier.rawValue == "Video"
        let entry = list.entries[row]
        let text = isName ? entry.video.lastPathComponent : list.status(entry)
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
        label.toolTip = isName ? entry.video.path : text
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        openButton.isEnabled = table.selectedRowIndexes.count == 1
    }

    // MARK: - Actions

    @objc private func methodChanged() {
        list.method = SubtitleQueue.Method(rawValue: methodPopup.indexOfSelectedItem) ?? .picture
    }

    func select(method: SubtitleQueue.Method) {
        list.method = method
    }

    @objc private func chooseVideos() {
        guard let window = window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.add(panel.urls) }
        }
    }

    @objc private func setBox() {
        // The selected video, else the one being watched if it is listed, else the first.
        let videos = list.videos
        let row = table.selectedRow >= 0 ? table.selectedRow
            : videos.firstIndex { $0 == playingVideo() } ?? 0
        guard videos.indices.contains(row) else { return explain("Add a video first, then set the box on it.") }
        onSetBox?(videos[row])
    }

    @objc func start() {
        if list.needsBox {
            return explain("Choose Set Box… and draw around the subtitles. The same box is used for every video.")
        }
        list.start(asking: window)
    }

    @objc func stopAll() { list.stopAll() }

    @objc private func removeSelected() {
        let rows = table.selectedRowIndexes
        table.deselectAll(nil)
        list.remove(rows)
    }

    @objc private func openSelected() { open(row: table.selectedRow) }
    @objc private func openClicked() { open(row: table.clickedRow) }

    func open(row: Int) {
        if list.entries.indices.contains(row) { onOpenVideo?(list.entries[row].video) }
    }

    private func explain(_ message: String) {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }
}
