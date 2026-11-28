import Foundation

/// How definitions are shown. Remembered between launches.
enum Preferences {
    static let changed = Notification.Name("DefinitionPreferencesChanged")

    static var chineseDefinitions: Bool {
        get { UserDefaults.standard.bool(forKey: "chineseDefinitions") }
        set { set(newValue, "chineseDefinitions") }
    }

    /// Script used for Chinese definitions; simplified unless chosen otherwise.
    static var traditionalCharacters: Bool {
        get { UserDefaults.standard.bool(forKey: "traditionalCharacters") }
        set { set(newValue, "traditionalCharacters") }
    }

    private static func set(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// What to do about subtitles, without being asked, when a video is opened.
enum BackgroundSubtitles: Int {
    case off, picture, audio

    static var onOpen: BackgroundSubtitles {
        get { BackgroundSubtitles(rawValue: UserDefaults.standard.integer(forKey: "subtitlesOnOpen")) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "subtitlesOnOpen") }
    }

    /// The box last drawn around burned-in subtitles, reused for later videos.
    static var savedArea: CGRect? {
        guard let v = UserDefaults.standard.array(forKey: "subtitleArea") as? [Double], v.count == 4 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }
}

/// Where each video's burned-in subtitles are, so card pictures can cover them.
enum CoverAreas {
    private static let key = "coverAreas"

    /// Fractions of the picture, from its top left. Videos are remembered by file name.
    static func area(for video: URL) -> CGRect? {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]]
        guard let v = all?[video.lastPathComponent], v.count == 4 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    static func set(_ area: CGRect?, for video: URL) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[video.lastPathComponent] = area.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }
        UserDefaults.standard.set(all, forKey: key)
    }
}

/// Where subtitles are burned into each video's picture, recorded when they are read, so that
/// listening mode can hide them.
enum BurnedAreas {
    private static let key = "burnedAreas"

    static func area(for video: URL) -> CGRect? {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]]
        guard let v = all?[video.lastPathComponent], v.count == 4 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    static func set(_ area: CGRect, for video: URL) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[video.lastPathComponent] = [area.minX, area.minY, area.width, area.height].map(Double.init)
        UserDefaults.standard.set(all, forKey: key)
    }
}
