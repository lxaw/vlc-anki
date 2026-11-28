import Cocoa

/// The ways of studying a video line by line: replaying and stepping through lines, pausing after
/// each one, listening with the subtitles hidden, and picking up where the video was left.
final class StudyController {
    private let player: PlayerViewController
    private let lines: LinesViewController
    private let resume = ResumeStore()

    private var video: URL?
    private var lastTime: Int64 = 0
    private var playFrom: Int64 = 0
    private var pausedAfter: Cue?          // the line the video stopped after
    private var peeking: Int64?            // start of the line shown while listening
    private var clipStop: DispatchWorkItem?
    private var lastRecorded = Date.distantPast
    private(set) var isListening = false

    var pausesAfterLines: Bool {
        get { UserDefaults.standard.bool(forKey: "pauseAfterLines") }
        set {
            UserDefaults.standard.set(newValue, forKey: "pauseAfterLines")
            lines.showModes(pausing: newValue, listening: isListening)
            player.overlay.flash(newValue ? "Pausing after each line" : "Playing through")
        }
    }

    init(player: PlayerViewController, lines: LinesViewController) {
        self.player = player
        self.lines = lines
        lines.showModes(pausing: pausesAfterLines, listening: false)
    }

    // MARK: - Following playback

    func opened(_ url: URL) {
        record()
        video = url
        lastTime = 0
        playFrom = 0
        pausedAfter = nil
        peeking = nil
        if let position = resume.position(for: url) {
            player.player?.startAt(position)
            playFrom = position
            player.overlay.flash("Resumed at \(PlayerViewController.clock(position)) (0 starts over)", seconds: 4)
        }
        if isListening { applyListening() }
    }

    func tick(_ time: Int64) {
        guard let vlc = player.player else { return }
        if time < lastTime || time - lastTime >= 1500 { playFrom = time }     // a jump
        if pausesAfterLines && vlc.isPlaying && clipStop == nil,
           let line = LineNavigation.finished(lines.lines, from: lastTime, to: time, playFrom: playFrom) {
            vlc.pause()
            pausedAfter = line
        }
        lastTime = time
        // A peek lasts until the next line begins.
        if let shown = peeking, let i = LineNavigation.current(lines.lines, at: time - 300),
           lines.lines[i].start != shown {
            peeking = nil
            applyListening()
        }
        if Date().timeIntervalSince(lastRecorded) > 5 && vlc.isPlaying { record() }
    }

    /// Saves the position of the video now open.
    func record() {
        guard let video = video, let vlc = player.player, vlc.currentURL == video else { return }
        lastRecorded = Date()
        resume.record(video, position: vlc.state == libvlc_Ended ? vlc.duration : vlc.time, duration: vlc.duration)
    }

    func startOver() {
        guard let video = video else { return }
        resume.forget(video)
        play(from: 0)
    }

    // MARK: - Lines

    /// Plays one stretch of the video and pauses after it.
    func playClip(from: Int64, to: Int64) {
        play(from: from)
        let rate = Double(player.player?.rate ?? 1)
        let stop = DispatchWorkItem { [weak self] in
            self?.clipStop = nil
            self?.player.player?.pause()
        }
        clipStop = stop
        // A moment extra, for the jump to take effect.
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(to - from) / 1000 / rate + 0.15, execute: stop)
    }

    /// Forgets a clip being played, for when something else pauses the video.
    func cancelClip() {
        clipStop?.cancel()
        clipStop = nil
    }

    func play(from time: Int64) {
        guard let vlc = player.player, vlc.currentURL != nil else { return }
        cancelClip()
        playFrom = max(0, time)
        lastTime = playFrom
        pausedAfter = nil
        vlc.seek(to: playFrom)
        vlc.resume()
    }

    /// "This line": the one just paused after, if the video is still there.
    private var currentLine: Int? {
        guard let vlc = player.player else { return nil }
        if let line = pausedAfter, !vlc.isPlaying, abs(vlc.time - line.end) < 900 {
            return lines.lines.firstIndex(of: line)
        }
        return LineNavigation.current(lines.lines, at: vlc.time)
    }

    private func go(to index: Int?) {
        guard let i = index, lines.lines.indices.contains(i) else {
            player.overlay.flash(lines.lines.isEmpty ? "No subtitle lines yet" : "No more lines")
            return
        }
        play(from: lines.lines[i].start - LineNavigation.leadIn)
    }

    func replayLine() { go(to: currentLine) }
    func previousLine() { go(to: currentLine.flatMap { $0 > 0 ? $0 - 1 : nil }) }
    func nextLine() {
        guard let vlc = player.player else { return }
        go(to: currentLine.map { $0 + 1 } ?? LineNavigation.next(lines.lines, at: vlc.time))
    }

    // MARK: - Listening with the subtitles hidden

    func toggleListening() {
        if !isListening, let video = video, hiddenArea(video) == nil, player.player?.subtitleTrack ?? -1 < 0 {
            // Nothing to hide yet: the subtitles must be part of the picture.
            player.selectSubtitleArea(button: "Hide This Area") { [weak self] area in
                BurnedAreas.set(area, for: video)
                self?.toggleListening()
            }
            return
        }
        isListening.toggle()
        peeking = nil
        applyListening()
        lines.showModes(pausing: pausesAfterLines, listening: isListening)
        player.overlay.flash(isListening ? "Listening: subtitles hidden (V peeks, L ends)" : "Subtitles shown")
    }

    /// Shows the subtitles of the current line only.
    func peek() {
        guard isListening, let i = currentLine else { return }
        peeking = peeking == nil ? lines.lines[i].start : nil
        applyListening()
    }

    /// Where this video's burned-in subtitles are, if known.
    private func hiddenArea(_ video: URL) -> CGRect? {
        BurnedAreas.area(for: video) ?? CoverAreas.area(for: video)
            ?? (SubtitleFiles.made(for: video, tag: SubtitleFiles.pictureTag) != nil
                ? BackgroundSubtitles.savedArea : nil)
    }

    private func applyListening() {
        let hidden = isListening && peeking == nil
        player.coveredArea = hidden ? video.flatMap(hiddenArea) : nil
        player.hidesSubtitles = hidden
        lines.hideText(isListening, except: peeking)
    }
}
