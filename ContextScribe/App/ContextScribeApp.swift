import SwiftUI
import AppKit
import Carbon
import Combine
import UserNotifications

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

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let didShowInitialSettingsKey = "didShowInitialSettings"
    var statusItem: NSStatusItem?
    var floatingHUD: FloatingHUDWindow?
    var coordinator: DictationCoordinator?
    var cursorPositionService: CursorPositionService?
    var appState: AppState?
    var eventMonitor: Any?
    var settingsWindow: NSWindow?
    var keyDownMonitor: Any?
    private var hotkeyTracker = HotkeyTracker(hotkeys: AppConfig.StateDefaults.hotkeys)
    private var hotkeyIsDown = false
    private var hotkeyPressTimestamp: TimeInterval = 0
    private var hotkeyLastTapTimestamp: TimeInterval?
    private var hotkeyTapCount = 0
    private var hotkeyTapDispatchWorkItem: DispatchWorkItem?
    private var hotkeyHoldStartWorkItem: DispatchWorkItem?
    private var hotkeyRecordingStartedByHold = false
    /// Set when a hold recording is discarded as a shortcut, possibly before startup finished.
    private var hotkeyHoldDiscarded = false
    private let hotkeyTapMaxDuration: TimeInterval = 0.25
    private let hotkeyDoubleTapInterval: TimeInterval = 0.35
    /// A key pressed within this time of a chord press marks it as a shortcut (⌃⌘F), and a
    /// hold recording it started is discarded. Later keys leave a long dictation alone.
    private let hotkeyShortcutGrace: TimeInterval = 1.5
    private var cancellables = Set<AnyCancellable>()
    private var stateBindingsConfigured = false
    private var pendingAppState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide dock icon (LSUIElement in Info.plist handles this)
        NSApp.setActivationPolicy(.accessory)

        // Show notifications while app is in the foreground
        UNUserNotificationCenter.current().delegate = self

        // Create coordinator
        coordinator = DictationCoordinator()

        // Create cursor position service
        cursorPositionService = CursorPositionService()

        // Create floating HUD
        floatingHUD = FloatingHUDWindow(
            cursorPositionService: cursorPositionService ?? CursorPositionService()
        )

        // Connect HUD mode selection to coordinator
        floatingHUD?.onModeSelected = { [weak self] modeName in
            self?.coordinator?.setModeOverride(modeName: modeName)
        }

        // Connect HUD cancel button to coordinator
        floatingHUD?.onCancelRequested = { [weak self] in
            Task { @MainActor in
                self?.coordinator?.cancelRecording()
            }
        }

        // Connect HUD retry button to coordinator
        floatingHUD?.onRetryRequested = { [weak self] in
            Task { @MainActor in
                await self?.coordinator?.retryLastRecording()
            }
        }

        // Connect coordinator to HUD (menu bar icon remains static)
        coordinator?.onHUDStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self = self else { return }

                // Keep the menu's Start/Stop Dictation item in sync with recording state.
                // This fires on every state transition (recording start, stop, success, etc.)
                // on the main thread, independent of whether the HUD is enabled.
                // Live-preview text updates (several per second) leave the menu alone.
                if case .recording(_, _, let partialText) = state, partialText != nil {
                } else {
                    self.setupMenu()
                }

                // Update HUD if enabled
                let appState = self.appState
                guard appState?.showFloatingHUD ?? true else { return }

                // If user chose to hide live preview, strip partialText from recording states
                let forwardedState: FloatingHUDWindow.HUDState
                if case .recording(let profile, let availableModes, _) = state,
                   appState?.showLiveTranscriptionPreview == false {
                    forwardedState = .recording(profile: profile, availableModes: availableModes, partialText: nil)
                } else {
                    forwardedState = state
                }

                self.floatingHUD?.setState(forwardedState)

                // Clear audio levels when HUD is hidden
                if case .hidden = forwardedState {
                    self.floatingHUD?.clearAudioLevels()
                }
            }
        }

        // Connect coordinator audio levels to HUD for waveform visualization
        coordinator?.onAudioLevelUpdate = { [weak self] level in
            Task { @MainActor in
                self?.floatingHUD?.updateAudioLevel(level)
            }
        }

        // Setup menu bar
        setupMenuBar()

        // Setup global hotkeys (Fn and ⌃⌘ by default; configurable in Settings)
        setupGlobalHotkey()

        Task { @MainActor in
            self.configureAppStateBindingsIfReady()
        }

        // First launch UX: show Settings so users can grant permissions and add API keys.
        if !UserDefaults.standard.bool(forKey: Self.didShowInitialSettingsKey) {
            UserDefaults.standard.set(true, forKey: Self.didShowInitialSettingsKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.openSettings()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    func injectAppState(_ state: AppState) {
        pendingAppState = state
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.setAppState(state)
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let menuBarIcon = MenuBarIconGenerator.createMenuBarIcon()
        if let button = statusItem?.button {
            button.image = menuBarIcon
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = hotkeyTooltip
        }

        
        setupMenu()

        // Listen for recording changes and rebuild menu
        RecentRecordingsManager.shared.onRecordingsChanged = { [weak self] _ in
            DispatchQueue.main.async {
                self?.setupMenu()
            }
        }

        // Rebuild the menu whenever accumulation mode/buffer changes
        AccumulationManager.shared.onChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.setupMenu()
            }
        }
    }

    /// App version for display, read at runtime from the bundle so it always matches
    /// the shipped build (stamped by build.sh) rather than a hardcoded string.
    /// Example: "ContextScribe 0.2.0-alpha (24)".
    static var versionDisplayString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        if let build, !build.isEmpty, build != short {
            return "ContextScribe \(short) (\(build))"
        }
        return "ContextScribe \(short)"
    }

    private func setupMenu() {
        let menu = NSMenu()

        // Status indicator / version
        let statusItem = NSMenuItem(title: Self.versionDisplayString, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        menu.addItem(NSMenuItem.separator())

        // Recent Recordings section
        let recentRecordings = RecentRecordingsManager.shared.recordings
        if !recentRecordings.isEmpty {
            // Add header with instruction
            let headerItem = NSMenuItem(title: "Recent Recordings (click to copy)", action: nil, keyEquivalent: "")
            headerItem.isEnabled = false
            menu.addItem(headerItem)

            // Add each recent recording
            for recording in recentRecordings {
                if recording.isFailed {
                    let menuItem = NSMenuItem(
                        title: "  \u{27F3} [Failed] \(recording.modeName)",
                        action: #selector(retryRecentRecording(_:)),
                        keyEquivalent: ""
                    )
                    menuItem.representedObject = recording.id
                    menuItem.toolTip = "Click to retry transcription"
                    menu.addItem(menuItem)
                } else {
                    let menuItem = NSMenuItem(
                        title: "  \(recording.preview)",
                        action: #selector(copyRecentRecording(_:)),
                        keyEquivalent: ""
                    )
                    menuItem.representedObject = recording.id
                    menuItem.toolTip = recording.text
                    menu.addItem(menuItem)
                }
            }

            menu.addItem(NSMenuItem.separator())
        }

        // Accumulation mode section
        let accumulation = AccumulationManager.shared
        let accumulateToggle = NSMenuItem(
            title: "Accumulate Dictations (triple-tap hotkey)",
            action: #selector(toggleAccumulationMode),
            keyEquivalent: ""
        )
        accumulateToggle.state = accumulation.isActive ? .on : .off
        accumulateToggle.toolTip = "When on, dictations collect in a buffer instead of pasting"
        menu.addItem(accumulateToggle)

        if accumulation.isActive || !accumulation.entries.isEmpty {
            let noteCount = accumulation.entries.count
            let headerItem = NSMenuItem(
                title: noteCount == 1 ? "  Accumulated (1 note)" : "  Accumulated (\(noteCount) notes)",
                action: nil,
                keyEquivalent: ""
            )
            headerItem.isEnabled = false
            menu.addItem(headerItem)

            let copyItem = NSMenuItem(
                title: "  Copy All to Clipboard",
                action: #selector(copyAccumulatedBuffer),
                keyEquivalent: ""
            )
            copyItem.isEnabled = noteCount > 0
            menu.addItem(copyItem)

            let clearItem = NSMenuItem(
                title: "  Clear Buffer",
                action: #selector(clearAccumulatedBuffer),
                keyEquivalent: ""
            )
            clearItem.isEnabled = noteCount > 0
            menu.addItem(clearItem)

            let keepItem = NSMenuItem(
                title: "  Keep Accumulating After Copy",
                action: #selector(toggleKeepAccumulating),
                keyEquivalent: ""
            )
            keepItem.state = accumulation.keepActiveAfterRelease ? .on : .off
            keepItem.toolTip = "By default, copying releases the buffer and turns accumulation off"
            menu.addItem(keepItem)
        }

        menu.addItem(NSMenuItem.separator())

        // Local transcription and its optional AI cleanup pass. setupMenu always runs on
        // the main thread, where AppState lives.
        let (localOn, cleanupOn, cleanupModel) = MainActor.assumeIsolated {
            (appState?.useLocalTranscription == true,
             appState?.localPostProcessing == true,
             appState?.refinementModel ?? "refinement model")
        }
        let localItem = NSMenuItem(
            title: "Transcribe Locally (Nano)",
            action: #selector(toggleLocalTranscription),
            keyEquivalent: ""
        )
        localItem.state = localOn ? .on : .off
        localItem.toolTip = "Transcribe on-device with Cohere Transcribe 2 Nano; audio never leaves your Mac"
        menu.addItem(localItem)

        let cleanupItem = NSMenuItem(
            title: "AI Cleanup (\(cleanupModel))",
            action: localOn ? #selector(toggleLocalPostProcessing) : nil,
            keyEquivalent: ""
        )
        cleanupItem.state = (localOn && cleanupOn) ? .on : .off
        cleanupItem.indentationLevel = 1
        cleanupItem.toolTip = localOn
            ? "Send the local transcript text (not audio) to apply vocabulary, context, snippets, and mode rules"
            : "Available when transcribing locally"
        menu.addItem(cleanupItem)
        menuLocalSnapshot = (localOn, cleanupOn, cleanupModel)

        menu.addItem(NSMenuItem.separator())

        // Record action — reflects live recording state and toggles it.
        let isRecording = coordinator?.isRecording == true
        menu.addItem(NSMenuItem(
            title: isRecording
                ? "Stop Dictation"
                : "Start Dictation (\(Hotkey.listDescription(hotkeyTracker.hotkeys)))",
            action: #selector(toggleDictation),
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

    
    private var hotkeyTooltip: String {
        "ContextScribe — Hold or double-tap \(Hotkey.listDescription(hotkeyTracker.hotkeys)) to dictate"
    }

    /// Applies an edited hotkey list from Settings. Clears any half-finished gesture.
    private func applyHotkeys(_ hotkeys: [Hotkey]) {
        guard hotkeys != hotkeyTracker.hotkeys else { return }
        hotkeyTracker.hotkeys = hotkeys
        hotkeyIsDown = false
        hotkeyHoldStartWorkItem?.cancel()
        hotkeyTapDispatchWorkItem?.cancel()
        hotkeyTapCount = 0
        hotkeyLastTapTimestamp = nil
        statusItem?.button?.toolTip = hotkeyTooltip
        setupMenu()
    }

    private func setupGlobalHotkey() {
        // Modifier changes drive the hotkeys. Global monitors see other apps' events,
        // local monitors our own (e.g. while Settings is focused).
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        // Ordinary keys only cancel: a key pressed while a chord is held means a shortcut.
        keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDownWhileHotkeyHeld(event)
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDownWhileHotkeyHeld(event)
            return event
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        for trackerEvent in hotkeyTracker.handle(flags: event.modifierFlags) {
            switch trackerEvent {
            case .pressed:
                hotkeyPressed(at: event.timestamp)
            case .released:
                hotkeyReleased(at: event.timestamp)
            case .invalidated:
                hotkeyInvalidated(at: event.timestamp)
            }
        }
    }

    private func handleKeyDownWhileHotkeyHeld(_ event: NSEvent) {
        guard hotkeyIsDown, !event.isARepeat else { return }
        // The Fn/Globe key itself can arrive as keyDown (63, or 179 when it opens the emoji
        // picker or dictation); it is part of the chord, not a shortcut key.
        guard event.keyCode != 63, event.keyCode != 179 else { return }
        // A stray key late in a held dictation is ignored; releasing the chord still stops it.
        if hotkeyRecordingStartedByHold,
           event.timestamp - hotkeyPressTimestamp > hotkeyShortcutGrace {
            return
        }
        coordinator?.logHandler?(DebugLog(
            event: "Hotkey Cancelled By Key",
            details: ["keyCode": "\(event.keyCode)"]
        ))
        hotkeyTracker.invalidate()
        hotkeyInvalidated(at: event.timestamp)
    }

    private func hotkeyPressed(at timestamp: TimeInterval) {
        hotkeyIsDown = true
        hotkeyPressTimestamp = timestamp
        hotkeyRecordingStartedByHold = false
        hotkeyHoldDiscarded = false

        // Don't arm hold-to-record while a multi-tap gesture is in progress. A genuine
        // hold-to-record always starts from idle; if the final tap of a double/triple-tap
        // stays down slightly longer than hotkeyTapMaxDuration, arming here would fire
        // startRecording() and the key-up early-return would then skip handleHotkeyTap,
        // swallowing that tap. So while we're within the double-tap window of a prior tap,
        // let the tap logic run instead of starting a hold recording.
        let midTapSequence: Bool
        if hotkeyTapCount >= 1, let lastTap = hotkeyLastTapTimestamp {
            midTapSequence = timestamp - lastTap <= hotkeyDoubleTapInterval
        } else {
            midTapSequence = false
        }

        // Schedule hold-to-record start after tap window to allow double-tap detection
        hotkeyHoldStartWorkItem?.cancel()
        if !midTapSequence {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard self.hotkeyIsDown else { return }
                guard self.coordinator?.isRecording == false else { return }

                self.hotkeyRecordingStartedByHold = true
                Task { @MainActor in
                    await self.coordinator?.startRecording()
                    // The chord came up while startup was still running (permission prompt,
                    // slow device): key-up's stop was a no-op then, so stop (or discard) now.
                    if !self.hotkeyIsDown, self.coordinator?.isRecording == true {
                        if self.hotkeyHoldDiscarded {
                            self.coordinator?.cancelRecording()
                        } else {
                            self.coordinator?.stopRecording()
                        }
                    }
                }
            }
            hotkeyHoldStartWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + hotkeyTapMaxDuration, execute: workItem)
        }
    }

    private func hotkeyReleased(at timestamp: TimeInterval) {
        guard hotkeyIsDown else { return }
        hotkeyIsDown = false
        hotkeyHoldStartWorkItem?.cancel()

        let pressDuration = timestamp - hotkeyPressTimestamp

        if hotkeyRecordingStartedByHold {
            coordinator?.stopRecording()
            hotkeyRecordingStartedByHold = false
            return
        }

        // Treat as tap if released quickly
        if pressDuration <= hotkeyTapMaxDuration {
            handleHotkeyTap(at: timestamp)
        } else if coordinator?.isRecording == true {
            // Allow long press to stop if recording is already active
            coordinator?.stopRecording()
        }
    }

    /// The chord turned out to be part of a shortcut (another key or modifier joined it).
    /// It neither counts as a tap nor, if caught early, leaves a recording behind.
    private func hotkeyInvalidated(at timestamp: TimeInterval) {
        guard hotkeyIsDown else { return }
        hotkeyIsDown = false
        hotkeyHoldStartWorkItem?.cancel()

        guard hotkeyRecordingStartedByHold else { return }
        hotkeyRecordingStartedByHold = false
        if timestamp - hotkeyPressTimestamp <= hotkeyShortcutGrace {
            hotkeyHoldDiscarded = true
            Task { @MainActor in
                self.coordinator?.cancelRecording()
            }
        } else {
            // A modifier joined well into a held dictation: end it normally.
            coordinator?.stopRecording()
        }
    }

    private func handleHotkeyTap(at timestamp: TimeInterval) {
        // Count consecutive taps within the double-tap window, then act once the window
        // closes. Deferring is required to tell double-tap (toggle recording) apart from
        // triple-tap (toggle accumulation mode); the cost is ~hotkeyDoubleTapInterval of added
        // latency on the double-tap action.
        if let lastTap = hotkeyLastTapTimestamp, timestamp - lastTap <= hotkeyDoubleTapInterval {
            hotkeyTapCount += 1
        } else {
            hotkeyTapCount = 1
        }
        hotkeyLastTapTimestamp = timestamp

        hotkeyTapDispatchWorkItem?.cancel()
        let dispatchItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let count = self.hotkeyTapCount
            self.hotkeyTapCount = 0
            self.hotkeyLastTapTimestamp = nil

            switch count {
            case 2:
                self.toggleRecording()
            case 3:
                self.toggleAccumulationMode()
            default:
                break  // single tap (or 4+): no-op
            }
        }
        hotkeyTapDispatchWorkItem = dispatchItem
        DispatchQueue.main.asyncAfter(deadline: .now() + hotkeyDoubleTapInterval, execute: dispatchItem)
    }

    private func toggleRecording() {
        guard let coordinator = coordinator else { return }

        if coordinator.isRecording {
            coordinator.stopRecording()
        } else {
            Task { @MainActor in
                await coordinator.startRecording()
            }
        }
    }

    /// Starts or stops dictation. Backs the menu item, which flips between
    /// "Start Dictation" and "Stop Dictation" to match `coordinator.isRecording`.
    @MainActor @objc func toggleLocalTranscription() {
        guard let appState else { return }
        appState.useLocalTranscription.toggle()
        appState.saveSettings()
        setupMenu()
    }

    @MainActor @objc func toggleLocalPostProcessing() {
        guard let appState else { return }
        appState.localPostProcessing.toggle()
        appState.saveSettings()
        setupMenu()
    }

    /// Menu state last rendered for the local-mode items, so settings-window changes
    /// rebuild the menu only when these values actually change.
    private var menuLocalSnapshot: (Bool, Bool, String)?

    @MainActor
    private func refreshMenuIfLocalSettingsChanged(_ state: AppState) {
        let current = (state.useLocalTranscription, state.localPostProcessing, state.refinementModel)
        // Compare with what setupMenu rendered (it substitutes a label for an empty model).
        if let last = menuLocalSnapshot, last == current { return }
        setupMenu()
    }

    @objc func toggleDictation() {
        toggleRecording()
    }

    @objc func copyRecentRecording(_ sender: NSMenuItem) {
        guard let recordingID = sender.representedObject as? UUID else { return }

        if RecentRecordingsManager.shared.copyToClipboard(recordingID) {
            // Show brief success notification
            NotificationHelper.showNotification(
                body: "Recording copied to clipboard"
            )
        }
    }

    @objc func retryRecentRecording(_ sender: NSMenuItem) {
        guard let recordingID = sender.representedObject as? UUID else { return }

        Task { @MainActor in
            await coordinator?.retryRecording(id: recordingID)
        }
    }

    // MARK: - Accumulation mode

    /// Toggles accumulation mode. Shared by the hotkey triple-tap gesture and the menu item.
    @objc func toggleAccumulationMode() {
        AccumulationManager.shared.toggleActive()
        presentAccumulationToggleFeedback()
    }

    /// Releases the accumulated buffer: copies the joined text to the clipboard, retains
    /// it as a single recent recording, then empties the buffer. By default this also
    /// leaves accumulation mode; the "Keep accumulating after copy" menu item flips that.
    @objc func copyAccumulatedBuffer() {
        let text = AccumulationManager.shared.combinedText
        guard !text.isEmpty else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        // Retain the combined batch so it's recoverable from Recent Recordings.
        RecentRecordingsManager.shared.addRecording(text: text, modeName: "Accumulated")

        let keepActive = AccumulationManager.shared.keepActiveAfterRelease
        AccumulationManager.shared.finishBatch(deactivate: !keepActive)

        NotificationHelper.showNotification(
            body: keepActive
                ? "Accumulated notes copied — still accumulating"
                : "Accumulated notes copied to clipboard"
        )
    }

    @objc func clearAccumulatedBuffer() {
        AccumulationManager.shared.clear()
    }

    @objc func toggleKeepAccumulating() {
        AccumulationManager.shared.keepActiveAfterRelease.toggle()
    }

    /// Shows a brief HUD confirmation after the mode is toggled, unless the HUD is
    /// disabled or a dictation is currently in flight (so we don't clobber its HUD).
    private func presentAccumulationToggleFeedback() {
        guard coordinator?.isRecording == false, coordinator?.isProcessing == false else { return }
        let active = AccumulationManager.shared.isActive
        let count = AccumulationManager.shared.entries.count
        Task { @MainActor in
            guard self.appState?.showFloatingHUD ?? true else { return }
            self.floatingHUD?.setState(.accumulationToggled(active: active, count: count))
        }
    }

    @objc func openSettings() {
        // Show in Dock and Command-Tab while settings window is open
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Refresh cursor position service permissions when settings open
        cursorPositionService?.refreshPermissionStatus()

        // If settings window already exists, just bring it to front
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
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
            // Return to menu bar only mode (hide from Dock and Command-Tab)
            NSApp.setActivationPolicy(.accessory)
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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

        // Shared objects are set once; value settings are re-synced on every change below.
        coordinator.clipboardMonitor = state.clipboardMonitor
        coordinator.modeManager = state.modeManager
        coordinator.vocabularyManager = state.vocabularyManager
        coordinator.snippetManager = state.snippetManager
        syncSettings(from: state, to: coordinator)
        coordinator.logHandler = { [weak state] log in
            state?.addDebugLog(log)
        }

        // Hotkeys live in the AppDelegate's event handling, not the coordinator
        state.$hotkeys
            .sink { [weak self] hotkeys in
                self?.applyHotkeys(hotkeys)
            }
            .store(in: &cancellables)

        // Bind selectedInputDeviceID changes to coordinator
        state.$selectedInputDeviceID
            .sink { [weak coordinator] id in
                coordinator?.selectedInputDeviceID = id
            }
            .store(in: &cancellables)

        // Sync launch at login state
        state.launchAtLogin = LaunchAtLoginService.shared.isEnabled()

        // Track previous coordinator values for delta computation
        var prevAudio = coordinator.audioProcessedSeconds
        var prevRequests = coordinator.requestCount
        var prevWords = coordinator.wordsProcessed

        // Bind coordinator stats to app state
        coordinator.objectWillChange.sink { [weak state, weak coordinator] _ in
            Task { @MainActor in
                guard let state = state, let coordinator = coordinator else { return }
                state.isRecording = coordinator.isRecording
                state.isProcessing = coordinator.isProcessing
                state.lastError = coordinator.lastError
                state.audioProcessedSeconds = coordinator.audioProcessedSeconds
                state.requestCount = coordinator.requestCount
                state.wordsProcessed = coordinator.wordsProcessed

                // Compute deltas and record daily usage
                let deltaAudio = coordinator.audioProcessedSeconds - prevAudio
                let deltaRequests = coordinator.requestCount - prevRequests
                let deltaWords = coordinator.wordsProcessed - prevWords

                if deltaAudio > 0 || deltaRequests > 0 || deltaWords > 0 {
                    state.recordUsage(
                        audioSeconds: deltaAudio,
                        requests: deltaRequests,
                        words: deltaWords
                    )
                }

                prevAudio = coordinator.audioProcessedSeconds
                prevRequests = coordinator.requestCount
                prevWords = coordinator.wordsProcessed
            }
        }.store(in: &cancellables)

        // Observe settings changes
        state.objectWillChange.sink { [weak self, weak state] _ in
            Task { @MainActor in
                guard let self = self, let state = state else { return }
                if let coordinator = self.coordinator {
                    self.syncSettings(from: state, to: coordinator)
                }
                self.refreshMenuIfLocalSettingsChanged(state)
            }
        }.store(in: &cancellables)
    }

    /// Copies every value setting from `AppState` to the coordinator. The single list to
    /// extend when adding a setting the dictation pipeline reads.
    @MainActor
    private func syncSettings(from state: AppState, to coordinator: DictationCoordinator) {
        coordinator.apiBaseURL = state.apiBaseURL
        coordinator.transcriptionModel = state.transcriptionModel
        coordinator.contextEnabled = state.contextEnabled
        coordinator.language = state.language
        coordinator.safetyTimeout = state.safetyTimeout
        coordinator.refinementModel = state.refinementModel
        coordinator.operatorEnabled = state.operatorEnabled
        coordinator.useSinglePass = state.useSinglePass
        coordinator.showLiveTranscriptionPreview = state.showLiveTranscriptionPreview
        coordinator.maxClipboardLength = state.maxClipboardLength
        coordinator.clipboardMaxAge = state.clipboardMaxAge
        coordinator.allowedContextSources = state.allowedContextSources
        coordinator.saveRecordingsToDownloads = state.saveRecordingsToDownloads
        coordinator.useFallbackProvider = state.useFallbackProvider
        coordinator.useLocalTranscription = state.useLocalTranscription
        coordinator.localPostProcessing = state.localPostProcessing
        coordinator.fallbackModel = state.fallbackModel
        coordinator.selectedInputDeviceID = state.selectedInputDeviceID
    }

    // Allow banner + sound even when app is frontmost
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    // Handle user interactions with delivered notifications
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let openSettings = userInfo["openSettings"] as? Bool, openSettings {
            DispatchQueue.main.async { [weak self] in
                self?.openSettings()
            }
        }
        completionHandler()
    }
}

// MARK: - App State
@MainActor
class AppState: ObservableObject {
    @Published var isRecording = false
    @Published var isProcessing = false
    @Published var lastError: String?
    @Published var apiBaseURL = AppConfig.StateDefaults.apiBaseURL
    @Published var transcriptionModel = AppConfig.StateDefaults.transcriptionModel
    @Published var contextEnabled = true
    @Published var safetyTimeout: Double = 300.0
    @Published var language = "en"
    @Published var refinementModel = AppConfig.StateDefaults.refinementModel
    @Published var useSinglePass = AppConfig.StateDefaults.useSinglePass
    @Published var maxClipboardLength = AppConfig.Context.maxContextChars
    @Published var clipboardMaxAge: TimeInterval = 600.0 // 10 minutes default
    @Published var allowAppName = true
    @Published var allowWindowTitle = true
    @Published var allowClipboard = true
    @Published var operatorEnabled = AppConfig.StateDefaults.operatorEnabled
    @Published var showFloatingHUD = true
    @Published var showLiveTranscriptionPreview = AppConfig.StateDefaults.showLiveTranscriptionPreview
    @Published var launchAtLogin = false
    @Published var debuggingEnabled = false {
        didSet {
            if !debuggingEnabled {
                clearDebugLogs()
                saveRecordingsToDownloads = false
            }
        }
    }
    @Published var saveRecordingsToDownloads = false
    @Published var useFallbackProvider = AppConfig.StateDefaults.useFallbackProvider
    @Published var useLocalTranscription = AppConfig.StateDefaults.useLocalTranscription
    @Published var localPostProcessing = AppConfig.StateDefaults.localPostProcessing
    @Published var fallbackModel = AppConfig.StateDefaults.fallbackModel
    @Published var hotkeys = AppConfig.StateDefaults.hotkeys
    @Published var debugLogs: [DebugLog] = []
    @Published var audioInputDevices: [AudioInputDevice] = []
    @Published var selectedInputDeviceID: String?
    @Published var defaultInputDeviceID: String?
    @Published var microphonePermissionStatus: PermissionStatus = .notDetermined
    @Published var accessibilityPermissionStatus: PermissionStatus = .denied

    // Mode management
    @Published var modeManager = ModeManager()

    // Vocabulary & Snippets
    @Published var vocabularyManager = CustomVocabularyManager()
    @Published var snippetManager = SnippetManager()

    private var cancellables = Set<AnyCancellable>()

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
    @Published var wordsProcessed: Int = 0 {
        didSet {
            UserDefaults.standard.set(wordsProcessed, forKey: "wordsProcessed")
        }
    }
    @Published var maxRecentRecordings: Int = 3 {
        didSet {
            RecentRecordingsManager.shared.maxRecordings = maxRecentRecordings
            UserDefaults.standard.set(maxRecentRecordings, forKey: "maxRecentRecordings")
        }
    }

    // Daily usage records
    private(set) var dailyUsageRecords: [DailyUsageRecord] = []

    var allowedContextSources: ContextSourcePreferences {
        get {
            ContextSourcePreferences(
                allowAppAndBundle: allowAppName,
                allowWindowTitle: allowWindowTitle,
                allowClipboard: allowClipboard
            )
        }
        set {
            allowAppName = newValue.allowAppAndBundle
            allowWindowTitle = newValue.allowWindowTitle
            allowClipboard = newValue.allowClipboard
        }
    }

    // Clipboard monitoring
    let clipboardMonitor = ClipboardMonitorService()
    private let routingProbe = TranscriptionService()

    init() {
        // Load persisted settings
        loadSettings()
        setupAudioInputMonitoring()
        refreshPermissions()

        // Start clipboard monitoring
        clipboardMonitor.startMonitoring()

        // Forward snippet manager changes to trigger UI updates
        snippetManager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)
    }

    var isSinglePassRouteActive: Bool {
        let providerNeedsSinglePass = !routingProbe.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL)
        let geminiSinglePassCapable = routingProbe.supportsGeminiSinglePass(
            model: refinementModel,
            baseURL: apiBaseURL
        )
        return geminiSinglePassCapable && (useSinglePass || providerNeedsSinglePass)
    }

    var hasBothAPIKeys: Bool {
        let keychain = KeychainService()
        return keychain.hasAPIKey(forAccount: AppConfig.Security.openAIKeychainAccountName)
            && keychain.hasAPIKey(forAccount: AppConfig.Security.geminiKeychainAccountName)
    }

    /// Returns the effective fallback model, auto-determining from primary if not explicitly set.
    var effectiveFallbackModel: String {
        if !fallbackModel.isEmpty { return fallbackModel }
        // Auto-determine: if primary is Gemini, fallback to OpenAI and vice versa
        if refinementModel.contains("gemini") {
            return AppConfig.API.openAISinglePassModel
        } else {
            return AppConfig.API.geminiSinglePassModel
        }
    }

    var isLiveTranscriptionPreviewAvailable: Bool {
        if useLocalTranscription { return true }
        let supportsTwoStep = routingProbe.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL)
        return supportsTwoStep && !isSinglePassRouteActive
    }

    private func loadSettings() {
        let defaults = UserDefaults.standard
        apiBaseURL = defaults.string(forKey: "apiBaseURL") ?? AppConfig.StateDefaults.apiBaseURL
        transcriptionModel = defaults.string(forKey: "transcriptionModel") ?? AppConfig.StateDefaults.transcriptionModel
        if AppConfig.API.retiredTranscriptionModels.contains(transcriptionModel) {
            transcriptionModel = AppConfig.StateDefaults.transcriptionModel
        }
        contextEnabled = defaults.bool(forKey: "contextEnabled", default: AppConfig.StateDefaults.contextEnabled)
        safetyTimeout = defaults.double(forKey: "safetyTimeout", default: AppConfig.StateDefaults.safetyTimeout)
        language = defaults.string(forKey: "language") ?? AppConfig.StateDefaults.language
        refinementModel = defaults.string(forKey: "refinementModel") ?? AppConfig.StateDefaults.refinementModel
        if AppConfig.API.retiredRefinementModels.contains(refinementModel) {
            refinementModel = AppConfig.API.retiredRefinementReplacement
        }
        useSinglePass = defaults.bool(forKey: "useSinglePass", default: AppConfig.StateDefaults.useSinglePass)
        maxClipboardLength = defaults.integer(forKey: "maxClipboardLength", default: AppConfig.StateDefaults.maxClipboardLength)
        clipboardMaxAge = defaults.double(forKey: "clipboardMaxAge", default: AppConfig.StateDefaults.clipboardMaxAge)
        allowAppName = defaults.bool(forKey: "allowAppName", default: AppConfig.StateDefaults.allowAppName)
        allowWindowTitle = defaults.bool(forKey: "allowWindowTitle", default: AppConfig.StateDefaults.allowWindowTitle)
        allowClipboard = defaults.bool(forKey: "allowClipboard", default: AppConfig.StateDefaults.allowClipboard)
        operatorEnabled = defaults.bool(forKey: "operatorEnabled", default: AppConfig.StateDefaults.operatorEnabled)
        showFloatingHUD = defaults.bool(forKey: "showFloatingHUD", default: AppConfig.StateDefaults.showFloatingHUD)
        showLiveTranscriptionPreview = defaults.bool(forKey: "showLiveTranscriptionPreview", default: AppConfig.StateDefaults.showLiveTranscriptionPreview)
        debuggingEnabled = defaults.bool(forKey: "debuggingEnabled", default: AppConfig.StateDefaults.debuggingEnabled)
        saveRecordingsToDownloads = defaults.bool(forKey: "saveRecordingsToDownloads", default: AppConfig.StateDefaults.saveRecordingsToDownloads)
        useFallbackProvider = defaults.bool(forKey: "useFallbackProvider", default: AppConfig.StateDefaults.useFallbackProvider)
        useLocalTranscription = defaults.bool(forKey: "useLocalTranscription", default: AppConfig.StateDefaults.useLocalTranscription)
        localPostProcessing = defaults.bool(forKey: "localPostProcessing", default: AppConfig.StateDefaults.localPostProcessing)
        fallbackModel = defaults.string(forKey: "fallbackModel") ?? AppConfig.StateDefaults.fallbackModel
        launchAtLogin = defaults.bool(forKey: "launchAtLogin", default: AppConfig.StateDefaults.launchAtLogin)
        hotkeys = Hotkey.decodeList(defaults.object(forKey: "hotkeys"), default: AppConfig.StateDefaults.hotkeys)

        // Load stats
        audioProcessedSeconds = defaults.integer(forKey: "audioProcessedSeconds")
        requestCount = defaults.integer(forKey: "requestCount")
        wordsProcessed = defaults.integer(forKey: "wordsProcessed")
        selectedInputDeviceID = defaults.string(forKey: "selectedInputDeviceID")

        // Load daily usage records
        loadDailyUsageRecords()

        // Load recent recordings settings
        maxRecentRecordings = defaults.integer(forKey: "maxRecentRecordings", default: AppConfig.StateDefaults.maxRecentRecordings)
        RecentRecordingsManager.shared.maxRecordings = maxRecentRecordings

        // Load vocabulary and snippets
        vocabularyManager = CustomVocabularyManager.load()
        snippetManager.load()
    }

    /// Restores every setting to `AppConfig.StateDefaults` (and the built-in modes), then saves.
    func resetToDefaults() {
        contextEnabled = AppConfig.StateDefaults.contextEnabled
        operatorEnabled = AppConfig.StateDefaults.operatorEnabled
        safetyTimeout = AppConfig.StateDefaults.safetyTimeout
        language = AppConfig.StateDefaults.language
        refinementModel = AppConfig.StateDefaults.refinementModel
        maxClipboardLength = AppConfig.StateDefaults.maxClipboardLength
        clipboardMaxAge = AppConfig.StateDefaults.clipboardMaxAge
        allowAppName = AppConfig.StateDefaults.allowAppName
        allowWindowTitle = AppConfig.StateDefaults.allowWindowTitle
        allowClipboard = AppConfig.StateDefaults.allowClipboard
        showFloatingHUD = AppConfig.StateDefaults.showFloatingHUD
        showLiveTranscriptionPreview = AppConfig.StateDefaults.showLiveTranscriptionPreview
        launchAtLogin = AppConfig.StateDefaults.launchAtLogin
        debuggingEnabled = AppConfig.StateDefaults.debuggingEnabled
        saveRecordingsToDownloads = AppConfig.StateDefaults.saveRecordingsToDownloads
        useLocalTranscription = AppConfig.StateDefaults.useLocalTranscription
        localPostProcessing = AppConfig.StateDefaults.localPostProcessing
        hotkeys = AppConfig.StateDefaults.hotkeys
        selectedInputDeviceID = nil
        modeManager.modes = ModeConfiguration.defaultModes
        modeManager.saveModes()
        saveSettings()
    }

    func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(apiBaseURL, forKey: "apiBaseURL")
        defaults.set(transcriptionModel, forKey: "transcriptionModel")
        defaults.set(contextEnabled, forKey: "contextEnabled")
        defaults.set(safetyTimeout, forKey: "safetyTimeout")
        defaults.set(language, forKey: "language")
        defaults.set(refinementModel, forKey: "refinementModel")
        defaults.set(useSinglePass, forKey: "useSinglePass")
        defaults.set(maxClipboardLength, forKey: "maxClipboardLength")
        defaults.set(clipboardMaxAge, forKey: "clipboardMaxAge")
        defaults.set(allowAppName, forKey: "allowAppName")
        defaults.set(allowWindowTitle, forKey: "allowWindowTitle")
        defaults.set(allowClipboard, forKey: "allowClipboard")
        defaults.set(operatorEnabled, forKey: "operatorEnabled")
        defaults.set(showFloatingHUD, forKey: "showFloatingHUD")
        defaults.set(showLiveTranscriptionPreview, forKey: "showLiveTranscriptionPreview")
        defaults.set(debuggingEnabled, forKey: "debuggingEnabled")
        defaults.set(saveRecordingsToDownloads, forKey: "saveRecordingsToDownloads")
        defaults.set(useFallbackProvider, forKey: "useFallbackProvider")
        defaults.set(useLocalTranscription, forKey: "useLocalTranscription")
        defaults.set(localPostProcessing, forKey: "localPostProcessing")
        defaults.set(fallbackModel, forKey: "fallbackModel")
        defaults.set(launchAtLogin, forKey: "launchAtLogin")
        defaults.set(hotkeys.map(\.rawValue), forKey: "hotkeys")
        defaults.set(audioProcessedSeconds, forKey: "audioProcessedSeconds")
        defaults.set(requestCount, forKey: "requestCount")
        defaults.set(wordsProcessed, forKey: "wordsProcessed")
        defaults.set(maxRecentRecordings, forKey: "maxRecentRecordings")
        if let selectedInputDeviceID {
            defaults.set(selectedInputDeviceID, forKey: "selectedInputDeviceID")
        } else {
            defaults.removeObject(forKey: "selectedInputDeviceID")
        }

        // Save vocabulary and snippets
        vocabularyManager.save()
        snippetManager.save()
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

    func refreshAudioInputDevices() {
        audioInputMonitor.refresh()
    }

    // MARK: - Permission Handling

    func refreshPermissions() {
        microphonePermissionStatus = permissionService.microphoneStatus()
        accessibilityPermissionStatus = permissionService.accessibilityStatus()
    }

    func requestMicrophonePermission() async {
        microphonePermissionStatus = await permissionService.requestMicrophonePermission()
    }

    func requestAccessibilityPermission() {
        accessibilityPermissionStatus = permissionService.requestAccessibilityPermission()
    }

    private func setupAudioInputMonitoring() {
        audioInputMonitor.onChange = { [weak self] devices, defaultID in
            guard let self = self else { return }
            self.defaultInputDeviceID = defaultID
            self.audioInputDevices = devices
            self.ensureValidAudioSelection()
        }
        audioInputMonitor.refresh()
    }

    private func ensureValidAudioSelection() {
        guard let selectedInputDeviceID else { return }

        let deviceExists = audioInputDevices.contains { $0.id == selectedInputDeviceID }
        if !deviceExists {
            self.selectedInputDeviceID = nil
            saveSettings()
        }
    }

    // MARK: - Daily Usage

    private static let dailyUsageDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var todayDateString: String {
        Self.dailyUsageDateFormatter.string(from: Date())
    }

    func recordUsage(audioSeconds: Int, requests: Int, words: Int) {
        let today = todayDateString
        if let idx = dailyUsageRecords.firstIndex(where: { $0.date == today }) {
            dailyUsageRecords[idx].audioSeconds += audioSeconds
            dailyUsageRecords[idx].requests += requests
            dailyUsageRecords[idx].words += words
        } else {
            dailyUsageRecords.append(DailyUsageRecord(
                date: today,
                audioSeconds: audioSeconds,
                requests: requests,
                words: words
            ))
        }
        saveDailyUsageRecords()
        objectWillChange.send()
    }

    var usageToday: DailyUsageRecord {
        let today = todayDateString
        return dailyUsageRecords.first(where: { $0.date == today })
            ?? DailyUsageRecord(date: today, audioSeconds: 0, requests: 0, words: 0)
    }

    var usageLast30Days: DailyUsageRecord {
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let cutoffString = Self.dailyUsageDateFormatter.string(from: cutoff)
        let filtered = dailyUsageRecords.filter { $0.date >= cutoffString && $0.date != "cumulative" }
        return DailyUsageRecord(
            date: "last30",
            audioSeconds: filtered.reduce(0) { $0 + $1.audioSeconds },
            requests: filtered.reduce(0) { $0 + $1.requests },
            words: filtered.reduce(0) { $0 + $1.words }
        )
    }

    var usageLifetime: DailyUsageRecord {
        DailyUsageRecord(
            date: "lifetime",
            audioSeconds: dailyUsageRecords.reduce(0) { $0 + $1.audioSeconds },
            requests: dailyUsageRecords.reduce(0) { $0 + $1.requests },
            words: dailyUsageRecords.reduce(0) { $0 + $1.words }
        )
    }

    private func loadDailyUsageRecords() {
        guard let data = UserDefaults.standard.data(forKey: "dailyUsageRecords"),
              let records = try? JSONDecoder().decode([DailyUsageRecord].self, from: data) else {
            dailyUsageRecords = []
            return
        }
        dailyUsageRecords = records
        collapseDailyUsageRecords()
    }

    private func saveDailyUsageRecords() {
        if let data = try? JSONEncoder().encode(dailyUsageRecords) {
            UserDefaults.standard.set(data, forKey: "dailyUsageRecords")
        }
    }

    /// Collapse records older than 30 days into a single cumulative bucket
    private func collapseDailyUsageRecords() {
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let cutoffString = Self.dailyUsageDateFormatter.string(from: cutoff)

        var cumulativeAudio = 0
        var cumulativeRequests = 0
        var cumulativeWords = 0
        var recentRecords: [DailyUsageRecord] = []

        for record in dailyUsageRecords {
            if record.date == "cumulative" {
                cumulativeAudio += record.audioSeconds
                cumulativeRequests += record.requests
                cumulativeWords += record.words
            } else if record.date < cutoffString {
                cumulativeAudio += record.audioSeconds
                cumulativeRequests += record.requests
                cumulativeWords += record.words
            } else {
                recentRecords.append(record)
            }
        }

        if cumulativeAudio > 0 || cumulativeRequests > 0 || cumulativeWords > 0 {
            recentRecords.insert(DailyUsageRecord(
                date: "cumulative",
                audioSeconds: cumulativeAudio,
                requests: cumulativeRequests,
                words: cumulativeWords
            ), at: 0)
        }

        dailyUsageRecords = recentRecords
        saveDailyUsageRecords()
    }

    private let audioInputMonitor = AudioInputDeviceMonitor()
    private let permissionService = PermissionService()
}

// MARK: - Daily Usage Record

struct DailyUsageRecord: Codable, Identifiable {
    let date: String          // "yyyy-MM-dd" or "cumulative"
    var audioSeconds: Int
    var requests: Int
    var words: Int
    var id: String { date }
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

    func integer(forKey key: String, default defaultValue: Int) -> Int {
        if object(forKey: key) == nil {
            return defaultValue
        }
        return integer(forKey: key)
    }
}
