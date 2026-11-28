import CoreGraphics
import Foundation
import Vision

/// Reads subtitles that are part of the picture: takes frames from the video, recognises the
/// text inside a chosen area with the Vision framework, and saves it as a subtitle file.
final class BurnedSubtitleExtractor: SubtitleJob {
    private static let framesPerSecond = 5

    private struct Frame {
        let width: Int, height: Int
        let pixels: Data               // 8-bit grey

        /// The bright pixels, where white or yellow subtitle text shows up.
        var brightMask: [Bool] { pixels.map { $0 > 200 } }
    }

    private let area: CGRect           // fractions of the picture, from the top left
    private let duration: Double       // seconds, for progress

    init(area: CGRect, duration: Double) {
        self.area = area
        self.duration = duration
    }

    override func run(video: URL, report: @escaping Report) throws -> URL {
        guard let ffmpeg = MediaTools.find("ffmpeg") else { throw Failure(MediaTools.installHint) }
        report("Reading the subtitles in the picture…", 0)
        let duration = self.duration > 0 ? self.duration : MediaTools.duration(of: video)

        let process = Process(), output = Pipe()
        process.executableURL = ffmpeg
        process.arguments = ["-nostdin", "-v", "error", "-i", video.path, "-map", "0:v:0",
                             // round=up: frame k shows the picture as it is at k / framesPerSecond.
                             "-vf", "fps=\(Self.framesPerSecond):round=up," + Self.filter(area),
                             "-pix_fmt", "gray", "-c:v", "pgm", "-f", "image2pipe", "-"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        // Recognition is the slow part, so several frames are read at once.
        let group = DispatchGroup(), slots = DispatchSemaphore(value: 4), lock = NSLock()
        var recognised: [Int: String] = [:]
        var sources: [Int] = []          // for every frame, the frame whose text it shows
        var latest = ""
        var previousMask: [Bool] = []
        var finished: [String] = []      // texts of the leading frames that have all been read
        var published = Date.distantPast
        let step = Int64(1000 / Self.framesPerSecond)

        // Shows the lines found so far. Recognition finishes out of order, so only the
        // unbroken run of frames from the start is used, minus the line still on screen.
        func publishProgress() {
            lock.lock()
            while finished.count < sources.count, let text = recognised[sources[finished.count]] {
                finished.append(text)
            }
            lock.unlock()
            let settled = Int64(finished.count) * step - 1000
            publish(SubtitleFile.lines(fromFrames: finished, step: step).filter { $0.end <= settled })
        }

        try launch(process, failure: "The picture could not be read from this video.") {
            var buffer = Data()
            while true {
                let data = output.fileHandleForReading.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let frame = Self.takeFrame(from: &buffer) {
                    autoreleasepool {
                        let i = sources.count
                        let mask = frame.brightMask
                        // Read again only when the text seems to have changed, and once a second
                        // regardless, for subtitles that are not bright.
                        if let last = sources.last, i - last < Self.framesPerSecond,
                           !Self.differs(mask, previousMask) {
                            sources.append(last)
                        } else {
                            sources.append(i)
                            previousMask = mask
                            slots.wait()
                            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                                let text = Self.recognise(frame)
                                lock.lock()
                                recognised[i] = text
                                if !text.isEmpty { latest = text }
                                lock.unlock()
                                slots.signal()
                            }
                        }
                        if Date().timeIntervalSince(published) > 1.5 {
                            published = Date()
                            publishProgress()
                        }
                        if i % 25 == 0 {
                            lock.lock()
                            let shown = latest
                            lock.unlock()
                            let done = Double(i) / Double(Self.framesPerSecond)
                            report("Reading the subtitles in the picture… \(shown)",
                                   duration > 0 ? min(1, done / duration) : nil)
                        }
                    }
                }
            }
            return ""
        }
        group.wait()
        try checkCancelled()

        let texts = sources.map { recognised[$0] ?? "" }
        let lines = SubtitleFile.lines(fromFrames: texts, step: step)
        guard !lines.isEmpty else {
            throw Failure("No Chinese text was found in the box. Draw it around the subtitles and try again.")
        }
        return try save(SubtitleFile.subRip(lines), for: video, tag: SubtitleFiles.pictureTag)
    }

    /// The text inside the area at one moment, to check where the box is.
    static func preview(video: URL, seconds: Double, area: CGRect) -> String? {
        guard let ffmpeg = MediaTools.find("ffmpeg"),
              var data = MediaTools.output(ffmpeg, [
                  "-nostdin", "-v", "error", "-ss", String(format: "%.3f", seconds), "-i", video.path,
                  "-map", "0:v:0", "-frames:v", "1", "-vf", filter(area),
                  "-pix_fmt", "gray", "-c:v", "pgm", "-f", "image2pipe", "-",
              ]),
              let frame = takeFrame(from: &data) else { return nil }
        return recognise(frame)
    }

    /// Crops to the area, makes pixels square, and enlarges small text.
    private static func filter(_ area: CGRect) -> String {
        let crop = String(format: "crop=w=iw*%.4f:h=ih*%.4f:x=iw*%.4f:y=ih*%.4f",
                          area.width, area.height, area.minX, area.minY)
        let zoom = "if(lt(ih,150),2,1)"
        return crop + ",scale=w='trunc(iw*if(gt(sar,0),sar,1)*\(zoom))':h='ih*\(zoom)':flags=bicubic"
    }

    /// Removes one PGM image ("P5\nWIDTH HEIGHT\n255\n" and the pixels) from the front of the buffer.
    private static func takeFrame(from buffer: inout Data) -> Frame? {
        let header = buffer.prefix(32).split(separator: UInt8(ascii: "\n"), maxSplits: 3,
                                              omittingEmptySubsequences: false)
        guard header.count == 4 else { return nil }
        let size = String(decoding: header[1], as: UTF8.self).split(separator: " ").compactMap { Int($0) }
        guard size.count == 2 else { return nil }
        let start = header[3].startIndex, length = size[0] * size[1]
        guard buffer.endIndex - start >= length else { return nil }
        let frame = Frame(width: size[0], height: size[1], pixels: Data(buffer[start..<(start + length)]))
        buffer = Data(buffer[(start + length)...])
        return frame
    }

    private static func differs(_ a: [Bool], _ b: [Bool]) -> Bool {
        guard a.count == b.count else { return true }
        var changed = 0, bright = 0, previous = 0
        for i in a.indices {
            if a[i] != b[i] { changed += 1 }
            if a[i] { bright += 1 }
            if b[i] { previous += 1 }
        }
        return changed > 30 + max(bright, previous) * 15 / 100
    }

    private static func recognise(_ frame: Frame) -> String {
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: frame.width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        // Top line first (Vision measures from the bottom). Low confidence is usually scenery or logos.
        return (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { found -> String? in
                guard let best = found.topCandidates(1).first, best.confidence > 0.4 else { return nil }
                let text = best.string.trimmingCharacters(in: .whitespaces)
                let keep = SubtitleFile.isChineseLine(text)
                    && !SubtitleFile.isEdgeScrap(text, centre: Double(found.boundingBox.midX))
                return keep ? text : nil
            }
            .joined(separator: " ")
    }
}
