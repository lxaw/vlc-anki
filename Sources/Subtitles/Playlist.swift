import Cocoa

/// The videos to play one after another, which can also have their subtitles made in turn. The
/// Playlist tab and the batch window show this one list, which is kept between launches. Use on
/// the main thread.
final class Playlist {
    struct Entry {
        let video: URL
        fileprivate(set) var item: SubtitleQueue.Item?
        fileprivate(set) var saved: URL?            // subtitles of the chosen kind already on disk
    }

    private static let methodKey = "batchMethod", startsKey = "queueStartsWhenAdded", videosKey = "playlist"

    private let queue: SubtitleQueue
    private(set) var entries: [Entry] = []
    private var held: Set<String> = []              // to be started once the box is drawn
    private var observers: [() -> Void] = []
    /// The playing video, if it has been taken off the list, and those that came after it.
    private var removed: (video: URL, after: [URL])?

    init(queue: SubtitleQueue) {
        self.queue = queue
        // Files deleted or moved since the last launch are left out.
        entries = (UserDefaults.standard.stringArray(forKey: Self.videosKey) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { Entry(video: URL(fileURLWithPath: $0), item: nil, saved: nil) }
        rescan()
        // Every job counts, including those asked for in the player: they go first.
        queue.observe { [weak self] _, event in
            guard let self = self, event != .lines else { return }
            if event == .finished { self.rescan() }
            self.changed()
            self.startHeldSoon()
        }
    }

    func observe(_ observer: @escaping () -> Void) {
        observers.append(observer)
    }

    private func changed() {
        observers.forEach { $0() }
    }

    /// Looks again for subtitle files on disk, then tells the views.
    func refresh() {
        rescan()
        changed()
        startHeldSoon()
    }

    private func rescan() {
        for i in entries.indices {
            entries[i].saved = SubtitleFiles.made(for: entries[i].video, tag: method.tag)
        }
    }

    // MARK: - Playing

    /// The video in the player, listed or not.
    var playing: URL? {
        didSet {
            guard playing.map(Self.path) != oldValue.map(Self.path) else { return }
            removed = nil
            changed()
        }
    }

    private static func path(_ video: URL) -> String { video.standardizedFileURL.path }

    func index(of video: URL) -> Int? {
        let wanted = Self.path(video)
        return entries.firstIndex { Self.path($0.video) == wanted }
    }

    /// Where the playing video is in the list.
    var playingIndex: Int? { playing.flatMap(index) }

    /// Whether what follows `video` is decided by this list. That stays so if the video is removed
    /// while it plays.
    func includes(_ video: URL) -> Bool {
        index(of: video) != nil || removed.map { Self.path($0.video) == Self.path(video) } == true
    }

    /// The next video in the list that is still there.
    func next(after video: URL) -> URL? {
        let rest: [URL]
        if let i = index(of: video) {
            rest = entries[(i + 1)...].map { $0.video }
        } else if let removed = removed, Self.path(removed.video) == Self.path(video) {
            rest = removed.after.filter { index(of: $0) != nil }
        } else {
            rest = []
        }
        return rest.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Choices

    var method: SubtitleQueue.Method {
        get { SubtitleQueue.Method(rawValue: UserDefaults.standard.integer(forKey: Self.methodKey)) ?? .picture }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.methodKey)
            refresh()
        }
    }

    /// Whether files added in the Queue tab start by themselves.
    var startsWhenAdded: Bool {
        get { UserDefaults.standard.object(forKey: Self.startsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.startsKey)
            changed()
        }
    }

    /// Reading the picture cannot begin before the box around the subtitles is drawn.
    var needsBox: Bool { method == .picture && BackgroundSubtitles.savedArea == nil }

    // MARK: - State

    var videos: [URL] { entries.map { $0.video } }
    var statuses: [String] { entries.map(status) }

    /// The queued work for an entry, if it belongs to the way now selected.
    private func item(of entry: Entry) -> SubtitleQueue.Item? {
        entry.item.flatMap { $0.method == method || $0.isActive ? $0 : nil }
    }

    func status(_ entry: Entry) -> String {
        guard let item = item(of: entry) else {
            return entry.saved != nil ? "Subtitles saved" : "No subtitles made yet"
        }
        switch item.state {
        case .waiting: return "Waiting"
        case .working(let stage, let fraction):
            let summary = stage.components(separatedBy: "…").first.map { $0 + "…" } ?? stage
            return summary + (fraction.map { " \(Int($0 * 100))%" } ?? "")
        case .done: return "Done: \(item.lines.count) lines"
        case .alreadyDone: return "Subtitles saved"
        case .failed(let message): return message.replacingOccurrences(of: "\n", with: " ")
        case .cancelled: return "Stopped"
        }
    }

    /// Whether Start would do something for this entry.
    func canStart(_ entry: Entry) -> Bool {
        item(of: entry)?.isActive != true && entry.saved == nil
    }

    /// Still to be done: waiting, being worked on, or not yet tried.
    private func isPending(_ entry: Entry) -> Bool {
        guard let item = item(of: entry) else { return entry.saved == nil }
        return item.isActive
    }

    /// How many files still need subtitles, counting any the player asked for.
    var remaining: Int {
        Set((entries.filter(isPending).map { $0.video } + queue.active.map { $0.video })
            .map { $0.standardizedFileURL.path }).count
    }

    /// Listed files that are being worked on or waiting their turn.
    var activeCount: Int { entries.filter { $0.item?.isActive == true }.count }
    var doneCount: Int { entries.filter { !isPending($0) && $0.saved != nil }.count }
    var stoppedCount: Int {
        entries.filter { if case .cancelled? = item(of: $0)?.state { return true } else { return false } }.count
    }
    var failedCount: Int {
        entries.filter { if case .failed? = item(of: $0)?.state { return true } else { return false } }.count
    }

    /// Work going on for a video that is not in this list, which the list's files wait behind.
    var otherWork: SubtitleQueue.Item? {
        queue.current.flatMap { current in entries.contains { $0.item === current } ? nil : current }
    }

    // MARK: - Changes

    /// Adds videos, or the videos inside folders, at the end or before row `position`, and returns
    /// all those found. Videos already listed stay where they are.
    @discardableResult
    func add(_ urls: [URL], at position: Int? = nil) -> [URL] {
        let found = SubtitleFiles.videos(in: urls)
        let new = found.filter { index(of: $0) == nil }.map { Entry(video: $0, item: nil, saved: nil) }
        entries.insert(contentsOf: new, at: min(max(position ?? entries.count, 0), entries.count))
        save()
        refresh()
        return found
    }

    /// Moves rows so that they come before what is now at row `target`.
    func move(_ rows: IndexSet, to target: Int) {
        let rows = rows.filter { entries.indices.contains($0) }
        let moving = rows.map { entries[$0] }
        let position = target - rows.filter { $0 < target }.count
        for row in rows.reversed() { entries.remove(at: row) }
        entries.insert(contentsOf: moving, at: min(max(position, 0), entries.count))
        save()
        changed()
    }

    private func save() {
        UserDefaults.standard.set(videos.map { $0.path }, forKey: Self.videosKey)
    }

    /// Queues the listed videos that need it, or those among `videos`. Without the box it needs,
    /// they are held until `boxWasSet`. The first transcription asks before downloading its model.
    func start(_ videos: [URL]? = nil, asking window: NSWindow?) {
        let wanted = videos.map { Set($0.map { $0.standardizedFileURL.path }) }
        let paths = Set(entries.filter(canStart).map { $0.video.standardizedFileURL.path }
            .filter { wanted?.contains($0) ?? true })
        guard !paths.isEmpty else { return }
        if needsBox {
            held.formUnion(paths)
            changed()
        } else if method == .audio && Transcriber.needsDownload {
            guard let window = window else { return }
            let alert = NSAlert()
            alert.messageText = "Download the speech model?"
            alert.informativeText = "This needs a one-time download of about 575 MB."
            alert.addButton(withTitle: "Download and Start")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { self.enqueue(paths) }
            }
        } else {
            enqueue(paths)
        }
    }

    func boxWasSet() {
        let waiting = held
        held = []
        refresh()
        if !waiting.isEmpty { start(waiting.map { URL(fileURLWithPath: $0) }, asking: nil) }
    }

    /// The box may be drawn elsewhere, such as in the Words tab; held files start then too.
    private func startHeldSoon() {
        guard !held.isEmpty, !needsBox, method == .picture else { return }
        // Not at once: this may be in the middle of the queue announcing a change.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.held.isEmpty, !self.needsBox, self.method == .picture else { return }
            self.boxWasSet()
        }
    }

    private func enqueue(_ paths: Set<String>) {
        let method = self.method, area = BackgroundSubtitles.savedArea
        var i = 0
        // By index: the list tells its views as each one is added.
        while i < entries.count {
            if paths.contains(entries[i].video.standardizedFileURL.path) && canStart(entries[i]) {
                let request = SubtitleQueue.Item(video: entries[i].video, method: method, origin: .batch,
                                                 area: method == .picture ? area : nil)
                entries[i].item = request
                entries[i].item = queue.add(request)
            }
            i += 1
        }
        held.subtract(paths)
        refresh()
    }

    func stopAll() {
        held = []
        entries.compactMap { $0.item }.filter { $0.isActive }.reversed().forEach(queue.cancel)
        changed()
    }

    func remove(_ rows: IndexSet) {
        let gone = rows.filter { entries.indices.contains($0) }.map { entries[$0] }
        let paths = Set(gone.map { Self.path($0.video) })
        // If the playing video goes, remember what came after it.
        if let current = playing, let i = index(of: current), paths.contains(Self.path(current)) {
            removed = (current, entries[(i + 1)...].map { $0.video })
        }
        entries.removeAll { paths.contains(Self.path($0.video)) }
        held.subtract(paths)
        save()
        gone.compactMap { $0.item }.filter { $0.isActive }.forEach(queue.cancel)
        changed()
    }

    func clear() {
        remove(IndexSet(entries.indices))
    }
}
