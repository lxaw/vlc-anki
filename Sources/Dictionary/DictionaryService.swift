import Foundation

/// Owns the dictionaries. All access happens on one background queue.
final class DictionaryService {
    private let queue = DispatchQueue(label: "dictionary", qos: .userInitiated)
    private var loaded: Result<ChineseDictionary, Error>?
    private var chinese: ChineseDefinitions?

    init() {
        queue.async { _ = self.dictionary() }
    }

    private func dictionary() -> Result<ChineseDictionary, Error> {
        if let loaded = loaded { return loaded }
        let result = Result {
            try ChineseDictionary(cedict: Self.resource("cedict_ts", "u8"),
                                  frequencies: Self.resource("frequency", "txt"))
        }
        loaded = result
        return result
    }

    /// The Chinese-Chinese dictionary, loaded on first use. Call only from inside `perform`.
    func chineseDefinitions() throws -> ChineseDefinitions {
        if let chinese = chinese { return chinese }
        let loaded = try ChineseDefinitions(url: Self.resource("chinese", "tsv"))
        chinese = loaded
        return loaded
    }

    /// Runs `work` in the background and delivers its result on the main thread.
    func perform<T>(_ work: @escaping (ChineseDictionary) throws -> T,
                    completion: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = self.dictionary().flatMap { dictionary in Result { try work(dictionary) } }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func resource(_ name: String, _ type: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: type) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).\(type)"])
        }
        return url
    }
}
