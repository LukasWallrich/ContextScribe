import Foundation

public struct CustomVocabularyManager: Codable {
    public var words: Set<String>

    private let userDefaultsKey = "customVocabulary"

    // Exclude userDefaultsKey from Codable
    private enum CodingKeys: String, CodingKey {
        case words
    }

    public init(words: Set<String> = []) {
        self.words = words
    }

    // MARK: - Word Management

    /// Add words from input string, parsing common separators
    public mutating func addWords(_ input: String) {
        let separators = CharacterSet(charactersIn: ",;\n\t")
        let newWords = input.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        words.formUnion(newWords)
    }

    /// Remove a specific word from the vocabulary
    public mutating func removeWord(_ word: String) {
        words.remove(word)
    }

    /// Clear all words
    public mutating func removeAll() {
        words.removeAll()
    }

    // MARK: - Formatting

    /// Format vocabulary for system prompt injection
    public func toPromptString() -> String? {
        guard !words.isEmpty else { return nil }
        let sortedWords = words.sorted(by: { $0.lowercased() < $1.lowercased() })
        return "**Custom Vocabulary (for disambiguation):** \(sortedWords.joined(separator: ", "))"
    }

    // MARK: - Persistence

    /// Save vocabulary to UserDefaults
    public func save() {
        let defaults = UserDefaults.standard
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(self)
            defaults.set(data, forKey: userDefaultsKey)
        } catch {
            print("Failed to save custom vocabulary: \(error)")
        }
    }

    /// Load vocabulary from UserDefaults
    public static func load() -> CustomVocabularyManager {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: "customVocabulary") else {
            return CustomVocabularyManager()
        }

        do {
            let decoder = JSONDecoder()
            return try decoder.decode(CustomVocabularyManager.self, from: data)
        } catch {
            print("Failed to load custom vocabulary: \(error)")
            return CustomVocabularyManager()
        }
    }
}
