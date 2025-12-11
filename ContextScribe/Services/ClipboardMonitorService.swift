import Foundation
import AppKit

/// Service that monitors clipboard changes to track when content was last updated
public final class ClipboardMonitorService: @unchecked Sendable {

    // MARK: - Properties

    /// The last known clipboard content
    private var lastKnownContent: String?

    /// The last time the clipboard content changed (thread-safe with lock)
    private var _lastChangeDate: Date?
    private let lock = NSLock()

    /// Polling interval (10 seconds)
    private let pollingInterval: TimeInterval = 10.0

    // MARK: - Initialization

    public init() {
        // Initialize with current clipboard state
        lastKnownContent = getCurrentClipboardContent()
        _lastChangeDate = Date()
    }

    // MARK: - Public Methods

    /// Starts monitoring the clipboard for changes
    @MainActor
    public func startMonitoring() {
        Timer.scheduledTimer(
            withTimeInterval: pollingInterval,
            repeats: true
        ) { [weak self] _ in
            self?.checkForClipboardChange()
        }

        // Fire immediately on start
        checkForClipboardChange()
    }

    /// Returns the age of the current clipboard content in seconds
    /// - Returns: Age in seconds, or nil if clipboard has never been tracked
    public func clipboardAge() -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard let lastChange = _lastChangeDate else { return nil }
        return Date().timeIntervalSince(lastChange)
    }

    /// Checks if the clipboard content is older than the specified threshold
    /// - Parameter maxAge: Maximum age in seconds
    /// - Returns: true if clipboard is older than maxAge, false otherwise
    public func isClipboardStale(maxAge: TimeInterval) -> Bool {
        guard let age = clipboardAge() else {
            // If we don't know when clipboard changed, assume it's fresh
            return false
        }
        return age > maxAge
    }

    // MARK: - Private Methods

    /// Checks if clipboard content has changed since last check
    private func checkForClipboardChange() {
        let currentContent = getCurrentClipboardContent()

        // If content has changed, update timestamp
        if currentContent != lastKnownContent {
            lastKnownContent = currentContent

            lock.lock()
            _lastChangeDate = Date()
            lock.unlock()
        }
    }

    /// Gets the current clipboard text content
    /// - Returns: Current clipboard string, or nil if not available
    private func getCurrentClipboardContent() -> String? {
        let pasteboard = NSPasteboard.general

        // Include change count to detect clipboard updates even if content is same
        let changeCount = pasteboard.changeCount

        // Combine change count with content to detect any clipboard update
        guard let content = pasteboard.string(forType: .string) else {
            return "\(changeCount)" // Return just change count if no string
        }

        return "\(changeCount):\(content)"
    }
}
