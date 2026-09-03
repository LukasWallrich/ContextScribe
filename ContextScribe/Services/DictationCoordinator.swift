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
    private let localTranscription: LocalTranscriptionService
    private let refinementService: LocalRefinementService
    private let cloudRefinement: CloudRefinementService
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
    private var currentPartialText: String?
    // Tracks whether the current session was explicitly cancelled by the user.
    // Read on the background processing thread and written from the main thread
    // (cancelRecording), so it is guarded by a lock to make the signal race-free.
    private let cancellationLock = NSLock()
    private var _wasCancelled = false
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
    public var showLiveTranscriptionPreview = true
    /// "gemini", "openai", or "local"; cloud engines fall back to the on-device
    /// model when no key is stored or the request fails.
    public var refinementEngine = AppConfig.StateDefaults.refinementEngine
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
            localTranscription.logHandler = logHandler
            refinementService.logHandler = logHandler
            cloudRefinement.logHandler = logHandler
            audioEngineService.logHandler = logHandler
        }
    }

    // MARK: - Initialization

    public init() {
        self.audioEngineService = AudioEngineService()
        self.audioLevelMonitor = AudioLevelMonitor()
        self.contextManager = ContextManagerService()
        self.localTranscription = LocalTranscriptionService()
        self.refinementService = LocalRefinementService()
        self.cloudRefinement = CloudRefinementService()
        self.injectionService = InjectionService()
        self.permissionService = PermissionService()
        self.contextManager.maxContextChars = maxClipboardLength
        self.contextManager.allowedSources = allowedContextSources

        // Feed every converted recording buffer into the on-device transcriber
        // (no-op whenever no speech session is active).
        audioEngineService.onConvertedBuffer = { [weak self] buffer in
            self?.localTranscription.feed(buffer)
        }

        // Live preview: the transcriber streams volatile results while recording.
        localTranscription.onPartialText = { [weak self] text in
            DispatchQueue.main.async {
                guard let self,
                      self.isRecording,
                      self.showLiveTranscriptionPreview,
                      !self.wasCancelled else { return }
                self.currentPartialText = text
                let availableModeNames = self.modeManager?.modes.map { $0.name } ?? []
                self.onHUDStateChange?(.recording(
                    profile: self.currentModeName,
                    availableModes: availableModeNames,
                    partialText: text
                ))
            }
        }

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

    // Set synchronously at startRecording entry, before its first await. The
    // permission checks suspend before isRecording becomes true, so isRecording
    // alone cannot stop a second trigger (e.g. Fn hold firing alongside a tap)
    // from starting a parallel flow whose failure path would tear down the
    // healthy session. Both call sites run on the main actor, as must this flag.
    private var isStartingRecording = false

    /// Starts recording audio
    public func startRecording() async {
        guard !isRecording, !isStartingRecording else {
            logHandler?(DebugLog(event: "Recording Start Ignored", details: ["reason": "already recording or starting"]))
            return
        }
        isStartingRecording = true
        defer { isStartingRecording = false }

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

        // Speech recognition permission is required for on-device dictation
        guard await LocalTranscriptionService.requestAuthorization() else {
            lastError = "Speech recognition permission required"
            logHandler?(DebugLog(event: "Recording Blocked", details: ["error": "No speech recognition permission"]))
            NotificationHelper.showNotification(
                body: "Allow Speech Recognition access for ContextScribe (System Settings → Privacy & Security → Speech Recognition)."
            )
            onHUDStateChange?(.error(message: "Speech permission needed"))
            return
        }

        do {
            // Start pre-buffering phase (audio engine with circular buffer)
            try audioEngineService.startPreBuffering(preferredDeviceID: selectedInputDeviceID)
            isRecording = true
            lastError = nil

            // Get context before starting the speech session: it feeds both
            // profile detection and the contextual strings that bias recognition
            // toward vocabulary and identifiers the speaker is likely to say.
            let clipboardAge = clipboardMonitor?.clipboardAge()
            let context = contextManager.gatherContext(enabled: contextEnabled, clipboardAge: clipboardAge)

            // Start the on-device transcription session (audio arriving in the
            // meantime is held in the service's pre-roll, so no words are lost).
            try await localTranscription.startSession(
                languageTag: language,
                contextualStrings: transcriptionContextStrings(context: context)
            )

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

            // Update HUD to show recording in progress with mode name and available modes
            let availableModeNames = modeManager?.modes.map { $0.name } ?? []
            onHUDStateChange?(.recording(profile: modeName, availableModes: availableModeNames, partialText: nil))

        } catch {
            // Tear down cleanly so a mid-start failure doesn't leave the app stuck in the
            // "recording" state (which would block all future recordings via the guard above).
            audioEngineService.cancelRecording()  // discards any captured audio without processing
            localTranscription.cancelSession()
            stopLevelMonitoring()
            audioLevelMonitor.stopMonitoring()
            currentRecordingURL = nil
            isRecording = false

            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": error.localizedDescription]))
            onHUDStateChange?(.error(message: error.localizedDescription))

            // A missing dictation model is recoverable: kick off the download now
            // so the next attempt can succeed.
            if case LocalTranscriptionService.TranscriptionError.assetNotInstalled = error {
                let languageTag = language
                let log = logHandler
                Task {
                    await LocalTranscriptionService.ensureModelInstalled(
                        languageTag: languageTag,
                        notify: { NotificationHelper.showNotification(body: $0) },
                        log: log
                    )
                }
            }
        }
    }

    /// Stops recording and processes the audio
    public func stopRecording() {
        guard isRecording else { return }

        isRecording = false

        // Stop timers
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
                    Task { await self?.localTranscription.cancelSession() }
                    self?.onHUDStateChange?(.error(message: "Recording too short (minimum \(minDuration)s)"))
                    return
                }

                // Process recording
                Task {
                    // All audio has been fed by now (the engine drains its processing
                    // queue before reporting the finalized file), so finalize the
                    // on-device session to get the full transcript.
                    let rawText = await self?.localTranscription.finalizeSession()
                    await self?.processRecording(rawText: rawText, audioURL: audioURL)
                }

            case .failure(let error):
                self?.lastError = error.localizedDescription
                self?.logHandler?(DebugLog(event: "Recording Save Failed", details: ["error": error.localizedDescription]))
                self?.onHUDStateChange?(.error(message: "Save failed"))
                Task { await self?.localTranscription.cancelSession() }
            }
            }
        }
    }

    /// Cancels the current recording or processing
    public func cancelRecording() {
        logHandler?(DebugLog(event: "Cancel Requested", details: ["isRecording": "\(isRecording)", "isProcessing": "\(isProcessing)"]))

        // Mark cancelled so background tasks can observe and bail early
        wasCancelled = true

        if isRecording {
            isRecording = false
            stopLevelMonitoring()
            audioLevelMonitor.stopMonitoring()
            audioEngineService.cancelRecording()
            localTranscription.cancelSession()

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

    private func processRecording(rawText: String?, audioURL: URL) async {
        let startTime = Date()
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
                if savedPath != audioURL.path {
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

        do {
            // Resolve the raw transcript. A live session already produced it;
            // retries re-transcribe the saved recording file on-device.
            let transcript: String
            if let rawText {
                transcript = rawText
            } else {
                guard !wasCancelled else { return }
                onHUDStateChange?(.transcribing)
                logHandler?(DebugLog(
                    event: "Retranscribing Saved Audio",
                    details: ["file": audioURL.lastPathComponent]
                ))
                transcript = try await localTranscription.transcribeFile(
                    at: audioURL,
                    languageTag: language,
                    contextualStrings: transcriptionContextStrings(context: nil)
                )
            }

            guard !wasCancelled else { return }
            guard !transcript.isEmpty else {
                throw LocalTranscriptionService.TranscriptionError.sessionFailed("No speech detected")
            }

            logHandler?(DebugLog(
                event: "Transcription Complete",
                details: ["text": DebugLog.redactedPreview(transcript)]
            ))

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

            // Refine with the on-device Apple Intelligence model; fall back to
            // raw text when it is unavailable or fails.
            guard !wasCancelled else { return }
            onHUDStateChange?(.refining)
            var refinementFailed = false
            var refinedText: String?

            // Cloud engine first when selected and a key is stored; any failure
            // falls through to the on-device model, and its failure to raw text.
            if let provider = CloudRefinementService.Provider(rawValue: refinementEngine),
               cloudRefinement.hasAPIKey(for: provider) {
                do {
                    refinedText = try await cloudRefinement.refine(
                        rawText: transcript,
                        context: context,
                        provider: provider,
                        language: language,
                        customFormattingRules: customFormattingRules,
                        customVocabulary: customVocabulary,
                        snippetExpansionRules: snippetRules
                    )
                } catch {
                    logHandler?(DebugLog(
                        event: "Cloud Refinement Fallback",
                        details: [
                            "reason": "Falling back to on-device refinement",
                            "error": error.localizedDescription
                        ]
                    ))
                }
            }

            if refinedText == nil {
                do {
                    refinedText = try await refinementService.refine(
                        rawText: transcript,
                        context: context,
                        language: language,
                        customFormattingRules: customFormattingRules,
                        customVocabulary: customVocabulary,
                        snippetExpansionRules: snippetRules
                    )
                } catch {
                    logHandler?(DebugLog(
                        event: "Refinement Fallback",
                        details: [
                            "reason": "Error during refinement, returning raw text",
                            "error": error.localizedDescription
                        ]
                    ))
                    refinedText = transcript
                    refinementFailed = true
                }
            }
            let finalText = refinedText ?? transcript

            // Check if cancelled during refinement
            guard !wasCancelled else { return }

            // Update stats (published — confine to main)
            let wordCount = finalText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            await MainActor.run {
                wordsProcessed += wordCount
                requestCount += 1
            }

            logHandler?(DebugLog(
                event: "Text Ready for Injection",
                details: ["text": DebugLog.redactedPreview(finalText)]
            ))

            // Deliver text: accumulate into the buffer when accumulation mode is active,
            // otherwise paste immediately and cache as a recent recording.
            // Injection + AccumulationManager/RecentRecordingsManager mutation run on main.
            let modeName = modeOverride?.name ?? currentModeName
            let accumulated = try await deliverRefinedText(finalText, context: context, modeName: modeName)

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

    /// Names the speaker plausibly said: custom vocabulary plus identifiers
    /// (camelCase, snake_case, dotted names) found in the gathered context.
    /// Capped at 50 — contextual strings bias recognition, and a long list
    /// dilutes the effect.
    private func transcriptionContextStrings(context: ContextData?) -> [String] {
        var strings = Array(vocabularyManager?.words ?? [])
        if let context {
            let source = [context.clipboardText, context.windowTitle]
                .compactMap { $0 }
                .joined(separator: " ")
            if !source.isEmpty, let regex = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9_.]{3,}") {
                let ns = source as NSString
                let identifiers = regex
                    .matches(in: source, range: NSRange(location: 0, length: ns.length))
                    .map { ns.substring(with: $0.range).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
                    .filter { token in
                        token.contains("_") || token.contains(".")
                            || token.dropFirst().contains(where: { $0.isUppercase })
                    }
                strings.append(contentsOf: identifiers)
            }
        }
        var seen = Set<String>()
        return Array(strings.filter { seen.insert($0).inserted }.prefix(50))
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
        await MainActor.run { lastFailedAudioURL = nil }
        await processRecording(rawText: nil, audioURL: audioURL)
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
        // Remove the failed recording entry before retrying (processRecording will add new one on success/failure)
        await MainActor.run { RecentRecordingsManager.shared.removeRecording(id) }
        await processRecording(rawText: nil, audioURL: audioURL)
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
