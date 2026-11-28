/// Which subtitle line is meant by "this one", "the previous one" and so on.
/// Lines are in time order and times are in milliseconds.
enum LineNavigation {
    /// Replaying starts a little early, because subtitle times are not exact.
    static let leadIn: Int64 = 200

    /// The line being spoken, or the last one spoken.
    static func current(_ lines: [Cue], at time: Int64) -> Int? {
        lines.lastIndex { $0.start <= time + 300 }
    }

    static func previous(_ lines: [Cue], at time: Int64) -> Int? {
        current(lines, at: time).flatMap { $0 > 0 ? $0 - 1 : nil }
    }

    static func next(_ lines: [Cue], at time: Int64) -> Int? {
        lines.firstIndex { $0.start > time + 300 }
    }

    /// The line whose end playback has just passed, going from `before` to `now`. Jumps are not
    /// playback, and lines that began before `playFrom` (where playing started) do not count.
    static func finished(_ lines: [Cue], from before: Int64, to now: Int64, playFrom: Int64) -> Cue? {
        guard now > before, now - before < 1500 else { return nil }
        return lines.last { before < $0.end + 100 && $0.end + 100 <= now && $0.start >= playFrom - 100 }
    }
}
