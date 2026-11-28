import SwiftUI
import Translation

/// Chinese to English with Apple's translator, which runs on this Mac. macOS only provides it
/// through SwiftUI, so `makeView()` returns an invisible view that must be placed in a window.
final class Translator: ObservableObject {
    private struct Request {
        let text: String
        let completion: (Result<String, Error>) -> Void
    }

    struct Unavailable: LocalizedError {
        let errorDescription: String? = "No translation yet. Download Chinese (Simplified) and English in "
            + "System Settings > General > Language & Region > Translation Languages."
    }

    private static let chinese = Locale.Language(identifier: "zh-Hans")
    private static let english = Locale.Language(identifier: "en")

    @Published fileprivate var configuration: TranslationSession.Configuration?
    private var requests: AsyncStream<Request>.Continuation?
    private var waiting: [Request] = []           // made before the session was ready
    private var askedToDownload = false

    func makeView() -> NSView {
        let view = NSHostingView(rootView: TranslatorView(translator: self))
        view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        return view
    }

    /// Call on the main thread; `completion` is called there too.
    func translate(_ text: String, completion: @escaping (Result<String, Error>) -> Void) {
        let request = Request(text: text, completion: completion)
        if let requests = requests {
            requests.yield(request)
        } else {
            waiting.append(request)
            if configuration == nil { configuration = .init(source: Self.chinese, target: Self.english) }
        }
    }

    /// Answers requests for as long as the session lives.
    fileprivate func serve(_ session: TranslationSession) async {
        let (stream, continuation) = AsyncStream<Request>.makeStream()
        await MainActor.run {
            self.requests = continuation
            self.waiting.forEach { continuation.yield($0) }
            self.waiting = []
        }
        for await request in stream {
            let result: Result<String, Error>
            do {
                let status = await LanguageAvailability().status(from: Self.chinese, to: Self.english)
                if status != .installed {
                    // macOS shows its download prompt. Ask once per launch, not once per card.
                    if askedToDownload { throw Unavailable() }
                    askedToDownload = true
                    try await session.prepareTranslation()
                }
                result = .success(try await session.translate(request.text).targetText)
            } catch {
                result = .failure(Unavailable())
            }
            await MainActor.run { request.completion(result) }
        }
    }
}

private struct TranslatorView: View {
    @ObservedObject var translator: Translator

    var body: some View {
        Color.clear.translationTask(translator.configuration) { session in
            await translator.serve(session)
        }
    }
}
