import CryptoKit
import Foundation

/// Makes a Chinese subtitle file from a video's audio, entirely on this Mac, with whisper.cpp.
/// Only the speech model is downloaded, the first time.
final class Transcriber: SubtitleJob {
    private struct Model {
        let name: String
        let url: String
        let sha256: String
    }

    private static let models = [
        Model(name: "ggml-large-v3-turbo-q5_0.bin",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin",
              sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
        Model(name: "ggml-silero-v5.1.2.bin",     // finds the speech, so silence and music are skipped
              url: "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v5.1.2.bin",
              sha256: "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"),
    ]

    private static var modelFolder: URL { supportFolder.appendingPathComponent("models") }

    static var needsDownload: Bool {
        models.contains { !FileManager.default.fileExists(atPath: modelFolder.appendingPathComponent($0.name).path) }
    }

    private let audioTrack: Int?

    /// `audioTrack` counts the audio tracks from 0; nil picks the Mandarin one.
    init(audioTrack: Int?) {
        self.audioTrack = audioTrack
    }

    override func run(video: URL, report: @escaping Report) throws -> URL {
        guard let ffmpeg = MediaTools.find("ffmpeg") else { throw Failure(MediaTools.installHint) }
        let whisper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("whisper-cli")

        try FileManager.default.createDirectory(at: Self.modelFolder, withIntermediateDirectories: true)
        for model in Self.models { try download(model, report: report) }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        report("Reading the audio…", nil)
        let audio = work.appendingPathComponent("audio.wav")
        try launch(ffmpeg, ["-nostdin", "-v", "error", "-i", video.path, "-map", "0:a:\(audioTrack ?? MediaTools.mandarinAudioTrack(in: video))",
                            "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", audio.path],
                   failure: "No audio could be read from this video.", showDetail: false)

        report("Transcribing…", 0)
        var heard: [SubtitleFile.Token] = []
        var published = Date.distantPast
        let output = work.appendingPathComponent("speech")
        let threads = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
        try launch(whisper, [
            "-m", Self.modelFolder.appendingPathComponent(Self.models[0].name).path,
            "--vad", "--vad-model", Self.modelFolder.appendingPathComponent(Self.models[1].name).path,
            "-l", "zh", "--prompt", "以下是普通话的句子。", "--suppress-nst",
            // One fragment per line, for accurate timing; they are joined into lines below.
            "--max-len", "1",
            "-t", String(threads), "-osrt", "-of", output.path, "--print-progress", "-f", audio.path,
        ], failure: "Speech recognition failed.", onOutput: { [unowned self] line in
            guard let token = SubtitleFile.token(fromProgressLine: line) else { return }
            heard.append(token)
            if Date().timeIntervalSince(published) < 1 { return }
            published = Date()
            // The last line may still be growing.
            self.publish(SubtitleFile.lines(from: heard).dropLast().map {
                Cue(start: $0.start, end: $0.end, text: EntryFormatter.simplified($0.text))
            })
        }) { line in
            // whisper-cli reports "progress = 42%".
            guard let range = line.range(of: "progress = *[0-9]+%", options: .regularExpression),
                  let percent = Double(line[range].filter { $0.isNumber }) else { return }
            report("Transcribing…", percent / 100)
        }

        let fragments = (try? Data(contentsOf: output.appendingPathExtension("srt"))) ?? Data()
        let lines = SubtitleFile.lines(from: SubtitleFile.tokens(fromSubRip: fragments))
        guard !lines.isEmpty else { throw Failure("No speech was found in this video.") }
        // Whisper sometimes writes traditional characters; keep the output consistent.
        let text = SubtitleFile.subRip(lines)
        return try save(EntryFormatter.simplified(text), for: video, tag: SubtitleFiles.audioTag)
    }

    /// `onOutput` receives each line the program prints; `onLine` its progress messages.
    private func launch(_ tool: URL, _ arguments: [String], failure: String, showDetail: Bool = true,
                        onOutput: ((Data) -> Void)? = nil, onLine: ((String) -> Void)? = nil) throws {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = onOutput == nil ? FileHandle.nullDevice : output
        process.standardError = errors
        try launch(process, failure: failure) {
            let group = DispatchGroup()
            var tail = ""
            DispatchQueue.global().async(group: group) {
                while true {
                    let data = errors.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    let chunk = String(decoding: data, as: UTF8.self)
                    chunk.split(separator: "\n").forEach { onLine?(String($0)) }
                    tail = String((tail + chunk).suffix(400))
                }
            }
            if let onOutput = onOutput {
                var buffer = Data()
                while true {
                    let data = output.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    buffer.append(data)
                    while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        onOutput(Data(buffer[..<newline]))
                        buffer = Data(buffer[buffer.index(after: newline)...])
                    }
                }
            }
            group.wait()
            return showDetail ? String(tail.split(separator: "\n").last ?? "") : ""
        }
    }

    private func download(_ model: Model, report: @escaping Report) throws {
        let destination = Self.modelFolder.appendingPathComponent(model.name)
        if FileManager.default.fileExists(atPath: destination.path) { return }

        let partial = destination.appendingPathExtension("part")
        let finished = DispatchSemaphore(value: 0)
        var failure: Error?
        let task = URLSession.shared.downloadTask(with: URL(string: model.url)!) { file, response, error in
            defer { finished.signal() }
            do {
                if let error = error { throw error }
                guard let file = file, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw Failure("The speech model could not be downloaded.")
                }
                try? FileManager.default.removeItem(at: partial)
                try FileManager.default.moveItem(at: file, to: partial)
            } catch {
                failure = error
            }
        }
        try begin { task.cancel() }
        task.resume()
        while finished.wait(timeout: .now() + 0.3) == .timedOut {
            report("Downloading the speech model (first time only)…", task.progress.fractionCompleted)
        }
        try end()
        if let failure = failure { throw failure }

        report("Checking the download…", nil)
        guard try Self.sha256(partial) == model.sha256 else {
            try? FileManager.default.removeItem(at: partial)
            throw Failure("The downloaded speech model was damaged. Please try again.")
        }
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    private static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: { () -> Bool in
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
