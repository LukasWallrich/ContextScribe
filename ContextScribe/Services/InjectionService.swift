import Foundation
import AppKit
import Carbon

/// Service for injecting refined text into the active application using atomic paste
public final class InjectionService {

    // MARK: - Errors

    public enum InjectionError: LocalizedError {
        case clipboardBackupFailed
        case pasteSimulationFailed

        public var errorDescription: String? {
            switch self {
            case .clipboardBackupFailed:
                return "Failed to backup clipboard"
            case .pasteSimulationFailed:
                return "Failed to simulate paste command"
            }
        }
    }

    // MARK: - Properties

    private let pasteDelay: UInt32
    private let dryRun: Bool

    // MARK: - Initialization

    /// Creates a new injection service
    /// - Parameters:
    ///   - pasteDelay: Delay in microseconds after paste (default: 50ms)
    ///   - dryRun: When true, skips the actual Cmd+V simulation (for tests)
    public init(pasteDelay: UInt32 = AppConfig.UI.pasteDelay, dryRun: Bool = false) {
        self.pasteDelay = pasteDelay
        self.dryRun = dryRun
    }

    // MARK: - Public Methods

    /// Injects refined text into the active application
    /// - Parameters:
    ///   - text: Text to inject
    ///   - context: Context data
    /// - Throws: InjectionError if injection fails
    public func injectText(_ text: String, context: ContextData) throws {
        // Backup current clipboard
        let pasteboard = NSPasteboard.general
        let originalClipboard = pasteboard.string(forType: .string)

        // Set clipboard to refined text
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            throw InjectionError.clipboardBackupFailed
        }

        // Give clipboard time to be set
        usleep(10000) // 10ms

        // Simulate Cmd+V paste (skipped in dry-run / test mode)
        if !dryRun {
            try simulatePaste()
        }

        // Wait for paste to complete before restoring clipboard
        // Use a longer delay to ensure the paste operation completes
        usleep(pasteDelay + 100000) // Original delay + 100ms extra for paste completion

        // Restore original clipboard
        DispatchQueue.main.async {
            pasteboard.clearContents()
            if let original = originalClipboard {
                pasteboard.setString(original, forType: .string)
            }
        }
    }

    // MARK: - Private Methods

    /// Simulates Cmd+V keyboard shortcut using CGEvent
    private func simulatePaste() throws {
        // Create events for Cmd+V
        let vKeyCode: CGKeyCode = 0x09 // V key

        // Key down event with Cmd modifier
        guard let keyDownEvent = CGEvent(
            keyboardEventSource: nil,
            virtualKey: vKeyCode,
            keyDown: true
        ) else {
            throw InjectionError.pasteSimulationFailed
        }

        keyDownEvent.flags = .maskCommand

        // Key up event with Cmd modifier
        guard let keyUpEvent = CGEvent(
            keyboardEventSource: nil,
            virtualKey: vKeyCode,
            keyDown: false
        ) else {
            throw InjectionError.pasteSimulationFailed
        }

        keyUpEvent.flags = .maskCommand

        // Post events
        keyDownEvent.post(tap: .cghidEventTap)
        keyUpEvent.post(tap: .cghidEventTap)
    }

    /// Shows a notification when injection is blocked
    /// - Parameter reason: Reason for blocking
    public func showBlockedNotification(reason: String) {
        NotificationHelper.showNotification(body: reason)
    }

    /// Validates that text can be injected
    /// - Parameters:
    ///   - text: Text to validate
    ///   - context: Context data
    /// - Returns: true if injection is allowed
    public func canInject(text: String, context: ContextData) -> Bool {
        // Don't inject empty text
        guard !text.isEmpty else {
            return false
        }

        return true
    }
}
