import Foundation
import Combine

/// Monitors audio levels and detects silence for voice activity detection (VAD)
public final class AudioLevelMonitor: ObservableObject {

    // MARK: - Properties

    @Published public private(set) var currentLevel: Float = 0
    @Published public private(set) var silenceDuration: TimeInterval = 0
    @Published public private(set) var totalDuration: TimeInterval = 0

    public var onSilenceDetected: (() -> Void)?
    public var onSafetyTimeout: (() -> Void)?

    private let silenceThreshold: Float
    private let silenceDurationLimit: TimeInterval
    private let safetyTimeout: TimeInterval

    private var timer: Timer?
    private var lastSoundTime: Date?
    private var monitoringStartTime: Date?
    private var isBelowThreshold = false

    // MARK: - Initialization

    /// Creates a new audio level monitor
    /// - Parameters:
    ///   - silenceThreshold: dB level below which is considered silence (default: -45dB)
    ///   - silenceDurationLimit: Duration of silence before triggering stop (default: 2s)
    ///   - safetyTimeout: Maximum recording duration before auto-stop (default: 300s)
    public init(
        silenceThreshold: Float = AppConfig.Audio.silenceThreshold,
        silenceDurationLimit: TimeInterval = AppConfig.Audio.silenceDuration,
        safetyTimeout: TimeInterval = AppConfig.Audio.safetyTimeoutSeconds
    ) {
        self.silenceThreshold = silenceThreshold
        self.silenceDurationLimit = silenceDurationLimit
        self.safetyTimeout = safetyTimeout
    }

    // MARK: - Public Methods

    /// Starts monitoring audio levels
    public func startMonitoring() {
        lastSoundTime = Date()
        monitoringStartTime = Date()
        silenceDuration = 0
        totalDuration = 0
        isBelowThreshold = false

        // Start timer for monitoring
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.updateMonitoring()
        }
    }

    /// Stops monitoring audio levels
    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        lastSoundTime = nil
        monitoringStartTime = nil
    }

    /// Updates the current audio level
    /// - Parameter level: Current audio level in dB
    public func updateLevel(_ level: Float) {
        currentLevel = level

        if level > silenceThreshold {
            // Sound detected
            lastSoundTime = Date()
            isBelowThreshold = false
            silenceDuration = 0
        } else {
            // Below threshold
            if !isBelowThreshold {
                isBelowThreshold = true
            }
        }
    }

    // MARK: - Private Methods

    private func updateMonitoring() {
        guard let lastSound = lastSoundTime,
              let startTime = monitoringStartTime else {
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

        // Update silence duration if below threshold
        if isBelowThreshold {
            silenceDuration = now.timeIntervalSince(lastSound)

            // Check if silence limit reached
            if silenceDuration >= silenceDurationLimit {
                onSilenceDetected?()
                stopMonitoring()
            }
        }
    }

    /// Checks if currently in silence
    /// - Returns: true if silence duration exceeds threshold
    public func isInSilence() -> Bool {
        return isBelowThreshold && silenceDuration >= silenceDurationLimit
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
