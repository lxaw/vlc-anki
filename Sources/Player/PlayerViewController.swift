import Cocoa

/// Sits on top of the video: receives clicks and dropped files, and shows short messages.
final class VideoOverlayView: NSView {
    var onDoubleClick: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    let placeholder = NSTextField(labelWithString: "Drop a video here, or press ⌘O")
    private let message = NSTextField(labelWithString: "")
    private var hideMessage: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])

        placeholder.font = .systemFont(ofSize: 17)
        placeholder.textColor = NSColor(white: 1, alpha: 0.55)
        message.font = .systemFont(ofSize: 18, weight: .semibold)
        message.textColor = .white
        message.wantsLayer = true
        message.shadow = {
            let s = NSShadow()
            s.shadowColor = .black
            s.shadowBlurRadius = 4
            return s
        }()
        message.isHidden = true
        message.lineBreakMode = .byTruncatingTail

        for v in [placeholder, message] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 14),
            message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            message.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Clicking the video takes keyboard focus away from the search field.
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { onDoubleClick?() }
    }

    func flash(_ text: String, seconds: Double = 1.5) {
        hideMessage?.cancel()
        message.stringValue = text
        message.isHidden = false
        let work = DispatchWorkItem { [weak self] in self?.message.isHidden = true }
        hideMessage = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFiles(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        if urls.isEmpty { return false }
        onDrop?(urls)
        return true
    }
}

/// An opaque bar over burned-in subtitles. Clicks pass through to the video.
final class CoverBar: NSView {
    private let hint = NSTextField(labelWithString: "Hidden: V peeks, L shows")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        layer?.cornerRadius = 6
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = NSColor(white: 1, alpha: 0.45)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The left-hand side: video with a control bar underneath.
final class PlayerViewController: NSViewController {
    static let speeds: [Float] = [0.5, 0.6, 0.75, 0.9, 1, 1.25, 1.5, 2]
    private static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "smi"]

    private let videoView = NSView()
    let overlay = VideoOverlayView()
    private(set) var player: VLCPlayer!

    private var playButton: NSButton!
    private var muteButton: NSButton!
    private let seekSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let volumeSlider = NSSlider(value: 100, minValue: 0, maxValue: 125, target: nil, action: nil)
    private let speedPopup = NSPopUpButton()
    private let strip = NSStackView()       // above the video; empty takes no room
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let durationLabel = NSTextField(labelWithString: "0:00")
    private var timer: Timer?
    private var isScrubbing = false
    private var activity: NSObjectProtocol?

    var onToggleDictionary: (() -> Void)?
    var onFileOpened: ((URL) -> Void)?
    var onSeveralVideos: (([URL]) -> Void)?
    var onTick: ((Int64) -> Void)?
    var onEnded: (() -> Void)?
    private var hasEnded = false
    private var hiddenTrack: Int32?
    private let cover = CoverBar()
    /// Part of the picture to hide, as fractions from its top left.
    var coveredArea: CGRect? { didSet { placeCover() } }
    /// Keeps VLC from drawing subtitle tracks; the chosen one returns afterwards.
    var hidesSubtitles = false { didSet { applySubtitleHiding() } }
    var onSubtitleAdded: ((URL) -> Void)?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 860, height: 600))

        videoView.wantsLayer = true
        videoView.layer?.backgroundColor = NSColor.black.cgColor
        overlay.onDoubleClick = { [weak self] in self?.view.window?.toggleFullScreen(nil) }
        overlay.onDrop = { [weak self] in self?.open($0) }

        playButton = button("play.fill", "Play or pause (Space)", #selector(togglePlay))
        let back = button("gobackward.5", "Back 5 seconds (←)", #selector(skipBack))
        let forward = button("goforward.5", "Forward 5 seconds (→)", #selector(skipForward))
        muteButton = button("speaker.wave.2.fill", "Mute (M)", #selector(toggleMute))
        let fullScreen = button("arrow.up.left.and.arrow.down.right", "Full screen (F)", #selector(toggleFullScreen))
        let dictionary = button("character.book.closed", "Show or hide the sidebar (⌘D)", #selector(toggleDictionary))

        seekSlider.target = self
        seekSlider.action = #selector(scrub)
        seekSlider.isContinuous = true
        seekSlider.refusesFirstResponder = true
        seekSlider.setContentHuggingPriority(.init(1), for: .horizontal)

        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.refusesFirstResponder = true
        volumeSlider.controlSize = .small
        volumeSlider.widthAnchor.constraint(equalToConstant: 80).isActive = true

        speedPopup.addItems(withTitles: Self.speeds.map(Self.speedTitle))
        speedPopup.selectItem(at: Self.speeds.firstIndex(of: 1)!)
        speedPopup.toolTip = "Playback speed ([ and ])"
        speedPopup.target = self
        speedPopup.action = #selector(speedChanged)
        speedPopup.controlSize = .small
        speedPopup.refusesFirstResponder = true

        for label in [timeLabel, durationLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
        }

        let seekRow = NSStackView(views: [timeLabel, seekSlider, durationLabel])
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttonRow = NSStackView(views: [playButton, back, forward, spacer, speedPopup,
                                            muteButton, volumeSlider, fullScreen, dictionary])
        buttonRow.spacing = 12

        strip.orientation = .vertical
        strip.spacing = 0
        let emptyStrip = strip.heightAnchor.constraint(equalToConstant: 0)
        emptyStrip.priority = .init(1)
        emptyStrip.isActive = true

        for v in [strip, videoView, overlay, seekRow, buttonRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: strip.bottomAnchor),
            videoView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            videoView.bottomAnchor.constraint(equalTo: seekRow.topAnchor, constant: -8),
            overlay.topAnchor.constraint(equalTo: videoView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: videoView.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: videoView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: videoView.trailingAnchor),
            seekRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            seekRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            seekRow.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -6),
            buttonRow.leadingAnchor.constraint(equalTo: seekRow.leadingAnchor),
            buttonRow.trailingAnchor.constraint(equalTo: seekRow.trailingAnchor),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        player = VLCPlayer(drawable: videoView)
        guard player != nil else {
            overlay.placeholder.stringValue = "VLC could not start. Rebuild the app with ./build.sh"
            return
        }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "volume") != nil {
            volumeSlider.integerValue = defaults.integer(forKey: "volume")
        }
        player.volume = Int32(volumeSlider.integerValue)

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Puts a view across the top, above the video. Hiding it gives the room back.
    func addStrip(_ view: NSView) {
        _ = self.view
        strip.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: strip.widthAnchor).isActive = true
    }

    // MARK: - Opening files

    /// Opens a video; subtitle files in the same drop are attached to it. Several videos, or a
    /// folder, go to the batch window instead and leave playback alone.
    func open(_ urls: [URL]) {
        guard player != nil else { return }
        let videos = SubtitleFiles.videos(in: urls)
        if videos.count > 1 || urls.contains(where: \.hasDirectoryPath) {
            onSeveralVideos?(videos)
            return
        }
        let isSubtitle = { (url: URL) in Self.subtitleExtensions.contains(url.pathExtension.lowercased()) }
        let subtitles = urls.filter(isSubtitle)
        if let video = urls.first(where: { !isSubtitle($0) }) {
            // Subtitles read from the picture must not be drawn over it again. If there are any,
            // load the other subtitle files by hand instead of letting VLC find them.
            // VLC would also load files of other videos whose names merely begin the same way.
            let beside = video.isFileURL ? SubtitleFiles.find(for: video) : []
            let isCopy = { (url: URL) in url.lastPathComponent.contains("." + SubtitleFiles.pictureTag) }
            let stem = video.deletingPathExtension().lastPathComponent
            let strangers = (try? FileManager.default.contentsOfDirectory(
                atPath: video.deletingLastPathComponent().path))?.contains { file in
                    let base = (file as NSString).deletingPathExtension
                    return Self.subtitleExtensions.contains((file as NSString).pathExtension.lowercased())
                        && base.lowercased().hasPrefix(stem.lowercased())
                        && !SubtitleFiles.name(base, belongsTo: stem)
                } ?? false
            let byHand = strangers || beside.contains(where: isCopy)
            endAreaSelection()
            guard player.open(video, autodetectSubtitles: !byHand) else {
                overlay.flash("Could not open \(video.lastPathComponent)")
                return
            }
            overlay.placeholder.isHidden = true
            hiddenTrack = nil
            onFileOpened?(video)
            // The last one added is shown, so the best goes last.
            if byHand { beside.reversed().filter { !isCopy($0) }.forEach { player.addSubtitle($0) } }
            view.window?.makeFirstResponder(overlay)
            subtitles.forEach(addSubtitle)
        } else {
            subtitles.forEach(addSubtitle)
        }
    }

    func addSubtitle(_ url: URL) {
        if player?.addSubtitle(url) == true {
            overlay.flash("Subtitles: \(url.lastPathComponent)")
        } else {
            overlay.flash("Open a video first")
        }
        // The words can be listed even without a video.
        onSubtitleAdded?(url)
    }

    // MARK: - Hiding subtitles

    private func applySubtitleHiding() {
        guard let player = player, player.currentURL != nil else { return }
        if hidesSubtitles, player.subtitleTrack >= 0 {
            hiddenTrack = player.subtitleTrack
            player.subtitleTrack = -1
        } else if !hidesSubtitles, let track = hiddenTrack {
            player.subtitleTrack = track
            hiddenTrack = nil
        }
    }

    private func placeCover() {
        guard let area = coveredArea, let size = player?.videoSize else {
            cover.isHidden = true
            return
        }
        if cover.superview == nil { overlay.addSubview(cover) }
        let picture = SubtitleAreaView.pictureRect(video: size, in: overlay.bounds)
        // The overlay measures from the bottom.
        cover.frame = CGRect(x: picture.minX + area.minX * picture.width, y: picture.maxY - area.maxY * picture.height,
                             width: area.width * picture.width, height: area.height * picture.height)
        cover.isHidden = false
    }

    // MARK: - Caption

    private lazy var captionLabel: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 24, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.isSelectable = false
        label.drawsBackground = true
        label.backgroundColor = NSColor(white: 0, alpha: 0.55)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        overlay.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -24),
            label.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, constant: -40),
        ])
        return label
    }()

    /// A line of text over the bottom of the video; nil hides it.
    var caption: String? {
        didSet {
            if caption == oldValue { return }
            captionLabel.stringValue = caption ?? ""
            captionLabel.isHidden = caption == nil
        }
    }

    // MARK: - Area of burned-in subtitles

    private(set) var areaView: SubtitleAreaView?
    private var previewTimer: Timer?
    private var previewed: (area: CGRect, time: Int64)?
    private var isPreviewing = false
    private static let defaultArea = CGRect(x: 0.15, y: 0.83, width: 0.68, height: 0.11)

    /// Lets the user mark where the subtitles are, then calls `completion` with that area.
    func selectSubtitleArea(button: String = "Extract Subtitles", completion: @escaping (CGRect) -> Void) {
        guard let player = player, let video = player.currentURL, video.isFileURL,
              let size = player.videoSize else {
            overlay.flash("Play a video first")
            return
        }
        endAreaSelection()
        let wasPlaying = player.isPlaying
        player.pause()
        // The last box is offered again; episodes of a show keep subtitles in one place.
        let selector = SubtitleAreaView(videoSize: size, area: BackgroundSubtitles.savedArea ?? Self.defaultArea,
                                        button: button)
        selector.onCancel = { [weak self] in
            self?.endAreaSelection()
            if wasPlaying { self?.player.resume() }
        }
        selector.onConfirm = { [weak self, weak selector] in
            guard let area = selector?.area else { return }
            UserDefaults.standard.set([area.minX, area.minY, area.width, area.height].map(Double.init),
                                      forKey: "subtitleArea")
            self?.endAreaSelection()
            completion(area)
            if wasPlaying { self?.player.resume() }     // keep watching while the work goes on
        }
        selector.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(selector, positioned: .above, relativeTo: overlay)
        NSLayoutConstraint.activate([
            selector.topAnchor.constraint(equalTo: overlay.topAnchor),
            selector.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            selector.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            selector.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
        ])
        areaView = selector
        previewed = nil
        updatePreview()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.updatePreview() }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
        view.window?.makeFirstResponder(overlay)
    }

    func endAreaSelection() {
        previewTimer?.invalidate()
        previewTimer = nil
        areaView?.removeFromSuperview()
        areaView = nil
    }

    /// Shows what would be read from the box right now, whenever the box or the picture changes.
    private func updatePreview() {
        guard let selector = areaView, let video = player.currentURL, !isPreviewing else { return }
        let area = selector.area, time = player.time
        if let last = previewed, last.area == area, abs(last.time - time) < 200 { return }
        previewed = (area, time)
        isPreviewing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let text = BurnedSubtitleExtractor.preview(video: video, seconds: Double(time) / 1000, area: area)
            DispatchQueue.main.async {
                self.isPreviewing = false
                if let text = text {
                    selector.preview.stringValue = text.isEmpty ? "No text in the box at this moment" : "Reads: \(text)"
                } else {
                    selector.preview.stringValue = MediaTools.find("ffmpeg") == nil ? MediaTools.installHint : ""
                }
            }
        }
    }

    // MARK: - Controls

    @objc func togglePlay() { player?.togglePlay(); refresh() }
    @objc func skipBack() { skip(-5) }
    @objc func skipForward() { skip(5) }

    func skip(_ seconds: Double) {
        guard player?.currentURL != nil else { return }
        player.skip(by: seconds)
        overlay.flash(String(format: "%+.0f s", seconds))
    }

    @objc func toggleMute() {
        guard let player = player else { return }
        player.isMuted.toggle()
        muteButton.image = symbol(player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        overlay.flash(player.isMuted ? "Muted" : "Sound on")
    }

    func changeVolume(by delta: Int) {
        volumeSlider.integerValue += delta
        volumeChanged()
        overlay.flash("Volume \(volumeSlider.integerValue)%")
    }

    @objc private func volumeChanged() {
        player?.volume = Int32(volumeSlider.integerValue)
        UserDefaults.standard.set(volumeSlider.integerValue, forKey: "volume")
    }

    @objc private func speedChanged() { setSpeed(index: speedPopup.indexOfSelectedItem) }

    func setSpeed(index: Int) {
        guard let player = player else { return }
        let i = min(max(index, 0), Self.speeds.count - 1)
        speedPopup.selectItem(at: i)
        player.rate = Self.speeds[i]
        overlay.flash("Speed \(Self.speedTitle(Self.speeds[i]))")
    }

    func stepSpeed(_ step: Int) { setSpeed(index: speedPopup.indexOfSelectedItem + step) }
    func resetSpeed() { setSpeed(index: Self.speeds.firstIndex(of: 1)!) }

    func shiftSubtitles(by milliseconds: Int64) {
        guard let player = player, player.currentURL != nil else { return }
        player.subtitleDelay += milliseconds * 1000
        overlay.flash("Subtitle delay \(player.subtitleDelay / 1000) ms")
    }

    static func speedTitle(_ speed: Float) -> String { String(format: "%g×", speed) }

    @objc private func scrub() {
        guard let player = player, player.duration > 0 else { return }
        isScrubbing = NSApp.currentEvent?.type != .leftMouseUp
        let target = Int64(seekSlider.doubleValue * Double(player.duration))
        player.seek(to: target)
        timeLabel.stringValue = Self.clock(target)
    }

    @objc private func toggleFullScreen() { view.window?.toggleFullScreen(nil) }
    @objc private func toggleDictionary() { onToggleDictionary?() }

    // MARK: - State

    private func refresh() {
        guard let player = player else { return }
        player.update()
        if isScrubbing && NSEvent.pressedMouseButtons & 1 == 0 { isScrubbing = false }
        let duration = player.duration
        if !isScrubbing {
            let ended = player.state == libvlc_Ended
            let time = ended ? duration : player.time
            seekSlider.doubleValue = duration > 0 ? Double(time) / Double(duration) : 0
            timeLabel.stringValue = Self.clock(time)
        }
        durationLabel.stringValue = Self.clock(duration)
        playButton.image = symbol(player.isPlaying ? "pause.fill" : "play.fill")
        if player.state == libvlc_Error {
            overlay.placeholder.stringValue = "This file could not be played"
            overlay.placeholder.isHidden = false
        }
        keepDisplayAwake(player.isPlaying)
        if player.currentURL != nil { onTick?(player.time) }
        let ended = player.state == libvlc_Ended
        if ended && !hasEnded { onEnded?() }
        hasEnded = ended
        applySubtitleHiding()       // tracks can appear after playback starts
        placeCover()                // follows window and picture size
    }

    private func keepDisplayAwake(_ awake: Bool) {
        if awake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing video")
        } else if !awake, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    static func clock(_ milliseconds: Int64) -> String {
        let s = Int(milliseconds / 1000)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: name) ?? NSImage()
    }

    private func button(_ icon: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: symbol(icon), target: self, action: action)
        b.isBordered = false
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        b.refusesFirstResponder = true
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        b.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return b
    }
}
