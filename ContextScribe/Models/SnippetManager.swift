import Foundation

// MARK: - Snippet Model

public struct Snippet: Codable, Identifiable, Equatable {
    public let id: UUID
    public var key: String
    public var content: String
    public var createdAt: Date

    public init(id: UUID = UUID(), key: String, content: String, createdAt: Date = Date()) {
        self.id = id
        self.key = key
        self.content = content
        self.createdAt = createdAt
    }
}

// MARK: - Snippet Manager

public class SnippetManager: ObservableObject, Codable {
    @Published public var snippets: [Snippet] = []

    private let userDefaultsKey = "snippetConfigurations"

    // MARK: - Initialization

    public init(snippets: [Snippet] = []) {
        self.snippets = snippets
    }

    // MARK: - Codable Conformance

    enum CodingKeys: String, CodingKey {
        case snippets
    }

    required public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        snippets = try container.decode([Snippet].self, forKey: .snippets)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(snippets, forKey: .snippets)
    }

    // MARK: - Snippet Management

    /// Add a new snippet
    public func addSnippet(_ snippet: Snippet) {
        // Check if snippet with same key already exists and update it
        if let existingIndex = snippets.firstIndex(where: { $0.key.lowercased() == snippet.key.lowercased() }) {
            snippets[existingIndex] = snippet
        } else {
            snippets.append(snippet)
        }
    }

    /// Update an existing snippet
    public func updateSnippet(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        }
    }

    /// Delete a snippet by ID
    public func deleteSnippet(id: UUID) {
        snippets.removeAll { $0.id == id }
    }

    /// Delete snippets at offsets
    public func deleteSnippets(at offsets: IndexSet) {
        snippets.remove(atOffsets: offsets)
    }

    /// Clear all snippets
    public func removeAll() {
        snippets.removeAll()
    }

    // MARK: - Contextual Matching

    /// Find a snippet using contextual matching (not algorithmic fuzzy matching)
    /// Matches if the connection makes sense and is obvious
    /// - Parameter spokenText: The text the user spoke (e.g., "calendar link")
    /// - Returns: The matched snippet, if any
    public func findSnippet(for spokenText: String) -> Snippet? {
        let normalized = spokenText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Exact match (case-insensitive)
        if let exact = snippets.first(where: { $0.key.lowercased() == normalized }) {
            return exact
        }

        // 2. Contextual match: check if all words in the key appear in the spoken text
        // This allows "calendar link" to match "cal link" (both contain "link", and "cal" is in "calendar")
        // Empty tokens (e.g. from double spaces) are dropped so they can't spuriously match:
        // an empty string is a substring of anything, which would make `allSatisfy` over-match.
        let normalizedWords = Set(normalized.components(separatedBy: .whitespaces).filter { !$0.isEmpty })

        // Nothing meaningful to match against.
        guard !normalizedWords.isEmpty else { return nil }

        let contextualMatch = snippets.first { snippet in
            let keyLower = snippet.key.lowercased()
            let keyWords = Set(keyLower.components(separatedBy: .whitespaces).filter { !$0.isEmpty })

            // A key with no real words must not match arbitrary input.
            guard !keyWords.isEmpty else { return false }

            // Check if all key words are found in spoken text (either exact or as substring)
            let allKeyWordsMatched = keyWords.allSatisfy { keyWord in
                normalizedWords.contains(where: { spokenWord in
                    spokenWord == keyWord || spokenWord.contains(keyWord) || keyWord.contains(spokenWord)
                })
            }

            return allKeyWordsMatched
        }

        return contextualMatch
    }

    // MARK: - Formatting

    /// Format snippets for system prompt injection
    public func toPromptString() -> String? {
        guard !snippets.isEmpty else { return nil }

        let snippetList = snippets.map { snippet in
            // Truncate content for prompt to avoid token bloat
            let truncatedContent = snippet.content.count > 100
                ? snippet.content.prefix(100) + "..."
                : snippet.content
            return "\"\(snippet.key)\": \"\(truncatedContent)\""
        }.joined(separator: "\n")

        return snippetList
    }

    // MARK: - Persistence

    /// Save snippets to UserDefaults
    public func save() {
        let defaults = UserDefaults.standard
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(self)
            defaults.set(data, forKey: userDefaultsKey)
        } catch {
            print("Failed to save snippets: \(error)")
        }
    }

    /// Load snippets from UserDefaults
    public func load() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: userDefaultsKey) else {
            return
        }

        do {
            let decoder = JSONDecoder()
            let loaded = try decoder.decode(SnippetManager.self, from: data)
            self.snippets = loaded.snippets
        } catch {
            print("Failed to load snippets: \(error)")
        }
    }

    // MARK: - Suggested Snippets

    /// Provide suggested snippets to help users get started
    public static func suggestedSnippets() -> [Snippet] {
        return [
            // Professional contact info
            Snippet(
                key: "email",
                content: "your.email@example.com",
                createdAt: Date()
            ),
            Snippet(
                key: "phone",
                content: "+1 (555) 123-4567",
                createdAt: Date()
            ),
            Snippet(
                key: "email sig",
                content: "Best regards,\n[Your Name]\n[Your Title]\n[Your Company]\n[Your Phone]\n[Your Email]",
                createdAt: Date()
            ),

            // Meeting links
            Snippet(
                key: "zoom link",
                content: "https://zoom.us/j/your-meeting-id",
                createdAt: Date()
            ),
            Snippet(
                key: "teams link",
                content: "https://teams.microsoft.com/l/meetup-join/your-meeting-id",
                createdAt: Date()
            ),
            Snippet(
                key: "cal link",
                content: "https://cal.com/your-username",
                createdAt: Date()
            ),
            Snippet(
                key: "meet link",
                content: "https://meet.google.com/your-meeting-id",
                createdAt: Date()
            ),

            // Code snippets
            Snippet(
                key: "func",
                content: "func functionName() {\n    // TODO: Implement\n}",
                createdAt: Date()
            ),
            Snippet(
                key: "class",
                content: "class ClassName {\n    // Properties and methods\n}",
                createdAt: Date()
            ),
            Snippet(
                key: "todo",
                content: "// TODO: ",
                createdAt: Date()
            ),
            Snippet(
                key: "fixme",
                content: "// FIXME: ",
                createdAt: Date()
            ),

            // Common responses
            Snippet(
                key: "thanks",
                content: "Thank you for your message. I'll get back to you shortly.",
                createdAt: Date()
            ),
            Snippet(
                key: "confirm",
                content: "Confirmed. I'll attend the meeting.",
                createdAt: Date()
            ),
            Snippet(
                key: "out of office",
                content: "I am currently out of the office with limited access to email. I will respond upon my return.",
                createdAt: Date()
            ),

            // Address
            Snippet(
                key: "address",
                content: "123 Main Street\nAnytown, ST 12345\nUnited States",
                createdAt: Date()
            ),

            // Social/Professional
            Snippet(
                key: "linkedin",
                content: "https://linkedin.com/in/your-profile",
                createdAt: Date()
            ),
            Snippet(
                key: "portfolio",
                content: "https://your-portfolio-website.com",
                createdAt: Date()
            )
        ]
    }
}
