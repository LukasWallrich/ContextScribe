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
                return "Failed to back up clipboard"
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
        // Backup the entire current clipboard (all items, all types), not just plain text.
        // Items can't be re-written to a pasteboard once its content changes, so we deep-copy
        // each item's types and data into fresh NSPasteboardItem instances now.
        let pasteboard = NSPasteboard.general
        let backup = Self.snapshotPasteboard(pasteboard)

        // Set clipboard to refined text
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            Self.restorePasteboard(pasteboard, from: backup)
            throw InjectionError.clipboardBackupFailed
        }
        // Our write's change count: if it moves on before the restore, someone copied something
        // newer (the user or another app), and restoring the backup would erase it.
        let injectedChangeCount = pasteboard.changeCount

        // Give clipboard time to be set
        usleep(10000) // 10ms

        // Simulate Cmd+V paste (skipped in dry-run / test mode)
        if !dryRun {
            do {
                try simulatePaste()
            } catch {
                Self.restorePasteboard(pasteboard, from: backup, ifChangeCountIs: injectedChangeCount)
                throw error
            }
        }

        // Wait for paste to complete before restoring clipboard
        // Use a longer delay to ensure the paste operation completes
        usleep(pasteDelay + 100000) // Original delay + 100ms extra for paste completion

        // Restore the original clipboard contents
        DispatchQueue.main.async {
            Self.restorePasteboard(pasteboard, from: backup, ifChangeCountIs: injectedChangeCount)
        }
    }

    /// Deep-copies every item on the pasteboard, preserving all representation types
    /// (text, RTF, images, files, concealed/password-manager types, etc.).
    static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }

    /// Restores the snapshot only while the pasteboard still holds the injected text.
    static func restorePasteboard(_ pasteboard: NSPasteboard, from items: [NSPasteboardItem], ifChangeCountIs expected: Int) {
        guard pasteboard.changeCount == expected else { return }
        restorePasteboard(pasteboard, from: items)
    }

    /// Restores a previously captured pasteboard snapshot, replacing current contents.
    static func restorePasteboard(_ pasteboard: NSPasteboard, from items: [NSPasteboardItem]) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        pasteboard.writeObjects(items)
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
