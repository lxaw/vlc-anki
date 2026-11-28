import Foundation

/// A long-running task that makes a subtitle file for a video. Subclasses implement `run`.
class SubtitleJob {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private struct Cancelled: Error {}

    typealias Report = (_ stage: String, _ fraction: Double?) -> Void

    static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MandarinPlayer")

    private let lock = NSLock()
    private var isCancelled = false
    private var stopCurrentStep: (() -> Void)?

    /// Receives, on the main thread, the lines finished so far while the job is running.
    var onLines: (([Cue]) -> Void)?

    func publish(_ lines: [Cue]) {
        DispatchQueue.main.async { self.onLines?(lines) }
    }

    /// Does the work on a background thread and returns the saved file.
    func run(video: URL, report: @escaping Report) throws -> URL {
        fatalError("subclasses implement run")
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        isCancelled = true
        stopCurrentStep?()
    }

    /// Both closures are called on the main thread. `completion(nil)` means cancelled.
    func start(video: URL, progress: @escaping Report, completion: @escaping (Result<URL, Error>?) -> Void) {
        let report: Report = { stage, fraction in
            DispatchQueue.main.async { progress(stage, fraction) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<URL, Error>?
            do {
                result = .success(try self.run(video: video, report: report))
            } catch is Cancelled {
                result = nil
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Writes `<video name>.<tag>.srt` next to the video without replacing any file;
    /// falls back to Application Support.
    func save(_ text: String, for video: URL, tag: String) throws -> URL {
        let stem = video.deletingPathExtension().lastPathComponent
        let fallback = Self.supportFolder.appendingPathComponent("subtitles")
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        var lastError: Error?
        for folder in [video.deletingLastPathComponent(), fallback] {
            for n in 1...99 {
                let suffix = n == 1 ? "" : " \(n)"
                let url = folder.appendingPathComponent("\(stem).\(tag)\(suffix).srt")
                if FileManager.default.fileExists(atPath: url.path) { continue }
                do {
                    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                    return url
                } catch {
                    lastError = error
                    break
                }
            }
        }
        throw lastError ?? Failure("The subtitle file could not be saved.")
    }

    // MARK: - Cancellable steps

    /// Remembers how to stop the step that is about to run.
    func begin(_ stop: @escaping () -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled { throw Cancelled() }
        stopCurrentStep = stop
    }

    /// Ends a step, throwing if the job was cancelled during it.
    func end() throws {
        lock.lock()
        defer { lock.unlock() }
        stopCurrentStep = nil
        if isCancelled { throw Cancelled() }
    }

    func checkCancelled() throws {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled { throw Cancelled() }
    }

    /// Runs a program, passing it to `read` while it works.
    func launch(_ process: Process, failure: String, read: () -> String) throws {
        process.standardInput = FileHandle.nullDevice
        try begin { if process.isRunning { process.terminate() } }
        try process.run()
        // Cancellation may have arrived between registering and starting.
        lock.lock()
        if isCancelled { process.terminate() }
        lock.unlock()

        let detail = read()
        process.waitUntilExit()
        try end()
        if process.terminationStatus != 0 {
            throw Failure(detail.isEmpty ? failure : "\(failure)\n\(detail)")
        }
    }
}
