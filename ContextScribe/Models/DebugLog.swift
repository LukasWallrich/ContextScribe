import Foundation

/// Debug log entry for troubleshooting
public struct DebugLog: Identifiable, Codable {
    public let id: UUID
    public let timestamp: Date
    public let event: String
    public let details: [String: String]
    public let duration: TimeInterval?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        event: String,
        details: [String: String] = [:],
        duration: TimeInterval? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.event = event
        self.details = details
        self.duration = duration
    }

    /// Format timestamp for display
    public var formattedTimestamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: timestamp)
    }

    /// Format duration for display
    public var formattedDuration: String? {
        guard let duration = duration else { return nil }
        return String(format: "%.2fs", duration)
    }
}
