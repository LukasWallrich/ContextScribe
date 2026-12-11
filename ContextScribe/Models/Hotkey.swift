import AppKit

/// A dictation hotkey: a chord of one or more modifier keys (Fn, Control, Option, Shift,
/// Command) held together. Matching is exact, so ⌃⌘ does not fire while ⌃⌥⌘ is held.
/// Chords with ordinary keys are not supported: the global event monitor cannot swallow
/// the keystroke, so it would also reach the frontmost app.
public struct Hotkey: Hashable, Identifiable {
    /// Modifiers a hotkey may use, in Apple's display order (Fn first, then ⌃⌥⇧⌘).
    public static let orderedModifiers: [(flag: NSEvent.ModifierFlags, symbol: String, name: String)] = [
        (.function, "Fn", "Fn"),
        (.control, "⌃", "Control"),
        (.option, "⌥", "Option"),
        (.shift, "⇧", "Shift"),
        (.command, "⌘", "Command"),
    ]
    public static let supportedFlags: NSEvent.ModifierFlags = [.function, .control, .option, .shift, .command]

    public static let fn = Hotkey([.function])
    public static let controlCommand = Hotkey([.control, .command])

    public let modifiers: NSEvent.ModifierFlags

    public init(_ modifiers: NSEvent.ModifierFlags) {
        self.modifiers = modifiers.intersection(Self.supportedFlags)
    }

    /// Restores a hotkey from its stored raw value; nil if it holds no supported modifier.
    public init?(rawValue: Int) {
        let hotkey = Hotkey(NSEvent.ModifierFlags(rawValue: UInt(max(rawValue, 0))))
        guard !hotkey.isEmpty else { return nil }
        self = hotkey
    }

    public var rawValue: Int { Int(modifiers.rawValue) }
    public var id: Int { rawValue }
    public var isEmpty: Bool { modifiers.isEmpty }

    /// Compact label such as "Fn" or "⌃⌘".
    public var displayString: String {
        let parts = Self.orderedModifiers.filter { modifiers.contains($0.flag) }.map(\.symbol)
        // Keep "Fn" readable next to symbols: "Fn ⌃" rather than "Fn⌃".
        if parts.first == "Fn", parts.count > 1 {
            return "Fn " + parts.dropFirst().joined()
        }
        return parts.joined()
    }

    /// Spelled-out label such as "Control + Command".
    public var spokenName: String {
        Self.orderedModifiers.filter { modifiers.contains($0.flag) }.map(\.name).joined(separator: " + ")
    }

    public static func == (lhs: Hotkey, rhs: Hotkey) -> Bool { lhs.modifiers == rhs.modifiers }
    public func hash(into hasher: inout Hasher) { hasher.combine(modifiers.rawValue) }

    /// Decodes a stored list, dropping empty, unknown and duplicate entries. An absent or
    /// fully invalid list yields the defaults so the app always has a working hotkey.
    public static func decodeList(_ stored: Any?, default defaultValue: [Hotkey]) -> [Hotkey] {
        guard let raw = stored as? [Int] else { return defaultValue }
        var seen = Set<Hotkey>()
        let hotkeys = raw.compactMap(Hotkey.init(rawValue:)).filter { seen.insert($0).inserted }
        return hotkeys.isEmpty ? defaultValue : hotkeys
    }

    /// "Fn or ⌃⌘" — for menu titles and tooltips.
    public static func listDescription(_ hotkeys: [Hotkey]) -> String {
        hotkeys.map(\.displayString).joined(separator: " or ")
    }
}

/// Turns raw modifier-flag changes into hotkey press and release events.
///
/// A chord counts as pressed only when a key is added and the held set then exactly equals
/// a configured hotkey. Releasing one key of ⌃⌘ therefore never "presses" a single-key
/// hotkey on the way down. Adding a modifier to a held chord (⌃⌘ → ⌃⌘⇧ for ⌃⌘⇧4) ends it
/// as `invalidated`, not `released`, so the caller can treat it as a shortcut, not dictation.
public struct HotkeyTracker {
    public enum Event: Equatable {
        case pressed(Hotkey)
        case released
        case invalidated
    }

    public var hotkeys: [Hotkey] {
        didSet { reset() }
    }
    public private(set) var active: Hotkey?
    private var previous: NSEvent.ModifierFlags = []

    public init(hotkeys: [Hotkey]) {
        self.hotkeys = hotkeys
    }

    public mutating func handle(flags: NSEvent.ModifierFlags) -> [Event] {
        let current = flags.intersection(Hotkey.supportedFlags)
        defer { previous = current }
        var events: [Event] = []

        if let held = active, current != held.modifiers {
            active = nil
            let addedKey = current.isStrictSuperset(of: held.modifiers)
            events.append(addedKey ? .invalidated : .released)
        }

        if active == nil, current.isStrictSuperset(of: previous),
           let match = hotkeys.first(where: { $0.modifiers == current }) {
            active = match
            events.append(.pressed(match))
        }
        return events
    }

    /// Ends the held chord without a release (a non-modifier key arrived while it was held).
    public mutating func invalidate() {
        active = nil
    }

    public mutating func reset() {
        active = nil
        previous = []
    }
}
