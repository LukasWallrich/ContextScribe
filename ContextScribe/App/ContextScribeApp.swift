import SwiftUI
import AppKit
import Carbon
import Combine

@main
struct ContextScribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState: AppState

    init() {
        let state = AppState()
        _appState = StateObject(wrappedValue: state)

        // Connect app state to the delegate immediately so logging works even before Settings is opened
        appDelegate.injectAppState(state)
    }

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(appState)
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var floatingHUD: FloatingHUDWindow?
    var coordinator: DictationCoordinator?
    var appState: AppState?
    var eventMonitor: Any?
    var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var stateBindingsConfigured = false
    private var pendingAppState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide dock icon (LSUIElement in Info.plist handles this)
        NSApp.setActivationPolicy(.accessory)

        // Create coordinator
        coordinator = DictationCoordinator()

        // Create floating HUD
        floatingHUD = FloatingHUDWindow()

        // Connect coordinator to HUD
        coordinator?.onHUDStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self = self,
                      let appState = self.appState,
                      appState.showFloatingHUD else {
                    return
                }
                self.floatingHUD?.setState(state)
            }
        }

        // Setup menu bar
        setupMenuBar()

        // Setup global hotkey (Fn key)
        setupGlobalHotkey()

        Task { @MainActor in
            self.configureAppStateBindingsIfReady()
        }
    }

    func injectAppState(_ state: AppState) {
        pendingAppState = state
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.setAppState(state)
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "ContextScribe")
        }

        setupMenu()
    }

    private func setupMenu() {
        let menu = NSMenu()

        // Status indicator
        let statusItem = NSMenuItem(title: "ContextScribe", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        menu.addItem(NSMenuItem.separator())

        // Record action
        menu.addItem(NSMenuItem(
            title: "Start Dictation (Hold Fn)",
            action: #selector(startDictation),
            keyEquivalent: ""
        ))

        menu.addItem(NSMenuItem.separator())

        // Settings
        menu.addItem(NSMenuItem(
            title: "Settings...",
            action: #selector(openSettings),
            keyEquivalent: ","
        ))

        // Quit
        menu.addItem(NSMenuItem(
            title: "Quit ContextScribe",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))

        self.statusItem?.menu = menu
    }

    private func setupGlobalHotkey() {
        // Monitor Fn key presses (flagsChanged events)
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }

        // Also monitor local events
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let fnKeyPressed = event.modifierFlags.contains(.function)

        if fnKeyPressed && coordinator?.isRecording == false {
            // Fn key pressed - start recording
            Task { @MainActor in
                await coordinator?.startRecording()
            }
        } else if !fnKeyPressed && coordinator?.isRecording == true {
            // Fn key released - stop recording
            coordinator?.stopRecording()
        }
    }

    @objc func startDictation() {
        Task { @MainActor in
            await coordinator?.startRecording()
        }
    }

    @objc func openSettings() {
        NSApp.activate(ignoringOtherApps: true)

        // If settings window already exists, just bring it to front
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }

        // Create settings window for menu bar app
        guard let appState = appState else { return }

        let settingsView = SettingsView()
            .environmentObject(appState)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.title = "ContextScribe Settings"
        window.center()
        window.contentView = NSHostingView(rootView: settingsView)
        window.isReleasedWhenClosed = false

        // Handle window close
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.settingsWindow = nil
        }

        window.makeKeyAndOrderFront(nil)
        self.settingsWindow = window
    }

    @MainActor
    func setAppState(_ state: AppState) {
        if self.appState !== state {
            cancellables.removeAll()
            stateBindingsConfigured = false
        }

        self.appState = state
        configureAppStateBindingsIfReady()
    }

    @MainActor
    private func configureAppStateBindingsIfReady() {
        guard !stateBindingsConfigured else { return }
        guard let coordinator = coordinator else { return }

        // If appState hasn't been set yet, try any pending state
        if appState == nil {
            appState = pendingAppState
        }
        guard let state = appState else { return }

        stateBindingsConfigured = true

        // Sync coordinator settings
        coordinator.contextEnabled = state.contextEnabled
        coordinator.language = state.language
        coordinator.safetyTimeout = state.safetyTimeout
        coordinator.refinementModel = state.refinementModel
        coordinator.logHandler = { [weak state] log in
            state?.addDebugLog(log)
        }

        // Sync launch at login state
        state.launchAtLogin = LaunchAtLoginService.shared.isEnabled()

        // Bind coordinator stats to app state
        coordinator.objectWillChange.sink { [weak state, weak coordinator] _ in
            Task { @MainActor in
                guard let state = state else { return }
                state.isRecording = coordinator?.isRecording ?? false
                state.isProcessing = coordinator?.isProcessing ?? false
                state.lastError = coordinator?.lastError
                state.audioProcessedSeconds = coordinator?.audioProcessedSeconds ?? 0
                state.requestCount = coordinator?.requestCount ?? 0
            }
        }.store(in: &cancellables)

        // Observe settings changes
        state.objectWillChange.sink { [weak self, weak state] _ in
            Task { @MainActor in
                guard let self = self, let state = state else { return }
                self.coordinator?.contextEnabled = state.contextEnabled
                self.coordinator?.language = state.language
                self.coordinator?.safetyTimeout = state.safetyTimeout
                self.coordinator?.refinementModel = state.refinementModel
            }
        }.store(in: &cancellables)
    }
}

// MARK: - App State
@MainActor
class AppState: ObservableObject {
    @Published var isRecording = false
    @Published var isProcessing = false
    @Published var lastError: String?
    @Published var contextEnabled = true
    @Published var safetyTimeout: Double = 300.0
    @Published var language = "en"
    @Published var refinementModel = "gpt-4o-mini"
    @Published var playSounds = true
    @Published var smartPunctuation = true
    @Published var showFloatingHUD = true
    @Published var launchAtLogin = false
    @Published var debuggingEnabled = false
    @Published var debugLogs: [DebugLog] = []

    // Usage stats
    @Published var audioProcessedSeconds: Int = 0 {
        didSet {
            UserDefaults.standard.set(audioProcessedSeconds, forKey: "audioProcessedSeconds")
        }
    }
    @Published var requestCount: Int = 0 {
        didSet {
            UserDefaults.standard.set(requestCount, forKey: "requestCount")
        }
    }

    init() {
        // Load persisted settings
        loadSettings()
    }

    private func loadSettings() {
        let defaults = UserDefaults.standard
        contextEnabled = defaults.bool(forKey: "contextEnabled", default: true)
        safetyTimeout = defaults.double(forKey: "safetyTimeout", default: 300.0)
        language = defaults.string(forKey: "language") ?? "en"
        refinementModel = defaults.string(forKey: "refinementModel") ?? "gpt-4o-mini"
        playSounds = defaults.bool(forKey: "playSounds", default: true)
        smartPunctuation = defaults.bool(forKey: "smartPunctuation", default: true)
        showFloatingHUD = defaults.bool(forKey: "showFloatingHUD", default: true)
        debuggingEnabled = defaults.bool(forKey: "debuggingEnabled", default: false)

        // Load stats
        audioProcessedSeconds = defaults.integer(forKey: "audioProcessedSeconds")
        requestCount = defaults.integer(forKey: "requestCount")
    }

    func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(contextEnabled, forKey: "contextEnabled")
        defaults.set(safetyTimeout, forKey: "safetyTimeout")
        defaults.set(language, forKey: "language")
        defaults.set(refinementModel, forKey: "refinementModel")
        defaults.set(playSounds, forKey: "playSounds")
        defaults.set(smartPunctuation, forKey: "smartPunctuation")
        defaults.set(showFloatingHUD, forKey: "showFloatingHUD")
        defaults.set(debuggingEnabled, forKey: "debuggingEnabled")
        defaults.set(audioProcessedSeconds, forKey: "audioProcessedSeconds")
        defaults.set(requestCount, forKey: "requestCount")
    }

    nonisolated func addDebugLog(_ log: DebugLog) {
        Task { @MainActor in
            guard self.debuggingEnabled else { return }
            self.debugLogs.append(log)
            // Keep only last 100 logs
            if self.debugLogs.count > 100 {
                self.debugLogs.removeFirst(self.debugLogs.count - 100)
            }
        }
    }

    func clearDebugLogs() {
        debugLogs.removeAll()
    }
}

// MARK: - UserDefaults Extension
extension UserDefaults {
    func bool(forKey key: String, default defaultValue: Bool) -> Bool {
        if object(forKey: key) == nil {
            return defaultValue
        }
        return bool(forKey: key)
    }

    func double(forKey key: String, default defaultValue: Double) -> Double {
        if object(forKey: key) == nil {
            return defaultValue
        }
        return double(forKey: key)
    }
}
