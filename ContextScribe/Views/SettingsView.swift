import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: SettingsTab = .general
    @State private var apiKeyInput = ""
    @State private var showingKeychainError = false
    @State private var keychainErrorMessage = ""

    private let keychainService = KeychainService()

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General"
        case dictation = "Dictation"
        case modes = "Modes"
        case vocabularySnippets = "Vocabulary & Snippets"
        case account = "Account & API"
        case context = "Context & Privacy"
        case debugging = "Debugging"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .dictation: return "mic.fill"
            case .modes: return "list.bullet.rectangle"
            case .vocabularySnippets: return "character.book.closed"
            case .account: return "key.fill"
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
            case .account: return .gray
            case .context: return .purple
            case .general: return .gray
            case .debugging: return .orange
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            // Sidebar
            VStack(alignment: .leading, spacing: 12) {
                // Navigation items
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
            }
            .navigationSplitViewColumnWidth(220)
        } detail: {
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
                    case .account:
                        AccountSettingsView()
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
                subtitle: "Shows interim text during two-step transcription. Not available in single-pass mode."
            ) {
                Toggle("", isOn: $appState.showLiveTranscriptionPreview)
                    .labelsHidden()
                    .disabled(!appState.isLiveTranscriptionPreviewAvailable)
                    .onChange(of: appState.showLiveTranscriptionPreview) { _ in
                        appState.saveSettings()
                    }
            }

            if !appState.isLiveTranscriptionPreviewAvailable {
                Text("Live preview is disabled because single-pass processing is active for the current provider/model.")
                    .font(.caption)
                    .foregroundColor(.secondary)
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

// MARK: - Account Settings

struct AccountSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var openAIAPIKeyInput = ""
    @State private var geminiAPIKeyInput = ""
    @State private var showingAlert = false
    @State private var alertMessage = ""

    private let keychainService = KeychainService()

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // API Key Section
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Keys")
                            .font(.headline)
                        Text("Store separate OpenAI and Gemini keys so switching providers does not overwrite either one.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("OpenAI API Key")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)

                        HStack {
                            SecureField("Paste your OpenAI key", text: $openAIAPIKeyInput)
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(Color(NSColor.textBackgroundColor))
                                .cornerRadius(6)
                                .font(.system(.body, design: .monospaced))

                            Button("Save") {
                                updateOpenAIAPIKey()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Gemini API Key")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)

                        HStack {
                            SecureField("Paste your Gemini key", text: $geminiAPIKeyInput)
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(Color(NSColor.textBackgroundColor))
                                .cornerRadius(6)
                                .font(.system(.body, design: .monospaced))

                            Button("Save") {
                                updateGeminiAPIKey()
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                            Text("Stored securely in macOS Keychain. You can keep both keys at the same time.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(16)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
            }

            // Refinement Model
            SettingRow(
                title: "Refinement Model",
                subtitle: "The brain that fixes your context"
            ) {
                Picker("", selection: $appState.refinementModel) {
                    Text("gemini-2.5-flash-lite (Recommended)").tag("gemini-2.5-flash-lite")
                    Text("gemini-3-flash-preview").tag("gemini-3-flash-preview")
                    Text("gpt-audio-mini (OpenAI one-pass)").tag("gpt-audio-mini")
                    Text("gpt-5-nano").tag("gpt-5-nano")
                    Text("gpt-5-mini").tag("gpt-5-mini")
                    Text("gpt-4o-mini").tag("gpt-4o-mini")
                    Text("gpt-4o").tag("gpt-4o")
                }
                .frame(width: 250)
                .onChange(of: appState.refinementModel) { _ in
                    appState.saveSettings()
                }
            }

            SettingRow(
                title: "Single-Pass Audio + Refinement",
                subtitle: "Use one multimodal call with audio input (OpenAI or Gemini) instead of separate transcription and refinement calls."
            ) {
                Toggle("", isOn: $appState.useSinglePassGemini)
                    .labelsHidden()
                    .onChange(of: appState.useSinglePassGemini) { _ in
                        appState.saveSettings()
                    }
            }

            Divider()

            // Advanced API Settings
            VStack(alignment: .leading, spacing: 16) {
                Text("Advanced API Settings")
                    .font(.headline)

                SettingRow(
                    title: "API Base URL",
                    subtitle: "Change this to use Gemini, Groq, or other OpenAI-compatible APIs"
                ) {
                    TextField("https://api.openai.com/v1", text: $appState.apiBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                        .onChange(of: appState.apiBaseURL) { _ in
                            appState.saveSettings()
                        }
                }

                HStack(spacing: 8) {
                    Button("Use OpenAI One-Pass Defaults") {
                        applyOpenAISinglePassDefaults()
                    }
                    .buttonStyle(.bordered)

                    Button("Use Gemini Single-Pass Defaults") {
                        applyGeminiSinglePassDefaults()
                    }
                    .buttonStyle(.bordered)

                    Text("Sets base URL, model, and enables one-pass mode.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                SettingRow(
                    title: "Transcription Model",
                    subtitle: appState.useSinglePassGemini
                        ? "Not used in single-pass mode"
                        : "Model used for speech-to-text in two-step mode (e.g., whisper-1)"
                ) {
                    TextField("whisper-1", text: $appState.transcriptionModel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                        .disabled(appState.useSinglePassGemini)
                        .opacity(appState.useSinglePassGemini ? 0.5 : 1.0)
                        .onChange(of: appState.transcriptionModel) { _ in
                            appState.saveSettings()
                        }
                }
                
                if appState.apiBaseURL.contains("groq.com") {
                    Text("Tip: For Groq, use model 'whisper-large-v3-turbo' for maximum speed.")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            Divider()

            // Usage Stats
            VStack(alignment: .leading, spacing: 12) {
                Text("Usage this session")
                    .font(.headline)

                HStack(spacing: 16) {
                    UsageCard(
                        title: "AUDIO PROCESSED",
                        value: formatSeconds(appState.audioProcessedSeconds),
                        color: .blue
                    )

                    UsageCard(
                        title: "REQUESTS",
                        value: "\(appState.requestCount)",
                        color: .purple
                    )
                }
            }
        }
        .alert("API Key", isPresented: $showingAlert) {
            Button("OK") { }
        } message: {
            Text(alertMessage)
        }
        .onAppear {
            loadAPIKeys()
        }
    }

    private func loadAPIKeys() {
        if let openAIKey = try? keychainService.loadAPIKey(forAccount: AppConfig.Security.openAIKeychainAccountName) {
            openAIAPIKeyInput = maskedKey(openAIKey)
        }
        if let geminiKey = try? keychainService.loadAPIKey(forAccount: AppConfig.Security.geminiKeychainAccountName) {
            geminiAPIKeyInput = maskedKey(geminiKey)
        }
    }

    private func updateOpenAIAPIKey() {
        guard let masked = updateAPIKey(
            rawKey: openAIAPIKeyInput,
            accountName: AppConfig.Security.openAIKeychainAccountName,
            providerDisplayName: "OpenAI-compatible"
        ) else {
            return
        }
        openAIAPIKeyInput = masked
    }

    private func updateGeminiAPIKey() {
        guard let masked = updateAPIKey(
            rawKey: geminiAPIKeyInput,
            accountName: AppConfig.Security.geminiKeychainAccountName,
            providerDisplayName: "Gemini"
        ) else {
            return
        }
        geminiAPIKeyInput = masked
    }

    private func updateAPIKey(rawKey: String, accountName: String, providerDisplayName: String) -> String? {
        guard !rawKey.isEmpty && !rawKey.contains("•") else {
            alertMessage = "Please enter a valid API key"
            showingAlert = true
            return nil
        }

        do {
            try keychainService.updateAPIKey(rawKey, forAccount: accountName)
            alertMessage = "\(providerDisplayName) API key updated successfully"
            showingAlert = true
            return maskedKey(rawKey)
        } catch {
            alertMessage = "Failed to save API key: \(error.localizedDescription)"
            showingAlert = true
            return nil
        }
    }

    private func maskedKey(_ key: String) -> String {
        String(repeating: "•", count: min(key.count, 30))
    }

    private func applyGeminiSinglePassDefaults() {
        appState.apiBaseURL = AppConfig.API.geminiOpenAIBaseURL
        appState.refinementModel = AppConfig.API.geminiSinglePassModel
        appState.useSinglePassGemini = true
        appState.saveSettings()
    }

    private func applyOpenAISinglePassDefaults() {
        appState.apiBaseURL = AppConfig.API.defaultBaseURL
        appState.refinementModel = AppConfig.API.openAISinglePassModel
        appState.useSinglePassGemini = true
        appState.saveSettings()
    }

    private func formatSeconds(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let secs = seconds % 60
        return String(format: "%dm %ds", minutes, secs)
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
                    Slider(value: $appState.safetyTimeout, in: 60...600, step: 60)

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
        if seconds >= 600 {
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
        appState.refinementModel = AppConfig.StateDefaults.refinementModel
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
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            Spacer()

            content
        }
    }
}

struct UsageCard: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(color)

            Text(value)
                .font(.system(size: 32, weight: .bold))
                .foregroundColor(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(color.opacity(0.1))
        .cornerRadius(8)
    }
}

// MARK: - Preview

#Preview {
    SettingsView()
        .environmentObject(AppState())
}
