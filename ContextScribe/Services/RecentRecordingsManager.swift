import Foundation
import AppKit

/// Represents a single recording with metadata
public struct RecentRecording: Codable, Identifiable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public let modeName: String
    public let preview: String

    public init(text: String, modeName: String) {
        self.id = UUID()
        self.text = text
        self.timestamp = Date()
        self.modeName = modeName

        // Create a preview (first 50 characters)
        let maxPreviewLength = 50
        if text.count > maxPreviewLength {
            let endIndex = text.index(text.startIndex, offsetBy: maxPreviewLength)
            self.preview = String(text[..<endIndex]) + "..."
        } else {
            self.preview = text
        }
    }
}

/// Manages recent recordings cache with configurable size
public final class RecentRecordingsManager {

    // MARK: - Singleton

    public static let shared = RecentRecordingsManager()

    // MARK: - Properties

    private let userDefaultsKey = "recentRecordings"
    private let maxRecordingsKey = "maxRecentRecordings"

    /// Maximum number of recordings to cache (default: 3)
    public var maxRecordings: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: maxRecordingsKey)
            return value > 0 ? value : 3
        }
        set {
            UserDefaults.standard.set(newValue, forKey: maxRecordingsKey)
            // Trim if necessary
            trimToMaxRecordings()
        }
    }

    /// Current recordings, ordered by most recent first
    public private(set) var recordings: [RecentRecording] = []

    /// Callback when recordings change
    public var onRecordingsChanged: (([RecentRecording]) -> Void)?

    // MARK: - Initialization

    private init() {
        loadRecordings()
    }

    // MARK: - Public Methods

    /// Adds a new recording to the cache
    /// - Parameters:
    ///   - text: The transcribed/refined text
    ///   - modeName: The mode/profile name used
    public func addRecording(text: String, modeName: String) {
        // Don't cache empty recordings
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let recording = RecentRecording(text: text, modeName: modeName)

        // Add to front of array (most recent first)
        recordings.insert(recording, at: 0)

        // Trim to max size
        trimToMaxRecordings()

        // Save to UserDefaults
        saveRecordings()

        // Notify listeners
        onRecordingsChanged?(recordings)
    }

    /// Clears all cached recordings
    public func clearAllRecordings() {
        recordings.removeAll()
        saveRecordings()
        onRecordingsChanged?(recordings)
    }

    /// Copies a recording to the clipboard
    /// - Parameter id: The ID of the recording to copy
    /// - Returns: true if successful, false otherwise
    public func copyToClipboard(_ id: UUID) -> Bool {
        guard let recording = recordings.first(where: { $0.id == id }) else {
            return false
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(recording.text, forType: .string)

        return true
    }

    // MARK: - Private Methods

    private func trimToMaxRecordings() {
        if recordings.count > maxRecordings {
            recordings = Array(recordings.prefix(maxRecordings))
        }
    }

    private func saveRecordings() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(recordings)
            UserDefaults.standard.set(data, forKey: userDefaultsKey)
        } catch {
            print("Failed to save recent recordings: \(error)")
        }
    }

    private func loadRecordings() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey) else {
            recordings = []
            return
        }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            recordings = try decoder.decode([RecentRecording].self, from: data)

            // Ensure we respect current max size
            trimToMaxRecordings()
        } catch {
            print("Failed to load recent recordings: \(error)")
            recordings = []
        }
    }
}
