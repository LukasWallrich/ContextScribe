import XCTest
@testable import ContextScribe

final class VocabularySnippetsTests: XCTestCase {

    // MARK: - CustomVocabularyManager Tests

    func testAddWordsCommaSeparated() {
        var manager = CustomVocabularyManager()
        manager.addWords("BMW, PostgreSQL, API")

        XCTAssertEqual(manager.words.count, 3)
        XCTAssertTrue(manager.words.contains("BMW"))
        XCTAssertTrue(manager.words.contains("PostgreSQL"))
        XCTAssertTrue(manager.words.contains("API"))
    }

    func testAddWordsSemicolonSeparated() {
        var manager = CustomVocabularyManager()
        manager.addWords("macOS;iOS;tvOS")

        XCTAssertEqual(manager.words.count, 3)
        XCTAssertTrue(manager.words.contains("macOS"))
        XCTAssertTrue(manager.words.contains("iOS"))
        XCTAssertTrue(manager.words.contains("tvOS"))
    }

    func testAddWordsNewlineSeparated() {
        var manager = CustomVocabularyManager()
        manager.addWords("Swift\nPython\nRust")

        XCTAssertEqual(manager.words.count, 3)
        XCTAssertTrue(manager.words.contains("Swift"))
        XCTAssertTrue(manager.words.contains("Python"))
        XCTAssertTrue(manager.words.contains("Rust"))
    }

    func testAddWordsMixedSeparators() {
        var manager = CustomVocabularyManager()
        manager.addWords("React, Vue; Angular\nSvelte")

        XCTAssertEqual(manager.words.count, 4)
        XCTAssertTrue(manager.words.contains("React"))
        XCTAssertTrue(manager.words.contains("Vue"))
        XCTAssertTrue(manager.words.contains("Angular"))
        XCTAssertTrue(manager.words.contains("Svelte"))
    }

    func testAddWordsTrimsWhitespace() {
        var manager = CustomVocabularyManager()
        manager.addWords("  BMW  ,  API  ,  macOS  ")

        XCTAssertEqual(manager.words.count, 3)
        XCTAssertTrue(manager.words.contains("BMW"))
        XCTAssertTrue(manager.words.contains("API"))
        XCTAssertTrue(manager.words.contains("macOS"))
    }

    func testAddWordsIgnoresEmptyStrings() {
        var manager = CustomVocabularyManager()
        manager.addWords("BMW,,,,API")

        XCTAssertEqual(manager.words.count, 2)
        XCTAssertTrue(manager.words.contains("BMW"))
        XCTAssertTrue(manager.words.contains("API"))
    }

    func testRemoveWord() {
        var manager = CustomVocabularyManager()
        manager.addWords("BMW, API, macOS")
        manager.removeWord("API")

        XCTAssertEqual(manager.words.count, 2)
        XCTAssertTrue(manager.words.contains("BMW"))
        XCTAssertTrue(manager.words.contains("macOS"))
        XCTAssertFalse(manager.words.contains("API"))
    }

    func testRemoveAllWords() {
        var manager = CustomVocabularyManager()
        manager.addWords("BMW, API, macOS")
        manager.removeAll()

        XCTAssertEqual(manager.words.count, 0)
    }

    func testToPromptStringWithWords() {
        var manager = CustomVocabularyManager()
        manager.addWords("BMW, API, macOS")

        let promptString = manager.toPromptString()
        XCTAssertNotNil(promptString)
        XCTAssertEqual(promptString, "API, BMW, macOS")
        XCTAssertTrue(promptString!.contains("BMW"))
        XCTAssertTrue(promptString!.contains("API"))
        XCTAssertTrue(promptString!.contains("macOS"))
    }

    func testVocabularyToPromptStringEmpty() {
        let manager = CustomVocabularyManager()
        let promptString = manager.toPromptString()

        XCTAssertNil(promptString)
    }

    // MARK: - SnippetManager Tests

    func testAddSnippet() {
        let manager = SnippetManager()
        let snippet = Snippet(key: "email", content: "test@example.com")
        manager.addSnippet(snippet)

        XCTAssertEqual(manager.snippets.count, 1)
        XCTAssertEqual(manager.snippets.first?.key, "email")
        XCTAssertEqual(manager.snippets.first?.content, "test@example.com")
    }

    func testUpdateSnippet() {
        let manager = SnippetManager()
        let snippet = Snippet(key: "email", content: "old@example.com")
        manager.addSnippet(snippet)

        let updatedSnippet = Snippet(
            id: snippet.id,
            key: "email",
            content: "new@example.com",
            createdAt: snippet.createdAt
        )
        manager.updateSnippet(updatedSnippet)

        XCTAssertEqual(manager.snippets.count, 1)
        XCTAssertEqual(manager.snippets.first?.content, "new@example.com")
    }

    func testDeleteSnippet() {
        let manager = SnippetManager()
        let snippet1 = Snippet(key: "email", content: "test@example.com")
        let snippet2 = Snippet(key: "phone", content: "555-1234")
        manager.addSnippet(snippet1)
        manager.addSnippet(snippet2)

        manager.deleteSnippet(id: snippet1.id)

        XCTAssertEqual(manager.snippets.count, 1)
        XCTAssertEqual(manager.snippets.first?.key, "phone")
    }

    func testRemoveAllSnippets() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "email", content: "test@example.com"))
        manager.addSnippet(Snippet(key: "phone", content: "555-1234"))
        manager.removeAll()

        XCTAssertEqual(manager.snippets.count, 0)
    }

    func testFindSnippetExactMatch() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "cal link", content: "https://cal.com/user"))

        let found = manager.findSnippet(for: "cal link")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.content, "https://cal.com/user")
    }

    func testFindSnippetExactMatchCaseInsensitive() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "cal link", content: "https://cal.com/user"))

        let found = manager.findSnippet(for: "CAL LINK")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.content, "https://cal.com/user")
    }

    func testFindSnippetContextualMatch() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "cal link", content: "https://cal.com/user"))

        // "calendar link" should match "cal link" contextually
        let found = manager.findSnippet(for: "calendar link")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.content, "https://cal.com/user")
    }

    func testFindSnippetNoMatchWhenTooFarOff() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "cal link", content: "https://cal.com/user"))

        // "email" should not match "cal link"
        let found = manager.findSnippet(for: "email")
        XCTAssertNil(found)
    }

    func testToPromptStringWithSnippets() {
        let manager = SnippetManager()
        manager.addSnippet(Snippet(key: "email", content: "test@example.com"))
        manager.addSnippet(Snippet(key: "phone", content: "555-1234"))

        let promptString = manager.toPromptString()
        XCTAssertNotNil(promptString)
        XCTAssertTrue(promptString!.contains("email"))
        XCTAssertTrue(promptString!.contains("test@example.com"))
        XCTAssertTrue(promptString!.contains("phone"))
        XCTAssertTrue(promptString!.contains("555-1234"))
    }

    func testSnippetToPromptStringEmpty() {
        let manager = SnippetManager()
        let promptString = manager.toPromptString()

        XCTAssertNil(promptString)
    }

    func testToPromptStringKeepsLongContent() {
        let manager = SnippetManager()
        let longContent = String(repeating: "a", count: 200)
        manager.addSnippet(Snippet(key: "long", content: longContent))

        let promptString = manager.toPromptString()
        XCTAssertNotNil(promptString)
        // The model expands snippets, so it must see the whole content.
        XCTAssertTrue(promptString!.contains(longContent))
    }

    func testSuggestedSnippets() {
        let suggested = SnippetManager.suggestedSnippets()

        XCTAssertGreaterThan(suggested.count, 0)
        XCTAssertTrue(suggested.contains(where: { $0.key == "email" }))
        XCTAssertTrue(suggested.contains(where: { $0.key == "phone" }))
        XCTAssertTrue(suggested.contains(where: { $0.key == "cal link" }))
    }

    // MARK: - Persistence Tests

    func testVocabularyPersistence() {
        // Save vocabulary
        var manager1 = CustomVocabularyManager()
        manager1.addWords("BMW, API, macOS")
        manager1.save()

        // Load in new instance
        let manager2 = CustomVocabularyManager.load()

        XCTAssertEqual(manager2.words.count, 3)
        XCTAssertTrue(manager2.words.contains("BMW"))
        XCTAssertTrue(manager2.words.contains("API"))
        XCTAssertTrue(manager2.words.contains("macOS"))

        // Clean up
        var cleanManager = CustomVocabularyManager()
        cleanManager.removeAll()
        cleanManager.save()
    }

    func testSnippetPersistence() {
        // Save snippets
        let manager1 = SnippetManager()
        manager1.addSnippet(Snippet(key: "email", content: "test@example.com"))
        manager1.addSnippet(Snippet(key: "phone", content: "555-1234"))
        manager1.save()

        // Load in new instance
        let manager2 = SnippetManager()
        manager2.load()

        XCTAssertEqual(manager2.snippets.count, 2)
        XCTAssertTrue(manager2.snippets.contains(where: { $0.key == "email" }))
        XCTAssertTrue(manager2.snippets.contains(where: { $0.key == "phone" }))

        // Clean up
        manager2.removeAll()
        manager2.save()
    }

    // MARK: - Edge Cases

    func testVocabularyWithSpecialCharacters() {
        var manager = CustomVocabularyManager()
        manager.addWords("Mc Donald's, O'Reilly, café")

        XCTAssertEqual(manager.words.count, 3)
        XCTAssertTrue(manager.words.contains("Mc Donald's"))
        XCTAssertTrue(manager.words.contains("O'Reilly"))
        XCTAssertTrue(manager.words.contains("café"))
    }

    func testSnippetWithNewlinesInContent() {
        let manager = SnippetManager()
        let multilineContent = "Line 1\nLine 2\nLine 3"
        manager.addSnippet(Snippet(key: "multiline", content: multilineContent))

        let found = manager.findSnippet(for: "multiline")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.content, multilineContent)
    }

    func testSnippetWithQuotesInContent() {
        let manager = SnippetManager()
        let contentWithQuotes = "She said \"Hello\" to me"
        manager.addSnippet(Snippet(key: "quote", content: contentWithQuotes))

        let found = manager.findSnippet(for: "quote")
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.content, contentWithQuotes)
    }
}
