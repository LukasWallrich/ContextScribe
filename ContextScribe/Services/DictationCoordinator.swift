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

    private let audioCaptureService: AudioCaptureService
    private let audioLevelMonitor: AudioLevelMonitor
    private let contextManager: ContextManagerService
    private let transcriptionService: TranscriptionService
    private let injectionService: InjectionService

    // MARK: - Properties

    private var recordingTimer: Timer?
    private var levelMonitorTimer: Timer?
    private var currentRecordingURL: URL?

    public var onHUDStateChange: ((FloatingHUDWindow.HUDState) -> Void)?

    // Settings
    public var contextEnabled = true
    public var language = "en"
    public var safetyTimeout: Double = 300.0
    public var refinementModel = "gpt-4o-mini"
    public var logHandler: ((DebugLog) -> Void)? {
        didSet {
            transcriptionService.logHandler = logHandler
        }
    }

    // MARK: - Initialization

    public init() {
        self.audioCaptureService = AudioCaptureService()
        self.audioLevelMonitor = AudioLevelMonitor()
        self.contextManager = ContextManagerService()
        self.transcriptionService = TranscriptionService()
        self.injectionService = InjectionService()

        setupAudioLevelMonitor()
    }

    // MARK: - Setup

    private func setupAudioLevelMonitor() {
        // Handle silence detection
        audioLevelMonitor.onSilenceDetected = { [weak self] in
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

        // Check microphone permission
        guard await audioCaptureService.checkMicrophonePermission() else {
            lastError = "Microphone permission denied"
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": "No microphone permission"]))
            onHUDStateChange?(.error(message: "No mic permission"))
            return
        }

        do {
            // Start recording
            try audioCaptureService.startRecording()
            isRecording = true
            lastError = nil

            // Get context for profile detection
            let context = contextManager.gatherContext(enabled: contextEnabled)

            logHandler?(DebugLog(
                event: "Recording Started",
                details: [
                    "profile": context.profile.displayName,
                    "context_enabled": String(contextEnabled),
                    "language": language,
                    "safety_timeout": String(format: "%.0fs", safetyTimeout)
                ]
            ))

            // Show HUD
            onHUDStateChange?(.recording(profile: context.profile.displayName))

            // Start audio level monitoring
            audioLevelMonitor.startMonitoring()

            // Start timer to update audio levels
            startLevelMonitoring()

        } catch {
            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Failed", details: ["error": error.localizedDescription]))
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

        // Stop recording
        do {
            let audioURL = try audioCaptureService.stopRecording()
            currentRecordingURL = audioURL

            // Update stats
            let duration = Int(audioCaptureService.getRecordingDuration())
            audioProcessedSeconds += duration

            logHandler?(DebugLog(
                event: "Recording Stopped",
                details: ["duration": String(format: "%.1fs", Double(duration))]
            ))

            // Process recording
            Task {
                await processRecording(audioURL: audioURL)
            }

        } catch {
            lastError = error.localizedDescription
            logHandler?(DebugLog(event: "Recording Save Failed", details: ["error": error.localizedDescription]))
            onHUDStateChange?(.error(message: "Save failed"))
        }
    }

    /// Cancels the current recording
    public func cancelRecording() {
        guard isRecording else { return }

        isRecording = false
        stopLevelMonitoring()
        audioLevelMonitor.stopMonitoring()
        audioCaptureService.cancelRecording()

        onHUDStateChange?(.hidden)
    }

    // MARK: - Private Methods

    private func processRecording(audioURL: URL) async {
        let startTime = Date()
        isProcessing = true
        onHUDStateChange?(.processing)

        logHandler?(DebugLog(event: "Processing Started", details: [:]))

        defer {
            isProcessing = false
            // Clean up audio file
            audioCaptureService.deleteRecording(at: audioURL)
        }

        do {
            // Gather context
            let context = contextManager.gatherContext(enabled: contextEnabled)

            logHandler?(DebugLog(
                event: "Context Gathered",
                details: [
                    "app": context.appName ?? "Unknown",
                    "bundle_id": context.bundleID ?? "Unknown",
                    "window_title": context.windowTitle ?? "None",
                    "profile": context.profile.displayName,
                    "is_secure_field": String(context.isSecureField),
                    "clipboard_length": "\(context.clipboardText?.count ?? 0) chars"
                ]
            ))

            // Check if focused element is secure
            if context.isSecureField {
                lastError = "Cannot dictate into secure fields"
                logHandler?(DebugLog(event: "Processing Blocked", details: ["reason": "Secure text field detected"]))
                onHUDStateChange?(.error(message: "Secure field"))
                injectionService.showBlockedNotification(reason: "Cannot dictate into password fields")
                return
            }

            // Transcribe and refine
            let refinedText = try await transcriptionService.transcribeAndRefine(
                audioFile: audioURL,
                language: language,
                context: context,
                model: refinementModel
            )

            // Update request count
            requestCount += 1

            logHandler?(DebugLog(
                event: "Text Ready for Injection",
                details: ["text": refinedText]
            ))

            // Inject text
            try injectionService.injectText(refinedText, context: context)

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
        levelMonitorTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }

            if let level = self.audioCaptureService.getCurrentAudioLevel() {
                self.audioLevelMonitor.updateLevel(level)
            }
        }
    }

    private func stopLevelMonitoring() {
        levelMonitorTimer?.invalidate()
        levelMonitorTimer = nil
    }

    // MARK: - Permission Checks

    /// Checks if all required permissions are granted
    /// - Returns: Dictionary of permission statuses
    public func checkPermissions() -> [String: Bool] {
        return [
            "accessibility": contextManager.hasAccessibilityPermission()
        ]
    }

    /// Requests accessibility permission
    public func requestAccessibilityPermission() {
        contextManager.requestAccessibilityPermission()
    }
}
