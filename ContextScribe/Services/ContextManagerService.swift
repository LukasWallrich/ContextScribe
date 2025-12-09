import Foundation
import AppKit

/// Service for gathering contextual information from the user's environment
public final class ContextManagerService {

    // MARK: - Properties

    private let maxContextChars: Int

    // MARK: - Initialization

    /// Creates a new context manager
    /// - Parameter maxContextChars: Maximum characters to capture from clipboard
    public init(maxContextChars: Int = AppConfig.Context.maxContextChars) {
        self.maxContextChars = maxContextChars
    }

    // MARK: - Public Methods

    /// Gathers context from the user's environment
    /// - Parameter enabled: Whether context gathering is enabled
    /// - Returns: ContextData with gathered information
    public func gatherContext(enabled: Bool = true) -> ContextData {
        // If context gathering is disabled, return empty context
        guard enabled else {
            return .empty
        }

        // Check if focused element is secure (password field)
        let isSecure = AccessibilityHelper.isFocusedElementSecure()

        // If secure field detected, abort gathering
        if isSecure {
            return ContextData(
                clipboardText: nil,
                windowTitle: nil,
                appName: nil,
                bundleID: nil,
                profile: .standard,
                isSecureField: true
            )
        }

        // Gather information
        let clipboard = getClipboardText()
        let windowTitle = AccessibilityHelper.getFrontmostWindowTitle()
        let appName = try? AccessibilityHelper.getFrontmostAppName()
        let bundleID = try? AccessibilityHelper.getFrontmostBundleID()

        // Detect profile from bundle ID
        let profile = bundleID.map { DictationProfile.detect(from: $0) } ?? .standard

        return ContextData(
            clipboardText: clipboard,
            windowTitle: windowTitle,
            appName: appName,
            bundleID: bundleID,
            profile: profile,
            isSecureField: false
        ).truncatingClipboard(to: maxContextChars)
    }

    /// Gets text from the clipboard
    /// - Returns: Clipboard text, or nil if not available
    private func getClipboardText() -> String? {
        let pasteboard = NSPasteboard.general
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
