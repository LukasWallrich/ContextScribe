import Foundation
import Combine

/// Monitors audio levels and detects silence for voice activity detection (VAD)
public final class AudioLevelMonitor: ObservableObject {

    // MARK: - Properties

    @Published public private(set) var currentLevel: Float = 0
    @Published public private(set) var silenceDuration: TimeInterval = 0
    @Published public private(set) var totalDuration: TimeInterval = 0

    public var onVoiceDetected: (() -> Void)?
    public var onInactivityPrompt: (() -> Void)?
    public var onInactivityTimeout: (() -> Void)?
    public var onSafetyTimeout: (() -> Void)?

    private let voiceThreshold: Float
    private let voiceDetectionDuration: TimeInterval
    private let inactivityPromptDuration: TimeInterval
    private let inactivityTimeoutDuration: TimeInterval
    private let safetyTimeout: TimeInterval

    private var timer: Timer?
    private var lastVoiceTime: Date?
    private var lastBelowThresholdTime: Date?
    private var monitoringStartTime: Date?
    private var voiceDetectionStartTime: Date?
    private var inactivityPromptShown = false
    private var isBelowThreshold = false

    // MARK: - Initialization

    /// Creates a new audio level monitor with VAD
    /// - Parameters:
    ///   - voiceThreshold: dB level above which is considered voice activity (default: -40dB)
    ///   - voiceDetectionDuration: Duration of sustained audio to trigger voice detection (default: 0.3s)
    ///   - inactivityPromptDelay: Duration of silence before showing "still recording?" prompt (default: 30s)
    ///   - inactivityTimeoutDelay: Duration of silence before auto-stopping (default: 40s)
    ///   - safetyTimeout: Maximum recording duration before auto-stop (default: 300s)
    public init(
        voiceThreshold: Float = AppConfig.Audio.voiceDetectionThreshold,
        voiceDetectionDuration: TimeInterval = AppConfig.Audio.voiceDetectionDuration,
        inactivityPromptDelay: TimeInterval = AppConfig.Audio.inactivityPromptDelay,
        inactivityTimeoutDelay: TimeInterval = AppConfig.Audio.inactivityTimeoutDelay,
        safetyTimeout: TimeInterval = AppConfig.Audio.safetyTimeoutSeconds
    ) {
        self.voiceThreshold = voiceThreshold
        self.voiceDetectionDuration = voiceDetectionDuration
        self.inactivityPromptDuration = inactivityPromptDelay
        self.inactivityTimeoutDuration = inactivityTimeoutDelay
        self.safetyTimeout = safetyTimeout
    }

    // MARK: - Public Methods

    /// Starts monitoring audio levels
    public func startMonitoring() {
        lastVoiceTime = Date()
        monitoringStartTime = Date()
        silenceDuration = 0
        totalDuration = 0
        isBelowThreshold = false
        inactivityPromptShown = false

        // Use Timer with .common run loop mode so it fires during key events (e.g., Fn hold)
        timer = Timer(timeInterval: 0.1, repeats: true, block: { [weak self] _ in
            self?.updateMonitoring()
        })
        if let timer = timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Stops monitoring audio levels
    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        lastVoiceTime = nil
        monitoringStartTime = nil
    }

    /// Updates the current audio level
    /// - Parameter level: Current audio level in dB
    public func updateLevel(_ level: Float) {
        currentLevel = level

        if level > voiceThreshold {
            // Audio above voice threshold
            lastVoiceTime = Date()
            voiceDetectionStartTime = voiceDetectionStartTime ?? Date()
            isBelowThreshold = false
            inactivityPromptShown = false
        } else {
            // Below voice threshold
            voiceDetectionStartTime = nil
            if !isBelowThreshold {
                isBelowThreshold = true
                lastBelowThresholdTime = Date()
            }
        }
    }

    // MARK: - Private Methods

    private func updateMonitoring() {
        guard let startTime = monitoringStartTime else {
            return
        }

        let now = Date()

        // Update total duration
        totalDuration = now.timeIntervalSince(startTime)

        // Check safety timeout
        if safetyTimeout > 0 && totalDuration >= safetyTimeout {
            onSafetyTimeout?()
            stopMonitoring()
            return
        }

        // Voice onset detection (300ms of sustained audio > -40dB)
        if let voiceStartTime = voiceDetectionStartTime {
            let voiceDetectionElapsed = now.timeIntervalSince(voiceStartTime)
            if voiceDetectionElapsed >= voiceDetectionDuration {
                onVoiceDetected?()
                voiceDetectionStartTime = nil // Clear so we don't trigger again
            }
        }

        // Inactivity handling (natural pauses allowed)
        if isBelowThreshold, let belowThresholdTime = lastBelowThresholdTime {
            silenceDuration = now.timeIntervalSince(belowThresholdTime)

            // After 30s of silence, show inactivity prompt
            if silenceDuration >= inactivityPromptDuration && !inactivityPromptShown {
                onInactivityPrompt?()
                inactivityPromptShown = true
            }

            // After 40s of silence (and prompt shown), timeout and stop
            if silenceDuration >= inactivityTimeoutDuration {
                onInactivityTimeout?()
                stopMonitoring()
            }
        }
    }

    /// Checks if currently in silence
    /// - Returns: true if silence duration exceeds threshold
    public func isInSilence() -> Bool {
        return isBelowThreshold && silenceDuration >= inactivityPromptDuration
    }

    /// Gets the remaining time before safety timeout
    /// - Returns: Remaining seconds, or nil if no timeout set
    public func getRemainingTime() -> TimeInterval? {
        guard safetyTimeout > 0, let startTime = monitoringStartTime else {
            return nil
        }

        let elapsed = Date().timeIntervalSince(startTime)
        return max(0, safetyTimeout - elapsed)
    }
}
