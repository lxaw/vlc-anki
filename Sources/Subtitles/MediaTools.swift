import Foundation

/// Where the words of a video can come from.
enum SubtitleSource: Equatable {
    case file(URL)
    case embedded(video: URL, index: Int, name: String, isText: Bool)

    var title: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .embedded(_, _, let name, let isText):
            return isText ? "In video: \(name)" : "In video: \(name) (picture subtitles, no text)"
        }
    }
}

/// ffmpeg is used to read the subtitle and audio tracks inside video files.
enum MediaTools {
    static let installHint = "ffmpeg is needed for this. Install it with: brew install ffmpeg"

    /// Apps opened from Finder have a minimal PATH, so look in the usual install folders too.
    static func find(_ name: String) -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + path.split(separator: ":").map(String.init)
        return folders.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs a program and returns what it prints, or nil if it fails.
    static func output(_ tool: URL, _ arguments: [String]) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    /// Length in seconds, or 0 if unknown.
    static func duration(of video: URL) -> Double {
        let arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", video.path]
        guard let ffprobe = find("ffprobe"), let data = output(ffprobe, arguments) else { return 0 }
        return Double(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Subtitle files next to a video whose names begin with the video's name. Chinese ones come first.
    static func sidecarSubtitles(for video: URL) -> [URL] {
        let folder = video.deletingLastPathComponent()
        let stem = video.deletingPathExtension().lastPathComponent.lowercased()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        func looksChinese(_ url: URL) -> Bool {
            let rest = url.deletingPathExtension().lastPathComponent.lowercased().dropFirst(stem.count)
            return ["zh", "chs", "cht", "chi", "中"].contains { rest.contains($0) }
        }
        return files.filter {
            SubtitleFile.extensions.contains($0.pathExtension.lowercased())
                && $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(stem)
        }.sorted {
            looksChinese($0) != looksChinese($1) ? looksChinese($0) : $0.lastPathComponent < $1.lastPathComponent
        }
    }

    /// Subtitle tracks stored inside a video. Chinese ones come first.
    static func embeddedSubtitles(in video: URL) -> [SubtitleSource] {
        struct Probe: Decodable {
            struct Stream: Decodable {
                let codec_name: String?
                let tags: [String: String]?
            }
            let streams: [Stream]
        }
        guard let ffprobe = find("ffprobe"),
              let data = output(ffprobe, ["-v", "error", "-select_streams", "s", "-show_entries",
                                          "stream=codec_name:stream_tags=language,title", "-of", "json", video.path]),
              let probe = try? JSONDecoder().decode(Probe.self, from: data) else { return [] }

        let textCodecs: Set<String> = ["subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text"]
        let tracks = probe.streams.enumerated().map { index, stream -> (chinese: Bool, source: SubtitleSource) in
            let language = stream.tags?["language"] ?? ""
            let label = [stream.tags?["title"], language.isEmpty ? nil : language].compactMap { $0 }
            let name = "track \(index + 1)" + (label.isEmpty ? "" : " – " + label.joined(separator: ", "))
            let chinese = ["chi", "zho", "zh", "cmn"].contains(language)
            return (chinese, .embedded(video: video, index: index, name: name,
                                       isText: textCodecs.contains(stream.codec_name ?? "")))
        }
        return (tracks.filter { $0.chinese } + tracks.filter { !$0.chinese }).map { $0.source }
    }

    /// The raw contents of a subtitle source; nil if it cannot be read.
    static func read(_ source: SubtitleSource) -> Data? {
        switch source {
        case .file(let url):
            return try? Data(contentsOf: url)
        case .embedded(let video, let index, _, let isText):
            guard isText, let ffmpeg = find("ffmpeg") else { return nil }
            return output(ffmpeg, ["-nostdin", "-v", "error", "-i", video.path,
                                   "-map", "0:s:\(index)", "-f", "srt", "-"])
        }
    }
}
