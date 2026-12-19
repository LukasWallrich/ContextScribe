import Foundation

/// Dictation profiles that modify refinement behavior based on app context
public enum DictationProfile: String, Codable, CaseIterable {
    case standard
    case email
    case code
    case chat

    /// Human-readable name for display
    public var displayName: String {
        switch self {
        case .standard:
            return "Standard"
        case .email:
            return "Email"
        case .code:
            return "Code"
        case .chat:
            return "Chat"
        }
    }

    /// Description of profile behavior
    public var description: String {
        switch self {
        case .standard:
            return "General-purpose dictation with balanced formatting"
        case .email:
            return "Professional tone, proper greetings, signature-friendly"
        case .code:
            return "Technical terminology, preserve case sensitivity"
        case .chat:
            return "Casual tone, emoji-friendly, conversational"
        }
    }

    /// Maps application bundle IDs to appropriate dictation profiles
    public static let bundleIDMapping: [String: DictationProfile] = [
        // Email clients
        "com.apple.mail": .email,
        "com.microsoft.Outlook": .email,
        "com.superhuman.Superhuman": .email,
        "com.postbox-inc.postboxapp": .email,
        "com.airmail.Airmail-OSX-Lite": .email,

        // Code editors & terminals
        "com.microsoft.VSCode": .code,
        "com.googlecode.iterm2": .code,
        "com.apple.dt.Xcode": .code,
        "com.github.atom": .code,
        "com.sublimetext.4": .code,
        "com.jetbrains.intellij": .code,
        "com.jetbrains.pycharm": .code,
        "net.kovidgoyal.kitty": .code,
        "com.github.wez.wezterm": .code,
        "com.t3tools.t3code": .code,

        // Chat & messaging
        "com.tinyspeck.slackmacgap": .chat,
        "com.hnc.Discord": .chat,
        "com.apple.MobileSMS": .chat,
        "com.telegram.desktop": .chat,
        "WhatsApp": .chat,
        "us.zoom.xos": .chat,
        "com.microsoft.teams": .chat,
    ]

    /// Detects the appropriate dictation profile for a given bundle ID
    /// - Parameter bundleID: The application's bundle identifier
    /// - Returns: The matched profile, or `.standard` if no match found
    public static func detect(from bundleID: String) -> DictationProfile {
        return bundleIDMapping[bundleID] ?? .standard
    }
}
