import Foundation

/// Manages "accumulation mode": when active, refined dictations are appended to a
/// buffer instead of being pasted immediately. The buffer is released (copied) on
/// request. Both the buffer (`entries`) and the mode (`isActive`) persist across
/// launches so they survive a relaunch together — a buffer left half-full stays
/// paired with the mode that was collecting it. Each capture surfaces an "Added to
/// buffer" HUD, so nothing is silently swallowed even when the mode was inherited
/// from a previous session. Mirrors `RecentRecordingsManager`'s singleton + callback
/// + UserDefaults pattern so the menu can rebuild whenever state changes.
public final class AccumulationManager {

    // MARK: - Singleton

    public static let shared = AccumulationManager()

    // MARK: - Constants

    /// Separator inserted between accumulated dictations (blank line between entries).
    public static let joiner = "\n\n"

    // MARK: - Persistence keys

    private let entriesKey = "accumulationEntries"
    private let keepActiveKey = "accumulationKeepActiveAfterRelease"
    private let isActiveKey = "accumulationIsActive"

    // MARK: - State

    /// Whether accumulation mode is currently on. Persisted alongside `entries` so the
    /// mode and the buffer it was collecting survive a relaunch together; the
    /// "Added to buffer" HUD keeps each capture visible so nothing is silently swallowed.
    public private(set) var isActive: Bool = false

    /// Refined dictation chunks in the order they were captured.
    public private(set) var entries: [String] = []

    /// When true, releasing the buffer keeps accumulation mode on for a fresh batch.
    /// When false (default), releasing turns accumulation mode off.
    public var keepActiveAfterRelease: Bool {
        get { UserDefaults.standard.bool(forKey: keepActiveKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: keepActiveKey)
            onChanged?()
        }
    }

    /// Fires whenever `isActive` or `entries` change (used to rebuild the menu / HUD).
    public var onChanged: (() -> Void)?

    // MARK: - Initialization

    private init() {
        loadEntries()
        isActive = UserDefaults.standard.bool(forKey: isActiveKey)
    }

    // MARK: - Derived state

    /// All accumulated entries joined into a single string ready for the clipboard.
    public var combinedText: String {
        entries.joined(separator: AccumulationManager.joiner)
    }

    // MARK: - Mode toggling

    public func toggleActive() {
        setActive(!isActive)
    }

    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        saveActive()
        onChanged?()
    }

    // MARK: - Buffer mutation

    /// Appends a refined dictation to the buffer (ignores empty/whitespace-only text).
    public func append(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        entries.append(text)
        saveEntries()
        onChanged?()
    }

    /// Empties the buffer without changing `isActive`.
    public func clear() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        saveEntries()
        onChanged?()
    }

    /// Empties the buffer after a release. When `deactivate` is true, also turns
    /// accumulation mode off. Coalesces both changes into a single `onChanged` call.
    public func finishBatch(deactivate: Bool) {
        entries.removeAll()
        if deactivate {
            isActive = false
            saveActive()
        }
        saveEntries()
        onChanged?()
    }

    // MARK: - Persistence

    private func saveActive() {
        UserDefaults.standard.set(isActive, forKey: isActiveKey)
    }

    private func saveEntries() {
        do {
            let data = try JSONEncoder().encode(entries)
            UserDefaults.standard.set(data, forKey: entriesKey)
        } catch {
            print("Failed to save accumulation buffer: \(error)")
        }
    }

    private func loadEntries() {
        guard let data = UserDefaults.standard.data(forKey: entriesKey) else {
            entries = []
            return
        }
        do {
            entries = try JSONDecoder().decode([String].self, from: data)
        } catch {
            print("Failed to load accumulation buffer: \(error)")
            entries = []
        }
    }
}
