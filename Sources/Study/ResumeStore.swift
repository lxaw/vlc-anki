import Foundation

/// Remembers where each video was left.
final class ResumeStore {
    private struct Place: Codable {
        let position: Int64, duration: Int64      // milliseconds
    }

    private let file: URL
    private var places: [String: Place] = [:]

    init(file: URL? = nil) {
        self.file = file
            ?? ProcessInfo.processInfo.environment["MP_RESUME_FILE"].map { URL(fileURLWithPath: $0) }   // tests
            ?? SubtitleFiles.supportFolder.appendingPathComponent("positions.json")
        if let data = try? Data(contentsOf: self.file) {
            places = (try? JSONDecoder().decode([String: Place].self, from: data)) ?? [:]
        }
    }

    /// Name and size, so a video that has been moved is still recognised.
    private func key(_ video: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int) ?? 0
        return "\(video.lastPathComponent)|\(size)"
    }

    /// Where to continue: nothing near the start or the end.
    func position(for video: URL) -> Int64? {
        guard let place = places[key(video)], place.position > 30_000,
              place.position < place.duration - 60_000 else { return nil }
        return place.position
    }

    func record(_ video: URL, position: Int64, duration: Int64) {
        guard duration > 0, position > 30_000 else { return }
        // Watched to the end: start over next time.
        places[key(video)] = position < duration - 60_000 ? Place(position: position, duration: duration) : nil
        save()
    }

    func forget(_ video: URL) {
        places[key(video)] = nil
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(places).write(to: file, options: .atomic)
    }
}
