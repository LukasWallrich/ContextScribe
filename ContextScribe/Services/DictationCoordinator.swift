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

    @Published public private(set) var wordsProcessed: Int = 0 {
        didSet {
            if wordsProcessed != oldValue {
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
    private var partialTranscriptionTimer: Timer?
    private var preBufferStatusLogTime: Date?
    private var noLevelLogTime: Date?
    private var preBufferStateLogTime: Date?
    private var levelTickLogTime: Date?
    private var currentRecordingURL: URL?
    private var currentPartialText: String?
    private var isPartialProcessing = false
    // Tracks whether the current session was explicitly cancelled by the user.
    // Read on the background processing thread and written from the main thread
    // (cancelRecording), so it is guarded by a lock to make the signal race-free.
    private let cancellationLock = NSLock()
    private var _wasCancelled = false
    /// Bumped by every cancel. Processing captures it at start, so a cancelled dictation stays
    /// cancelled even after the next recording resets `wasCancelled`.
    private var _cancelGeneration = 0
    private var cancelGeneration: Int {
        get { cancellationLock.lock(); defer { cancellationLock.unlock() }; return _cancelGeneration }
        set { cancellationLock.lock(); _cancelGeneration = newValue; cancellationLock.unlock() }
    }
    private var wasCancelled: Bool {
        get { cancellationLock.lock(); defer { cancellationLock.unlock() }; return _wasCancelled }
        set { cancellationLock.lock(); _wasCancelled = newValue; cancellationLock.unlock() }
    }
    /// URL of the last failed recording's saved audio file, for HUD retry button
    public private(set) var lastFailedAudioURL: URL?

    public var onHUDStateChange: ((FloatingHUDWindow.HUDState) -> Void)?
    public var onAudioLevelUpdate: ((Float) -> Void)?

    // Settings
    public var contextEnabled = true
    public var language = "en"
    public var safetyTimeout: Double = 300.0
    public var apiBaseURL = AppConfig.API.defaultBaseURL {
        didSet {
            // Settings sync re-assigns every value on any AppState change (including debug
            // logs); only a real change may touch the service, or it would undo a fallback's
            // temporary endpoint mid-request.
            guard apiBaseURL != oldValue else { return }
            transcriptionService.baseURL = apiBaseURL
        }
    }
    public var transcriptionModel = AppConfig.API.transcriptionModel
    public var refinementModel = AppConfig.API.refinementModel
    public var useSinglePass = false
    public var showLiveTranscriptionPreview = true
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
    public var useFallbackProvider = false
    /// Cohere Transcribe 2 Nano on this Mac. Audio never leaves the Mac; with
    /// `localPostProcessing` on, the transcript text is cleaned up by `refinementModel`.
    public var useLocalTranscription = false {
        didSet {
            if oldValue && !useLocalTranscription { localTranscriptionService.shutdown() }
        }
    }
    public var localPostProcessing = AppConfig.StateDefaults.localPostProcessing
    /// Local/cleanup choice captured when a recording starts, so toggling the menu mid-recording
    /// cannot send audio recorded in local mode to a remote provider.
    private var recordingRoute = ProcessingRoute(local: false, localCleanup: true)

    private struct ProcessingRoute {
        let local: Bool
        let localCleanup: Bool
    }

    private var currentRoute: ProcessingRoute {
        ProcessingRoute(local: useLocalTranscription, localCleanup: localPostProcessing)
    }
    private let localTranscriptionService = LocalTranscriptionService()
    public var fallbackModel = ""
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
            localTranscriptionService.logHandler = logHandler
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
                body: "Enable Accessibility access for ContextScribe to read context and paste text."
            )
            onHUDStateChange?(.error(message: "Enable Accessibility"))
            return
        }

        // Check microphone permission
        guard await audioEngineService.checkMicrophonePermission() else {
            lastError = "Microphone permission denied"
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": "No microphone permission"]))
            NotificationHelper.showNotification(
                body: "Allow Microphone access for ContextScribe to record dictation."
            )
            onHUDStateChange?(.error(message: "No microphone permission"))
            return
        }

        // Check for API key presence before starting recording and notify user if missing
        // (local transcription needs neither a key nor a compatible remote model).
        let keychain = KeychainService()
        let route = singlePassRoutingState()
        let providerNeedsSinglePass = route.providerNeedsSinglePass
        let singlePassModelCapable = route.singlePassModelCapable
        let shouldUseSinglePass = route.shouldUseSinglePass

        if !useLocalTranscription && providerNeedsSinglePass && !singlePassModelCapable {
            lastError = "One-pass model required for this provider"
            logHandler?(DebugLog(
                event: "Recording Blocked",
                details: ["error": "Provider requires single-pass model but current model is incompatible"]
            ))
            NotificationHelper.showNotification(
                body: "This API endpoint requires one-pass audio processing. Choose a compatible model in Settings → Account & API.",
                userInfo: ["openSettings": true]
            )
            onHUDStateChange?(.error(message: "Choose one-pass model"))
            return
        }

        let requiresGeminiKey = transcriptionService.requiredKeyAccountName(baseURL: apiBaseURL) == AppConfig.Security.geminiKeychainAccountName
        let requiredAccount = requiresGeminiKey
            ? AppConfig.Security.geminiKeychainAccountName
            : AppConfig.Security.openAIKeychainAccountName
        let hasRequiredKey = keychain.hasAPIKey(forAccount: requiredAccount)
        let hasLegacyGeminiFallback = requiresGeminiKey &&
            ((try? keychain.loadAPIKey(forAccount: AppConfig.Security.openAIKeychainAccountName))
                .flatMap { $0 }
                .map(TranscriptionService.isLikelyGeminiKey) ?? false)

        if !useLocalTranscription && !hasRequiredKey && !hasLegacyGeminiFallback {
            lastError = "API key required"
            logHandler?(DebugLog(event: "Recording Blocked", details: ["error": "No API key in keychain"]))
            let providerName = requiresGeminiKey ? "Gemini" : "OpenAI-compatible"
            NotificationHelper.showNotification(
                body: "Open Settings → Account & API to add your \(providerName) API key before recording.",
                userInfo: ["openSettings": true]
            )
            onHUDStateChange?(.error(message: "Add API key"))
            return
        }

        // Load the local model while the user speaks (no-op if the helper is already up).
        if useLocalTranscription {
            localTranscriptionService.prepare()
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

            // Starting a new recording session — clear any previous cancellation marker
            wasCancelled = false
            recordingRoute = currentRoute

            logHandler?(DebugLog(
                event: "Recording Pre-Buffering Started",
                details: [
                    "profile": modeName,
                    "context_enabled": String(contextEnabled),
                    "language": language,
                    "safety_timeout": String(format: "%.0fs", safetyTimeout)
                ]
            ))

            // Start audio level monitoring for inactivity detection
            audioLevelMonitor.setSafetyTimeout(safetyTimeout)
            audioLevelMonitor.startMonitoring()

            // Start timer to update audio levels
            startLevelMonitoring()

            // Transition immediately to active recording (no VAD wait - recording starts on trigger)
            // Create temp recording file
            let tempDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let recordingsDir = tempDir.appendingPathComponent("ContextScribeRecordings", isDirectory: true)
            try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)

            let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let recordingURL = recordingsDir.appendingPathComponent("recording_\(timestamp).wav")

            logHandler?(DebugLog(
                event: "Recording Started",
                details: ["file": recordingURL.lastPathComponent]
            ))

            // Start formal recording (flushes pre-buffer to file)
            try audioEngineService.startRecording(outputURL: recordingURL)
            currentRecordingURL = recordingURL
            currentPartialText = nil
            isPartialProcessing = false

            // Start partial transcription for local or two-step routing when preview is enabled.
            if showLiveTranscriptionPreview && (useLocalTranscription || !shouldUseSinglePass) {
                startPartialTranscriptionTimer()
            }

            // Update HUD to show recording in progress with mode name and available modes
            let availableModeNames = modeManager?.modes.map { $0.name } ?? []
            onHUDStateChange?(.recording(profile: modeName, availableModes: availableModeNames, partialText: nil))

        } catch {
            // Tear down cleanly so a mid-start failure doesn't leave the app stuck in the
            // "recording" state (which would block all future recordings via the guard above).
            audioEngineService.cancelRecording()  // discards any captured audio without processing
            stopLevelMonitoring()
            stopPartialTranscriptionTimer()
            audioLevelMonitor.stopMonitoring()
            currentRecordingURL = nil
            isRecording = false

            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": error.localizedDescription]))
            onHUDStateChange?(.error(message: "Recording failed"))
        }
    }

    /// Stops recording and processes the audio
    public func stopRecording() {
        guard isRecording else { return }

        isRecording = false

        // Stop timers
        stopLevelMonitoring()
        stopPartialTranscriptionTimer()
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

        // Route and cancel generation belong to this recording; a cancel from here on aborts it.
        let route = recordingRoute
        let generation = cancelGeneration

        // Stop recording with async completion. The completion runs on the audio engine's
        // background queue, so hop to the main thread before touching published/UI state.
        audioEngineService.stopRecording { [weak self] result in
            DispatchQueue.main.async {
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

                // Skip transcription for very short recordings
                let minDuration = Int(AppConfig.Audio.minimumRecordingDuration)
                if duration < minDuration {
                    self?.logHandler?(DebugLog(
                        event: "Recording Too Short",
                        details: ["duration": "\(duration)s", "minimum": "\(minDuration)s"]
                    ))
                    self?.audioEngineService.deleteRecording(at: audioURL)
                    self?.onHUDStateChange?(.error(message: "Recording too short (minimum \(minDuration)s)"))
                    return
                }

                // Process recording with the route chosen when recording started
                Task {
                    await self?.processRecording(audioURL: audioURL, route: route, generation: generation)
                }

            case .failure(let error):
                self?.lastError = error.localizedDescription
                self?.logHandler?(DebugLog(event: "Recording Save Failed", details: ["error": error.localizedDescription]))
                self?.onHUDStateChange?(.error(message: "Save failed"))
            }
            }
        }
    }

    /// Cancels the current recording or processing
    public func cancelRecording() {
        logHandler?(DebugLog(event: "Cancel Requested", details: ["isRecording": "\(isRecording)", "isProcessing": "\(isProcessing)"]))

        // Mark cancelled so background tasks can observe and bail early
        wasCancelled = true
        cancelGeneration += 1

        if isRecording {
            isRecording = false
            stopLevelMonitoring()
            stopPartialTranscriptionTimer()
            audioLevelMonitor.stopMonitoring()
            audioEngineService.cancelRecording()

            // Remove any in-progress recording file if present
            if let url = currentRecordingURL {
                audioEngineService.deleteRecording(at: url)
                currentRecordingURL = nil
            }
        }

        // Also stop any ongoing processing
        isProcessing = false

        // Hide HUD immediately
        onHUDStateChange?(.hidden)
    }

    // MARK: - Private Methods

    private func processRecording(audioURL: URL, route processingRoute: ProcessingRoute, generation: Int? = nil) async {
        let startTime = Date()
        let generation = generation ?? cancelGeneration
        var wasCancelled: Bool { self.cancelGeneration != generation }
        await MainActor.run { isProcessing = true }
        var processingSucceeded = false
        // If user cancelled before processing started, abort now
        if wasCancelled {
            logHandler?(DebugLog(event: "Processing Aborted", details: ["reason": "wasCancelled at start"]))
            await MainActor.run { isProcessing = false }
            return
        }

        onHUDStateChange?(.transcribing)
        currentPartialText = nil

        logHandler?(DebugLog(event: "Processing Started", details: [:]))
        persistRecordingToDownloads(from: audioURL)

        defer {
            if processingSucceeded || wasCancelled {
                // Clean up audio file on success or cancellation (file I/O stays off-main).
                audioEngineService.deleteRecording(at: audioURL)
            } else {
                // Save audio for retry on failure
                let savedPath = saveAudioForRetry(from: audioURL)
                // Only delete the source when it isn't the file being preserved for retry.
                // On a repeated retry the source already lives in FailedRecordings, so
                // saveAudioForRetry returns that same path and we must not delete it.
                if let savedPath, savedPath != audioURL.path {
                    audioEngineService.deleteRecording(at: audioURL)
                }
                let modeName = modeOverride?.name ?? currentModeName
                // Manager mutation + published state must happen on the main thread.
                DispatchQueue.main.async { [weak self] in
                    RecentRecordingsManager.shared.addRecording(
                        text: "[Transcription failed]",
                        modeName: modeName,
                        audioFilePath: savedPath
                    )
                    if let path = savedPath {
                        self?.lastFailedAudioURL = URL(fileURLWithPath: path)
                    }
                }
            }
            // Reset published UI state on the main thread (ordered after any addRecording above).
            DispatchQueue.main.async { [weak self] in self?.isProcessing = false }
        }

        // The mode chosen for this dictation (override, else detected from the app). Kept outside
        // the `do` so the provider fallback uses the same mode after the override is cleared.
        var resolvedMode: ModeConfiguration? = modeOverride

        do {
            // Gather context
            let clipboardAge = clipboardMonitor?.clipboardAge()
            let context = contextManager.gatherContext(enabled: contextEnabled, clipboardAge: clipboardAge)

            // Check if cancelled during context gathering
            guard !wasCancelled else { return }

            logHandler?(DebugLog(
                event: "Context Gathered",
                details: [
                    "app": context.appName ?? "Unknown",
                    "bundle_id": context.bundleID ?? "Unknown",
                    "window_title": context.windowTitle.map { DebugLog.redactedPreview($0) } ?? "None",
                    "profile": context.profile.displayName,
                    "clipboard_length": "\(context.clipboardText?.count ?? 0) chars"
                ]
            ))

            // Get custom formatting rules from mode override or detected mode
            var customFormattingRules: String? = nil

            // Check if there's a mode override set
            if let override = modeOverride {
                customFormattingRules = override.promptRules
                resolvedMode = override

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
                resolvedMode = mode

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

            func runTwoStepPipeline() async throws -> (text: String, refinementFailed: Bool) {
                // Two-step transcription needs an OpenAI-compatible /audio/transcriptions
                // endpoint (e.g. Whisper). The configured base URL (e.g. Gemini) may not
                // expose one, in which case fail with a clear, actionable message rather
                // than an opaque API/no-key error.
                guard transcriptionService.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL) else {
                    throw TranscriptionService.TranscriptionError.apiError(
                        "The current API endpoint does not support two-step transcription (no /audio/transcriptions endpoint). Enable One-Pass mode in Settings → Account & API, or switch to an OpenAI-compatible transcription endpoint."
                    )
                }
                let rawText = try await transcriptionService.transcribe(
                    audioFile: audioURL,
                    model: transcriptionModel,
                    language: String(language.prefix(2)).lowercased(),
                    keywords: vocabularyManager.map { Array($0.words).sorted() } ?? []
                )

                guard !wasCancelled else { return (rawText, false) }

                onHUDStateChange?(.refining)
                do {
                    let refinedText = try await transcriptionService.refine(
                        rawText: rawText,
                        context: context,
                        model: refinementModel,
                        language: language,
                        customFormattingRules: customFormattingRules,
                        customVocabulary: customVocabulary,
                        snippetExpansionRules: snippetRules,
                        modeName: resolvedMode?.name
                    )
                    return (refinedText, false)
                } catch {
                    // Fallback to raw text on refinement error
                    logHandler?(DebugLog(
                        event: "Refinement Fallback",
                        details: [
                            "reason": "Error during refinement, returning raw text",
                            "error": error.localizedDescription
                        ]
                    ))
                    return (rawText, true)
                }
            }

            let refinedText: String
            let refinementFailed: Bool
            let route = singlePassRoutingState()
            let singlePassModelCapable = route.singlePassModelCapable
            let providerNeedsSinglePass = route.providerNeedsSinglePass
            let shouldUseSinglePass = route.shouldUseSinglePass

            if processingRoute.local {
                // Nano's clean-mode transcript. Nano takes no vocabulary or context, so the
                // optional cleanup pass (text only, never audio) applies vocabulary, context,
                // snippets and mode rules.
                let localStart = Date()
                // The live preview's session is named after the recording file; reusing it
                // means only the audio after its last committed phrase is transcribed now.
                let localText = try await localTranscriptionService.transcribe(
                    audioFile: audioURL,
                    language: language,
                    finishingLiveSession: audioURL.lastPathComponent
                )
                logHandler?(DebugLog(
                    event: "Local Transcription Completed",
                    details: [
                        "model": LocalTranscriptionService.modelName,
                        "duration": String(format: "%.2fs", Date().timeIntervalSince(localStart))
                    ]
                ))

                if processingRoute.localCleanup && !wasCancelled {
                    onHUDStateChange?(.refining)
                    do {
                        refinedText = try await transcriptionService.refine(
                            rawText: localText,
                            context: context,
                            model: refinementModel,
                            language: language,
                            customFormattingRules: customFormattingRules,
                            customVocabulary: customVocabulary,
                            snippetExpansionRules: snippetRules,
                            modeName: resolvedMode?.name
                        )
                        refinementFailed = false
                    } catch {
                        logHandler?(DebugLog(
                            event: "Refinement Fallback",
                            details: [
                                "reason": "Cleanup of local transcript failed, using Nano text",
                                "error": error.localizedDescription
                            ]
                        ))
                        refinedText = localText
                        refinementFailed = true
                    }
                } else {
                    refinedText = localText
                    refinementFailed = false
                }
            } else if providerNeedsSinglePass && !singlePassModelCapable {
                throw TranscriptionService.TranscriptionError.apiError(
                    "The current API endpoint does not support two-step transcription (no /audio/transcriptions endpoint). Enable One-Pass mode in Settings → Account & API and choose a compatible audio model, or switch to an OpenAI-compatible transcription endpoint."
                )
            } else if shouldUseSinglePass {
                do {
                    refinedText = try await transcriptionService.transcribeAndRefineSinglePassAudio(
                        audioFile: audioURL,
                        context: context,
                        model: refinementModel,
                        language: language,
                        customFormattingRules: customFormattingRules,
                        customVocabulary: customVocabulary,
                        snippetExpansionRules: snippetRules,
                        modeName: resolvedMode?.name
                    )
                    refinementFailed = false
                } catch {
                    let canFallbackToTwoStep = transcriptionService.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL)
                    logHandler?(DebugLog(
                        event: "Single-Pass Fallback",
                        details: [
                            "error": error.localizedDescription,
                            "fallback_to_two_step": String(canFallbackToTwoStep)
                        ]
                    ))

                    if canFallbackToTwoStep {
                        let twoStepResult = try await runTwoStepPipeline()
                        refinedText = twoStepResult.text
                        refinementFailed = twoStepResult.refinementFailed
                    } else {
                        throw error
                    }
                }
            } else {
                let twoStepResult = try await runTwoStepPipeline()
                refinedText = twoStepResult.text
                refinementFailed = twoStepResult.refinementFailed
            }

            // Check if cancelled during refinement
            guard !wasCancelled else { return }
            guard !refinedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranscriptionService.TranscriptionError.apiError("The model returned no text")
            }

            // Update stats (published — confine to main)
            let wordCount = refinedText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            await MainActor.run {
                wordsProcessed += wordCount
                requestCount += 1
            }

            logHandler?(DebugLog(
                event: "Text Ready for Injection",
                details: ["text": DebugLog.redactedPreview(refinedText)]
            ))

            // Deliver text: accumulate into the buffer when accumulation mode is active,
            // otherwise paste immediately and cache as a recent recording.
            // Injection + AccumulationManager/RecentRecordingsManager mutation run on main.
            let modeName = modeOverride?.name ?? currentModeName
            let accumulated = try await deliverRefinedText(refinedText, context: context, modeName: modeName)

            let totalDuration = Date().timeIntervalSince(startTime)

            logHandler?(DebugLog(
                event: "Processing Completed",
                details: ["total_duration": String(format: "%.2fs", totalDuration)],
                duration: totalDuration
            ))

            // Show success or warning
            processingSucceeded = true
            if accumulated {
                onHUDStateChange?(.addedToBuffer(count: AccumulationManager.shared.entries.count))
            } else if refinementFailed {
                onHUDStateChange?(.successWithWarning(message: "Refinement failed, using raw text"))
            } else {
                onHUDStateChange?(.success)
            }
            await MainActor.run { lastError = nil }

        } catch {
            // Attempt fallback to alternative provider before giving up. Never in local
            // mode: the user chose offline processing, so audio must not be uploaded.
            if !processingRoute.local, !wasCancelled, let fallbackConfig = fallbackProviderConfig() {
                logHandler?(DebugLog(
                    event: "Primary Provider Failed, Trying Fallback",
                    details: [
                        "primary_error": error.localizedDescription,
                        "fallback_baseURL": fallbackConfig.baseURL,
                        "fallback_model": fallbackConfig.model
                    ]
                ))

                onHUDStateChange?(.transcribing)

                let savedURL = transcriptionService.baseURL
                transcriptionService.baseURL = fallbackConfig.baseURL

                do {
                    let clipboardAge = clipboardMonitor?.clipboardAge()
                    let fbContext = contextManager.gatherContext(enabled: contextEnabled, clipboardAge: clipboardAge)
                    let fbMode = resolvedMode ?? {
                        guard let mm = modeManager, let bid = fbContext.bundleID else { return nil as ModeConfiguration? }
                        return mm.detectMode(from: bid)
                    }()
                    let fbVocabulary = vocabularyManager?.toPromptString()
                    let fbSnippetRules: String? = {
                        guard let sl = snippetManager?.toPromptString() else { return nil }
                        return AppConfig.snippetExpansionRules(snippetList: sl)
                    }()

                    let fbText = try await transcriptionService.transcribeAndRefineSinglePassAudio(
                        audioFile: audioURL,
                        context: fbContext,
                        model: fallbackConfig.model,
                        language: language,
                        customFormattingRules: fbMode?.promptRules,
                        customVocabulary: fbVocabulary,
                        snippetExpansionRules: fbSnippetRules,
                        modeName: fbMode?.name
                    )

                    transcriptionService.baseURL = savedURL

                    guard !wasCancelled else { return }
                    guard !fbText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw TranscriptionService.TranscriptionError.apiError("The fallback model returned no text")
                    }

                    let wordCount = fbText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                    await MainActor.run {
                        wordsProcessed += wordCount
                        requestCount += 1
                    }

                    let modeName = modeOverride?.name ?? currentModeName
                    let accumulated = try await deliverRefinedText(fbText, context: fbContext, modeName: modeName)

                    let totalDuration = Date().timeIntervalSince(startTime)
                    logHandler?(DebugLog(
                        event: "Fallback Processing Completed",
                        details: ["total_duration": String(format: "%.2fs", totalDuration)],
                        duration: totalDuration
                    ))

                    processingSucceeded = true
                    if accumulated {
                        onHUDStateChange?(.addedToBuffer(count: AccumulationManager.shared.entries.count))
                    } else {
                        onHUDStateChange?(.successWithWarning(message: "Used fallback provider"))
                    }
                    await MainActor.run { lastError = nil }
                    return
                } catch {
                    transcriptionService.baseURL = savedURL
                    logHandler?(DebugLog(
                        event: "Fallback Also Failed",
                        details: ["error": error.localizedDescription]
                    ))
                    // Fall through to show original error
                }
            }

            await MainActor.run { lastError = error.localizedDescription }
            logHandler?(DebugLog(
                event: "Processing Failed",
                details: ["error": error.localizedDescription]
            ))
            onHUDStateChange?(.error(message: "Processing failed"))
        }
    }

    /// Routes refined text to its destination: the accumulation buffer when accumulation
    /// mode is active, otherwise immediate injection plus a recent-recordings entry.
    /// - Returns: `true` if the text was accumulated (caller shows the buffer HUD state).
    @discardableResult
    private func deliverRefinedText(_ text: String, context: ContextData, modeName: String) async throws -> Bool {
        // AccumulationManager / RecentRecordingsManager mutate state read by the menu on the
        // main thread, so their entry points are called on main. Injection (clipboard paste)
        // keeps running off the main thread, as before, to avoid blocking the UI on its delays.
        if await MainActor.run(body: { AccumulationManager.shared.isActive }) {
            await MainActor.run { AccumulationManager.shared.append(text) }
            return true
        }
        try injectionService.injectText(text, context: context)
        await MainActor.run { RecentRecordingsManager.shared.addRecording(text: text, modeName: modeName) }
        return false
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

    private func startPartialTranscriptionTimer() {
        partialTranscriptionTimer?.invalidate()
        // The resident Nano helper answers a live update in ~0.1-0.2 s; remote calls are slower and billed.
        let interval: TimeInterval = recordingRoute.local ? 0.5 : 4.0
        partialTranscriptionTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task {
                await self?.performPartialTranscription()
            }
        }
        RunLoop.main.add(partialTranscriptionTimer!, forMode: .common)
    }

    private func stopPartialTranscriptionTimer() {
        partialTranscriptionTimer?.invalidate()
        partialTranscriptionTimer = nil
    }

    private func performPartialTranscription() async {
        guard isRecording && !isPartialProcessing && !wasCancelled else { return }
        if recordingRoute.local {
            await performLocalPartialTranscription()
            return
        }
        guard transcriptionService.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL) else { return }

        // Don't start if we're already processing a partial
        isPartialProcessing = true
        defer { isPartialProcessing = false }

        guard let partialURL = audioEngineService.createPartialRecordingCopy() else {
            return
        }

        defer {
            try? FileManager.default.removeItem(at: partialURL)
        }

        do {
            let text = try await transcriptionService.transcribe(
                audioFile: partialURL,
                model: transcriptionModel,
                language: String(language.prefix(2)).lowercased()
            )

            showPartialText(text)
        } catch {
            // Silently ignore partial errors to not interrupt recording
            logHandler?(DebugLog(
                event: "Partial Transcription Failed",
                details: ["error": error.localizedDescription]
            ))
        }
    }

    /// Reads the recording file as it grows (no copy); the helper commits text at pauses,
    /// so each update only re-transcribes the phrase in progress.
    private func performLocalPartialTranscription() async {
        guard let recordingURL = currentRecordingURL else { return }
        isPartialProcessing = true
        defer { isPartialProcessing = false }
        do {
            let text = try await localTranscriptionService.transcribeLive(
                recording: recordingURL,
                session: recordingURL.lastPathComponent,
                language: language
            )
            showPartialText(text)
        } catch {
            logHandler?(DebugLog(
                event: "Partial Transcription Failed",
                details: ["error": error.localizedDescription, "provider": "local"]
            ))
        }
    }

    private func showPartialText(_ text: String) {
        // Ensure the user hasn't stopped or cancelled while the transcription ran
        guard !text.isEmpty, isRecording, !wasCancelled, text != currentPartialText else { return }
        currentPartialText = text
        let availableModeNames = modeManager?.modes.map { $0.name } ?? []
        onHUDStateChange?(.recording(
            profile: currentModeName,
            availableModes: availableModeNames,
            partialText: text
        ))
    }

    private func stopLevelMonitoring() {
        levelMonitorTimer?.invalidate()
        levelMonitorTimer = nil
        preBufferStatusLogTime = nil
        noLevelLogTime = nil
        preBufferStateLogTime = nil
        levelTickLogTime = nil
    }

    /// Returns fallback provider configuration if available, or nil if fallback is not possible.
    private func fallbackProviderConfig() -> (baseURL: String, model: String, keyAccount: String)? {
        guard useFallbackProvider else { return nil }

        let keychain = KeychainService()

        // Determine current provider from base URL
        let isCurrentlyGemini = apiBaseURL.lowercased().contains("generativelanguage.googleapis.com")

        if isCurrentlyGemini {
            // Fallback to OpenAI
            let account = AppConfig.Security.openAIKeychainAccountName
            guard keychain.hasAPIKey(forAccount: account) else { return nil }
            let model = fallbackModel.isEmpty ? AppConfig.API.openAISinglePassModel : fallbackModel
            return (baseURL: AppConfig.API.defaultBaseURL, model: model, keyAccount: account)
        } else {
            // Fallback to Gemini
            let account = AppConfig.Security.geminiKeychainAccountName
            guard keychain.hasAPIKey(forAccount: account) else { return nil }
            let model = fallbackModel.isEmpty ? AppConfig.API.geminiSinglePassModel : fallbackModel
            return (baseURL: AppConfig.API.geminiOpenAIBaseURL, model: model, keyAccount: account)
        }
    }

    private func singlePassRoutingState() -> (
        providerNeedsSinglePass: Bool,
        singlePassModelCapable: Bool,
        shouldUseSinglePass: Bool
    ) {
        let providerNeedsSinglePass = !transcriptionService.supportsAudioTranscriptionsEndpoint(baseURL: apiBaseURL)
        let singlePassModelCapable = transcriptionService.supportsSinglePassAudioRefinement(
            model: refinementModel,
            baseURL: apiBaseURL
        )
        let shouldUseSinglePass = singlePassModelCapable && (useSinglePass || providerNeedsSinglePass)
        return (providerNeedsSinglePass, singlePassModelCapable, shouldUseSinglePass)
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

    /// Retries processing the last failed recording
    public func retryLastRecording() async {
        guard let audioURL = lastFailedAudioURL else {
            logHandler?(DebugLog(event: "Retry Failed", details: ["error": "No failed audio to retry"]))
            return
        }
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            logHandler?(DebugLog(event: "Retry Failed", details: ["error": "Audio file no longer exists"]))
            await MainActor.run { lastFailedAudioURL = nil }
            return
        }

        logHandler?(DebugLog(event: "Retry Started", details: ["file": audioURL.lastPathComponent]))
        await MainActor.run {
            lastFailedAudioURL = nil
            // processRecording adds a fresh entry if this attempt fails too; keep the file.
            RecentRecordingsManager.shared.removeRecordings(withAudioPath: audioURL.path)
        }
        await processRecording(audioURL: audioURL, route: currentRoute)
    }

    /// Retries processing a specific failed recording by its RecentRecording ID.
    public func retryRecording(id: UUID) async {
        guard let recording = RecentRecordingsManager.shared.recordings.first(where: { $0.id == id }),
              let audioPath = recording.audioFilePath else {
            logHandler?(DebugLog(event: "Retry Failed", details: ["error": "Recording not found or no audio"]))
            return
        }

        let audioURL = URL(fileURLWithPath: audioPath)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            logHandler?(DebugLog(event: "Retry Failed", details: ["error": "Audio file no longer exists"]))
            await MainActor.run { RecentRecordingsManager.shared.removeRecording(id) }
            return
        }

        logHandler?(DebugLog(event: "Retry Started", details: ["file": audioURL.lastPathComponent]))
        // Drop the failed entry but keep its audio: processRecording reads it, then deletes it on
        // success or adds a fresh failed entry for it.
        await MainActor.run { RecentRecordingsManager.shared.removeRecordings(withAudioPath: audioURL.path) }
        await processRecording(audioURL: audioURL, route: currentRoute)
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
            onHUDStateChange?(.recording(
                profile: modeName,
                availableModes: availableModeNames,
                partialText: currentPartialText
            ))
        }
    }

    /// Clears any mode override
    private func clearModeOverride() {
        modeOverride = nil
    }

    /// Copies the audio file to Application Support/ContextScribe/FailedRecordings/ for retry.
    /// Returns the saved file path, or nil if saving failed.
    private func saveAudioForRetry(from sourceURL: URL) -> String? {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return nil }

        guard let appSupportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }

        let failedDir = appSupportDir
            .appendingPathComponent("ContextScribe", isDirectory: true)
            .appendingPathComponent("FailedRecordings", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: failedDir, withIntermediateDirectories: true)
            let destination = failedDir.appendingPathComponent(sourceURL.lastPathComponent)

            // When retrying a previously failed recording, the source is already the saved
            // copy inside FailedRecordings. Copying onto itself throws "file exists", so keep
            // the file in place and return its path instead of destroying it.
            if sourceURL.standardizedFileURL == destination.standardizedFileURL {
                return sourceURL.path
            }

            try FileManager.default.copyItem(at: sourceURL, to: destination)

            logHandler?(DebugLog(
                event: "Audio Saved for Retry",
                details: ["path": destination.path]
            ))

            return destination.path
        } catch {
            logHandler?(DebugLog(
                event: "Failed to Save Audio for Retry",
                details: ["error": error.localizedDescription]
            ))
            return nil
        }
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
