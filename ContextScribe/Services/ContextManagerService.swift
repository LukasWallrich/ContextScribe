import Foundation
import AppKit

/// Preferences controlling which context sources are captured
public struct ContextSourcePreferences: Equatable {
    public var allowAppAndBundle: Bool
    public var allowWindowTitle: Bool
    public var allowClipboard: Bool

    public init(
        allowAppAndBundle: Bool = true,
        allowWindowTitle: Bool = true,
        allowClipboard: Bool = true
    ) {
        self.allowAppAndBundle = allowAppAndBundle
        self.allowWindowTitle = allowWindowTitle
        self.allowClipboard = allowClipboard
    }

    public static let all = ContextSourcePreferences()
}

/// Service for gathering contextual information from the user's environment
public final class ContextManagerService {

    // MARK: - Properties

    private var _maxContextChars: Int
    public var allowedSources: ContextSourcePreferences
    public var clipboardMaxAge: TimeInterval

    public var maxContextChars: Int {
        get { _maxContextChars }
        set { _maxContextChars = max(0, newValue) }
    }

    // MARK: - Initialization

    /// Creates a new context manager
    /// - Parameters:
    ///   - maxContextChars: Maximum characters to capture from clipboard
    ///   - allowedSources: Which context sources are allowed
    ///   - clipboardMaxAge: Maximum age of clipboard content in seconds (default 600 = 10 minutes)
    public init(
        maxContextChars: Int = AppConfig.Context.maxContextChars,
        allowedSources: ContextSourcePreferences = .all,
        clipboardMaxAge: TimeInterval = 600.0
    ) {
        self._maxContextChars = max(0, maxContextChars)
        self.allowedSources = allowedSources
        self.clipboardMaxAge = clipboardMaxAge
    }

    // MARK: - Public Methods

    /// Gathers context from the user's environment
    /// - Parameters:
    ///   - enabled: Whether context gathering is enabled
    ///   - clipboardAge: Age of current clipboard content in seconds (nil means unknown/fresh)
    /// - Returns: ContextData with gathered information
    public func gatherContext(enabled: Bool = true, clipboardAge: TimeInterval? = nil) -> ContextData {
        // If context gathering is disabled, return empty context
        guard enabled else {
            return .empty
        }

        // Check if clipboard should be included based on age
        let shouldIncludeClipboard = allowedSources.allowClipboard && {
            guard let age = clipboardAge else {
                // If age is unknown, include clipboard (assume fresh)
                return true
            }
            // Exclude if clipboard is older than max age (0 means no limit)
            return clipboardMaxAge == 0 || age <= clipboardMaxAge
        }()

        // Gather information
        let clipboard = shouldIncludeClipboard ? getClipboardText() : nil
        let windowTitle = allowedSources.allowWindowTitle ? AccessibilityHelper.getFrontmostWindowTitle() : nil
        let appName = allowedSources.allowAppAndBundle ? (try? AccessibilityHelper.getFrontmostAppName()) : nil
        let bundleID = allowedSources.allowAppAndBundle ? (try? AccessibilityHelper.getFrontmostBundleID()) : nil

        // Detect profile from bundle ID when allowed
        let profile: DictationProfile
        if let bundleID, allowedSources.allowAppAndBundle {
            profile = DictationProfile.detect(from: bundleID)
        } else {
            profile = .standard
        }

        return ContextData(
            clipboardText: clipboard,
            windowTitle: windowTitle,
            appName: appName,
            bundleID: bundleID,
            profile: profile
        ).truncatingClipboard(to: _maxContextChars)
    }

    /// Gets text from the clipboard
    /// - Returns: Clipboard text, or nil if not available
    private func getClipboardText() -> String? {
        let pasteboard = NSPasteboard.general
        // Password managers mark secrets as concealed/transient (nspasteboard.org); never
        // send those to a model as context.
        let sensitive: Set<NSPasteboard.PasteboardType> = [
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        ]
        if let types = pasteboard.types, !sensitive.isDisjoint(with: types) { return nil }
        return pasteboard.string(forType: .string)
    }

    /// Detects the appropriate dictation profile for a bundle ID
    /// - Parameter bundleID: Application bundle identifier
    /// - Returns: Detected DictationProfile
    public func detectProfile(from bundleID: String) -> DictationProfile {
        return DictationProfile.detect(from: bundleID)
    }

    /// Checks if accessibility permissions are granted
    /// - Returns: true if permissions are available
    public func hasAccessibilityPermission() -> Bool {
        return AccessibilityHelper.checkPermission()
    }

    /// Requests accessibility permissions
    public func requestAccessibilityPermission() {
        AccessibilityHelper.requestPermission()
    }
}
