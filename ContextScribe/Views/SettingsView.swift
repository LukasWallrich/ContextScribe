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
                subtitle: "Shows interim text while you speak: every half second when transcribing locally, every 4 seconds with two-step remote transcription. Not available in single-pass mode."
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

            // Operator Commands
            SettingRow(
                title: "Enable Operator Commands",
                subtitle: "Say \"Operator\" followed by a command to use AI as an editor instead of a transcriptionist."
            ) {
                Toggle("", isOn: $appState.operatorEnabled)
                    .labelsHidden()
                    .onChange(of: appState.operatorEnabled) { _ in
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

// MARK: - Account Settings

struct AccountSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var openAIAPIKeyInput = ""
    @State private var geminiAPIKeyInput = ""
    @State private var showingAlert = false
    @State private var alertMessage = ""
    @State private var advancedExpanded = false
    @State private var showingURLResetAlert = false
    @State private var pendingURLModel = ""
    @State private var localModelStatus: String?
    @State private var isPreparingLocalModel = false

    private let keychainService = KeychainService()
    private let localTranscriptionService = LocalTranscriptionService()

    private var onePassModels: [(label: String, tag: String)] {
        [
            ("gemini-2.5-flash-lite (Recommended)", "gemini-2.5-flash-lite"),
            ("gemini-3-flash-preview", "gemini-3-flash-preview"),
            ("gpt-audio-mini (OpenAI)", "gpt-audio-mini"),
        ]
    }

    private var twoStepModels: [(label: String, tag: String)] {
        [
            ("gemini-2.5-flash-lite", "gemini-2.5-flash-lite"),
            ("gemini-3-flash-preview", "gemini-3-flash-preview"),
            ("gpt-6-luna", "gpt-6-luna"),
            ("gpt-4o-mini", "gpt-4o-mini"),
            ("gpt-4o", "gpt-4o"),
        ]
    }

    private var currentModelList: [(label: String, tag: String)] {
        appState.useSinglePass ? onePassModels : twoStepModels
    }

    /// Fallback models: one-pass models from the *other* provider than the primary.
    private var fallbackModelList: [(label: String, tag: String)] {
        let primaryIsGemini = appState.refinementModel.contains("gemini")
        if primaryIsGemini {
            return [
                ("gpt-audio-mini", "gpt-audio-mini"),
            ]
        } else {
            return [
                ("gemini-2.5-flash-lite", "gemini-2.5-flash-lite"),
                ("gemini-3-flash-preview", "gemini-3-flash-preview"),
            ]
        }
    }

    private var isCustomURL: Bool {
        let url = appState.apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return url != AppConfig.API.defaultBaseURL && url != AppConfig.API.geminiOpenAIBaseURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // API Key Section
            VStack(alignment: .leading, spacing: 12) {
                Text("API Keys")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 12) {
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

            // Local transcription (offline, no LLM cleanup)
            VStack(alignment: .leading, spacing: 8) {
                SettingRow(
                    title: "Local Transcription",
                    subtitle: "\(LocalTranscriptionService.modelName) on this Mac. Audio never leaves the Mac."
                ) {
                    Toggle("", isOn: $appState.useLocalTranscription)
                        .labelsHidden()
                        .onChange(of: appState.useLocalTranscription) { enabled in
                            appState.saveSettings()
                            if enabled { prepareLocalModel() }
                        }
                }

                if appState.useLocalTranscription {
                    SettingRow(
                        title: "AI Cleanup",
                        subtitle: appState.localPostProcessing
                            ? "Sends the transcript text (not audio) to \(appState.refinementModel) to apply vocabulary, context, snippets and mode rules."
                            : "Off: pastes Nano's transcript as is (punctuated, fillers removed; no vocabulary). Fully offline."
                    ) {
                        Toggle("", isOn: $appState.localPostProcessing)
                            .labelsHidden()
                            .onChange(of: appState.localPostProcessing) { _ in
                                appState.saveSettings()
                            }
                    }

                    HStack(spacing: 8) {
                        Button(isPreparingLocalModel ? "Preparing…" : "Prepare Model") {
                            prepareLocalModel()
                        }
                        .buttonStyle(.bordered)
                        .disabled(isPreparingLocalModel)

                        if let status = localModelStatus {
                            Text(status)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // Processing Mode
            SettingRow(
                title: "Processing Mode",
                subtitle: appState.useSinglePass
                    ? "Transcribe and refine in a single call"
                    : "Separate transcription then refinement"
            ) {
                Picker("", selection: $appState.useSinglePass) {
                    Text("One-Pass").tag(true)
                    Text("Two-Step").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .onChange(of: appState.useSinglePass) { _ in
                    ensureModelCompatibility()
                    appState.saveSettings()
                }
            }

            // Refinement Model
            SettingRow(
                title: "Refinement Model",
                subtitle: "Model used to clean up and format transcriptions"
            ) {
                Picker("", selection: $appState.refinementModel) {
                    ForEach(currentModelList, id: \.tag) { model in
                        Text(model.label).tag(model.tag)
                    }
                }
                .frame(width: 300)
                .onChange(of: appState.refinementModel) { newModel in
                    autoSetBaseURL(for: newModel)
                    appState.saveSettings()
                }
            }

            // Fallback Provider
            VStack(alignment: .leading, spacing: 8) {
                SettingRow(
                    title: "Fallback Provider",
                    subtitle: appState.hasBothAPIKeys
                        ? "If primary fails, try the other provider"
                        : "Requires both OpenAI and Gemini API keys"
                ) {
                    Toggle("", isOn: $appState.useFallbackProvider)
                        .labelsHidden()
                        .disabled(!appState.hasBothAPIKeys)
                        .onChange(of: appState.useFallbackProvider) { _ in
                            appState.saveSettings()
                        }
                }

                if appState.useFallbackProvider && appState.hasBothAPIKeys {
                    SettingRow(
                        title: "Fallback Model",
                        subtitle: "Model to use when primary provider fails"
                    ) {
                        Picker("", selection: $appState.fallbackModel) {
                            Text("Auto (\(appState.effectiveFallbackModel))").tag("")
                            ForEach(fallbackModelList, id: \.tag) { model in
                                Text(model.label).tag(model.tag)
                            }
                        }
                        .frame(width: 300)
                        .onChange(of: appState.fallbackModel) { _ in
                            appState.saveSettings()
                        }
                    }
                }
            }

            // Advanced Settings
            DisclosureGroup(isExpanded: $advancedExpanded) {
                VStack(alignment: .leading, spacing: 16) {
                    SettingRow(
                        title: "API Base URL",
                        subtitle: "Change this to use Groq or other OpenAI-compatible APIs"
                    ) {
                        TextField("https://api.openai.com/v1", text: $appState.apiBaseURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                            .onChange(of: appState.apiBaseURL) { _ in
                                appState.saveSettings()
                            }
                    }

                    if !appState.useSinglePass {
                        SettingRow(
                            title: "Transcription Model",
                            subtitle: "Model used for speech-to-text (e.g., gpt-transcribe)"
                        ) {
                            TextField("gpt-transcribe", text: $appState.transcriptionModel)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 300)
                                .onChange(of: appState.transcriptionModel) { _ in
                                    appState.saveSettings()
                                }
                        }
                    }

                    if appState.apiBaseURL.contains("groq.com") {
                        Text("Tip: For Groq, use model 'whisper-large-v3-turbo' for maximum speed.")
                            .font(.caption)
                            .foregroundColor(.blue)
                    }

                    Button("Reset to Defaults") {
                        resetAdvancedToDefaults()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 8)
            } label: {
                Text("Advanced API Settings")
                    .font(.headline)
            }

        }
        .alert("API Key", isPresented: $showingAlert) {
            Button("OK") { }
        } message: {
            Text(alertMessage)
        }
        .alert("Custom API URL", isPresented: $showingURLResetAlert) {
            Button("Reset URL") {
                applyURLForModel(pendingURLModel)
            }
            Button("Keep Custom URL", role: .cancel) { }
        } message: {
            Text("You have a custom API Base URL set. Would you like to reset it to match the selected model's provider?")
        }
        .onAppear {
            loadAPIKeys()
        }
    }

    /// Installs the Python dependencies and downloads the model (~0.9 GB on first run).
    private func prepareLocalModel() {
        guard !isPreparingLocalModel else { return }
        isPreparingLocalModel = true
        localModelStatus = "Installing and downloading the model (first run: ~0.9 GB)…"
        Task {
            let status: String
            do {
                try await localTranscriptionService.warmUp()
                status = "Ready."
            } catch {
                status = error.localizedDescription
            }
            await MainActor.run {
                localModelStatus = status
                isPreparingLocalModel = false
            }
        }
    }

    private func ensureModelCompatibility() {
        let validTags = currentModelList.map { $0.tag }
        if !validTags.contains(appState.refinementModel) {
            let newDefault = appState.useSinglePass ? "gemini-2.5-flash-lite" : "gemini-2.5-flash-lite"
            appState.refinementModel = newDefault
            autoSetBaseURL(for: newDefault)
        }
    }

    private func autoSetBaseURL(for model: String) {
        if isCustomURL {
            pendingURLModel = model
            showingURLResetAlert = true
        } else {
            applyURLForModel(model)
        }
    }

    private func applyURLForModel(_ model: String) {
        if model.contains("gemini") {
            appState.apiBaseURL = AppConfig.API.geminiOpenAIBaseURL
        } else if model.hasPrefix("gpt") {
            appState.apiBaseURL = AppConfig.API.defaultBaseURL
        }
        appState.saveSettings()
    }

    private func resetAdvancedToDefaults() {
        applyURLForModel(appState.refinementModel)
        appState.transcriptionModel = AppConfig.StateDefaults.transcriptionModel
        appState.saveSettings()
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

            // Global Hotkeys
            HotkeySettingsSection(appState: appState)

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
        appState.resetToDefaults()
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

/// Editable list of dictation hotkeys. Each hotkey is a chord of modifier keys, toggled
/// with chips rather than recorded from the keyboard, so editing never triggers dictation.
struct HotkeySettingsSection: View {
    @ObservedObject var appState: AppState

    /// Offered by "Add Hotkey", in order, skipping ones already configured.
    private static let suggestions: [Hotkey] = [
        .fn, .controlCommand, Hotkey([.control, .option]), Hotkey([.option, .command]),
        Hotkey([.control, .shift]), Hotkey([.control, .option, .command]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(
                title: "Global Hotkeys",
                subtitle: "Hold to record, double-tap to latch, triple-tap to toggle accumulation"
            ) {
                Button("Add Hotkey") { addHotkey() }
                    .disabled(nextSuggestion == nil)
            }

            ForEach(Array(appState.hotkeys.enumerated()), id: \.element) { index, hotkey in
                HStack(spacing: 6) {
                    ForEach(Hotkey.orderedModifiers, id: \.symbol) { modifier in
                        modifierChip(modifier, in: hotkey, at: index)
                    }
                    Text(hotkey.spokenName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.leading, 6)
                    Spacer()
                    Button {
                        removeHotkey(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(appState.hotkeys.count <= 1)
                    .help(appState.hotkeys.count <= 1 ? "Keep at least one hotkey" : "Remove this hotkey")
                }
            }

            Text("Each hotkey is the exact set of modifiers held together. Pressing another key while holding one cancels it, so shortcuts such as ⌃⌘F still work.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modifierChip(
        _ modifier: (flag: NSEvent.ModifierFlags, symbol: String, name: String),
        in hotkey: Hotkey,
        at index: Int
    ) -> some View {
        let isOn = hotkey.modifiers.contains(modifier.flag)
        var toggled = hotkey.modifiers
        if isOn { toggled.remove(modifier.flag) } else { toggled.insert(modifier.flag) }
        let candidate = Hotkey(toggled)
        // Block edits that would leave an empty chord or duplicate another hotkey.
        let allowed = !candidate.isEmpty && !appState.hotkeys.contains(candidate)

        // Not `.disabled`: that would also fade a chip that is on but can't be turned off.
        return Button {
            guard allowed else { return }
            replaceHotkey(at: index, with: candidate)
        } label: {
            Text(modifier.symbol)
                .fontWeight(.medium)
                .frame(minWidth: 22)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(isOn ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                .foregroundColor(isOn ? .white : .primary)
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.secondary.opacity(isOn ? 0 : 0.4), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .opacity(allowed || isOn ? 1 : 0.4)
        .help(allowed ? modifier.name : (isOn ? "A hotkey needs at least one key" : "Already used by another hotkey"))
    }

    private var nextSuggestion: Hotkey? {
        Self.suggestions.first { !appState.hotkeys.contains($0) }
    }

    private func addHotkey() {
        guard let hotkey = nextSuggestion else { return }
        appState.hotkeys.append(hotkey)
        appState.saveSettings()
    }

    private func replaceHotkey(at index: Int, with hotkey: Hotkey) {
        guard appState.hotkeys.indices.contains(index) else { return }
        appState.hotkeys[index] = hotkey
        appState.saveSettings()
    }

    private func removeHotkey(at index: Int) {
        guard appState.hotkeys.count > 1, appState.hotkeys.indices.contains(index) else { return }
        appState.hotkeys.remove(at: index)
        appState.saveSettings()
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
