import Foundation

/// Timed watching: a number of rounds, with a rest between one round and the next. The caller
/// passes in the time, in seconds from any fixed start, so nothing here needs a clock.
struct Timebox {
    struct Plan: Equatable {
        static let watchMinutes = 1...180, restSeconds = 5...1800, roundCount = 1...50

        var watch: TimeInterval     // seconds
        var rest: TimeInterval      // seconds
        var rounds: Int

        /// The plan last chosen; 20 minutes, a 20 second rest, three rounds to begin with.
        static func saved(in defaults: UserDefaults = .standard) -> Plan {
            func value(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
                clamp(defaults.object(forKey: key) as? Int ?? fallback, range)
            }
            return Plan(watch: Double(value("focusWatchMinutes", 20, watchMinutes)) * 60,
                        rest: Double(value("focusRestSeconds", 20, restSeconds)),
                        rounds: value("focusRounds", 3, roundCount))
        }

        func save(in defaults: UserDefaults = .standard) {
            defaults.set(Self.clamp(Int(watch / 60), Self.watchMinutes), forKey: "focusWatchMinutes")
            defaults.set(Self.clamp(Int(rest), Self.restSeconds), forKey: "focusRestSeconds")
            defaults.set(Self.clamp(rounds, Self.roundCount), forKey: "focusRounds")
        }

        private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value, range.lowerBound), range.upperBound)
        }
    }

    enum Phase: Equatable { case watching, resting, finished }

    let plan: Plan
    private(set) var phase = Phase.watching
    private(set) var round = 1
    private var ends: TimeInterval
    private var pausedAt: TimeInterval?

    init(plan: Plan, now: TimeInterval) {
        self.plan = plan
        ends = now + plan.watch
    }

    var isPaused: Bool { pausedAt != nil }

    /// Seconds left in the current watch or rest.
    func remaining(at now: TimeInterval) -> TimeInterval {
        phase == .finished ? 0 : max(0, ends - (pausedAt ?? now))
    }

    mutating func pause(at now: TimeInterval) {
        if pausedAt == nil && phase != .finished { pausedAt = now }
    }

    mutating func resume(at now: TimeInterval) {
        guard let since = pausedAt else { return }
        ends += now - since
        pausedAt = nil
    }

    /// Moves on if the current watch or rest is over, and returns the phase just entered.
    /// One step at a time, each timed from now, so a delay never swallows a rest.
    mutating func advance(to now: TimeInterval) -> Phase? {
        guard pausedAt == nil, phase != .finished, now >= ends else { return nil }
        if phase == .resting {
            beginRound(at: now)
        } else if round >= plan.rounds {
            phase = .finished       // no rest after the last round
        } else {
            phase = .resting
            ends = now + plan.rest
        }
        return phase
    }

    /// Ends a rest early.
    mutating func skipRest(at now: TimeInterval) -> Phase? {
        guard phase == .resting else { return nil }
        pausedAt = nil
        beginRound(at: now)
        return phase
    }

    private mutating func beginRound(at now: TimeInterval) {
        round += 1
        phase = .watching
        ends = now + plan.watch
    }
}
