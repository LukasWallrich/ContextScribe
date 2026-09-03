import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: SettingsTab = .general

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General"
        case dictation = "Dictation"
        case modes = "Modes"
        case vocabularySnippets = "Vocabulary & Snippets"
        case localModels = "Local Models"
        case context = "Context & Privacy"
        case debugging = "Debugging"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .dictation: return "mic.fill"
            case .modes: return "list.bullet.rectangle"
            case .vocabularySnippets: return "character.book.closed"
            case .localModels: return "sparkles"
            case .context: return "wand.and.stars"
            case .general: return "gearshape.fill"
            case .debugging: return "ant.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .dictation: return .blue
            case .modes: return .green
            case .vocabularySnippets: return .orange
            case .localModels: return .pink
            case .context: return .purple
            case .general: return .gray
            case .debugging: return .orange
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar — always visible; collapsing it is intentionally not offered.
            List(SettingsTab.allCases, selection: $selectedTab) { tab in
                Label {
                    Text(tab.rawValue)
                } icon: {
                    Image(systemName: tab.icon)
                        .foregroundColor(tab.iconColor)
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .frame(width: 220)

            Divider()

            // Detail view
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Show permissions only on General tab
                    if selectedTab == .general {
                        PermissionsHeaderView(
                            microphoneStatus: appState.microphonePermissionStatus,
                            accessibilityStatus: appState.accessibilityPermissionStatus,
                            onRequestMicrophone: {
                                Task {
                                    await appState.requestMicrophonePermission()
                                    appState.refreshPermissions()
                                }
                            },
                            onRequestAccessibility: {
                                appState.requestAccessibilityPermission()
                                // Accessibility permission updates after the user responds in System Settings
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                                    await MainActor.run {
                                        appState.refreshPermissions()
                                    }
                                }
                            },
                            onRefreshStatuses: {
                                appState.refreshPermissions()
                            }
                        )
                    }

                    // Title
                    Text(selectedTab.rawValue)
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .padding(.bottom, 8)

                    // Content based on selected tab
                    switch selectedTab {
                    case .dictation:
                        DictationSettingsView()
                    case .modes:
                        ModesSettingsView()
                    case .vocabularySnippets:
                        VocabularySnippetsView()
                    case .localModels:
                        LocalModelsSettingsView()
                    case .context:
                        ContextSettingsView()
                    case .general:
                        GeneralSettingsView()
                    case .debugging:
                        DebuggingSettingsView()
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(NSColor.windowBackgroundColor))
            .onAppear {
                appState.refreshPermissions()
            }
        }
        .frame(minWidth: 800, minHeight: 600)
    }
}

// MARK: - Dictation Settings

struct DictationSettingsView: View {
    @EnvironmentObject var appState: AppState
    private let systemDefaultDeviceTag = "system-default"

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Transcription Language
            SettingRow(
                title: "Transcription Language",
                subtitle: "Used by transcription and editing models"
            ) {
                Picker("", selection: $appState.language) {
                    Text("English (US)").tag("en")
                    Text("English (UK)").tag("en-GB")
                    Text("Spanish").tag("es")
                    Text("French").tag("fr")
                    Text("German").tag("de")
                    Text("Japanese").tag("ja")
                    Text("Chinese").tag("zh")
                }
                .frame(width: 200)
            }

            // Microphone Source
            SettingRow(
                title: "Microphone Source",
                subtitle: "Select input device"
            ) {
                Picker("", selection: inputDeviceSelectionBinding) {
                    Text(systemDefaultLabel).tag(systemDefaultDeviceTag)
                    ForEach(appState.audioInputDevices) { device in
                        Text(deviceLabel(for: device)).tag(device.id)
                    }
                }
                .frame(width: 260)
                .onAppear {
                    appState.refreshAudioInputDevices()
                }
            }

            // Live transcription preview toggle
            SettingRow(
                title: "Show live transcription preview while recording",
                subtitle: "Streams interim text from the on-device speech model while you speak."
            ) {
                Toggle("", isOn: $appState.showLiveTranscriptionPreview)
                    .labelsHidden()
                    .onChange(of: appState.showLiveTranscriptionPreview) { _ in
                        appState.saveSettings()
                    }
            }

        }
    }

    private var inputDeviceSelectionBinding: Binding<String> {
        Binding(
            get: { appState.selectedInputDeviceID ?? systemDefaultDeviceTag },
            set: { newValue in
                let selection = newValue == systemDefaultDeviceTag ? nil : newValue
                if appState.selectedInputDeviceID != selection {
                    appState.selectedInputDeviceID = selection
                    appState.saveSettings()
                }
            }
        )
    }

    private var systemDefaultLabel: String {
        if let defaultID = appState.defaultInputDeviceID,
           let defaultDevice = appState.audioInputDevices.first(where: { $0.id == defaultID }) {
            return "System Default (\(defaultDevice.name))"
        }
        return "System Default"
    }

    private func deviceLabel(for device: AudioInputDevice) -> String {
        device.isDefault ? "\(device.name) (Current Default)" : device.name
    }
}

// MARK: - Local Models Settings

struct LocalModelsSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var appleIntelligenceIssue: String?
    @State private var speechAuthorized: Bool = false
    @State private var resolvedLocale: Locale?
    @State private var assetStatus: LocalTranscriptionService.AssetStatus?
    @State private var isInstalling = false
    @State private var installError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("On-Device Models")
                            .font(.headline)
                            .foregroundColor(.pink)

                        Text("Dictation always runs on your Mac via Apple's built-in speech model — audio never leaves this machine. Refinement of the transcribed text can run on-device (Apple Intelligence) or through a cloud model of your choice below.")
                            .font(.subheadline)
                            .foregroundColor(.pink.opacity(0.8))
                    }
                    Spacer()
                }
                .padding(20)
                .background(Color.pink.opacity(0.08))
                .cornerRadius(8)
            }

            // Refinement engine choice
            SettingRow(
                title: "Refinement Engine",
                subtitle: "Cloud engines send only the transcribed text (plus context) — never audio — and fall back to on-device when unavailable."
            ) {
                Picker("", selection: $appState.refinementEngine) {
                    Text("Gemini (cloud)").tag("gemini")
                    Text("OpenAI (cloud)").tag("openai")
                    Text("On-device only").tag("local")
                }
                .labelsHidden()
                .frame(width: 180)
                .onChange(of: appState.refinementEngine) { _ in
                    appState.saveSettings()
                }
            }

            if appState.refinementEngine == "gemini" {
                APIKeyRow(
                    provider: .gemini,
                    subtitle: "Model: \(CloudRefinementService.Provider.gemini.defaultModel)"
                )
            }
            if appState.refinementEngine == "openai" {
                APIKeyRow(
                    provider: .openai,
                    subtitle: "Model: \(CloudRefinementService.Provider.openai.defaultModel) (priority tier)"
                )
            }

            // Apple Intelligence (refinement)
            SettingRow(
                title: "Apple Intelligence (On-Device Refinement)",
                subtitle: "Used when selected above, and as the fallback when a cloud engine fails",
                statusText: appleIntelligenceStatusText,
                statusColor: appleIntelligenceIssue == nil ? .green : .orange
            )

            // Speech recognition permission
            SettingRow(
                title: "Speech Recognition Permission",
                subtitle: "Required to run the on-device speech model"
            ) {
                HStack(spacing: 8) {
                    Text(speechAuthorized ? "Granted" : "Not granted")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(speechAuthorized ? .green : .red)
                    if !speechAuthorized {
                        Button("Request Access") {
                            Task { await refreshStatuses() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            // Dictation model for selected language
            SettingRow(
                title: "Dictation Model",
                subtitle: dictationModelSubtitle
            ) {
                if assetStatus == .needsDownload {
                    Button(action: { Task { await installModel() } }) {
                        if isInstalling {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Download")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInstalling)
                }
            }

            if let installError {
                Text(installError)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if assetStatus == .needsDownload {
                Text("The first dictation in this language will fail until the model finishes downloading.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .task { await refreshStatuses() }
        .onChange(of: appState.language) { _ in
            Task { await refreshStatuses() }
        }
    }

    private var appleIntelligenceStatusText: String {
        appleIntelligenceIssue == nil ? "Available" : (appleIntelligenceIssue ?? "Unavailable")
    }

    private var dictationModelSubtitle: String {
        guard let locale = resolvedLocale else {
            return "No built-in dictation model supports the selected language (\(appState.language))."
        }
        switch assetStatus {
        case .installed:
            return "Installed for \(locale.identifier)."
        case .needsDownload:
            return "Supported but not yet downloaded for \(locale.identifier)."
        case .unsupported:
            return "No built-in dictation model supports the selected language (\(locale.identifier))."
        case .unknown, .none:
            return "Checking availability for \(locale.identifier)…"
        }
    }

    private func refreshStatuses() async {
        appleIntelligenceIssue = LocalRefinementService.availabilityIssue()
        speechAuthorized = LocalTranscriptionService.authorizationGranted()
        resolvedLocale = await LocalTranscriptionService.resolveLocale(forLanguageTag: appState.language)
        if let locale = resolvedLocale {
            assetStatus = await LocalTranscriptionService.assetStatus(forLocale: locale)
        } else {
            assetStatus = .unsupported
        }
    }

    private func installModel() async {
        guard let locale = resolvedLocale else { return }
        isInstalling = true
        installError = nil
        do {
            try await LocalTranscriptionService.installModel(forLocale: locale)
        } catch {
            installError = error.localizedDescription
        }
        isInstalling = false
        await refreshStatuses()
    }
}

// MARK: - API Key Entry

/// Keychain-backed API key entry for one cloud refinement provider.
struct APIKeyRow: View {
    let provider: CloudRefinementService.Provider
    let subtitle: String

    @State private var draftKey = ""
    @State private var hasStoredKey = false
    @State private var message: String?

    private let keychain = KeychainService()

    var body: some View {
        SettingRow(
            title: "\(provider.displayName) API Key",
            subtitle: subtitle
        ) {
            HStack(spacing: 8) {
                if hasStoredKey {
                    Text("Stored")
                        .font(.subheadline)
                        .foregroundColor(.green)
                    Button("Remove") {
                        try? keychain.deleteAPIKey(forAccount: provider.keychainAccount)
                        hasStoredKey = false
                        message = nil
                    }
                    .buttonStyle(.bordered)
                } else {
                    SecureField("Paste key", text: $draftKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                    Button("Save") {
                        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty else { return }
                        do {
                            try keychain.saveAPIKey(key, forAccount: provider.keychainAccount)
                            draftKey = ""
                            hasStoredKey = true
                            message = nil
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            hasStoredKey = (try? keychain.loadAPIKey(forAccount: provider.keychainAccount)) != nil
        }
        if let message {
            Text(message)
                .font(.caption)
                .foregroundColor(.red)
        }
    }
}

// MARK: - Context Settings

struct ContextSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // Enhance with Context
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enhance with Context")
                            .font(.headline)
                            .foregroundColor(.purple)

                        Text("Allow ContextScribe to read your clipboard and active window title to correct names, formatting, and intent.")
                            .font(.subheadline)
                            .foregroundColor(.purple.opacity(0.8))
                    }

                    Spacer()

                    Toggle("", isOn: $appState.contextEnabled)
                        .labelsHidden()
                        .onChange(of: appState.contextEnabled) { _ in
                            appState.saveSettings()
                        }
                }
                .padding(20)
                .background(Color.purple.opacity(0.08))
                .cornerRadius(8)
            }

            // Safety Timeout
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Safety Timeout (Wallet Guard)")
                        .font(.headline)

                    Spacer()

                    Text("\(formatTimeout(appState.safetyTimeout))")
                        .font(.headline)
                        .foregroundColor(.blue)
                }

                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: {
                                // 0 means "no limit"; show the slider at its top position.
                                appState.safetyTimeout == 0 ? 600.0 : appState.safetyTimeout
                            },
                            set: { newValue in
                                // Top position maps to 0 (disabled) so "No Limit" truly removes the cap.
                                appState.safetyTimeout = newValue >= 600 ? 0 : newValue
                                appState.saveSettings()
                            }
                        ),
                        in: 60...600,
                        step: 60
                    )

                    HStack {
                        Text("1 min")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Spacer()

                        Text("Auto-stop recording")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Spacer()

                        Text("No Limit")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            // Allowed Data Sources
            VStack(alignment: .leading, spacing: 16) {
                Text("Allowed Data Sources")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: allowAppNameBinding) {
                        Text("Active App Name (e.g., \"Mail\")")
                    }

                    Toggle(isOn: allowWindowTitleBinding) {
                        Text("Window Title (e.g., \"Re: Invoice\")")
                    }

                    Toggle(isOn: allowClipboardBinding) {
                        Text(
                            appState.maxClipboardLength == 0
                            ? "Clipboard Content (No Limit)"
                            : "Clipboard Content (Last \(appState.maxClipboardLength.formatted()) chars)"
                        )
                    }
                }
            }

            // Clipboard Settings
            VStack(alignment: .leading, spacing: 24) {
                // Max Clipboard Characters
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Max Clipboard Characters")
                            .font(.headline)

                        Spacer()

                        Text(formatMaxClipboardLength(appState.maxClipboardLength))
                            .font(.headline)
                            .foregroundColor(.blue)
                    }

                    VStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: {
                                    // If no limit (0), show slider at max position
                                    appState.maxClipboardLength == 0 ? 25000.0 : Double(appState.maxClipboardLength)
                                },
                                set: { newValue in
                                    if newValue >= 25000 {
                                        appState.maxClipboardLength = 0 // 0 means no limit
                                    } else {
                                        appState.maxClipboardLength = Int(newValue)
                                    }
                                    appState.saveSettings()
                                }
                            ),
                            in: 0...25000,
                            step: 1000
                        )

                        HStack {
                            Text("0 chars")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text("Character limit")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text("No Limit")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // Clipboard Max Age
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Clipboard Max Age")
                            .font(.headline)

                        Spacer()

                        Text(formatClipboardMaxAge(appState.clipboardMaxAge))
                            .font(.headline)
                            .foregroundColor(.blue)
                    }

                    VStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: {
                                    // If no limit (0), show slider at max position
                                    appState.clipboardMaxAge == 0 ? 65.0 : appState.clipboardMaxAge / 60.0
                                },
                                set: { newValue in
                                    if newValue >= 65 {
                                        appState.clipboardMaxAge = 0 // 0 means no limit
                                    } else {
                                        appState.clipboardMaxAge = newValue * 60.0
                                    }
                                    appState.saveSettings()
                                }
                            ),
                            in: 1...65,
                            step: 1
                        )

                        HStack {
                            Text("1 min")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text("Max age")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text("No Limit")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func formatTimeout(_ seconds: Double) -> String {
        if seconds == 0 || seconds >= 600 {
            return "No Limit"
        }
        let minutes = Int(seconds) / 60
        return "\(minutes) min"
    }

    private func formatMaxClipboardLength(_ chars: Int) -> String {
        if chars == 0 {
            return "No Limit"
        }
        return "\(chars.formatted()) chars"
    }

    private func formatClipboardMaxAge(_ seconds: TimeInterval) -> String {
        if seconds == 0 {
            return "No Limit"
        }
        let minutes = Int(seconds) / 60
        if minutes == 1 {
            return "1 min"
        }
        return "\(minutes) min"
    }

    private var allowAppNameBinding: Binding<Bool> {
        Binding(
            get: { appState.allowAppName },
            set: { newValue in
                appState.allowAppName = newValue
                appState.saveSettings()
            }
        )
    }

    private var allowWindowTitleBinding: Binding<Bool> {
        Binding(
            get: { appState.allowWindowTitle },
            set: { newValue in
                appState.allowWindowTitle = newValue
                appState.saveSettings()
            }
        )
    }

    private var allowClipboardBinding: Binding<Bool> {
        Binding(
            get: { appState.allowClipboard },
            set: { newValue in
                appState.allowClipboard = newValue
                appState.saveSettings()
            }
        )
    }
}

// MARK: - General Settings

struct GeneralSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var showingResetAlert = false
    @State private var launchAtLoginMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // Launch at Login
            VStack(alignment: .leading, spacing: 8) {
                SettingRow(
                    title: "Launch at Login",
                    subtitle: "Start ContextScribe when you sign in"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { newValue in
                            do {
                                let service = LaunchAtLoginService.shared
                                if newValue {
                                    try service.enable()
                                    appState.launchAtLogin = true
                                } else {
                                    try service.disable()
                                    appState.launchAtLogin = false
                                }
                                appState.saveSettings()
                                refreshLaunchAtLoginMessage()
                            } catch {
                                // Show error to user
                                appState.lastError = error.localizedDescription
                                launchAtLoginMessage = error.localizedDescription
                                // Revert toggle if failed
                                appState.launchAtLogin = !newValue
                            }
                        }
                    ))
                    .labelsHidden()
                }

                if let message = launchAtLoginMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Global Hotkey
            SettingRow(
                title: "Global Hotkey",
                subtitle: "Hold or double-tap to record"
            ) {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.caption)
                    Text("Fn")
                        .fontWeight(.medium)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(6)
            }

            // Floating HUD
            SettingRow(
                title: "Floating HUD",
                subtitle: "Show status near cursor"
            ) {
                Toggle("", isOn: $appState.showFloatingHUD)
                    .labelsHidden()
            }

            Divider()

            // Usage Stats
            UsageStatsTable(appState: appState)

            Divider()

            // Reset Button
            Button(action: {
                showingResetAlert = true
            }) {
                Text("Reset Application Settings...")
                    .foregroundColor(.red)
            }
            .buttonStyle(.plain)
            .alert("Reset Settings", isPresented: $showingResetAlert) {
                Button("Cancel", role: .cancel) { }
                Button("Reset", role: .destructive) {
                    resetSettings()
                }
            } message: {
                Text("This will reset all settings to their default values. This action cannot be undone.")
            }
        }
        .onAppear {
            refreshLaunchAtLoginMessage()
        }
    }

    private func resetSettings() {
        do {
            try LaunchAtLoginService.shared.disable()
        } catch {
            launchAtLoginMessage = error.localizedDescription
        }
        appState.contextEnabled = AppConfig.StateDefaults.contextEnabled
        appState.safetyTimeout = AppConfig.StateDefaults.safetyTimeout
        appState.language = AppConfig.StateDefaults.language
        appState.maxClipboardLength = AppConfig.StateDefaults.maxClipboardLength
        appState.clipboardMaxAge = AppConfig.StateDefaults.clipboardMaxAge
        appState.allowAppName = AppConfig.StateDefaults.allowAppName
        appState.allowWindowTitle = AppConfig.StateDefaults.allowWindowTitle
        appState.allowClipboard = AppConfig.StateDefaults.allowClipboard
        appState.showFloatingHUD = AppConfig.StateDefaults.showFloatingHUD
        appState.showLiveTranscriptionPreview = AppConfig.StateDefaults.showLiveTranscriptionPreview
        appState.launchAtLogin = AppConfig.StateDefaults.launchAtLogin
        appState.debuggingEnabled = AppConfig.StateDefaults.debuggingEnabled
        appState.saveRecordingsToDownloads = AppConfig.StateDefaults.saveRecordingsToDownloads
        appState.selectedInputDeviceID = nil
        // Reset modes to defaults
        appState.modeManager.modes = ModeConfiguration.defaultModes
        appState.modeManager.saveModes()
        appState.saveSettings()
    }

    private func refreshLaunchAtLoginMessage() {
        if LaunchAtLoginService.shared.requiresUserApproval() {
            launchAtLoginMessage = LaunchAtLoginError.requiresApproval.errorDescription
        } else {
            launchAtLoginMessage = nil
        }
    }
}

// MARK: - Debugging Settings

struct DebuggingSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // Enable Debugging Toggle
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enable Debugging")
                            .font(.headline)
                            .foregroundColor(.orange)

                        Text("Capture detailed logs about context, API calls, and performance. Only enable when troubleshooting issues.")
                            .font(.subheadline)
                            .foregroundColor(.orange.opacity(0.8))
                    }

                    Spacer()

                    Toggle("", isOn: $appState.debuggingEnabled)
                        .labelsHidden()
                        .onChange(of: appState.debuggingEnabled) { _ in
                            appState.saveSettings()
                        }
                }
                .padding(20)
                .background(Color.orange.opacity(0.08))
                .cornerRadius(8)
            }

            // Debug Logs
            if appState.debuggingEnabled {
                SettingRow(
                    title: "Keep recordings in Downloads",
                    subtitle: "Copies each raw recording to Downloads/ContextScribe Recordings so you can inspect it later."
                ) {
                    Toggle("", isOn: $appState.saveRecordingsToDownloads)
                        .labelsHidden()
                        .onChange(of: appState.saveRecordingsToDownloads) { _ in
                            appState.saveSettings()
                        }
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Debug Logs")
                            .font(.headline)

                        Spacer()

                        Text("\(appState.debugLogs.count) entries")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button("Copy Logs") {
                            copyLogsToClipboard()
                        }
                        .buttonStyle(.bordered)
                        .disabled(appState.debugLogs.isEmpty)

                        Button("Clear Logs") {
                            appState.clearDebugLogs()
                        }
                        .buttonStyle(.bordered)
                    }

                    // Log entries
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if appState.debugLogs.isEmpty {
                                Text("No logs yet. Perform a dictation to see debug information here.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .padding()
                            } else {
                                ForEach(appState.debugLogs) { log in
                                    DebugLogEntryView(log: log)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 400)
                    .padding(12)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(8)
                }
            } else {
                Text("Enable debugging to see detailed logs.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
            }
        }
    }

    private func copyLogsToClipboard() {
        guard !appState.debugLogs.isEmpty else { return }
        let formattedLogs = appState.debugLogs.map(formatLogForClipboard).joined(separator: "\n\n")

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(formattedLogs, forType: .string)
    }

    private func formatLogForClipboard(_ log: DebugLog) -> String {
        var lines: [String] = []
        var header = "[\(log.formattedTimestamp)] \(log.event)"

        if let duration = log.formattedDuration {
            header += " (\(duration))"
        }

        lines.append(header)

        for (key, value) in log.details.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(key): \(value)")
        }

        return lines.joined(separator: "\n")
    }
}

struct DebugLogEntryView: View {
    let log: DebugLog

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(log.formattedTimestamp)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)

                Text(log.event)
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.semibold)

                if let duration = log.formattedDuration {
                    Spacer()
                    Text(duration)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.blue)
                }
            }

            if !log.details.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(log.details.sorted(by: { $0.key < $1.key })), id: \.key) { key, value in
                        HStack(alignment: .top) {
                            Text("\(key):")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 120, alignment: .leading)

                            Text(value)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.leading, 8)
            }
        }
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
    }
}

// MARK: - Helper Views

struct PermissionsHeaderView: View {
    let microphoneStatus: PermissionStatus
    let accessibilityStatus: PermissionStatus
    let onRequestMicrophone: () -> Void
    let onRequestAccessibility: () -> Void
    let onRefreshStatuses: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Permissions")
                    .font(.title3)
                    .fontWeight(.semibold)

                Spacer()

                Button {
                    onRefreshStatuses()
                } label: {
                    Label("Refresh status", systemImage: "arrow.clockwise")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: 12) {
                PermissionStatusCard(
                    title: "Microphone",
                    description: "Required to capture your dictation audio.",
                    status: microphoneStatus,
                    action: onRequestMicrophone
                )

                PermissionStatusCard(
                    title: "Accessibility",
                    description: "Needed to read window titles and paste text for you.",
                    status: accessibilityStatus,
                    action: onRequestAccessibility
                )
            }
        }
        .padding(16)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
    }
}

struct PermissionStatusCard: View {
    let title: String
    let description: String
    let status: PermissionStatus
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: status.iconName)
                    .foregroundColor(status.accentColor)
                Text(title)
                    .font(.headline)

                Spacer()

                Text(status.labelText)
                    .font(.caption)
                    .foregroundColor(status.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(status.accentColor.opacity(0.12))
                    .cornerRadius(6)
            }

            Text(description)
                .font(.subheadline)
                .foregroundColor(.secondary)

            if !status.isGranted {
                Button(action: action) {
                    Text(status.actionTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(8)
    }
}

private extension PermissionStatus {
    var labelText: String {
        switch self {
        case .granted:
            return "Granted"
        case .notDetermined:
            return "Not requested"
        case .denied:
            return "Not granted"
        }
    }

    var accentColor: Color {
        switch self {
        case .granted:
            return .green
        case .notDetermined:
            return .orange
        case .denied:
            return .red
        }
    }

    var iconName: String {
        switch self {
        case .granted:
            return "checkmark.shield.fill"
        case .notDetermined:
            return "questionmark.shield.fill"
        case .denied:
            return "exclamationmark.triangle.fill"
        }
    }

    var actionTitle: String {
        switch self {
        case .granted:
            return ""
        case .notDetermined:
            return "Request Access"
        case .denied:
            return "Request Again"
        }
    }
}

struct SettingRow<Content: View>: View {
    let title: String
    let subtitle: String
    var statusText: String?
    var statusColor: Color
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.statusText = nil
        self.statusColor = .secondary
        self.content = content()
    }

    /// Row that shows a colored status line instead of a control.
    init(title: String, subtitle: String, statusText: String, statusColor: Color) where Content == EmptyView {
        self.title = title
        self.subtitle = subtitle
        self.statusText = statusText
        self.statusColor = statusColor
        self.content = EmptyView()
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                if let statusText {
                    Text(statusText)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(statusColor)
                }
            }

            Spacer()

            content
        }
    }
}

struct UsageStatsTable: View {
    @ObservedObject var appState: AppState

    private struct Column {
        let title: String
        let record: DailyUsageRecord
        let color: Color
    }

    private var columns: [Column] {
        [
            Column(title: "Today", record: appState.usageToday, color: .blue),
            Column(title: "Last 30 Days", record: appState.usageLast30Days, color: .purple),
            Column(title: "Lifetime", record: appState.usageLifetime, color: .orange),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Usage")
                .font(.headline)

            HStack(spacing: 12) {
                ForEach(columns, id: \.title) { col in
                    usageColumn(col)
                }
            }
        }
    }

    private func usageColumn(_ col: Column) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(col.title.uppercased())
                .font(.caption)
                .fontWeight(.bold)
                .foregroundColor(col.color)

            statRow(icon: "clock", label: "Time", value: formatTime(col.record.audioSeconds))
            statRow(icon: "arrow.up.arrow.down", label: "Requests", value: formatNumber(col.record.requests))
            statRow(icon: "text.word.spacing", label: "Words", value: formatNumber(col.record.words))
            statRow(icon: "speedometer", label: "WPM", value: formatWordsPerMin(words: col.record.words, seconds: col.record.audioSeconds))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(col.color.opacity(0.06))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(col.color.opacity(0.15), lineWidth: 1)
        )
    }

    private func statRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 14)

            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)

            Spacer()

            Text(value)
                .font(.system(.subheadline, design: .rounded))
                .fontWeight(.semibold)
        }
    }

    private func formatTime(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        } else if seconds < 3600 {
            let m = seconds / 60
            let s = seconds % 60
            return "\(m)m \(s)s"
        } else {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return "\(h)h \(m)m"
        }
    }

    private func formatNumber(_ value: Int) -> String {
        value.formatted()
    }

    private func formatWordsPerMin(words: Int, seconds: Int) -> String {
        guard seconds > 0 else { return "\u{2014}" }
        let wpm = Double(words) / (Double(seconds) / 60.0)
        return "\(Int(wpm.rounded()))"
    }
}

// MARK: - Preview

#Preview {
    SettingsView()
        .environmentObject(AppState())
}
