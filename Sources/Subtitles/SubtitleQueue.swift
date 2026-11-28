import Foundation

/// Makes subtitles for videos one at a time, whoever asked: the buttons beside the video, the
/// "when a video opens" setting, or the batch window. Use on the main thread.
final class SubtitleQueue {
    enum Method: Int {
        case picture, audio
        var tag: String { self == .picture ? SubtitleFiles.pictureTag : SubtitleFiles.audioTag }
    }

    /// Why a video is being worked on. Requests made by hand go ahead of the others.
    enum Origin { case manual, onOpen, batch }

    enum State {
        case waiting
        case working(stage: String, fraction: Double?)
        case done(URL)
        case alreadyDone(URL)
        case failed(String)
        case cancelled
    }

    final class Item {
        let video: URL
        let method: Method
        fileprivate(set) var origin: Origin
        let area: CGRect?             // the box around burned-in subtitles
        let audioTrack: Int?          // nil: pick the Mandarin track
        let duration: Double          // seconds, 0 if unknown
        fileprivate(set) var state = State.waiting
        fileprivate(set) var lines: [Cue] = []      // found so far

        init(video: URL, method: Method, origin: Origin, area: CGRect? = nil, audioTrack: Int? = nil,
             duration: Double = 0) {
            self.video = video
            self.method = method
            self.origin = origin
            self.area = area
            self.audioTrack = audioTrack
            self.duration = duration
        }

        var isActive: Bool {
            switch state {
            case .waiting, .working: return true
            default: return false
            }
        }
    }

    enum Event { case added, started, progress, lines, finished }

    private(set) var current: Item?
    private var waiting: [Item] = []
    private var job: SubtitleJob?
    private var activity: NSObjectProtocol?
    private var observers: [(Item, Event) -> Void] = []

    func observe(_ observer: @escaping (Item, Event) -> Void) {
        observers.append(observer)
    }

    private func notify(_ item: Item, _ event: Event) {
        observers.forEach { $0(item, event) }
    }

    /// Everything waiting or being worked on.
    var active: [Item] { (current.map { [$0] } ?? []) + waiting }

    func activeItem(for video: URL, method: Method? = nil) -> Item? {
        active.first { $0.video == video && (method == nil || $0.method == method) }
    }

    /// Queues a request and returns the item that stands for it. Asking again for something
    /// already queued returns the same item. Except by hand, a video whose subtitles were made
    /// before is not done again.
    @discardableResult
    func add(_ request: Item) -> Item {
        if let existing = activeItem(for: request.video, method: request.method) {
            if request.origin == .manual, existing !== current {
                waiting.removeAll { $0 === existing }
                existing.origin = .manual
                insert(existing)
            }
            return existing
        }
        if request.origin != .manual, let url = SubtitleFiles.made(for: request.video, tag: request.method.tag) {
            request.state = .alreadyDone(url)
            notify(request, .finished)
            return request
        }
        insert(request)
        notify(request, .added)
        startNext()
        return request
    }

    private func insert(_ item: Item) {
        let index = item.origin == .manual
            ? waiting.firstIndex { $0.origin != .manual } ?? waiting.endIndex
            : waiting.endIndex
        waiting.insert(item, at: index)
    }

    func cancel(_ item: Item) {
        if item === current {
            job?.cancel()              // finishes through the job's completion
        } else if waiting.contains(where: { $0 === item }) {
            waiting.removeAll { $0 === item }
            item.state = .cancelled
            notify(item, .finished)
        }
    }

    /// Cancels everything, or everything of one origin.
    func cancelAll(_ origin: Origin? = nil) {
        // Waiting items first, so cancelling the current one does not start another of them.
        for item in waiting.reversed() where origin == nil || item.origin == origin { cancel(item) }
        if let item = current, origin == nil || item.origin == origin { cancel(item) }
    }

    private func startNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let item = waiting.removeFirst()
        let job: SubtitleJob
        switch item.method {
        case .picture:
            guard let area = item.area else { return fail(item, "Draw the box around the subtitles first.") }
            BurnedAreas.set(area, for: item.video)
            job = BurnedSubtitleExtractor(area: area, duration: item.duration)
        case .audio:
            job = Transcriber(audioTrack: item.audioTrack)
        }
        guard FileManager.default.fileExists(atPath: item.video.path) else {
            return fail(item, "The video can no longer be found.")
        }
        current = item
        self.job = job
        item.state = .working(stage: "Starting…", fraction: nil)
        if activity == nil {
            // Keeps the Mac awake and at full speed during long runs.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Making subtitles")
        }
        job.onLines = { [weak self] lines in
            guard let self = self, self.current === item else { return }
            item.lines = lines
            self.notify(item, .lines)
        }
        notify(item, .started)
        job.start(video: item.video, progress: { [weak self] stage, fraction in
            guard let self = self, self.current === item else { return }
            item.state = .working(stage: stage, fraction: fraction)
            self.notify(item, .progress)
        }, completion: { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let url)?:
                if let data = try? Data(contentsOf: url) {
                    item.lines = SubtitleFile.parse(String(decoding: data, as: UTF8.self))
                }
                item.state = .done(url)
            case .failure(let error)?:
                item.state = .failed(error.localizedDescription)
            case nil:
                item.state = .cancelled
            }
            self.current = nil
            self.job = nil
            self.notify(item, .finished)
            self.startNext()
            if self.current == nil, let activity = self.activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
        })
    }

    private func fail(_ item: Item, _ message: String) {
        item.state = .failed(message)
        notify(item, .finished)
        startNext()
    }
}
