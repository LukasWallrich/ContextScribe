import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: SettingsTab = .dictation
    @State private var searchText = ""
    @State private var apiKeyInput = ""
    @State private var showingKeychainError = false
    @State private var keychainErrorMessage = ""

    private let keychainService = KeychainService()

    enum SettingsTab: String, CaseIterable, Identifiable {
        case dictation = "Dictation"
        case account = "Account & API"
        case context = "Context & Privacy"
        case general = "General"
        case debugging = "Debugging"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .dictation: return "mic.fill"
            case .account: return "key.fill"
            case .context: return "wand.and.stars"
            case .general: return "gearshape.fill"
            case .debugging: return "ant.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .dictation: return .blue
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
                // Search bar
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.gray)
                    TextField("Search", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)
                .padding(.horizontal)
                .padding(.top, 8)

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
                    // Title
                    Text(selectedTab.rawValue)
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .padding(.bottom, 8)

                    // Content based on selected tab
                    switch selectedTab {
                    case .dictation:
                        DictationSettingsView()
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
        }
        .frame(minWidth: 800, minHeight: 600)
    }
}

// MARK: - Dictation Settings

struct DictationSettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Transcription Language
            SettingRow(
                title: "Transcription Language",
                subtitle: "Used by the Whisper model (STT)"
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
                Picker("", selection: .constant("default")) {
                    Text("MacBook Pro").tag("default")
                    Text("Built-in Microphone").tag("built-in")
                }
                .frame(width: 200)
            }

            // Sound Feedback
            SettingRow(
                title: "Sound Feedback",
                subtitle: "Play a chime when recording starts/stops"
            ) {
                Toggle("", isOn: $appState.playSounds)
                    .labelsHidden()
            }

            // Smart Punctuation
            SettingRow(
                title: "Smart Punctuation",
                subtitle: "Automatically infer commas and periods"
            ) {
                Toggle("", isOn: $appState.smartPunctuation)
                    .labelsHidden()
            }
        }
    }
}

// MARK: - Account Settings

struct AccountSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var apiKeyInput = ""
    @State private var showingAlert = false
    @State private var alertMessage = ""

    private let keychainService = KeychainService()

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // API Key Section
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("OpenAI API Key")
                            .font(.headline)
                        Text("Get your API key from https://platform.openai.com/api-keys")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Paste your API key below:")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)

                        HStack {
                            SecureField("Paste your API key here", text: $apiKeyInput)
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(Color(NSColor.textBackgroundColor))
                                .cornerRadius(6)
                                .font(.system(.body, design: .monospaced))

                            Button("Save") {
                                updateAPIKey()
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                            Text("Stored securely in macOS Keychain. Never shared.")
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
                    Text("gpt-5-nano (Recommended)").tag("gpt-5-nano")
                    Text("gpt-4o-mini").tag("gpt-4o-mini")
                    Text("gpt-4o").tag("gpt-4o")
                }
                .frame(width: 250)
                .onChange(of: appState.refinementModel) { _ in
                    appState.saveSettings()
                }
            }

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
            loadAPIKey()
        }
    }

    private func loadAPIKey() {
        if let key = try? keychainService.loadAPIKey() {
            // Show masked version
            apiKeyInput = String(repeating: "•", count: min(key.count, 30))
        }
    }

    private func updateAPIKey() {
        guard !apiKeyInput.isEmpty && !apiKeyInput.contains("•") else {
            alertMessage = "Please enter a valid API key"
            showingAlert = true
            return
        }

        do {
            try keychainService.updateAPIKey(apiKeyInput)
            alertMessage = "API key updated successfully"
            showingAlert = true
            // Mask the input after saving
            apiKeyInput = String(repeating: "•", count: min(apiKeyInput.count, 30))
        } catch {
            alertMessage = "Failed to save API key: \(error.localizedDescription)"
            showingAlert = true
        }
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
    @State private var allowAppName = true
    @State private var allowWindowTitle = true
    @State private var allowClipboard = true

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
                    Toggle(isOn: $allowAppName) {
                        Text("Active App Name (e.g., \"Mail\")")
                    }

                    Toggle(isOn: $allowWindowTitle) {
                        Text("Window Title (e.g., \"Re: Invoice\")")
                    }

                    Toggle(isOn: $allowClipboard) {
                        Text("Clipboard Content (Last 2000 chars)")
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
}

// MARK: - General Settings

struct GeneralSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var showingResetAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            // Launch at Login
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
                        } catch {
                            // Show error to user
                            appState.lastError = error.localizedDescription
                            // Revert toggle if failed
                            appState.launchAtLogin = !newValue
                        }
                    }
                ))
                .labelsHidden()
            }

            // Global Hotkey
            SettingRow(
                title: "Global Hotkey",
                subtitle: "Hold to record"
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
    }

    private func resetSettings() {
        appState.contextEnabled = true
        appState.safetyTimeout = 300.0
        appState.language = "en"
        appState.refinementModel = "gpt-4o-mini"
        appState.playSounds = true
        appState.smartPunctuation = true
        appState.showFloatingHUD = true
        appState.launchAtLogin = false
        appState.debuggingEnabled = false
        appState.saveSettings()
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
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Debug Logs")
                            .font(.headline)

                        Spacer()

                        Text("\(appState.debugLogs.count) entries")
                            .font(.caption)
                            .foregroundColor(.secondary)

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
