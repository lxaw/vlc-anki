import Cocoa
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let playerController = PlayerViewController()
    let subtitleQueue = SubtitleQueue()
    lazy var sidebar = SidebarViewController(queue: subtitleQueue)
    private(set) lazy var batch = BatchWindowController(queue: subtitleQueue)
    private(set) var window: NSWindow!
    private var sidebarItem: NSSplitViewItem!
    private var filesToOpen: [URL] = []
    private var isReady = false

    private let translator = Translator()
    private let audioMenu = NSMenu(title: "Audio")
    private let subtitleMenu = NSMenu(title: "Subtitles")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        buildMenus()
        buildWindow()
        installKeyboardShortcuts()
        isReady = true

        let arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        filesToOpen += arguments.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if !filesToOpen.isEmpty { playerController.open(filesToOpen) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if isReady { playerController.open(urls) } else { filesToOpen += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unfinished = subtitleQueue.active.filter { $0.origin == .batch }.count
        guard unfinished > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while subtitles are being made?"
        alert.informativeText = "\(unfinished) video\(unfinished == 1 ? " is" : "s are") not finished. "
            + "Finished subtitle files are kept."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        subtitleQueue.cancelAll()
    }

    // MARK: - Window

    private func buildWindow() {
        let split = NSSplitViewController()
        let videoItem = NSSplitViewItem(viewController: playerController)
        videoItem.minimumThickness = 460
        videoItem.holdingPriority = .init(200)       // the video absorbs window resizing
        sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = 280
        sidebarItem.maximumThickness = 640
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = .init(260)
        split.addSplitViewItem(videoItem)
        split.addSplitViewItem(sidebarItem)
        split.splitView.dividerStyle = .thin

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Mandarin Player"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1200, height: 720))
        window.contentMinSize = NSSize(width: 740, height: 420)
        window.collectionBehavior = .fullScreenPrimary
        window.center()
        window.setFrameAutosaveName("PlayerWindow")
        split.splitView.layoutSubtreeIfNeeded()
        split.splitView.setPosition(split.splitView.bounds.width - 340, ofDividerAt: 0)
        split.splitView.autosaveName = "PlayerSplit"
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(playerController.overlay)

        playerController.onToggleDictionary = { [weak self] in self?.toggleDictionary() }
        connectSidebar()
    }

    private func connectSidebar() {
        let words = sidebar.subtitleWords
        _ = words.view               // load it now so it can follow the player while hidden
        let lines = sidebar.lines
        _ = lines.view
        playerController.onFileOpened = { [weak self] url in
            self?.window.title = url.lastPathComponent
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            words.videoOpened(url)
        }
        playerController.onSeveralVideos = { [weak self] in self?.showBatch(adding: $0) }
        batch.onOpenVideo = { [weak self] video in
            guard let self = self else { return }
            // Its saved subtitles load from disk, ready for cards.
            self.window.makeKeyAndOrderFront(nil)
            self.playerController.open([video])
            self.sidebarItem.isCollapsed = false
            self.sidebar.showLines()
        }
        batch.onSetBox = { [weak self] video in self?.drawBatchBox(on: video) }
        batch.playingVideo = { [weak self] in self?.playerController.player?.currentURL }
        playerController.onTick = { [weak self] time in
            lines.playbackMoved(to: time)
            self?.playerController.caption = words.liveCaption(at: time)
        }
        words.onLines = { lines.show($0, video: words.videoURL) }
        words.onJobStatus = { lines.showJobStatus($0, otherVideo: $1) }
        playerController.view.addSubview(translator.makeView(), positioned: .below, relativeTo: nil)
        lines.store.translate = { [translator] text, completion in
            translator.translate(text, completion: completion)
        }
        words.onJobStarted = { [weak self] in self?.sidebar.showLines() }
        // Choosing a line goes back to that part of the show and plays it.
        lines.onSeek = { [weak self] in
            self?.playerController.player?.seek(to: $0)
            self?.playerController.player?.resume()
        }
        lines.onLookUp = { [weak self] text in
            self?.sidebar.showDictionary()
            self?.sidebar.dictionary.search(for: text)
        }
        lines.onMessage = { [weak self] in self?.playerController.overlay.flash($0) }
        lines.audioTrackIndex = { words.audioTrackIndex() }
        lines.onMarkSubtitles = { [weak self] in
            self?.playerController.selectSubtitleArea(button: "Hide This Area on Cards") { area in
                guard let video = self?.playerController.player?.currentURL else { return }
                CoverAreas.set(area, for: video)
                lines.refreshLabels()
            }
        }
        playerController.onSubtitleAdded = { words.add($0) }
        words.onSubtitleGenerated = { [weak self] in self?.playerController.player?.addSubtitle($0) }
        words.onSeek = { [weak self] in self?.playerController.player?.seek(to: $0) }
        words.onLookUp = { [weak self] word in
            self?.sidebar.showDictionary()
            self?.sidebar.dictionary.search(for: word)
        }
        words.audioTrackIndex = { [weak self] in
            guard let player = self?.playerController.player else { return 0 }
            // VLC lists a "Disable" entry (negative id) before the real tracks.
            return player.audioTracks.filter { $0.id >= 0 }.firstIndex { $0.id == player.audioTrack } ?? 0
        }
        words.videoDuration = { [weak self] in Double(self?.playerController.player?.duration ?? 0) / 1000 }
        words.onSelectArea = { [weak self] in
            self?.playerController.selectSubtitleArea { words.extract(area: $0) }
        }
        sidebar.dictionary.onLeaveSearch = { [weak self] in
            guard let self = self else { return }
            self.window.makeFirstResponder(self.playerController.overlay)
        }
    }

    // MARK: - Batch

    private func showBatch(adding videos: [URL] = []) {
        batch.add(videos)
        batch.showWindow(nil)
        batch.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func showBatchWindow() { showBatch() }

    /// Opens a video, paused, for drawing the box that the whole batch will use.
    private func drawBatchBox(on video: URL) {
        window.makeKeyAndOrderFront(nil)
        if playerController.player?.currentURL != video { playerController.open([video]) }
        func whenPictureAppears(_ attempts: Int) {
            guard let player = playerController.player, player.currentURL == video else { return }
            guard player.videoSize != nil else {
                if attempts > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { whenPictureAppears(attempts - 1) }
                }
                return
            }
            player.pause()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.playerController.selectSubtitleArea(button: "Use This Box") { _ in
                    self?.batch.refresh()
                    self?.batch.window?.makeKeyAndOrderFront(nil)
                }
            }
        }
        whenPictureAppears(25)
    }

    // MARK: - Keyboard

    /// Single-key shortcuts like VLC's. They are ignored while the user is typing.
    private func installKeyboardShortcuts() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, event.window === self.window else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if let editor = window.firstResponder as? NSTextView, editor.isEditable { return false }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        // Up and down move through the word list when it has focus.
        if window.firstResponder is NSTableView && [125, 126].contains(event.keyCode) { return false }
        let shift = event.modifierFlags.contains(.shift)
        let player = playerController
        if let area = playerController.areaView {
            if event.keyCode == 36 { area.confirm(); return true }                      // return
            if event.keyCode == 53 { playerController.endAreaSelection(); return true }  // escape
        }
        switch event.keyCode {
        case 49: player.togglePlay()                        // space
        case 123: player.skip(shift ? -1 : -5)              // left
        case 124: player.skip(shift ? 1 : 5)                // right
        case 125: player.changeVolume(by: -5)               // down
        case 126: player.changeVolume(by: 5)                // up
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": window.toggleFullScreen(nil)
            case "m": player.toggleMute()
            case "[": player.stepSpeed(-1)
            case "]": player.stepSpeed(1)
            case "=": player.resetSpeed()
            case "g": player.shiftSubtitles(by: -100)
            case "h": player.shiftSubtitles(by: 100)
            case "/": searchDictionary()
            case "c": makeCard()
            default: return false
            }
        }
        return true
    }

    // MARK: - Actions

    @objc private func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true      // so a video and its subtitles can be picked together
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.playerController.open(panel.urls) }
        }
    }

    @objc private func addSubtitleFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "ass", "ssa", "vtt", "sub", "smi"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = playerController.player?.currentURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { self.playerController.addSubtitle(url) }
        }
    }

    @objc func searchDictionary() {
        sidebarItem.isCollapsed = false
        sidebar.showDictionary()
        sidebar.dictionary.focusSearch()
    }

    @objc func toggleDictionary() {
        let hide = !sidebarItem.isCollapsed
        if hide { window.makeFirstResponder(playerController.overlay) }
        sidebarItem.animator().isCollapsed = hide
    }

    @objc private func showSubtitleWords() {
        sidebarItem.isCollapsed = false
        sidebar.showSubtitleWords()
    }

    @objc private func generateSubtitles() {
        showSubtitleWords()
        sidebar.subtitleWords.requestGeneration()
    }

    @objc private func extractSubtitles() {
        showSubtitleWords()
        sidebar.subtitleWords.onSelectArea?()
    }

    @objc private func showLines() {
        sidebarItem.isCollapsed = false
        sidebar.showLines()
    }

    @objc private func makeCard() {
        guard let player = playerController.player, player.currentURL != nil else { return }
        sidebar.lines.addCard(at: player.time)
    }

    @objc private func sendCards() {
        showLines()
        sidebar.lines.sendPressed()
    }

    @objc private func fillTranslations() {
        showLines()
        sidebar.lines.fillTranslationsInAnki()
    }

    @objc private func exportCards() {
        showLines()
        sidebar.lines.exportPressed()
    }

    @objc private func toggleChinese() { Preferences.chineseDefinitions.toggle() }
    @objc private func toggleTraditional() { Preferences.traditionalCharacters.toggle() }

    @objc private func togglePlay() { playerController.togglePlay() }
    @objc private func skipBack() { playerController.skip(-5) }
    @objc private func skipForward() { playerController.skip(5) }
    @objc private func slower() { playerController.stepSpeed(-1) }
    @objc private func faster() { playerController.stepSpeed(1) }
    @objc private func normalSpeed() { playerController.resetSpeed() }
    @objc private func toggleMute() { playerController.toggleMute() }
    @objc private func subtitlesEarlier() { playerController.shiftSubtitles(by: -100) }
    @objc private func subtitlesLater() { playerController.shiftSubtitles(by: 100) }
    @objc private func chooseAudio(_ item: NSMenuItem) { playerController.player?.audioTrack = Int32(item.tag) }
    @objc private func chooseSubtitle(_ item: NSMenuItem) { playerController.player?.subtitleTrack = Int32(item.tag) }

    // MARK: - Menus

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleChinese) { item.state = Preferences.chineseDefinitions ? .on : .off }
        if item.action == #selector(toggleTraditional) { item.state = Preferences.traditionalCharacters ? .on : .off }
        if item.action == #selector(generateSubtitles) || item.action == #selector(extractSubtitles) {
            return playerController.player?.currentURL != nil && !sidebar.subtitleWords.isWorking
        }
        return true
    }

    /// Track lists depend on the open file, so rebuild them whenever a menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let player = playerController.player
        menu.removeAllItems()
        if menu === audioMenu {
            menu.addItem(item("Mute  (M)", #selector(toggleMute)))
            menu.addItem(.separator())
            addTracks(player?.audioTracks ?? [], selected: player?.audioTrack, to: menu, action: #selector(chooseAudio))
        } else {
            menu.addItem(item("Add Subtitle File…", #selector(addSubtitleFile), "o", [.command, .shift]))
            menu.addItem(item("Generate Subtitles from Audio…", #selector(generateSubtitles)))
            menu.addItem(item("Extract Burned-in Subtitles…", #selector(extractSubtitles)))
            menu.addItem(item("Show Words in Subtitles", #selector(showSubtitleWords), "l"))
            menu.addItem(item("Show Earlier  (G)", #selector(subtitlesEarlier)))
            menu.addItem(item("Show Later  (H)", #selector(subtitlesLater)))
            menu.addItem(.separator())
            addTracks(player?.subtitleTracks ?? [], selected: player?.subtitleTrack, to: menu,
                      action: #selector(chooseSubtitle))
        }
    }

    private func addTracks(_ tracks: [VLCPlayer.Track], selected: Int32?, to menu: NSMenu, action: Selector) {
        if tracks.isEmpty {
            menu.addItem(NSMenuItem(title: "No tracks", action: nil, keyEquivalent: ""))
        }
        for track in tracks {
            let entry = item(track.name, action)
            entry.tag = Int(track.id)
            entry.state = track.id == selected ? .on : .off
            menu.addItem(entry)
        }
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private func buildMenus() {
        let main = NSMenu()
        func add(_ menu: NSMenu) {
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            return m
        }
        // Items without a target go to whichever view has focus.
        func standard(_ title: String, _ action: Selector, _ key: String,
                      _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }

        add(menu("Mandarin Player", [
            standard("About Mandarin Player", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            standard("Hide Mandarin Player", #selector(NSApplication.hide(_:)), "h"),
            standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            standard("Quit Mandarin Player", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        add(menu("File", [
            item("Open…", #selector(openFile), "o"),
            item("Batch Subtitles…", #selector(showBatchWindow), "b"),
            standard("Close", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        add(menu("Edit", [
            standard("Undo", Selector(("undo:")), "z"),
            standard("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            standard("Cut", #selector(NSText.cut(_:)), "x"),
            standard("Copy", #selector(NSText.copy(_:)), "c"),
            standard("Paste", #selector(NSText.paste(_:)), "v"),
            standard("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Search Dictionary", #selector(searchDictionary), "f"),
        ]))
        add(menu("Playback", [
            item("Play / Pause", #selector(togglePlay), "p"),
            item("Back 5 Seconds  (←)", #selector(skipBack)),
            item("Forward 5 Seconds  (→)", #selector(skipForward)),
            .separator(),
            item("Slower  ([)", #selector(slower)),
            item("Faster  (])", #selector(faster)),
            item("Normal Speed  (=)", #selector(normalSpeed)),
        ]))
        for dynamic in [audioMenu, subtitleMenu] {
            dynamic.delegate = self
            menuNeedsUpdate(dynamic)
            add(dynamic)
        }
        add(menu("Cards", [
            item("Make Anki Card from Current Line  (C)", #selector(makeCard)),
            item("Send Cards to Anki…", #selector(sendCards), "e", [.command, .shift]),
            item("Export Cards to a File…", #selector(exportCards)),
            .separator(),
            item("Add Missing Translations in Anki", #selector(fillTranslations)),
        ]))
        add(menu("View", [
            item("Show / Hide Sidebar", #selector(toggleDictionary), "d"),
            item("Subtitle Lines", #selector(showLines), "j"),
            .separator(),
            item("Definitions in Chinese", #selector(toggleChinese), "e"),
            item("Chinese Definitions in Traditional Characters", #selector(toggleTraditional)),
            .separator(),
            standard("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))
        let windowMenu = menu("Window", [
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            standard("Zoom", #selector(NSWindow.performZoom(_:)), ""),
        ])
        add(windowMenu)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}
