import Cocoa

/// A small Swift wrapper around the parts of libVLC that the app uses.
final class VLCPlayer {
    struct Track {
        let id: Int32
        let name: String
    }

    private let instance: OpaquePointer
    private var player: OpaquePointer           // a new one for each video; see `open`
    private let drawable: NSView
    private(set) var currentURL: URL?
    private var pendingSeek: Int64?
    private var appliedSettings = false
    private var subtitles: [URL] = []            // added to the current video
    private var waitingSubtitles: [URL] = []     // to hand to VLC once it is playing

    var volume: Int32 = 100 { didSet { libvlc_audio_set_volume(player, volume) } }
    var isMuted = false { didSet { libvlc_audio_set_mute(player, isMuted ? 1 : 0) } }
    var rate: Float = 1 { didSet { libvlc_media_player_set_rate(player, rate) } }

    init?(drawable: NSView) {
        // libVLC finds its codecs through this variable, so set it before libvlc_new.
        let plugins = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("plugins")
        setenv("VLC_PLUGIN_PATH", plugins.path, 1)

        var options = [
            "--no-video-title-show",
            // Used for subtitle files that are not UTF-8; common for Chinese subtitles.
            "--subsdec-encoding=GB18030",
        ]
        if ProcessInfo.processInfo.environment["VLC_VERBOSE"] == nil { options.append("--quiet") }
        let argv = options.map { UnsafePointer<CChar>(strdup($0)) }
        defer { argv.forEach { free(UnsafeMutablePointer(mutating: $0)) } }

        var pointers: [UnsafePointer<CChar>?] = argv
        guard let instance = libvlc_new(Int32(pointers.count), &pointers),
              let player = Self.makePlayer(instance, drawable) else { return nil }
        self.instance = instance
        self.player = player
        self.drawable = drawable
    }

    private static func makePlayer(_ instance: OpaquePointer, _ drawable: NSView) -> OpaquePointer? {
        guard let player = libvlc_media_player_new(instance) else { return nil }
        libvlc_media_player_set_nsobject(player, Unmanaged.passUnretained(drawable).toOpaque())
        // Mouse and keyboard are handled by the app, not by VLC's video view.
        libvlc_video_set_mouse_input(player, 0)
        libvlc_video_set_key_input(player, 0)
        return player
    }

    /// Stops and frees a player that is no longer wanted. Stopping waits for VLC's threads, and
    /// one that is still setting up its picture waits for the main thread, so doing this on the
    /// main thread can freeze the app.
    private static func retire(_ old: OpaquePointer) {
        libvlc_media_player_set_pause(old, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            libvlc_media_player_stop(old)
            libvlc_media_player_release(old)
        }
    }

    // MARK: - Playback

    @discardableResult
    func open(_ url: URL, autodetectSubtitles: Bool = true) -> Bool {
        let media = url.isFileURL
            ? libvlc_media_new_path(instance, url.path)
            : libvlc_media_new_location(instance, url.absoluteString)
        guard let media = media else { return false }
        if !autodetectSubtitles { libvlc_media_add_option(media, ":no-sub-autodetect-file") }
        if currentURL != nil {
            guard let fresh = Self.makePlayer(instance, drawable) else {
                libvlc_media_release(media)
                return false
            }
            Self.retire(player)
            player = fresh
        }
        libvlc_media_player_set_media(player, media)
        libvlc_media_release(media)
        currentURL = url
        pendingSeek = nil
        appliedSettings = false
        subtitles = []
        waitingSubtitles = []
        let started = libvlc_media_player_play(player) == 0
        if started { applySound(to: player, tries: 150) }
        return started
    }

    /// Sets the volume the moment there is sound to set, so a new video never starts too loud.
    private func applySound(to target: OpaquePointer, tries: Int) {
        guard tries > 0, target == player else { return }
        if libvlc_audio_set_volume(player, volume) == 0 {
            libvlc_audio_set_mute(player, isMuted ? 1 : 0)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                self?.applySound(to: target, tries: tries - 1)
            }
        }
    }

    var state: libvlc_state_t { libvlc_media_player_get_state(player) }
    var isPlaying: Bool { libvlc_media_player_is_playing(player) != 0 }
    private var isFinished: Bool { [libvlc_Ended, libvlc_Stopped, libvlc_Error].contains(state) }

    var time: Int64 { max(0, libvlc_media_player_get_time(player)) }          // milliseconds
    var duration: Int64 { max(0, libvlc_media_player_get_length(player)) }    // milliseconds
    var hasVideo: Bool { libvlc_media_player_has_vout(player) > 0 }

    /// The picture's shape as displayed, allowing for non-square pixels and rotation.
    var videoSize: CGSize? {
        var width: UInt32 = 0, height: UInt32 = 0
        guard libvlc_video_get_size(player, 0, &width, &height) == 0, width > 0, height > 0,
              let media = libvlc_media_player_get_media(player) else { return nil }
        defer { libvlc_media_release(media) }
        var size = CGSize(width: Int(width), height: Int(height))

        var tracks: UnsafeMutablePointer<UnsafeMutablePointer<libvlc_media_track_t>?>?
        let count = libvlc_media_tracks_get(media, &tracks)
        guard let list = tracks else { return size }
        defer { libvlc_media_tracks_release(list, count) }
        for i in 0..<Int(count) {
            guard let track = list[i], track.pointee.i_type == libvlc_track_video,
                  let video = track.pointee.video?.pointee else { continue }
            if video.i_sar_num > 0 && video.i_sar_den > 0 {
                size.width *= CGFloat(video.i_sar_num) / CGFloat(video.i_sar_den)
            }
            // Orientations from "left top" onwards are turned a quarter.
            if video.i_orientation.rawValue >= libvlc_video_orient_left_top.rawValue {
                size = CGSize(width: size.height, height: size.width)
            }
            break
        }
        return size
    }

    func togglePlay() {
        guard currentURL != nil else { return }
        if isFinished {
            restart()
        } else {
            libvlc_media_player_set_pause(player, state == libvlc_Paused ? 0 : 1)
        }
    }

    func pause() { libvlc_media_player_set_pause(player, 1) }
    /// Jumps to a time once the video just opened starts playing.
    func startAt(_ milliseconds: Int64) { pendingSeek = milliseconds }
    func resume() { if state == libvlc_Paused { libvlc_media_player_set_pause(player, 0) } }

    private func restart() {
        libvlc_media_player_stop(player)
        appliedSettings = false
        libvlc_media_player_play(player)
    }

    func seek(to milliseconds: Int64) {
        guard currentURL != nil else { return }
        let end = duration > 0 ? duration : Int64.max
        let target = min(max(0, milliseconds), end)
        if isFinished {
            pendingSeek = target      // applied by update() once playback has restarted
            restart()
        } else {
            libvlc_media_player_set_time(player, target)
        }
    }

    func skip(by seconds: Double) { seek(to: time + Int64(seconds * 1000)) }

    /// Called periodically. Some settings only stick once audio and video output exist.
    func update() {
        guard isPlaying else { return }
        if !appliedSettings {
            libvlc_audio_set_volume(player, volume)
            libvlc_audio_set_mute(player, isMuted ? 1 : 0)
            libvlc_media_player_set_rate(player, rate)
            waitingSubtitles = subtitles      // VLC forgets added files when playback restarts
            appliedSettings = true
        }
        waitingSubtitles.forEach { attach($0) }
        waitingSubtitles = []
        if let target = pendingSeek {
            libvlc_media_player_set_time(player, target)
            pendingSeek = nil
        }
    }

    // MARK: - Tracks and subtitles

    var audioTracks: [Track] { tracks(libvlc_audio_get_track_description(player)) }
    var subtitleTracks: [Track] { tracks(libvlc_video_get_spu_description(player)) }

    var audioTrack: Int32 {
        get { libvlc_audio_get_track(player) }
        set { libvlc_audio_set_track(player, newValue) }
    }

    var subtitleTrack: Int32 {
        get { libvlc_video_get_spu(player) }
        set { libvlc_video_set_spu(player, newValue) }
    }

    /// Microseconds; positive values show subtitles later.
    var subtitleDelay: Int64 {
        get { libvlc_video_get_spu_delay(player) }
        set { libvlc_video_set_spu_delay(player, newValue) }
    }

    /// Shows a subtitle file on the current video, now or as soon as it plays.
    @discardableResult
    func addSubtitle(_ url: URL) -> Bool {
        guard currentURL != nil else { return false }
        subtitles.removeAll { $0 == url }
        subtitles.append(url)
        // Before the first update, `update` attaches everything in `subtitles`.
        guard appliedSettings else { return true }
        if isFinished { return true }            // attached again after a restart
        return attach(url)
    }

    @discardableResult
    private func attach(_ url: URL) -> Bool {
        libvlc_media_player_add_slave(player, libvlc_media_slave_type_subtitle, url.absoluteString, true) == 0
    }

    private func tracks(_ head: UnsafeMutablePointer<libvlc_track_description_t>?) -> [Track] {
        var result: [Track] = []
        var node = head
        while let n = node {
            let name = n.pointee.psz_name.map { String(cString: $0) } ?? "Track \(n.pointee.i_id)"
            result.append(Track(id: n.pointee.i_id, name: name))
            node = n.pointee.p_next
        }
        if let head = head { libvlc_track_description_list_release(head) }
        return result
    }
}
