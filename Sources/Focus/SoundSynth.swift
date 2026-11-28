import Foundation

/// Makes the background sounds from nothing, so no recordings have to be shipped or licensed.
/// Each is a loop whose end runs straight into its beginning.
enum SoundSynth {
    static let sampleRate = 44_100.0

    struct Loop {
        var left: [Float]
        var right: [Float]
        var count: Int { left.count }

        fileprivate init(count: Int) {
            left = [Float](repeating: 0, count: count)
            right = left
        }

        fileprivate init(left: [Float], right: [Float]) {
            self.left = left
            self.right = right
        }

        /// Adds a short sound starting at `start`; whatever runs past the end wraps round.
        /// `pan` runs from 0 (left) to 1 (right).
        fileprivate mutating func add(at start: Int, length: Int, pan: Float = 0.5, _ sample: (Int) -> Float) {
            let leftGain = cos(pan * .pi / 2), rightGain = sin(pan * .pi / 2)
            for i in 0..<length {
                let value = sample(i), at = (start + i) % count
                left[at] += value * leftGain
                right[at] += value * rightGain
            }
        }
    }

    // MARK: - Water

    static func stream() -> Loop {
        let count = seconds(40)
        func channel(_ seed: UInt64) -> [Float] {
            var random = Random(seed)
            var body = LowPass(700), floor = LowPass(120), air = LowPass(6000), airFloor = LowPass(2500)
            // Resonances that wander in pitch and strength make the gurgle.
            var voices = (0..<5).map { _ in Gurgle(random: &random) }
            return seamless(count) { _ in
                let noise = random.signed()
                let low = body.run(noise)
                var value = (low - floor.run(low)) * 0.55
                let high = air.run(random.signed())
                value += (high - airFloor.run(high)) * 0.07
                for v in voices.indices { value += voices[v].next(&random) }
                return value
            }
        }
        var loop = Loop(left: channel(11), right: channel(12))
        // Bubbles: short tones that rise in pitch as they die away.
        var random = Random(13)
        for _ in 0..<(count / Int(sampleRate) * 45) {
            let pitch = 450 * pow(5, random.unit()), length = seconds(Double(0.012 + 0.045 * random.unit()))
            let rise = 0.25 + 0.75 * random.unit()
            let strength = 0.025 + 0.25 * pow(random.unit(), 3)
            var phase: Float = 0
            loop.add(at: random.index(count), length: length, pan: random.unit()) { i in
                let t = Float(i) / Float(length)
                phase += 2 * .pi * pitch * (1 + rise * t) / Float(sampleRate)
                return sin(phase) * strength * min(1, t * 12) * exp(-4 * t) * (1 - t)
            }
        }
        return finished(loop)
    }

    // MARK: - Rain

    static func rain() -> Loop {
        let count = seconds(40)
        func channel(_ seed: UInt64) -> [Float] {
            var random = Random(seed)
            var top = LowPass(4800), top2 = LowPass(7000), floor = LowPass(500), rumble = LowPass(220)
            var swell = Wander(from: 0.8, to: 1.15, every: 2...6)
            return seamless(count) { _ in
                let noise = random.signed()
                let hiss = top2.run(top.run(noise))
                return ((hiss - floor.run(hiss)) * 0.55 + rumble.run(random.signed()) * 0.5) * swell.next(&random)
            }
        }
        var loop = Loop(left: channel(21), right: channel(22))
        var random = Random(23)
        // Many small drops...
        for _ in 0..<(count / Int(sampleRate) * 260) {
            let length = seconds(Double(0.001 + 0.004 * random.unit())), strength = 0.03 + 0.4 * pow(random.unit(), 4)
            var soften = LowPass(1500 + 5000 * random.unit())
            var noise = Random(random.next())
            loop.add(at: random.index(count), length: length, pan: random.unit()) { i in
                soften.run(noise.signed()) * strength * exp(-4 * Float(i) / Float(length))
            }
        }
        // ...and now and then a nearer one that rings.
        for _ in 0..<(count / Int(sampleRate) * 5) {
            let pitch = 900 * pow(3.5, random.unit()), length = seconds(Double(0.012 + 0.018 * random.unit()))
            let strength = 0.02 + 0.08 * pow(random.unit(), 2)
            loop.add(at: random.index(count), length: length, pan: random.unit()) { i in
                let t = Float(i) / Float(length)
                return sin(2 * .pi * pitch * Float(i) / Float(sampleRate)) * strength
                    * min(1, t * 20) * exp(-5 * t) * (1 - t)
            }
        }
        return finished(loop)
    }

    // MARK: - Brown noise

    static func brownNoise() -> Loop {
        let count = seconds(30)
        func channel(_ seed: UInt64) -> [Float] {
            var random = Random(seed)
            var integrate = LowPass(80), offset = LowPass(18), smooth = LowPass(2500)
            return seamless(count) { _ in
                let low = integrate.run(random.signed())
                return smooth.run(low - offset.run(low))
            }
        }
        return finished(Loop(left: channel(31), right: channel(32)))
    }

    // MARK: - Lo-fi beat

    private struct Chord {
        let bass: Int
        let notes: [Int]        // MIDI note numbers
    }

    /// Sixteen bars of soft keys, bass and a swung beat, under the crackle of an old record.
    static func lofi() -> Loop {
        let beat = 60.0 / 75, bar = beat * 4, bars = 16
        let count = seconds(bar * Double(bars))
        let dm9 = Chord(bass: 38, notes: [53, 57, 60, 64]), g13 = Chord(bass: 43, notes: [53, 57, 59, 64])
        let cmaj9 = Chord(bass: 36, notes: [52, 55, 59, 62]), am9 = Chord(bass: 33, notes: [55, 59, 60, 64])
        let fmaj9 = Chord(bass: 41, notes: [57, 60, 64, 67]), em7 = Chord(bass: 40, notes: [55, 59, 62, 64])
        let g9sus = Chord(bass: 43, notes: [53, 57, 60, 62])
        let verse = [dm9, g13, cmaj9, am9], bridge = [fmaj9, em7, dm9, g9sus]
        let song = verse + verse + bridge + verse

        var music = Loop(count: count), drums = Loop(count: count)
        var random = Random(41)
        /// Where a moment falls: `at` counts beats within bar number `number`.
        func place(_ number: Int, _ at: Double) -> Int { seconds(Double(number) * bar + at * beat) % count }
        // Slow wavering, as from a worn tape; whole cycles per loop, so the join is smooth.
        let loopSeconds = Float(count) / Float(sampleRate)
        let wow = 2 * Float.pi * (loopSeconds * 0.5).rounded() / loopSeconds

        func keys(_ note: Int, at start: Int, length: Double, strength: Float, pan: Float) {
            let samples = seconds(length), pitch = frequency(note)
            var phase: Float = 0
            music.add(at: start, length: samples, pan: pan) { i in
                let t = Float(i) / Float(sampleRate), whole = Float((start + i) % count) / Float(sampleRate)
                phase += 2 * .pi * pitch * (1 + 0.0028 * sin(wow * whole)) / Float(sampleRate)
                let tone = sin(phase + 1.1 * exp(-t / 0.35) * sin(phase)) + 0.12 * sin(2 * phase) * exp(-t / 0.5)
                let release = min(1, Float(samples - i) / Float(sampleRate) / 0.25)
                return tone * strength * min(1, t / 0.012) * exp(-t / 1.7) * release
            }
        }
        func bass(_ note: Int, at start: Int, length: Double) {
            let samples = seconds(length), pitch = frequency(note)
            music.add(at: start, length: samples) { i in
                let t = Float(i) / Float(sampleRate), angle = 2 * .pi * pitch * t
                let release = min(1, Float(samples - i) / Float(sampleRate) / 0.06)
                return (sin(angle) + 0.35 * sin(2 * angle)) * 0.22 * min(1, t / 0.01) * exp(-t / 1.1) * release
            }
        }
        var kicks: [Int] = []
        func kick(at start: Int, strength: Float) {
            kicks.append(start)
            var phase: Float = 0
            drums.add(at: start, length: seconds(0.35)) { i in
                let t = Float(i) / Float(sampleRate)
                phase += 2 * .pi * (46 + 70 * exp(-t / 0.035)) / Float(sampleRate)
                return sin(phase) * strength * min(1, t / 0.002) * exp(-t / 0.13) * min(1, (0.35 - t) / 0.05)
            }
        }
        func snare(at start: Int, strength: Float) {
            var noise = Random(random.next()), top = LowPass(3800), floor = LowPass(900)
            drums.add(at: start, length: seconds(0.25), pan: 0.54) { i in
                let t = Float(i) / Float(sampleRate), n = top.run(noise.signed())
                let rattle = (n - floor.run(n)) * exp(-t / 0.07)
                let body = sin(2 * .pi * 185 * t) * 0.35 * exp(-t / 0.045)
                return (rattle + body) * strength * min(1, t / 0.001) * min(1, (0.25 - t) / 0.04)
            }
        }
        func hat(at start: Int, strength: Float) {
            var noise = Random(random.next()), floor = LowPass(3800)
            drums.add(at: start, length: seconds(0.08), pan: 0.62) { i in
                let t = Float(i) / Float(sampleRate), n = noise.signed()
                return (n - floor.run(n)) * strength * min(1, t / 0.001) * exp(-t / 0.018)
            }
        }

        for (number, chord) in song.enumerated() {
            for (i, note) in chord.notes.enumerated() {
                let pan = 0.32 + 0.12 * Float(i)
                // Rolled slightly, like fingers landing one after another.
                keys(note, at: place(number, 0) + seconds(0.016 * Double(i)), length: beat * 2.6,
                     strength: 0.145, pan: pan)
                keys(note, at: place(number, 2.62) + seconds(0.012 * Double(i)), length: beat * 1.4,
                     strength: 0.08, pan: pan)
            }
            bass(chord.bass, at: place(number, 0), length: beat * 1.8)
            bass(chord.bass, at: place(number, 2.62), length: beat * 1.1)
            kick(at: place(number, 0), strength: 0.45)
            kick(at: place(number, 2.62), strength: 0.34)
            if number % 4 == 3 { kick(at: place(number, 1.62), strength: 0.2) }
            snare(at: place(number, 1.02), strength: 0.3)
            snare(at: place(number, 3.02), strength: 0.3)
            for eighth in 0..<8 {
                // Every second eighth comes late: the swing.
                let at = Double(eighth / 2) + (eighth % 2 == 0 ? 0 : 0.62)
                hat(at: place(number, at), strength: (eighth % 2 == 0 ? 0.4 : 0.25) * (0.75 + 0.5 * random.unit()))
            }
            // A few high notes in the second and last four bars.
            if number / 4 % 2 == 1 {
                let scale = [67, 69, 72, 74, 76]
                for at in [0.5, 1.62, 3.0] where random.unit() < 0.7 {
                    keys(scale[random.index(scale.count)], at: place(number, at), length: beat * 1.5,
                         strength: 0.055, pan: 0.58)
                }
            }
        }

        // The keys and bass dip under each kick.
        var duck = [Float](repeating: 1, count: count)
        for kick in kicks {
            for i in 0..<seconds(0.4) {
                let t = Float(i) / Float(sampleRate), at = (kick + i) % count
                duck[at] = min(duck[at], 1 - 0.3 * min(1, t / 0.01) * exp(-t / 0.12))
            }
        }
        var mix = Loop(count: count)
        for i in 0..<count {
            mix.left[i] = music.left[i] * duck[i] + drums.left[i]
            mix.right[i] = music.right[i] * duck[i] + drums.right[i]
        }
        mix.left = muffled(mix.left)
        mix.right = muffled(mix.right)

        // The record: faint hiss and scattered ticks.
        var hiss = LowPass(3000), hissFloor = LowPass(400)
        let surface = seamless(count) { _ in
            let n = hiss.run(random.signed())
            return (n - hissFloor.run(n)) * 0.012
        }
        for i in 0..<count {
            mix.left[i] += surface[i]
            mix.right[i] += surface[i]
        }
        for _ in 0..<Int(loopSeconds * 7) {
            let length = seconds(Double(0.0004 + 0.0012 * random.unit())), strength = 0.01 + 0.09 * pow(random.unit(), 5)
            let sign: Float = random.unit() < 0.5 ? -1 : 1
            mix.add(at: random.index(count), length: length, pan: random.unit()) { i in
                sign * strength * exp(-5 * Float(i) / Float(length))
            }
        }
        return finished(mix)
    }

    /// Takes off the top, running once beforehand so the filter's state carries over the join.
    private static func muffled(_ samples: [Float]) -> [Float] {
        var first = LowPass(4200), second = LowPass(5500)
        for sample in samples.suffix(seconds(0.5)) { _ = second.run(first.run(sample)) }
        return samples.map { second.run(first.run($0)) }
    }

    // MARK: - File data

    /// The loop as the contents of a 16-bit stereo WAV file.
    static func wav(_ loop: Loop) -> Data {
        var data = Data(capacity: 44 + loop.count * 4)
        func text(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func number<T: FixedWidthInteger>(_ n: T) { withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(loop.count * 4), rate = UInt32(sampleRate)
        text("RIFF"); number(36 + bytes); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(2))
        number(rate); number(rate * 4); number(UInt16(4)); number(UInt16(16))
        text("data"); number(bytes)
        var samples = [Int16](repeating: 0, count: loop.count * 2)
        for i in 0..<loop.count {
            samples[2 * i] = Int16(max(-1, min(1, loop.left[i])) * 32767).littleEndian
            samples[2 * i + 1] = Int16(max(-1, min(1, loop.right[i])) * 32767).littleEndian
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    // MARK: - Pieces

    private static func seconds(_ s: Double) -> Int { Int((s * sampleRate).rounded()) }
    private static func frequency(_ note: Int) -> Float { 440 * pow(2, Float(note - 69) / 12) }

    /// `count` samples of a continuous noise whose end leads into its beginning: a little more is
    /// made, and the extra is faded into the start.
    private static func seamless(_ count: Int, _ sample: (Int) -> Float) -> [Float] {
        let overlap = seconds(1)
        var samples = (0..<(count + overlap)).map(sample)
        for i in 0..<overlap {
            let angle = Float(i) / Float(overlap) * .pi / 2
            samples[i] = samples[i] * sin(angle) + samples[count + i] * cos(angle)
        }
        samples.removeLast(overlap)
        return samples
    }

    /// Brings every sound to a similar loudness, rounding off any peaks.
    private static func finished(_ loop: Loop) -> Loop {
        var energy = 0.0
        for i in 0..<loop.count { energy += Double(loop.left[i] * loop.left[i] + loop.right[i] * loop.right[i]) }
        let gain = Float(0.1 / max((energy / Double(loop.count * 2)).squareRoot(), 1e-9))
        func shape(_ x: Float) -> Float {
            let y = x * gain, size = abs(y)
            return size <= 0.6 ? y : (y < 0 ? -1 : 1) * (0.6 + 0.35 * tanh((size - 0.6) / 0.35))
        }
        return Loop(left: loop.left.map(shape), right: loop.right.map(shape))
    }

    /// Repeatable random numbers (SplitMix64).
    private struct Random {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }       // 0 ..< 1
        mutating func signed() -> Float { unit() * 2 - 1 }                            // -1 ..< 1
        mutating func index(_ count: Int) -> Int { Int(next() % UInt64(count)) }
    }

    private struct LowPass {
        private let amount: Float
        private var value: Float = 0
        init(_ cutoff: Float) { amount = 1 - exp(-2 * .pi * cutoff / Float(SoundSynth.sampleRate)) }
        mutating func run(_ x: Float) -> Float {
            value += amount * (x - value)
            return value
        }
    }

    /// A value drifting between random targets.
    private struct Wander {
        let low: Float, high: Float
        let every: ClosedRange<Float>       // seconds between new targets
        private var value: Float
        private var step: Float = 0
        private var left = 0

        init(from low: Float, to high: Float, every: ClosedRange<Float>) {
            self.low = low
            self.high = high
            self.every = every
            value = (low + high) / 2
        }

        mutating func next(_ random: inout Random) -> Float {
            if left == 0 {
                let seconds = every.lowerBound + (every.upperBound - every.lowerBound) * random.unit()
                left = max(1, Int(seconds * Float(SoundSynth.sampleRate)))
                step = (low + (high - low) * random.unit() - value) / Float(left)
            }
            left -= 1
            value += step
            return value
        }
    }

    /// Noise through a narrow resonance whose pitch and strength keep changing.
    private struct Gurgle {
        private var pitch: Wander, strength: Wander
        private var low: Float = 0, band: Float = 0
        private var tune: Float = 0
        private var tick = 0

        init(random: inout Random) {
            let base = 280 * pow(4, random.unit())
            pitch = Wander(from: base, to: base * 2.2, every: 0.04...0.22)
            strength = Wander(from: 0, to: 0.2, every: 0.05...0.35)
        }

        mutating func next(_ random: inout Random) -> Float {
            let frequency = pitch.next(&random)
            if tick % 16 == 0 { tune = 2 * sin(.pi * frequency / Float(SoundSynth.sampleRate)) }
            tick += 1
            // A state-variable filter, which stays stable while its pitch moves.
            low += tune * band
            let high = random.signed() - low - 0.14 * band
            band += tune * high
            return band * strength.next(&random)
        }
    }
}
