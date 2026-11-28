import Cocoa

/// Accepts videos and folders dragged anywhere onto it.
private final class DropView: NSView {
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
    private struct Entry {
        let video: URL
        var item: SubtitleQueue.Item?
    }

    private static let methodKey = "batchMethod"

    private let queue: SubtitleQueue
    private var entries: [Entry] = []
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

    var videos: [URL] { entries.map { $0.video } }
    var statuses: [String] { entries.map(status) }
    private var method: SubtitleQueue.Method {
        SubtitleQueue.Method(rawValue: methodPopup.indexOfSelectedItem) ?? .picture
    }

    init(queue: SubtitleQueue) {
        self.queue = queue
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
        queue.observe { [weak self] item, _ in
            guard let self = self, self.entries.contains(where: { $0.item === item }) else { return }
            self.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func buildContent() {
        let root = DropView(frame: NSRect(x: 0, y: 0, width: 720, height: 440))
        root.onDrop = { [weak self] in self?.add($0) }

        methodPopup.addItems(withTitles: ["The picture (burned-in subtitles)", "The audio (speech recognition)"])
        methodPopup.selectItem(at: UserDefaults.standard.integer(forKey: Self.methodKey))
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
        let known = Set(entries.map { $0.video.standardizedFileURL.path })
        entries += SubtitleFiles.videos(in: urls)
            .filter { !known.contains($0.standardizedFileURL.path) }
            .map { Entry(video: $0, item: nil) }
        refresh()
    }

    /// The queued work for an entry, if it belongs to the way now selected.
    private func item(of entry: Entry) -> SubtitleQueue.Item? {
        entry.item.flatMap { $0.method == method || $0.isActive ? $0 : nil }
    }

    private func savedSubtitles(_ entry: Entry) -> URL? {
        SubtitleFiles.made(for: entry.video, tag: method.tag)
    }

    private func status(_ entry: Entry) -> String {
        guard let item = item(of: entry) else {
            return savedSubtitles(entry) != nil ? "Subtitles saved. Double-click to make cards." : "Ready"
        }
        switch item.state {
        case .waiting: return "Waiting"
        case .working(let stage, let fraction):
            let summary = stage.components(separatedBy: "…").first.map { $0 + "…" } ?? stage
            return summary + (fraction.map { " \(Int($0 * 100))%" } ?? "")
        case .done: return "Done: \(item.lines.count) lines. Double-click to make cards."
        case .alreadyDone: return "Subtitles saved. Double-click to make cards."
        case .failed(let message): return message.replacingOccurrences(of: "\n", with: " ")
        case .cancelled: return "Stopped"
        }
    }

    /// Whether Start would do something for this entry.
    private func canStart(_ entry: Entry) -> Bool {
        if item(of: entry)?.isActive == true { return false }
        return savedSubtitles(entry) == nil
    }

    func refresh() {
        let selection = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(selection, byExtendingSelection: false)
        placeholder.isHidden = !entries.isEmpty
        let picture = method == .picture
        boxButton.isHidden = !picture
        boxLabel.stringValue = !picture ? ""
            : BackgroundSubtitles.savedArea == nil ? "Draw the box around the subtitles before starting."
            : "Uses the box drawn last."
        let working = entries.filter { $0.item?.isActive == true }.count
        let ready = entries.filter { savedSubtitles($0) != nil }.count
        summary.stringValue = entries.isEmpty ? ""
            : "\(entries.count) video\(entries.count == 1 ? "" : "s"), \(ready) with subtitles"
                + (working > 0 ? ", \(working) to go" : "")
        startButton.isEnabled = entries.contains(where: canStart)
        stopButton.isEnabled = working > 0
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        openButton.isEnabled = table.selectedRowIndexes.count == 1
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let isName = tableColumn?.identifier.rawValue == "Video"
        let text = isName ? entries[row].video.lastPathComponent : status(entries[row])
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
        label.toolTip = isName ? entries[row].video.path : text
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty
        openButton.isEnabled = table.selectedRowIndexes.count == 1
    }

    // MARK: - Actions

    @objc private func methodChanged() {
        UserDefaults.standard.set(methodPopup.indexOfSelectedItem, forKey: Self.methodKey)
        refresh()
    }

    func select(method: SubtitleQueue.Method) {
        methodPopup.selectItem(at: method.rawValue)
        methodChanged()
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
        let row = table.selectedRow >= 0 ? table.selectedRow
            : entries.firstIndex { $0.video == playingVideo() } ?? 0
        guard entries.indices.contains(row) else { return explain("Add a video first, then set the box on it.") }
        onSetBox?(entries[row].video)
    }

    @objc func start() {
        if method == .picture && BackgroundSubtitles.savedArea == nil {
            return explain("Choose Set Box… and draw around the subtitles. The same box is used for every video.")
        }
        if method == .audio && Transcriber.needsDownload {
            guard let window = window else { return }
            let alert = NSAlert()
            alert.messageText = "Download the speech model?"
            alert.informativeText = "This needs a one-time download of about 575 MB."
            alert.addButton(withTitle: "Download and Start")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { self.enqueue() }
            }
            return
        }
        enqueue()
    }

    private func enqueue() {
        let method = self.method, area = BackgroundSubtitles.savedArea
        for i in entries.indices where canStart(entries[i]) {
            let request = SubtitleQueue.Item(video: entries[i].video, method: method, origin: .batch,
                                             area: method == .picture ? area : nil)
            entries[i].item = request
            entries[i].item = queue.add(request)
        }
        refresh()
    }

    @objc func stopAll() {
        entries.compactMap { $0.item }.filter { $0.isActive }.reversed().forEach(queue.cancel)
        refresh()
    }

    @objc private func removeSelected() {
        for row in table.selectedRowIndexes.reversed() where entries.indices.contains(row) {
            let removed = entries.remove(at: row)
            if let item = removed.item, item.isActive { queue.cancel(item) }
        }
        table.deselectAll(nil)
        refresh()
    }

    @objc private func openSelected() { open(row: table.selectedRow) }
    @objc private func openClicked() { open(row: table.clickedRow) }

    func open(row: Int) {
        if entries.indices.contains(row) { onOpenVideo?(entries[row].video) }
    }

    private func explain(_ message: String) {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }
}
