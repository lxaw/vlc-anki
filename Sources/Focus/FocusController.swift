import Cocoa

/// Focus mode: background sound, and timed watching with rests.
final class FocusController {
    let sound = BackgroundSound()
    private(set) var timebox: Timebox?
    private let player: PlayerViewController
    private let study: StudyController
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var cover: RestView?
    private var resumesAfterRest = false

    /// Called when the sound or the session changes, including each tick of the countdown.
    var onChange: (() -> Void)?
    var chime: (String) -> Void = { NSSound(named: $0)?.play() }

    init(player: PlayerViewController, study: StudyController) {
        self.player = player
        self.study = study
        sound.onChange = { [weak self] in self?.onChange?() }
        sound.onMessage = { [weak self] in self?.player.overlay.flash($0, seconds: 4) }
    }

    /// Time that stands still while the Mac sleeps, so closing the lid does not use up a round.
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var isRunning: Bool { timebox != nil }
    var isResting: Bool { timebox?.phase == .resting }
    /// Whether the video is covered, by a rest or the closing message.
    var isCovering: Bool { cover != nil }

    /// The round and the time left; nil when no session is running.
    var status: String? {
        guard let box = timebox else { return nil }
        let phase = box.phase == .resting ? "Rest after round" : "Round"
        return "\(phase) \(box.round) of \(box.plan.rounds) · \(Self.clock(box.remaining(at: now))) left"
            + (box.isPaused ? " (paused)" : "")
    }

    // MARK: - Session

    func start(_ plan: Timebox.Plan = .saved()) {
        end()
        timebox = Timebox(plan: plan, now: now)
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Keeps the countdown on time while the video is paused or the window hidden.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Timing a study session")
        let rounds = plan.rounds == 1 ? "1 round" : "\(plan.rounds) rounds"
        player.overlay.flash("Focus: \(rounds) of \(Self.length(plan.watch))", seconds: 3)
        onChange?()
    }

    /// Ends the session and uncovers the video, which stays as it is.
    func end() {
        stopTiming()
        uncover()
        onChange?()
    }

    func togglePause() {
        guard let box = timebox else { return }
        if box.isPaused { timebox?.resume(at: now) } else { timebox?.pause(at: now) }
        tick()
    }

    func skipRest() {
        if timebox?.skipRest(at: now) != nil { watchAgain() }
    }

    /// What Return does while the video is covered.
    func moveOn() {
        if isResting { skipRest() } else { uncover(); onChange?() }
    }

    private func tick() {
        guard timebox != nil else { return }
        switch timebox?.advance(to: now) {
        case .resting?: beginRest()
        case .watching?: watchAgain()
        case .finished?: finish()
        case nil: break
        }
        if isResting {
            // Nothing plays during a rest, however it was started.
            if player.player?.isPlaying == true {
                study.cancelClip()
                player.player?.pause()
            }
            describeRest()
        }
        onChange?()
    }

    private func beginRest() {
        resumesAfterRest = player.player?.isPlaying == true
        study.cancelClip()
        player.player?.pause()
        showCover()
        describeRest()
        chime("Glass")
    }

    private func describeRest() {
        guard let box = timebox else { return }
        cover?.show(title: box.isPaused ? "Rest (timer paused)" : "Rest your eyes",
                    time: Self.clock(box.remaining(at: now)),
                    detail: "Look at something far away. Round \(box.round + 1) of \(box.plan.rounds) comes next. "
                        + "Return skips the rest.",
                    button: "Skip Rest")
    }

    private func watchAgain() {
        uncover()
        if resumesAfterRest { player.player?.resume() }
        resumesAfterRest = false
        chime("Ping")
        if let box = timebox { player.overlay.flash("Round \(box.round) of \(box.plan.rounds)", seconds: 3) }
        onChange?()
    }

    private func finish() {
        guard let plan = timebox?.plan else { return }
        stopTiming()
        study.cancelClip()
        player.player?.pause()
        showCover()
        let rounds = plan.rounds == 1 ? "1 round" : "\(plan.rounds) rounds"
        cover?.show(title: "Session done", time: nil, detail: "\(rounds) of \(Self.length(plan.watch)).",
                    button: "Close")
        chime("Hero")
    }

    private func stopTiming() {
        timer?.invalidate()
        timer = nil
        timebox = nil
        resumesAfterRest = false
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    // MARK: - Cover

    private func showCover() {
        uncover()
        let view = RestView()
        view.onMain = { [weak self] in self?.moveOn() }
        view.onEnd = { [weak self] in self?.end() }
        view.translatesAutoresizingMaskIntoConstraints = false
        player.view.addSubview(view, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: player.view.topAnchor),
            view.bottomAnchor.constraint(equalTo: player.view.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: player.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: player.view.trailingAnchor),
        ])
        cover = view
    }

    private func uncover() {
        cover?.removeFromSuperview()
        cover = nil
    }

    /// A countdown reads a whole second until it is really over.
    private static func clock(_ seconds: TimeInterval) -> String {
        PlayerViewController.clock(Int64(seconds.rounded(.up)) * 1000)
    }

    private static func length(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) seconds" }
        let minutes = Int(seconds / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
