import AVFoundation

/// Sound that plays alongside the video, with a volume of its own: the video's volume and mute
/// do not touch it. Use on the main thread.
final class BackgroundSound: NSObject, AVAudioPlayerDelegate {
    enum Kind: String, CaseIterable {
        case stream, rain, brownNoise, lofi, ownAudio

        var title: String {
            switch self {
            case .stream: return "Flowing water"
            case .rain: return "Rain"
            case .brownNoise: return "Brown noise"
            case .lofi: return "Lo-fi beat"
            case .ownAudio: return "My own audio"
            }
        }

        /// Nil for sounds that come from files.
        func make() -> SoundSynth.Loop? {
            switch self {
            case .stream: return SoundSynth.stream()
            case .rain: return SoundSynth.rain()
            case .brownNoise: return SoundSynth.brownNoise()
            case .lofi: return SoundSynth.lofi()
            case .ownAudio: return nil
            }
        }
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "flac", "caf"]

    private let defaults: UserDefaults
    private(set) var isOn = false
    private var player: AVAudioPlayer?
    private var made: (kind: Kind, data: Data)?     // the last sound made, kept for the next time
    private var request = 0                         // outdates sounds still being made
    private var track = 0

    var onChange: (() -> Void)?
    var onMessage: ((String) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    /// The sound chosen last.
    private(set) var kind: Kind {
        get { defaults.string(forKey: "backgroundSound").flatMap(Kind.init) ?? .stream }
        set { defaults.set(newValue.rawValue, forKey: "backgroundSound") }
    }

    /// From 0 to 1.
    var volume: Float {
        get { defaults.object(forKey: "backgroundVolume") == nil ? 0.35 : defaults.float(forKey: "backgroundVolume") }
        set {
            defaults.set(min(max(newValue, 0), 1), forKey: "backgroundVolume")
            player?.volume = volume
        }
    }

    /// The files of "My own audio", played in turn.
    private(set) var files: [URL] {
        get { (defaults.stringArray(forKey: "backgroundFiles") ?? []).map { URL(fileURLWithPath: $0) } }
        set { defaults.set(newValue.map(\.path), forKey: "backgroundFiles") }
    }

    /// Whether sound is coming out now (false while a sound is still being made).
    var isSounding: Bool { player?.isPlaying == true }

    func toggle() { isOn ? stop() : play() }

    func play(_ chosen: Kind? = nil) {
        if let chosen = chosen { kind = chosen }
        silence()
        isOn = true
        defer { onChange?() }
        let kind = self.kind
        guard kind != .ownAudio else { return playFile(0) }
        if let made = made, made.kind == kind { return start(made.data) }
        let request = self.request
        DispatchQueue.global(qos: .userInitiated).async {
            guard let loop = kind.make() else { return }
            let data = SoundSynth.wav(loop)
            DispatchQueue.main.async {
                guard request == self.request else { return }
                self.made = (kind, data)
                self.start(data)
            }
        }
    }

    func stop() {
        silence()
        isOn = false
        onChange?()
    }

    /// Takes audio files, or folders of them, as "My own audio" and plays them.
    @discardableResult
    func use(_ urls: [URL]) -> Bool {
        let found = Self.audioFiles(in: urls)
        guard !found.isEmpty else {
            onMessage?("No audio files there that can be played (MP3, M4A, WAV, FLAC…)")
            return false
        }
        files = found
        play(.ownAudio)
        return true
    }

    /// The audio among some files; folders contribute the audio directly inside them, in order.
    static func audioFiles(in urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            guard url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else { return [url] }
            let inside = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            return inside.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
    }

    private func silence() {
        request += 1
        player?.stop()
        player = nil
    }

    private func start(_ data: Data) {
        guard let player = try? AVAudioPlayer(data: data), begin(player, loops: -1) else {
            return fail("The sound could not be played")
        }
        onChange?()
    }

    /// Plays the file at `index`, or the next one after it that works.
    private func playFile(_ index: Int) {
        let files = self.files
        for step in 0..<files.count {
            let i = (index + step) % files.count
            if let player = try? AVAudioPlayer(contentsOf: files[i]), begin(player, loops: 0) {
                track = i
                return
            }
        }
        fail(files.isEmpty ? "Choose some audio first" : "Your audio files could not be played")
    }

    private func begin(_ player: AVAudioPlayer, loops: Int) -> Bool {
        player.numberOfLoops = loops
        player.volume = volume
        player.delegate = self
        guard player.play() else { return false }
        self.player = player
        return true
    }

    private func fail(_ message: String) {
        stop()
        onMessage?(message)
    }

    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard finished === self.player, self.isOn else { return }
            self.playFile(self.track + 1)
        }
    }
}
