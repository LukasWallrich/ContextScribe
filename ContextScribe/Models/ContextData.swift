import Foundation

/// Contextual information gathered from the user's environment to enhance dictation refinement
public struct ContextData: Codable, Equatable {
    /// Text currently on the clipboard (truncated to maxContextChars)
    public let clipboardText: String?

    /// Title of the active window
    public let windowTitle: String?

    /// Name of the frontmost application
    public let appName: String?

    /// Bundle identifier of the frontmost application
    public let bundleID: String?

    /// Detected dictation profile based on the active application
    public let profile: DictationProfile

    /// Timestamp when context was gathered
    public let timestamp: Date

    public init(
        clipboardText: String? = nil,
        windowTitle: String? = nil,
        appName: String? = nil,
        bundleID: String? = nil,
        profile: DictationProfile = .standard,
        timestamp: Date = Date()
    ) {
        self.clipboardText = clipboardText
        self.windowTitle = windowTitle
        self.appName = appName
        self.bundleID = bundleID
        self.profile = profile
        self.timestamp = timestamp
    }

    /// Creates an empty context (used when context gathering is disabled)
    public static var empty: ContextData {
        ContextData(
            clipboardText: nil,
            windowTitle: nil,
            appName: nil,
            bundleID: nil,
            profile: .standard
        )
    }

    /// Converts context data to JSON string for API payload
    /// - Returns: JSON string representation, or nil if encoding fails
    public func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }

        return string
    }

    /// Truncates clipboard text to the specified maximum length
    /// - Parameter maxLength: Maximum number of characters to retain (0 = remove clipboard)
    /// - Returns: New ContextData with truncated clipboard text
    public func truncatingClipboard(to maxLength: Int) -> ContextData {
        // 0 means remove clipboard entirely
        guard maxLength > 0 else {
            return ContextData(
                clipboardText: nil,
                windowTitle: windowTitle,
                appName: appName,
                bundleID: bundleID,
                profile: profile,
                timestamp: timestamp
            )
        }

        guard let clipboard = clipboardText, clipboard.count > maxLength else {
            return self
        }

        // Keep the last N characters (most recent content)
        let truncated = String(clipboard.suffix(maxLength))

        return ContextData(
            clipboardText: truncated,
            windowTitle: windowTitle,
            appName: appName,
            bundleID: bundleID,
            profile: profile,
            timestamp: timestamp
        )
    }
}
