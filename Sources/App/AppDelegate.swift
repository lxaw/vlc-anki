import Cocoa
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let playerController = PlayerViewController()
    let subtitleQueue = SubtitleQueue()
    private(set) lazy var playlist = Playlist(queue: subtitleQueue)
    lazy var sidebar = SidebarViewController(queue: subtitleQueue, list: playlist)
    private(set) lazy var batch = BatchWindowController(list: playlist)
    private(set) var window: NSWindow!
    private var sidebarItem: NSSplitViewItem!
    private var filesToOpen: [URL] = []
    private var isReady = false

    private(set) var study: StudyController!
    private(set) var focus: FocusController!
    private(set) var focusBar: FocusBar!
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
        study?.record()
        focus?.sound.stop()
        focus?.end()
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
        study = StudyController(player: playerController, lines: lines)
        connectFocus()
        lines.onTogglePause = { [weak self] in self?.study.pausesAfterLines.toggle() }
        let known = sidebar.known, service = sidebar.service
        words.knownWords = { known.words }
        lines.annotate = { cues, done in
            guard known.updated != nil else { return done(nil) }
            let studied = known.words
            service.perform({ dictionary in
                Dictionary(cues.map { ($0.start, dictionary.newWords(in: $0.text, known: studied)) },
                           uniquingKeysWith: { first, _ in first })
            }, completion: { done(try? $0.get()) })
        }
        lines.onKnownWords = { [weak self] in self?.chooseKnownWords() }
        NotificationCenter.default.addObserver(forName: KnownWords.changed, object: nil, queue: .main) { _ in
            lines.findNewWords()
            words.knownWordsChanged()
        }
        // Brought up to date once a day when Anki happens to be open; otherwise the saved words are used.
        if let updated = known.updated, Date().timeIntervalSince(updated) > 20 * 3600 {
            known.refresh(service: service) { _ in }
        }
        lines.onPlayClip = { [weak self] in self?.study.playClip(from: $0, to: $1) }
        lines.onCorrectLine = { words.correct($0, to: $1) }
        lines.onToggleListening = { [weak self] in self?.study.toggleListening() }
        playerController.onFileOpened = { [weak self] url in
            self?.window.title = url.lastPathComponent
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            words.videoOpened(url)
            self?.playlist.playing = url
            self?.study.opened(url)
        }
        playerController.onEnded = { [weak self] in
            guard let self = self, let video = self.playerController.player?.currentURL else { return }
            self.study.record()
            // Not at once: the player is still reporting that this one ended.
            DispatchQueue.main.async { self.finished(video) }
        }
        connectPlaylist()
        playerController.onTick = { [weak self] time in
            guard let self = self else { return }
            self.study.tick(time)
            lines.playbackMoved(to: time)
            self.playerController.caption = self.study.isListening ? nil : words.liveCaption(at: time)
        }
        words.onLines = { lines.show($0, video: words.videoURL) }
        words.onJobStatus = { lines.showJobStatus($0, otherVideo: $1) }
        playerController.view.addSubview(translator.makeView(), positioned: .below, relativeTo: nil)
        lines.store.translate = { [translator] text, completion in
            translator.translate(text, completion: completion)
        }
        words.onJobStarted = { [weak self] in self?.sidebar.showLines() }
        // Choosing a line goes back to that part of the show and plays it.
        lines.onSeek = { [weak self] in self?.study.play(from: $0) }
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

    // MARK: - Studying

    private(set) lazy var knownWindow = KnownWordsWindowController(known: sidebar.known, service: sidebar.service)

    @objc private func chooseKnownWords() {
        knownWindow.showWindow(nil)
        knownWindow.window?.makeKeyAndOrderFront(nil)
        knownWindow.reload()
    }

    @objc private func replayLine() { study.replayLine() }
    @objc private func previousLine() { study.previousLine() }
    @objc private func nextLine() { study.nextLine() }
    @objc private func togglePauseAfterLines() { study.pausesAfterLines.toggle() }
    @objc private func toggleListening() { study.toggleListening() }
    @objc private func peek() { study.peek() }
    @objc private func startOver() { study.startOver() }

    // MARK: - What plays next

    /// Plays a video from the playlist, saying where in it that is.
    private func play(_ video: URL) {
        if let i = playlist.index(of: video) {
            playerController.overlay.flash("\(i + 1) of \(playlist.entries.count): \(video.lastPathComponent)", seconds: 3)
        }
        playerController.open([video])
    }

    /// A playlist carries on by itself; elsewhere the next video in the folder is offered.
    private func finished(_ video: URL) {
        guard playerController.player?.currentURL == video else { return }      // something else was opened
        if playlist.includes(video) {
            guard let next = playlist.next(after: video) else {
                return playerController.overlay.flash("End of the playlist", seconds: 6)
            }
            // A rest, or the end of a session, is not interrupted.
            if focus.isCovering {
                playerController.overlay.flash("Next: \(next.lastPathComponent) (N)", seconds: 12)
            } else {
                play(next)
            }
        } else if let next = SubtitleFiles.next(after: video) {
            playerController.overlay.flash("Next: \(next.lastPathComponent) (N)", seconds: 12)
        }
    }

    @objc private func nextVideo() {
        guard let video = playerController.player?.currentURL else { return }
        if playlist.includes(video) {
            if let next = playlist.next(after: video) { play(next) }
            else { playerController.overlay.flash("Last video in the playlist") }
        } else if let next = SubtitleFiles.next(after: video) {
            playerController.open([next])
        } else {
            playerController.overlay.flash("No later video in this folder")
        }
    }

    // MARK: - Focus

    private func connectFocus() {
        focus = FocusController(player: playerController, study: study)
        focusBar = FocusBar(focus: focus)
        focusBar.isHidden = !FocusBar.chosen
        playerController.addStrip(focusBar)
        focus.onChange = { [weak self] in
            guard let self = self else { return }
            // A running session is always shown, so its time left can be seen.
            if self.focus.isRunning && self.focusBar.isHidden { self.focusBar.isHidden = false }
            self.focusBar.refresh()
        }
        focusBar.onChooseAudio = { [weak self] in self?.chooseBackgroundAudio() }
        focusBar.onHide = { [weak self] in self?.toggleFocusBar() }
        focusBar.onDone = { [weak self] in
            guard let self = self else { return }
            self.window.makeFirstResponder(self.playerController.overlay)
        }
    }

    @objc private func toggleFocusBar() {
        let show = focusBar.isHidden
        if !show { window.makeFirstResponder(playerController.overlay) }
        FocusBar.chosen = show
        focusBar.isHidden = !show
        if !show && focus.isRunning { playerController.overlay.flash("The session goes on (T shows it)", seconds: 4) }
    }

    @objc private func chooseBackgroundAudio() {
        let panel = NSOpenPanel()
        panel.message = "Choose audio files, or a folder of them, to play in the background"
        panel.prompt = "Play"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.audio]
        panel.beginSheetModal(for: window) { response in
            if response == .OK { self.focus.sound.use(panel.urls) }
        }
    }

    @objc private func toggleBackgroundSound() {
        focus.sound.toggle()
        if focus.sound.isOn { playerController.overlay.flash("Background sound: \(focus.sound.kind.title) (B stops)") }
        else { playerController.overlay.flash("Background sound off") }
    }

    @objc private func chooseSound(_ item: NSMenuItem) {
        let kind = BackgroundSound.Kind.allCases[item.tag]
        if kind == .ownAudio && focus.sound.files.isEmpty { chooseBackgroundAudio() }
        else { focus.sound.play(kind) }
    }

    @objc private func startOrEndSession() { focus.isRunning ? focus.end() : focus.start() }
    @objc private func pauseSession() { focus.togglePause() }
    @objc private func skipRest() { focus.skipRest() }

    // MARK: - Playlist and batch

    private func connectPlaylist() {
        // Several videos dropped on the player join the playlist beside it.
        playerController.onSeveralVideos = { [weak self] videos in
            self?.showPlaylist()
            self?.sidebar.playlist.add(videos)
        }
        // With nothing open yet, the first video added starts playing.
        sidebar.playlist.onAdded = { [weak self] videos in
            guard let self = self, self.playerController.player?.currentURL == nil,
                  let first = videos.first else { return }
            self.play(first)
        }
        let playing: () -> URL? = { [weak self] in self?.playerController.player?.currentURL }
        sidebar.playlist.onPlay = { [weak self] in self?.play($0) }
        sidebar.playlist.playingVideo = playing
        sidebar.playlist.onSetBox = { [weak self] video in
            self?.drawBatchBox(on: video) { self?.playlist.boxWasSet() }
        }
        batch.onOpenVideo = { [weak self] video in
            guard let self = self else { return }
            // Its saved subtitles load from disk, ready for cards.
            self.window.makeKeyAndOrderFront(nil)
            self.play(video)
            self.sidebarItem.isCollapsed = false
            self.sidebar.showLines()
        }
        batch.playingVideo = playing
        batch.onSetBox = { [weak self] video in
            self?.drawBatchBox(on: video) {
                self?.playlist.boxWasSet()
                self?.batch.window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    @objc private func showPlaylist() {
        sidebarItem.isCollapsed = false
        sidebar.showPlaylist()
    }

    @objc private func showBatchWindow() {
        batch.refresh()
        batch.showWindow(nil)
        batch.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a video, paused, for drawing the box that the whole batch will use.
    private func drawBatchBox(on video: URL, done: @escaping () -> Void) {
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
                self?.playerController.selectSubtitleArea(button: "Use This Box") { _ in done() }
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
        if focus.isCovering {
            // Playback keys wait until the video is uncovered. Return skips the rest.
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            let closing = !focus.isResting && event.keyCode == 49       // space, once done
            if [36, 76, 53].contains(event.keyCode) || closing { focus.moveOn(); return true }
            if ![125, 126].contains(event.keyCode) && !["f", "m", "b", "t"].contains(key) { return true }
        }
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
            case "r": study.replayLine()
            case ",": study.previousLine()
            case ".": study.nextLine()
            case "p": study.pausesAfterLines.toggle()
            case "l": study.toggleListening()
            case "v": study.peek()
            case "n": nextVideo()
            case "0": study.startOver()
            case "b": toggleBackgroundSound()
            case "t": toggleFocusBar()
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
        if item.action == #selector(togglePauseAfterLines) { item.state = study?.pausesAfterLines == true ? .on : .off }
        if item.action == #selector(toggleListening) { item.state = study?.isListening == true ? .on : .off }
        if item.action == #selector(toggleChinese) { item.state = Preferences.chineseDefinitions ? .on : .off }
        if item.action == #selector(toggleTraditional) { item.state = Preferences.traditionalCharacters ? .on : .off }
        if item.action == #selector(toggleFocusBar) { item.state = focusBar?.isHidden == false ? .on : .off }
        if item.action == #selector(toggleBackgroundSound) { item.state = focus?.sound.isOn == true ? .on : .off }
        if item.action == #selector(chooseSound) {
            let playing = focus?.sound.isOn == true && focus.sound.kind == BackgroundSound.Kind.allCases[item.tag]
            item.state = playing ? .on : .off
        }
        if item.action == #selector(startOrEndSession) {
            item.title = focus?.isRunning == true ? "End Timed Session" : "Start Timed Session"
        }
        if item.action == #selector(pauseSession) {
            item.title = focus?.timebox?.isPaused == true ? "Resume Timer" : "Pause Timer"
            return focus?.isRunning == true
        }
        if item.action == #selector(skipRest) { return focus?.isResting == true }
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
            .separator(),
            item("Replay Line  (R)", #selector(replayLine)),
            item("Previous Line  (,)", #selector(previousLine)),
            item("Next Line  (.)", #selector(nextLine)),
            item("Pause After Each Line  (P)", #selector(togglePauseAfterLines)),
            .separator(),
            item("Listening Mode  (L)", #selector(toggleListening)),
            item("Peek at This Line  (V)", #selector(peek)),
            .separator(),
            item("Next Video  (N)", #selector(nextVideo)),
            item("Start from the Beginning  (0)", #selector(startOver)),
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
            item("Known Words…", #selector(chooseKnownWords)),
        ]))
        let sounds = BackgroundSound.Kind.allCases.enumerated().map { index, kind -> NSMenuItem in
            let entry = item(kind.title, #selector(chooseSound))
            entry.tag = index
            return entry
        }
        let soundItem = NSMenuItem(title: "Sound", action: nil, keyEquivalent: "")
        soundItem.submenu = menu("Sound", sounds + [.separator(),
                                                    item("Choose Audio…", #selector(chooseBackgroundAudio))])
        add(menu("Focus", [
            item("Show Focus Strip  (T)", #selector(toggleFocusBar)),
            .separator(),
            item("Background Sound  (B)", #selector(toggleBackgroundSound)),
            soundItem,
            .separator(),
            item("Start Timed Session", #selector(startOrEndSession)),
            item("Pause Timer", #selector(pauseSession)),
            item("Skip Rest", #selector(skipRest)),
        ]))
        add(menu("View", [
            item("Show / Hide Sidebar", #selector(toggleDictionary), "d"),
            item("Subtitle Lines", #selector(showLines), "j"),
            item("Playlist", #selector(showPlaylist), "k"),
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
