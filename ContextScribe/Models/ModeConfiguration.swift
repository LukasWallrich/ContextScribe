import Foundation

/// Configuration for a dictation mode including prompt rules and app associations
public struct ModeConfiguration: Codable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var description: String
    public var promptRules: String
    public var associatedBundleIDs: [String]
    public var isBuiltIn: Bool
    public var iconName: String
    public var color: String  // Color name for UI

    public init(
        id: String = UUID().uuidString,
        name: String,
        description: String,
        promptRules: String,
        associatedBundleIDs: [String] = [],
        isBuiltIn: Bool = false,
        iconName: String = "doc.text",
        color: String = "blue"
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.promptRules = promptRules
        self.associatedBundleIDs = associatedBundleIDs
        self.isBuiltIn = isBuiltIn
        self.iconName = iconName
        self.color = color
    }
}

// MARK: - Default Mode Configurations

extension ModeConfiguration {
    /// Built-in rules shipped before the 2026-12-18 prompt rewrite. A saved built-in mode still
    /// holding one of these unedited is moved to the current default on load; edited rules stay.
    static let legacyDefaultRules: [String: [String]] = [
        "standard": ["""
            1. **Clarity:** Use sophisticated punctuation (em-dashes, semicolons) where appropriate.
            2. **Layout:** Focus on clean, logical paragraph breaks.
            """],
        "email": ["""
            1. **Professional Layout:** Ensure clear paragraphing and standard sentence-case.
            2. **Integrity:** Do not change the user's level of formality.
            """],
        "code": ["""
            1. **Token Dominance:** Prioritize context tokens for variables/files.
            2. **Formatting:** Use monospace-friendly punctuation. Do not capitalize code fragments.
            """],
        "chat": ["""
            1. **Casual Casing:** Use lowercase as the default. Capitalize proper nouns and "I".
            2. **Expressiveness:** Add relevant emojis where they naturally fit the sentiment or tone.
            3. **Shortcuts:** Keep common chat abbreviations (e.g., "lol", "brb").
            """]
    ]

    /// Compares rules line by line, ignoring surrounding whitespace.
    static func normalizedRules(_ rules: String) -> String {
        rules.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// All built-in default modes
    public static let defaultModes: [ModeConfiguration] = [
        ModeConfiguration(
            id: "standard",
            name: "Standard",
            description: "General-purpose dictation with balanced formatting",
            promptRules: AppConfig.defaultFormattingRules(for: "Standard"),
            associatedBundleIDs: [],  // Fallback mode, no specific apps
            isBuiltIn: true,
            iconName: "doc.text",
            color: "gray"
        ),
        ModeConfiguration(
            id: "email",
            name: "Email",
            description: "Professional tone, proper greetings, signature-friendly",
            promptRules: AppConfig.defaultFormattingRules(for: "Email"),
            associatedBundleIDs: [
                "com.apple.mail",
                "com.microsoft.Outlook",
                "com.superhuman.Superhuman",
                "com.postbox-inc.postboxapp",
                "com.airmail.Airmail-OSX-Lite"
            ],
            isBuiltIn: true,
            iconName: "envelope.fill",
            color: "blue"
        ),
        ModeConfiguration(
            id: "code",
            name: "Code",
            description: "Technical terminology, preserve case sensitivity",
            promptRules: AppConfig.defaultFormattingRules(for: "Code"),
            associatedBundleIDs: [
                "com.microsoft.VSCode",
                "com.googlecode.iterm2",
                "com.apple.dt.Xcode",
                "com.github.atom",
                "com.sublimetext.4",
                "com.jetbrains.intellij",
                "com.jetbrains.pycharm",
                "net.kovidgoyal.kitty",
                "com.github.wez.wezterm",
                "com.t3tools.t3code"
            ],
            isBuiltIn: true,
            iconName: "chevron.left.forwardslash.chevron.right",
            color: "green"
        ),
        ModeConfiguration(
            id: "chat",
            name: "Chat",
            description: "Casual tone, emoji-friendly, conversational",
            promptRules: AppConfig.defaultFormattingRules(for: "Chat"),
            associatedBundleIDs: [
                "com.tinyspeck.slackmacgap",
                "com.hnc.Discord",
                "com.apple.MobileSMS",
                "com.telegram.desktop",
                "WhatsApp",
                "us.zoom.xos",
                "com.microsoft.teams"
            ],
            isBuiltIn: true,
            iconName: "bubble.left.and.bubble.right.fill",
            color: "purple"
        )
    ]

    }

// MARK: - Mode Manager

/// Manages mode configurations and app-to-mode mappings
public class ModeManager: ObservableObject {
    @Published public var modes: [ModeConfiguration] = []

    private let userDefaultsKey = "modeConfigurations"

    public init() {
        loadModes()
    }

    /// Load modes from UserDefaults, falling back to defaults
    public func loadModes() {
        if let data = UserDefaults.standard.data(forKey: userDefaultsKey),
           let savedModes = try? JSONDecoder().decode([ModeConfiguration].self, from: data) {
            // Merge saved modes with defaults to ensure built-in modes exist
            var mergedModes = ModeConfiguration.defaultModes

            // Update built-in modes with any user customizations
            for savedMode in savedModes {
                if let index = mergedModes.firstIndex(where: { $0.id == savedMode.id }) {
                    // Keep built-in flag but update other properties
                    var updatedMode = savedMode
                    updatedMode.isBuiltIn = mergedModes[index].isBuiltIn
                    let legacy = ModeConfiguration.legacyDefaultRules[savedMode.id] ?? []
                    if legacy.map(ModeConfiguration.normalizedRules)
                        .contains(ModeConfiguration.normalizedRules(savedMode.promptRules)) {
                        updatedMode.promptRules = mergedModes[index].promptRules
                    }
                    mergedModes[index] = updatedMode
                } else if !savedMode.isBuiltIn {
                    // Add custom modes
                    mergedModes.append(savedMode)
                }
            }

            modes = mergedModes
        } else {
            modes = ModeConfiguration.defaultModes
        }
    }

    /// Save modes to UserDefaults
    public func saveModes() {
        if let data = try? JSONEncoder().encode(modes) {
            UserDefaults.standard.set(data, forKey: userDefaultsKey)
        }
    }

    /// Detect the appropriate mode for a given bundle ID
    public func detectMode(from bundleID: String) -> ModeConfiguration {
        // Find the mode with this bundle ID in its associations
        for mode in modes {
            if mode.associatedBundleIDs.contains(bundleID) {
                return mode
            }
        }
        // Fallback to standard mode
        return modes.first { $0.id == "standard" } ?? ModeConfiguration.defaultModes[0]
    }

    /// Add a new custom mode
    public func addMode(_ mode: ModeConfiguration) {
        modes.append(mode)
        saveModes()
    }

    /// Update an existing mode
    public func updateMode(_ mode: ModeConfiguration) {
        if let index = modes.firstIndex(where: { $0.id == mode.id }) {
            modes[index] = mode
            saveModes()
        }
    }

    /// Delete a custom mode (cannot delete built-in modes)
    public func deleteMode(_ mode: ModeConfiguration) {
        guard !mode.isBuiltIn else { return }
        modes.removeAll { $0.id == mode.id }
        saveModes()
    }

    /// Reset a built-in mode to its default settings
    public func resetToDefault(_ mode: ModeConfiguration) {
        guard mode.isBuiltIn,
              let defaultMode = ModeConfiguration.defaultModes.first(where: { $0.id == mode.id }) else {
            return
        }

        if let index = modes.firstIndex(where: { $0.id == mode.id }) {
            modes[index] = defaultMode
            saveModes()
        }
    }

    /// Check if a mode has been modified from its default
    public func isModified(_ mode: ModeConfiguration) -> Bool {
        guard mode.isBuiltIn,
              let defaultMode = ModeConfiguration.defaultModes.first(where: { $0.id == mode.id }) else {
            return false
        }
        return mode.promptRules != defaultMode.promptRules ||
               mode.associatedBundleIDs != defaultMode.associatedBundleIDs
    }

    /// Get all bundle IDs that are currently assigned to any mode
    public func allAssignedBundleIDs() -> Set<String> {
        Set(modes.flatMap { $0.associatedBundleIDs })
    }

    /// Move a bundle ID from one mode to another
    public func moveBundleID(_ bundleID: String, to targetModeId: String) {
        // Remove from all modes first
        for i in modes.indices {
            modes[i].associatedBundleIDs.removeAll { $0 == bundleID }
        }

        // Add to target mode
        if let index = modes.firstIndex(where: { $0.id == targetModeId }) {
            modes[index].associatedBundleIDs.append(bundleID)
        }

        saveModes()
    }
}
