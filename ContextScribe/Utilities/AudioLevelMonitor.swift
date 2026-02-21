import Foundation
import Combine

/// Monitors audio levels and tracks silence/inactivity for voice activity detection
public final class AudioLevelMonitor: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var currentLevel: Float = 0
    @Published public private(set) var silenceDuration: TimeInterval = 0
    @Published public private(set) var totalDuration: TimeInterval = 0

    // MARK: - Callbacks

    public var onInactivityPrompt: (() -> Void)?
    public var onInactivityTimeout: (() -> Void)?
    public var onSafetyTimeout: (() -> Void)?

    // MARK: - Configuration

    private let voiceThreshold: Float
    private let inactivityPromptDelay: TimeInterval
    private let inactivityTimeoutDelay: TimeInterval
    private var safetyTimeout: TimeInterval

    // MARK: - State

    private var monitorTimer: Timer?
    private var startTime: Date?
    private var lastVoiceTime: Date?
    private var promptFired = false
    private var timeoutFired = false
    private var safetyFired = false

    // MARK: - Initialization

    /// Creates an audio level monitor with configurable thresholds
    /// - Parameters:
    ///   - voiceThreshold: Minimum dB level to consider voice (default -55.0)
    ///   - inactivityPromptDelay: Seconds of silence before prompt (default 30.0)
    ///   - inactivityTimeoutDelay: Seconds of silence before timeout (default 40.0)
    ///   - safetyTimeout: Maximum recording duration (default 300.0)
    public init(
        voiceThreshold: Float = AppConfig.Audio.voiceDetectionThreshold,
        inactivityPromptDelay: TimeInterval = AppConfig.Audio.inactivityPromptDelay,
        inactivityTimeoutDelay: TimeInterval = AppConfig.Audio.inactivityTimeoutDelay,
        safetyTimeout: TimeInterval = AppConfig.Audio.safetyTimeoutSeconds
    ) {
        self.voiceThreshold = voiceThreshold
        self.inactivityPromptDelay = inactivityPromptDelay
        self.inactivityTimeoutDelay = inactivityTimeoutDelay
        self.safetyTimeout = safetyTimeout
    }

    // MARK: - Public Methods

    /// Starts monitoring audio levels
    public func startMonitoring() {
        stopMonitoring()

        let now = Date()
        startTime = now
        lastVoiceTime = now

        // Reset state
        promptFired = false
        timeoutFired = false
        safetyFired = false
        silenceDuration = 0
        totalDuration = 0
        currentLevel = 0

        // Create timer (100ms interval)
        monitorTimer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick()
        }

        // Add to .common run loop mode so it fires during event tracking (e.g., Fn key hold)
        if let timer = monitorTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Stops monitoring audio levels
    public func stopMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        startTime = nil
        lastVoiceTime = nil
    }

    /// Updates the current audio level
    /// - Parameter level: Audio level in dB
    public func updateLevel(_ level: Float) {
        currentLevel = level

        // Reset silence timer if voice detected
        if level >= voiceThreshold {
            lastVoiceTime = Date()
            silenceDuration = 0
            promptFired = false  // Allow prompt to fire again if voice resumes
        }
    }

    /// Returns whether currently in silence
    public func isInSilence() -> Bool {
        return silenceDuration >= inactivityPromptDelay
    }

    /// Returns remaining time until safety timeout
    /// - Returns: Remaining seconds, or nil if no safety timeout
    public func getRemainingTime() -> TimeInterval? {
        guard safetyTimeout > 0, let start = startTime else {
            return nil
        }
        let elapsed = Date().timeIntervalSince(start)
        return max(0, safetyTimeout - elapsed)
    }

    /// Updates the safety timeout used for future checks.
    /// Pass 0 or less to disable safety timeout.
    public func setSafetyTimeout(_ timeout: TimeInterval) {
        safetyTimeout = max(0, timeout)
    }

    // MARK: - Private Methods

    private func tick() {
        guard let start = startTime, let lastVoice = lastVoiceTime else {
            return
        }

        let now = Date()

        // Update durations
        totalDuration = now.timeIntervalSince(start)
        silenceDuration = now.timeIntervalSince(lastVoice)

        // Check inactivity prompt
        if !promptFired && silenceDuration >= inactivityPromptDelay {
            promptFired = true
            DispatchQueue.main.async { [weak self] in
                self?.onInactivityPrompt?()
            }
        }

        // Check inactivity timeout
        if !timeoutFired && silenceDuration >= inactivityTimeoutDelay {
            timeoutFired = true
            DispatchQueue.main.async { [weak self] in
                self?.onInactivityTimeout?()
            }
        }

        // Check safety timeout
        if !safetyFired && safetyTimeout > 0 && totalDuration >= safetyTimeout {
            safetyFired = true
            DispatchQueue.main.async { [weak self] in
                self?.onSafetyTimeout?()
            }
        }
    }

    deinit {
        stopMonitoring()
    }
}
