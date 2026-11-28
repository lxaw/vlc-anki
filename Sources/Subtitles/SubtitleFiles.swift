import CryptoKit
import Foundation

/// Where subtitle files for a video live. Saving, listing and skipping finished videos all use
/// this, so subtitles made once are always found again.
enum SubtitleFiles {
    static let pictureTag = "zh.ocr"            // read from burned-in text
    static let audioTag = "zh.generated"        // transcribed from speech

    static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MandarinPlayer")

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "flv", "wmv", "ts", "m2ts", "mpg", "mpeg", "rmvb", "ogv",
    ]

    /// A folder to search or save in, and how file names for the video begin there.
    struct Place {
        let folder: URL
        let stem: String
    }

    /// Beside the video; or, if that folder cannot be written, in Application Support, where the
    /// name carries a mark of the video's path so that two "ep01" files stay apart.
    static func places(for video: URL, fallback: URL = supportFolder.appendingPathComponent("subtitles")) -> [Place] {
        let stem = video.deletingPathExtension().lastPathComponent
        let mark = SHA256.hash(data: Data(video.standardizedFileURL.path.utf8))
            .prefix(4).map { String(format: "%02x", $0) }.joined()
        return [Place(folder: video.deletingLastPathComponent(), stem: stem),
                Place(folder: fallback, stem: "\(stem).\(mark)")]
    }

    /// Whether a subtitle file named `name` belongs to a video named `stem`. "ep1" must not
    /// claim the subtitles of "ep10".
    static func name(_ name: String, belongsTo stem: String) -> Bool {
        let name = name.lowercased(), stem = stem.lowercased()
        guard name.hasPrefix(stem) else { return false }
        guard let next = name.dropFirst(stem.count).first else { return true }
        return !(next.isASCII && (next.isLetter || next.isNumber))
    }

    /// Subtitle files saved for a video, best first: other Chinese files, then those read from the
    /// picture, then transcriptions, then the rest. Newer files come first among equals.
    static func find(for video: URL, in places: [Place]? = nil) -> [URL] {
        var found: [(rank: Int, date: Date, url: URL)] = []
        for place in places ?? self.places(for: video) {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: place.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in files where SubtitleFile.extensions.contains(url.pathExtension.lowercased()) {
                let base = url.deletingPathExtension().lastPathComponent
                guard name(base, belongsTo: place.stem) else { continue }
                let rest = base.lowercased().dropFirst(place.stem.count)
                let rank: Int
                if rest.contains("." + pictureTag) { rank = 1 }
                else if rest.contains("." + audioTag) { rank = 2 }
                else if ["zh", "chs", "cht", "chi", "中"].contains(where: { rest.contains($0) }) { rank = 0 }
                else { rank = 3 }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                found.append((rank, date ?? .distantPast, url))
            }
        }
        return found.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }.map { $0.url }
    }

    /// The newest subtitles made earlier in the given way, if any.
    static func made(for video: URL, tag: String) -> URL? {
        find(for: video).first { $0.lastPathComponent.contains(".\(tag)") }
    }

    /// The video after this one in its folder.
    static func next(after video: URL) -> URL? {
        let all = videos(in: [video.deletingLastPathComponent()])
        guard let i = all.firstIndex(where: { $0.lastPathComponent == video.lastPathComponent }),
              i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    /// The videos among some files. Folders contribute the videos directly inside them, in the
    /// order a person would number them.
    static func videos(in urls: [URL]) -> [URL] {
        var result: [URL] = [], seen = Set<String>()
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            let inside = isFolder.boolValue
                ? ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)) ?? [])
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                : [url]
            for file in inside where videoExtensions.contains(file.pathExtension.lowercased()) {
                if seen.insert(file.standardizedFileURL.path).inserted { result.append(file) }
            }
        }
        return result
    }
}
