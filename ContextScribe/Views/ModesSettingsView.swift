import SwiftUI

struct ModesSettingsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModeId: String? = "standard"
    @State private var previousSelectedModeId: String?
    @State private var showingAddModeSheet = false
    @State private var showingAddAppSheet = false
    @State private var showingResetAlert = false
    @State private var editedPromptRules: String = ""
    @State private var hasUnsavedChanges = false
    @State private var refreshID = UUID()  // Force view refresh

    var selectedMode: ModeConfiguration? {
        appState.modeManager.modes.first { $0.id == selectedModeId }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            // Left column: Mode list
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Available Modes")
                        .font(.headline)
                    Spacer()
                    Button(action: { showingAddModeSheet = true }) {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add custom mode")
                }

                List(appState.modeManager.modes, selection: $selectedModeId) { mode in
                    ModeListRow(mode: mode, isSelected: selectedModeId == mode.id)
                        .tag(mode.id)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 200)
            }
            .frame(width: 220)

            // Right column: Mode details
            if let mode = selectedMode {
                ModeDetailView(
                    mode: mode,
                    editedPromptRules: $editedPromptRules,
                    hasUnsavedChanges: $hasUnsavedChanges,
                    showingAddAppSheet: $showingAddAppSheet,
                    showingResetAlert: $showingResetAlert,
                    onSave: saveChanges,
                    onDelete: deleteMode,
                    onAppRemoved: { refreshID = UUID() }
                )
                .environmentObject(appState)
                .id(refreshID)  // Force refresh when apps are added/removed
            } else {
                VStack {
                    Spacer()
                    Text("Select a mode to view details")
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: selectedModeId) { newValue in
            // Auto-save current mode's changes before switching
            saveCurrentChangesIfNeeded(for: previousSelectedModeId)

            if let mode = appState.modeManager.modes.first(where: { $0.id == newValue }) {
                editedPromptRules = mode.promptRules
                hasUnsavedChanges = false
            }

            previousSelectedModeId = newValue
        }
        .onAppear {
            previousSelectedModeId = selectedModeId
            if let mode = selectedMode {
                editedPromptRules = mode.promptRules
            }
        }
        .sheet(isPresented: $showingAddModeSheet) {
            AddModeSheet(onAdd: { newMode in
                appState.modeManager.addMode(newMode)
                selectedModeId = newMode.id
            })
        }
        .sheet(isPresented: $showingAddAppSheet) {
            if let mode = selectedMode {
                AddAppSheet(
                    mode: mode,
                    existingBundleIDs: appState.modeManager.allAssignedBundleIDs(),
                    onAdd: { bundleID in
                        addAppToMode(bundleID)
                    }
                )
            }
        }
        .alert("Reset to Default", isPresented: $showingResetAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Reset", role: .destructive) {
                if let mode = selectedMode {
                    appState.modeManager.resetToDefault(mode)
                    editedPromptRules = appState.modeManager.modes.first { $0.id == mode.id }?.promptRules ?? ""
                    hasUnsavedChanges = false
                }
            }
        } message: {
            Text("This will reset the prompt rules and app associations to their original defaults. This cannot be undone.")
        }
    }

    private func saveChanges() {
        guard var mode = selectedMode else { return }
        mode.promptRules = editedPromptRules
        appState.modeManager.updateMode(mode)
        hasUnsavedChanges = false
    }

    private func deleteMode() {
        guard let mode = selectedMode, !mode.isBuiltIn else { return }
        appState.modeManager.deleteMode(mode)
        selectedModeId = "standard"
    }

    private func addAppToMode(_ bundleID: String) {
        guard var mode = selectedMode else { return }
        if !mode.associatedBundleIDs.contains(bundleID) {
            mode.associatedBundleIDs.append(bundleID)
            appState.modeManager.updateMode(mode)
            // Force view refresh
            refreshID = UUID()
        }
    }

    private func saveCurrentChangesIfNeeded(for modeId: String?) {
        guard hasUnsavedChanges,
              let modeId,
              var mode = appState.modeManager.modes.first(where: { $0.id == modeId }) else { return }
        mode.promptRules = editedPromptRules
        appState.modeManager.updateMode(mode)
        hasUnsavedChanges = false
    }
}

// MARK: - Mode List Row

struct ModeListRow: View {
    let mode: ModeConfiguration
    let isSelected: Bool

    var modeColor: Color {
        switch mode.color {
        case "blue": return .blue
        case "green": return .green
        case "purple": return .purple
        case "orange": return .orange
        case "red": return .red
        case "gray": return .gray
        default: return .blue
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: mode.iconName)
                .foregroundColor(modeColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(mode.name)
                        .fontWeight(.medium)
                    if !mode.isBuiltIn {
                        Text("Custom")
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.2))
                            .cornerRadius(3)
                    }
                }
                Text("\(mode.associatedBundleIDs.count) apps")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Mode Detail View

struct ModeDetailView: View {
    let mode: ModeConfiguration
    @Binding var editedPromptRules: String
    @Binding var hasUnsavedChanges: Bool
    @Binding var showingAddAppSheet: Bool
    @Binding var showingResetAlert: Bool
    let onSave: () -> Void
    let onDelete: () -> Void
    let onAppRemoved: () -> Void
    @EnvironmentObject var appState: AppState
    @State private var justSaved: Bool = false

    var isModified: Bool {
        appState.modeManager.isModified(mode)
    }

    var modeColor: Color {
        switch mode.color {
        case "blue": return .blue
        case "green": return .green
        case "purple": return .purple
        case "orange": return .orange
        case "red": return .red
        case "gray": return .gray
        default: return .blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Header
            HStack {
                Image(systemName: mode.iconName)
                    .font(.title)
                    .foregroundColor(modeColor)

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(mode.name)
                            .font(.title2)
                            .fontWeight(.bold)

                        if isModified || justSaved {
                            Text("Modified")
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.2))
                                .cornerRadius(4)
                        }
                    }
                    Text(mode.description)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            Divider()

            // Associated Apps Section
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Associated Applications")
                        .font(.headline)

                    Spacer()

                    Button(action: { showingAddAppSheet = true }) {
                        Label("Add App", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }

                if mode.associatedBundleIDs.isEmpty {
                    Text(mode.id == "standard"
                         ? "Standard mode is the fallback for apps without a specific mode."
                         : "No apps associated with this mode yet.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(8)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(mode.associatedBundleIDs, id: \.self) { bundleID in
                                AppAssociationRow(
                                    bundleID: bundleID,
                                    onRemove: {
                                        removeApp(bundleID)
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                    .padding(8)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                }
            }

            // Prompt Rules Section
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Formatting Rules")
                        .font(.headline)

                    Spacer()

                    if mode.isBuiltIn {
                        Button("Reset to Default") {
                            showingResetAlert = true
                        }
                        .buttonStyle(.bordered)
                        .disabled(!isModified && !hasUnsavedChanges)
                    }
                }

                Text("These rules are included in the AI prompt to control how your dictation is formatted:")
                    .font(.caption)
                    .foregroundColor(.secondary)

                HStack {
                    Spacer()
                    if hasUnsavedChanges {
                        Button("Save Changes") {
                            onSave()
                            justSaved = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                justSaved = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                TextEditor(text: $editedPromptRules)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                    )
                    .onChange(of: editedPromptRules) { newValue in
                        hasUnsavedChanges = newValue != mode.promptRules
                        justSaved = false
                    }
            }

            Spacer()

            // Delete button for custom modes
            if !mode.isBuiltIn {
                HStack {
                    Spacer()
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete Mode", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func removeApp(_ bundleID: String) {
        var updatedMode = mode
        updatedMode.associatedBundleIDs.removeAll { $0 == bundleID }
        appState.modeManager.updateMode(updatedMode)
        onAppRemoved()
    }
}

// MARK: - App Association Row

struct AppAssociationRow: View {
    let bundleID: String
    let onRemove: () -> Void

    var appName: String {
        // Try to get the app name from the bundle ID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        // Fallback to extracting name from bundle ID
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    var body: some View {
        HStack {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "app.fill")
                    .frame(width: 24, height: 24)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(appName)
                    .fontWeight(.medium)
                Text(bundleID)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(6)
    }
}

// MARK: - Add Mode Sheet

struct AddModeSheet: View {
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var promptRules = ""
    @State private var selectedColor = "blue"
    @State private var selectedIcon = "doc.text"

    let onAdd: (ModeConfiguration) -> Void

    let availableColors = ["blue", "green", "purple", "orange", "red", "gray"]
    let availableIcons = [
        "doc.text", "envelope.fill", "chevron.left.forwardslash.chevron.right",
        "bubble.left.and.bubble.right.fill", "note.text", "pencil",
        "book.fill", "globe", "briefcase.fill", "graduationcap.fill"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Create Custom Mode")
                .font(.title2)
                .fontWeight(.bold)

            VStack(alignment: .leading, spacing: 16) {
                // Name
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name")
                        .font(.headline)
                    TextField("Mode name", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                // Description
                VStack(alignment: .leading, spacing: 4) {
                    Text("Description")
                        .font(.headline)
                    TextField("Brief description", text: $description)
                        .textFieldStyle(.roundedBorder)
                }

                // Icon and Color
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Icon")
                            .font(.headline)
                        Picker("", selection: $selectedIcon) {
                            ForEach(availableIcons, id: \.self) { icon in
                                Image(systemName: icon).tag(icon)
                            }
                        }
                        .frame(width: 100)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Color")
                            .font(.headline)
                        Picker("", selection: $selectedColor) {
                            ForEach(availableColors, id: \.self) { color in
                                HStack {
                                    Circle()
                                        .fill(colorFromString(color))
                                        .frame(width: 12, height: 12)
                                    Text(color.capitalized)
                                }
                                .tag(color)
                            }
                        }
                        .frame(width: 120)
                    }
                }

                // Prompt Rules
                VStack(alignment: .leading, spacing: 4) {
                    Text("Formatting Rules")
                        .font(.headline)
                    Text("Define how dictation should be formatted in this mode")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextEditor(text: $promptRules)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 100)
                        .padding(4)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                        )
                }
            }

            Spacer()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Create Mode") {
                    let newMode = ModeConfiguration(
                        name: name,
                        description: description,
                        promptRules: promptRules,
                        associatedBundleIDs: [],
                        isBuiltIn: false,
                        iconName: selectedIcon,
                        color: selectedColor
                    )
                    onAdd(newMode)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || promptRules.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 450, height: 500)
    }

    private func colorFromString(_ colorName: String) -> Color {
        switch colorName {
        case "blue": return .blue
        case "green": return .green
        case "purple": return .purple
        case "orange": return .orange
        case "red": return .red
        case "gray": return .gray
        default: return .blue
        }
    }
}

// MARK: - Add App Sheet

struct AddAppSheet: View {
    @Environment(\.dismiss) var dismiss
    let mode: ModeConfiguration
    let existingBundleIDs: Set<String>
    let onAdd: (String) -> Void

    @State private var bundleIDInput = ""
    @State private var searchText = ""
    @State private var runningApps: [RunningAppInfo] = []
    @State private var selectedAppBundleID: String?

    struct RunningAppInfo: Identifiable {
        let id: String  // bundle ID
        let name: String
        let icon: NSImage
        var isAlreadyAssigned: Bool
    }

    var filteredApps: [RunningAppInfo] {
        if searchText.isEmpty {
            return runningApps
        }
        return runningApps.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.id.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add Application to \(mode.name)")
                .font(.title2)
                .fontWeight(.bold)

            // Running apps
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Running Applications")
                        .font(.headline)
                    Spacer()
                    Text("\(filteredApps.count) apps")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                // Search field
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search apps...", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredApps) { app in
                            HStack {
                                Image(nsImage: app.icon)
                                    .resizable()
                                    .frame(width: 24, height: 24)

                                VStack(alignment: .leading) {
                                    Text(app.name)
                                        .fontWeight(.medium)
                                    Text(app.id)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                if app.isAlreadyAssigned {
                                    Text("Already assigned")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                } else {
                                    Button("Add") {
                                        onAdd(app.id)
                                        dismiss()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(8)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                        }
                    }
                }
                .frame(height: 200)
            }

            Divider()

            // Manual entry
            VStack(alignment: .leading, spacing: 8) {
                Text("Or Enter Bundle ID Manually")
                    .font(.headline)

                HStack {
                    TextField("com.example.app", text: $bundleIDInput)
                        .textFieldStyle(.roundedBorder)

                    Button("Add") {
                        if !bundleIDInput.isEmpty {
                            onAdd(bundleIDInput)
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(bundleIDInput.isEmpty || existingBundleIDs.contains(bundleIDInput))
                }

                if existingBundleIDs.contains(bundleIDInput) {
                    Text("This app is already assigned to a mode")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            Spacer()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .frame(width: 450, height: 450)
        .onAppear {
            loadRunningApps()
        }
    }

    private func loadRunningApps() {
        let workspace = NSWorkspace.shared
        var apps: [RunningAppInfo] = []

        for app in workspace.runningApplications {
            guard let bundleID = app.bundleIdentifier,
                  let name = app.localizedName,
                  app.activationPolicy == .regular else {
                continue
            }

            let icon = app.icon ?? NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil)!

            apps.append(RunningAppInfo(
                id: bundleID,
                name: name,
                icon: icon,
                isAlreadyAssigned: existingBundleIDs.contains(bundleID)
            ))
        }

        runningApps = apps.sorted { $0.name < $1.name }
    }
}

#Preview {
    ModesSettingsView()
        .environmentObject(AppState())
        .frame(width: 700, height: 500)
}
