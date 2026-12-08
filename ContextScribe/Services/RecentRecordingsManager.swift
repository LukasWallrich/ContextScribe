import Foundation
import AppKit

/// Represents a single recording with metadata
public struct RecentRecording: Codable, Identifiable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public let modeName: String
    public let preview: String
    public let audioFilePath: String?

    /// Whether this recording represents a failed transcription with a saved audio file.
    public var isFailed: Bool {
        audioFilePath != nil
    }

    public init(text: String, modeName: String, audioFilePath: String? = nil) {
        self.id = UUID()
        self.text = text
        self.timestamp = Date()
        self.modeName = modeName
        self.audioFilePath = audioFilePath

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
    ///   - audioFilePath: Path to saved audio file (for failed recordings that can be retried)
    public func addRecording(text: String, modeName: String, audioFilePath: String? = nil) {
        // Don't cache empty recordings (unless it's a failed recording with audio)
        guard audioFilePath != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        // One entry per audio file: a retry that fails again replaces its old entry, so evicting
        // or removing one entry can never delete audio another entry still points to.
        if let audioFilePath {
            recordings.removeAll { $0.audioFilePath == audioFilePath }
        }

        let recording = RecentRecording(text: text, modeName: modeName, audioFilePath: audioFilePath)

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
        for recording in recordings {
            deleteAudioFileIfNeeded(recording)
        }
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
            let removed = Array(recordings.suffix(from: maxRecordings))
            recordings = Array(recordings.prefix(maxRecordings))

            // Clean up audio files from removed recordings
            for recording in removed {
                deleteAudioFileIfNeeded(recording)
            }
        }
    }

    /// Removes the audio file associated with a recording, if any.
    private func deleteAudioFileIfNeeded(_ recording: RecentRecording) {
        guard let path = recording.audioFilePath else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Removes the entries for an audio file without deleting the file (a retry is about to read it).
    public func removeRecordings(withAudioPath path: String) {
        let before = recordings.count
        recordings.removeAll { $0.audioFilePath == path }
        guard recordings.count != before else { return }
        saveRecordings()
        onRecordingsChanged?(recordings)
    }

    /// Removes a specific recording by ID and deletes its audio file.
    public func removeRecording(_ id: UUID) {
        if let index = recordings.firstIndex(where: { $0.id == id }) {
            let recording = recordings.remove(at: index)
            deleteAudioFileIfNeeded(recording)
            saveRecordings()
            onRecordingsChanged?(recordings)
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
