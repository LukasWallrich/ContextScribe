import Foundation
import Combine

/// Coordinates the entire dictation flow: record → transcribe → refine → inject
public final class DictationCoordinator: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var isRecording = false
    @Published public private(set) var isProcessing = false
    @Published public private(set) var lastError: String?

    @Published public private(set) var audioProcessedSeconds: Int = 0 {
        didSet {
            if audioProcessedSeconds != oldValue {
                // Notify about changes
                objectWillChange.send()
            }
        }
    }

    @Published public private(set) var requestCount: Int = 0 {
        didSet {
            if requestCount != oldValue {
                // Notify about changes
                objectWillChange.send()
            }
        }
    }

    // MARK: - Services

    private let audioEngineService: AudioEngineService
    private let audioLevelMonitor: AudioLevelMonitor
    private let contextManager: ContextManagerService
    private let transcriptionService: TranscriptionService
    private let injectionService: InjectionService
    private let permissionService: PermissionService

    // MARK: - Properties

    private var recordingTimer: Timer?
    private var levelMonitorTimer: Timer?
    private var preBufferStatusLogTime: Date?
    private var noLevelLogTime: Date?
    private var preBufferStateLogTime: Date?
    private var levelTickLogTime: Date?
    private var currentRecordingURL: URL?

    public var onHUDStateChange: ((FloatingHUDWindow.HUDState) -> Void)?
    public var onAudioLevelUpdate: ((Float) -> Void)?

    // Settings
    public var contextEnabled = true
    public var language = "en"
    public var safetyTimeout: Double = 300.0
    public var refinementModel = "gpt-4o-mini"
    public var modeManager: ModeManager?
    public var vocabularyManager: CustomVocabularyManager?
    public var snippetManager: SnippetManager?
    public var clipboardMonitor: ClipboardMonitorService?
    public var maxClipboardLength = AppConfig.Context.maxContextChars {
        didSet {
            contextManager.maxContextChars = maxClipboardLength
        }
    }
    public var saveRecordingsToDownloads = false
    public var clipboardMaxAge: TimeInterval = 600.0 {
        didSet {
            contextManager.clipboardMaxAge = clipboardMaxAge
        }
    }
    public var allowedContextSources: ContextSourcePreferences = .all {
        didSet {
            contextManager.allowedSources = allowedContextSources
        }
    }

    // Mode override for current dictation
    private var modeOverride: ModeConfiguration?
    private var currentModeName: String = "Standard"
    public var selectedInputDeviceID: String? {
        didSet {
            // Only log if the value actually changed
            guard oldValue != selectedInputDeviceID else { return }

            logHandler?(DebugLog(
                event: "Input Device Changed",
                details: ["device_id": selectedInputDeviceID ?? "None (using default)"]
            ))
        }
    }
    public var logHandler: ((DebugLog) -> Void)? {
        didSet {
            transcriptionService.logHandler = logHandler
            audioEngineService.logHandler = logHandler
        }
    }

    // MARK: - Initialization

    public init() {
        self.audioEngineService = AudioEngineService()
        self.audioLevelMonitor = AudioLevelMonitor()
        self.contextManager = ContextManagerService()
        self.transcriptionService = TranscriptionService()
        self.injectionService = InjectionService()
        self.permissionService = PermissionService()
        self.contextManager.maxContextChars = maxClipboardLength
        self.contextManager.allowedSources = allowedContextSources

        setupAudioLevelMonitor()
    }

    // MARK: - Setup

    private func setupAudioLevelMonitor() {
        // Handle voice detection (transition from pre-buffering to active recording)
        audioLevelMonitor.onVoiceDetected = { [weak self] in
            DispatchQueue.main.async {
                self?.onVoiceDetected()
            }
        }

        // Handle inactivity prompt (30s silence)
        audioLevelMonitor.onInactivityPrompt = { [weak self] in
            DispatchQueue.main.async {
                self?.onHUDStateChange?(.inactivityPrompt)
            }
        }

        // Handle inactivity timeout (40s silence)
        audioLevelMonitor.onInactivityTimeout = { [weak self] in
            DispatchQueue.main.async {
                self?.stopRecording()
            }
        }

        // Handle safety timeout
        audioLevelMonitor.onSafetyTimeout = { [weak self] in
            DispatchQueue.main.async {
                self?.stopRecording()
            }
        }
    }

    // MARK: - Public Methods

    /// Starts recording audio
    public func startRecording() async {
        guard !isRecording else { return }

        logHandler?(DebugLog(event: "Recording Start Requested", details: [:]))

        // Accessibility permission is required for context reads and paste simulation
        let accessibilityStatus = permissionService.accessibilityStatus()
        guard accessibilityStatus.isGranted else {
            lastError = "Accessibility permission required"
            logHandler?(DebugLog(event: "Recording Blocked", details: ["error": "No accessibility permission"]))
            contextManager.requestAccessibilityPermission()
            NotificationHelper.showNotification(
                body: "Enable Accessibility access for ContextScribe to read context and paste results."
            )
            onHUDStateChange?(.error(message: "Enable accessibility"))
            return
        }

        // Check microphone permission
        guard await audioEngineService.checkMicrophonePermission() else {
            lastError = "Microphone permission denied"
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": "No microphone permission"]))
            NotificationHelper.showNotification(
                body: "Allow microphone access for ContextScribe to capture your dictation."
            )
            onHUDStateChange?(.error(message: "No mic permission"))
            return
        }

        do {
            // Start pre-buffering phase (audio engine with circular buffer)
            try audioEngineService.startPreBuffering(preferredDeviceID: selectedInputDeviceID)
            isRecording = true
            lastError = nil

            // Get context for profile detection
            let clipboardAge = clipboardMonitor?.clipboardAge()
            let context = contextManager.gatherContext(enabled: contextEnabled, clipboardAge: clipboardAge)

            // Determine the mode name from ModeManager or fall back to profile
            var modeName = context.profile.displayName

            if let modeManager = modeManager {
                // Detect mode from bundle ID
                if let bundleID = context.bundleID {
                    modeName = modeManager.detectMode(from: bundleID).name
                }
            }

            currentModeName = modeName

            logHandler?(DebugLog(
                event: "Recording Pre-Buffering Started",
                details: [
                    "profile": modeName,
                    "context_enabled": String(contextEnabled),
                    "language": language,
                    "safety_timeout": String(format: "%.0fs", safetyTimeout)
                ]
            ))

            // Start audio level monitoring (still needed for inactivity detection during recording)
            audioLevelMonitor.startMonitoring()

            // Start timer to update audio levels
            startLevelMonitoring()

            // Immediately transition to active recording (bypass VAD wait)
            onVoiceDetected()

        } catch {
            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": error.localizedDescription]))
            onHUDStateChange?(.error(message: "Recording failed"))
        }
    }

    /// Called when voice is detected - transitions to active recording
    private func onVoiceDetected() {
        // Guard against multiple calls - only transition once from pre-buffering
        guard audioEngineService.isInPreBuffering else {
            return
        }

        logHandler?(DebugLog(event: "Voice Detected", details: [:]))

        // Transition to active recording phase
        let tempDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let recordingsDir = tempDir.appendingPathComponent("ContextScribeRecordings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        } catch {
            logHandler?(DebugLog(
                event: "Recording Failed to Start",
                details: ["error": "Cannot create recordings directory: \(error.localizedDescription)"]
            ))
            return
        }
        let fileName = "recording-\(UUID().uuidString).m4a"
        let recordingURL = recordingsDir.appendingPathComponent(fileName)

        do {
            try audioEngineService.startRecording(outputURL: recordingURL)
            currentRecordingURL = recordingURL

            // Show HUD in recording state with mode name
            let modeName = currentModeName
            onHUDStateChange?(.recording(profile: modeName, availableModes: []))

            logHandler?(DebugLog(
                event: "Active Recording Started",
                details: ["url": recordingURL.lastPathComponent]
            ))
        } catch {
            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Failed to Start", details: ["error": error.localizedDescription]))
            onHUDStateChange?(.error(message: "Recording failed"))
        }
    }

    /// Stops recording and processes the audio
    public func stopRecording() {
        guard isRecording else { return }

        isRecording = false

        // Stop level monitoring
        stopLevelMonitoring()
        audioLevelMonitor.stopMonitoring()

        // Check if we were still in pre-buffering (voice never detected)
        if audioEngineService.isInPreBuffering {
            let maxLevel = audioEngineService.getMaxObservedLevel()
            logHandler?(DebugLog(
                event: "Recording Stopped",
                details: [
                    "reason": "No voice detected during pre-buffering",
                    "max_level_db": String(format: "%.1f", maxLevel)
                ]
            ))
            audioEngineService.cancelRecording()
            onHUDStateChange?(.hidden)
            return
        }

        // Get duration before stopping
        let duration = Int(audioEngineService.getRecordingDuration())

        // Stop recording with async completion
        audioEngineService.stopRecording { [weak self] result in
            switch result {
            case .success(let audioURL):
                self?.currentRecordingURL = audioURL

                // Log file availability immediately after saving
                let exists = FileManager.default.fileExists(atPath: audioURL.path)
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: audioURL.path)[.size] as? NSNumber)?
                    .intValue ?? 0

                self?.logHandler?(DebugLog(
                    event: "Recording File Ready",
                    details: [
                        "path": audioURL.path,
                        "exists": String(exists),
                        "size_bytes": "\(size)"
                    ]
                ))

                // Update stats
                self?.audioProcessedSeconds += duration

                self?.logHandler?(DebugLog(
                    event: "Recording Stopped",
                    details: ["duration": String(format: "%.1fs", Double(duration))]
                ))

                // Process recording
                Task {
                    await self?.processRecording(audioURL: audioURL)
                }

            case .failure(let error):
                self?.lastError = error.localizedDescription
                self?.logHandler?(DebugLog(event: "Recording Save Failed", details: ["error": error.localizedDescription]))
                self?.onHUDStateChange?(.error(message: "Save failed"))
            }
        }
    }

    /// Cancels the current recording
    public func cancelRecording() {
        guard isRecording else { return }

        isRecording = false
        stopLevelMonitoring()
        audioLevelMonitor.stopMonitoring()
        audioEngineService.cancelRecording()

        onHUDStateChange?(.hidden)
    }

    // MARK: - Private Methods

    private func processRecording(audioURL: URL) async {
        let startTime = Date()
        isProcessing = true
        onHUDStateChange?(.processing)

        logHandler?(DebugLog(event: "Processing Started", details: [:]))
        persistRecordingToDownloads(from: audioURL)

        defer {
            isProcessing = false
            // Clean up audio file
            audioEngineService.deleteRecording(at: audioURL)
        }

        do {
            // Gather context
            let clipboardAge = clipboardMonitor?.clipboardAge()
            let context = contextManager.gatherContext(enabled: contextEnabled, clipboardAge: clipboardAge)

            logHandler?(DebugLog(
                event: "Context Gathered",
                details: [
                    "app": context.appName ?? "Unknown",
                    "bundle_id": context.bundleID ?? "Unknown",
                    "window_title": context.windowTitle ?? "None",
                    "profile": context.profile.displayName,
                    "clipboard_length": "\(context.clipboardText?.count ?? 0) chars"
                ]
            ))

            // Get custom formatting rules from mode override or detected mode
            var customFormattingRules: String? = nil

            // Check if there's a mode override set
            if let override = modeOverride {
                customFormattingRules = override.promptRules

                logHandler?(DebugLog(
                    event: "Using Mode Override",
                    details: [
                        "mode": override.name,
                        "is_built_in": String(override.isBuiltIn),
                        "has_custom_rules": String(!override.promptRules.isEmpty)
                    ]
                ))
            } else if let modeManager = modeManager, let bundleID = context.bundleID {
                let mode = modeManager.detectMode(from: bundleID)
                customFormattingRules = mode.promptRules

                logHandler?(DebugLog(
                    event: "Mode Detected",
                    details: [
                        "mode": mode.name,
                        "is_built_in": String(mode.isBuiltIn),
                        "has_custom_rules": String(!mode.promptRules.isEmpty)
                    ]
                ))
            }

            // Clear mode override after use
            clearModeOverride()

            // Get custom vocabulary and snippet expansion rules
            let customVocabulary = vocabularyManager?.toPromptString()
            let snippetRules: String? = {
                guard let snippetList = snippetManager?.toPromptString() else {
                    return nil
                }
                return AppConfig.snippetExpansionRules(snippetList: snippetList)
            }()

            logHandler?(DebugLog(
                event: "Customization Loaded",
                details: [
                    "has_custom_vocabulary": String(customVocabulary != nil),
                    "has_snippet_rules": String(snippetRules != nil),
                    "vocabulary_count": "\(vocabularyManager?.words.count ?? 0) words",
                    "snippet_count": "\(snippetManager?.snippets.count ?? 0) snippets"
                ]
            ))

            // Transcribe and refine
            let refinedText = try await transcriptionService.transcribeAndRefine(
                audioFile: audioURL,
                language: language,
                context: context,
                model: refinementModel,
                customFormattingRules: customFormattingRules,
                customVocabulary: customVocabulary,
                snippetExpansionRules: snippetRules
            )

            // Update request count
            requestCount += 1

            logHandler?(DebugLog(
                event: "Text Ready for Injection",
                details: ["text": refinedText]
            ))

            // Inject text
            try injectionService.injectText(refinedText, context: context)

            // Cache the recording for recovery
            let modeName = modeOverride?.name ?? currentModeName
            RecentRecordingsManager.shared.addRecording(text: refinedText, modeName: modeName)

            let totalDuration = Date().timeIntervalSince(startTime)

            logHandler?(DebugLog(
                event: "Processing Completed",
                details: ["total_duration": String(format: "%.2fs", totalDuration)],
                duration: totalDuration
            ))

            // Show success
            onHUDStateChange?(.success)
            lastError = nil

        } catch {
            lastError = error.localizedDescription
            logHandler?(DebugLog(
                event: "Processing Failed",
                details: ["error": error.localizedDescription]
            ))
            onHUDStateChange?(.error(message: "Processing failed"))
        }
    }

    private func startLevelMonitoring() {
        preBufferStatusLogTime = nil
        noLevelLogTime = nil
        preBufferStateLogTime = nil
        levelTickLogTime = nil

        // Use Timer with .common run loop mode so it fires during key events (e.g., Fn hold)
        // Timer.scheduledTimer only uses .default mode which doesn't fire during .eventTracking
        levelMonitorTimer = Timer(timeInterval: 0.1, repeats: true, block: { [weak self] _ in
            guard let self = self else { return }

            if let level = self.audioEngineService.getCurrentAudioLevel() {
                self.audioLevelMonitor.updateLevel(level)

                // Pass level to HUD for waveform visualization
                self.onAudioLevelUpdate?(level)

                // Log periodic diagnostics while waiting for voice to ensure audio is flowing
                if self.audioEngineService.isInPreBuffering {
                    let now = Date()
                    if self.preBufferStatusLogTime == nil || now.timeIntervalSince(self.preBufferStatusLogTime!) >= 2.0 {
                        self.preBufferStatusLogTime = now
                        self.logHandler?(DebugLog(
                            event: "Pre-Buffering Audio Level",
                            details: [
                                "level_db": String(format: "%.1f", level),
                                "engine_running": String(self.audioEngineService.isEngineRunning),
                                "actively_recording": String(self.audioEngineService.isActivelyRecording),
                                "max_level_db": String(format: "%.1f", self.audioEngineService.getMaxObservedLevel())
                            ]
                        ))
                    }

                    // More frequent tick logging (every 0.5s) to see actual levels
                    if self.levelTickLogTime == nil || now.timeIntervalSince(self.levelTickLogTime!) >= 0.5 {
                        self.levelTickLogTime = now
                        self.logHandler?(DebugLog(
                            event: "Pre-Buffering Level Tick",
                            details: [
                                "level_db": String(format: "%.1f", level),
                                "max_level_db": String(format: "%.1f", self.audioEngineService.getMaxObservedLevel()),
                                "engine_running": String(self.audioEngineService.isEngineRunning)
                            ]
                        ))
                    }
                } else {
                    self.preBufferStatusLogTime = nil
                }
                self.noLevelLogTime = nil
            } else if self.audioEngineService.isInPreBuffering {
                // Surface when we are not seeing any audio yet
                let now = Date()
                if self.noLevelLogTime == nil || now.timeIntervalSince(self.noLevelLogTime!) >= 2.0 {
                    self.noLevelLogTime = now
                    self.logHandler?(DebugLog(
                        event: "Pre-Buffering No Audio Yet",
                        details: [
                            "engine_running": String(self.audioEngineService.isEngineRunning),
                            "actively_recording": String(self.audioEngineService.isActivelyRecording)
                        ]
                    ))
                }
            } else {
                // Log unexpected state loss during pre-buffering to debug timer/runloop behavior
                let now = Date()
                if self.preBufferStateLogTime == nil || now.timeIntervalSince(self.preBufferStateLogTime!) >= 2.0 {
                    self.preBufferStateLogTime = now
                    self.logHandler?(DebugLog(
                        event: "Pre-Buffering State Lost",
                        details: [
                            "engine_running": String(self.audioEngineService.isEngineRunning),
                            "actively_recording": String(self.audioEngineService.isActivelyRecording),
                            "in_pre_buffering": String(self.audioEngineService.isInPreBuffering)
                        ]
                    ))
                }
            }
        })

        // Add to .common mode so timer fires during both .default and .eventTracking modes
        if let timer = levelMonitorTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopLevelMonitoring() {
        levelMonitorTimer?.invalidate()
        levelMonitorTimer = nil
        preBufferStatusLogTime = nil
        noLevelLogTime = nil
        preBufferStateLogTime = nil
        levelTickLogTime = nil
    }

    // MARK: - Permission Checks

    /// Checks if all required permissions are granted
    /// - Returns: Dictionary of permission statuses
    public func checkPermissions() -> [String: Bool] {
        return [
            "accessibility": permissionService.accessibilityStatus().isGranted,
            "microphone": permissionService.microphoneStatus().isGranted
        ]
    }

    /// Requests accessibility permission
    public func requestAccessibilityPermission() {
        contextManager.requestAccessibilityPermission()
    }

    /// Sets a mode override for the current recording
    /// - Parameter modeName: The name of the mode to use
    public func setModeOverride(modeName: String) {
        guard let modeManager = modeManager else { return }

        if let mode = modeManager.modes.first(where: { $0.name == modeName }) {
            modeOverride = mode
            currentModeName = modeName

            logHandler?(DebugLog(
                event: "Mode Override Set",
                details: ["mode": modeName]
            ))

            // Update HUD to show new mode
            let availableModeNames = modeManager.modes.map { $0.name }
            onHUDStateChange?(.recording(profile: modeName, availableModes: availableModeNames))
        }
    }

    /// Clears any mode override
    private func clearModeOverride() {
        modeOverride = nil
    }

    /// Copies the recorded audio file to Downloads for debugging
    private func persistRecordingToDownloads(from sourceURL: URL) {
        guard saveRecordingsToDownloads else { return }
        guard let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            logHandler?(DebugLog(
                event: "Recording Save Failed",
                details: ["error": "Downloads directory not available"]
            ))
            return
        }

        let targetDir = downloadsDir.appendingPathComponent("ContextScribe Recordings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            logHandler?(DebugLog(
                event: "Recording Save Failed",
                details: ["error": "Cannot create folder: \(error.localizedDescription)"]
            ))
            return
        }

        let fm = FileManager.default
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let ext = sourceURL.pathExtension
        let originalName = sourceURL.lastPathComponent

        var candidateName = originalName
        var destination = targetDir.appendingPathComponent(candidateName)
        var counter = 1

        while fm.fileExists(atPath: destination.path) {
            let suffix = counter == 1 ? "-copy" : "-copy-\(counter)"
            if ext.isEmpty {
                candidateName = "\(baseName)\(suffix)"
            } else {
                candidateName = "\(baseName)\(suffix).\(ext)"
            }
            destination = targetDir.appendingPathComponent(candidateName)
            counter += 1
        }

        do {
            try fm.copyItem(at: sourceURL, to: destination)
            logHandler?(DebugLog(
                event: "Recording Saved to Downloads",
                details: ["path": destination.path]
            ))
        } catch {
            logHandler?(DebugLog(
                event: "Recording Save Failed",
                details: ["error": error.localizedDescription]
            ))
        }
    }
}
