import Foundation
import AVFoundation
import Combine

/// Service for capturing audio using AVAudioEngine with real-time processing
/// Note: On macOS, we don't use AVAudioSession (it's iOS/watchOS/tvOS only)
/// Instead, AVAudioEngine handles audio I/O directly
public final class AudioEngineService: NSObject {
    // MARK: - Errors

    public enum AudioEngineError: LocalizedError {
        case microphonePermissionDenied
        case engineInitializationFailed(String)
        case recordingFailed(String)
        case noRecordingInProgress
        case fileNotFound

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "Microphone permission denied. Please enable in System Settings."
            case .engineInitializationFailed(let reason):
                return "Audio engine initialization failed: \(reason)"
            case .recordingFailed(let reason):
                return "Recording failed: \(reason)"
            case .noRecordingInProgress:
                return "No recording in progress"
            case .fileNotFound:
                return "Recording file not found"
            }
        }
    }

    // MARK: - Properties

    private let audioEngine = AVAudioEngine()
    private var audioFileWriter: AudioFileWriter?
    private var circularBuffer: CircularAudioBuffer?
    private var recordingURL: URL?
    private var isRecording = false
    private var isPreBuffering = false
    private var recordingStartTime: Date?
    private var hasReceivedAudioBuffer = false
    private var hasLoggedAudioLevel = false
    private var hasLoggedWriteError = false
    private var maxObservedLevel: Float = -120
    private let lock = NSLock()

    public private(set) var currentAudioLevel: Float = -120
    public var logHandler: ((DebugLog) -> Void)?

    /// Returns true if actively recording to file (not just pre-buffering)
    public var isActivelyRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRecording && audioFileWriter != nil
    }

    /// Returns true if the AVAudioEngine is running
    public var isEngineRunning: Bool {
        return audioEngine.isRunning
    }

    /// Returns true if in pre-buffering phase (waiting for voice)
    public var isInPreBuffering: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPreBuffering && !isRecording
    }

    // MARK: - Public Methods

    /// Checks if microphone permission is granted
    public func checkMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    /// Starts pre-buffering audio (first phase of recording)
    /// - Parameter preferredDeviceID: Optional device ID for audio input (not currently used on macOS)
    /// - Throws: AudioEngineError if initialization fails
    public func startPreBuffering(preferredDeviceID: String? = nil) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !isPreBuffering && !isRecording else {
            throw AudioEngineError.recordingFailed("Audio engine already running")
        }

        let inputNode = audioEngine.inputNode
        let defaultDevice = AVCaptureDevice.default(for: .audio)

        hasReceivedAudioBuffer = false
        hasLoggedAudioLevel = false
        maxObservedLevel = -120

        // IMPORTANT: Start engine FIRST to initialize audio hardware
        // On macOS, inputNode.outputFormat() returns invalid format (sampleRate=0) before engine starts
        do {
            try audioEngine.start()
        } catch {
            throw AudioEngineError.engineInitializationFailed(error.localizedDescription)
        }

        // NOW get format - it will be valid after engine starts
        let format = inputNode.outputFormat(forBus: 0)

        // Validate format
        guard format.sampleRate > 0 else {
            audioEngine.stop()
            throw AudioEngineError.engineInitializationFailed(
                "Invalid audio format: sampleRate = \(format.sampleRate)"
            )
        }

        // Initialize circular buffer with actual sample rate
        let sampleRate = Float(format.sampleRate)
        circularBuffer = CircularAudioBuffer(duration: AppConfig.Audio.preBufferDuration, sampleRate: sampleRate)

        // Setup audio tap with valid format
        try setupAudioTap()

        isPreBuffering = true
        isRecording = false
        recordingStartTime = nil

        logHandler?(DebugLog(
            event: "Audio Engine Pre-Buffering",
            details: [
                "input_sample_rate": String(format.sampleRate),
                "input_channels": "\(format.channelCount)",
                "engine_running": String(audioEngine.isRunning),
                "default_input_device": defaultDevice?.localizedName ?? "Unknown",
                "default_input_uid": defaultDevice?.uniqueID ?? "Unknown"
            ]
        ))
    }

    /// Starts formal recording (flushes pre-buffer and begins file writing)
    /// - Parameter outputURL: URL where the m4a file will be saved
    /// - Throws: AudioEngineError if recording fails
    public func startRecording(outputURL: URL) throws {
        lock.lock()
        defer { lock.unlock() }

        guard isPreBuffering else {
            throw AudioEngineError.noRecordingInProgress
        }

        // Get and validate the input format
        let inputFormat = audioEngine.inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw AudioEngineError.recordingFailed(
                "Invalid audio format for recording: sampleRate = \(inputFormat.sampleRate)"
            )
        }

        // Remove existing file
        try? FileManager.default.removeItem(at: outputURL)

        // Create file writer
        let fileWriter = try AudioFileWriter(outputURL: outputURL, format: inputFormat)
        self.audioFileWriter = fileWriter
        self.recordingURL = outputURL
        self.hasLoggedWriteError = false

        // Flush pre-buffer and write to file
        if let buffer = circularBuffer {
            let bufferedSamples = buffer.flush()
            for bufferedBuffer in bufferedSamples {
                try fileWriter.write(bufferedBuffer)
            }
        }

        // Transition out of pre-buffering state now that we're recording to file
        isPreBuffering = false
        isRecording = true
        recordingStartTime = Date()

        logHandler?(DebugLog(
            event: "Audio Engine Recording Started",
            details: [
                "output_file": outputURL.lastPathComponent,
                "buffered_frames": "\(circularBuffer?.totalFrames ?? 0)",
                "buffer_count": "\(circularBuffer?.bufferCount ?? 0)"
            ]
        ))
    }

    /// Stops recording and finalizes the audio file
    /// - Parameter completion: Called with the file URL when done
    public func stopRecording(completion: @escaping (Result<URL, Error>) -> Void) {
        lock.lock()
        let fileWriter = audioFileWriter
        let recordURL = recordingURL
        lock.unlock()

        guard let writer = fileWriter, recordURL != nil else {
            completion(.failure(AudioEngineError.noRecordingInProgress))
            return
        }

        // Finalize the file
        writer.finalize { result in
            self.lock.lock()
            self.isRecording = false
            self.isPreBuffering = false
            self.recordingStartTime = nil
            self.hasReceivedAudioBuffer = false
            self.hasLoggedAudioLevel = false
            self.maxObservedLevel = -120
            self.audioFileWriter = nil
            self.recordingURL = nil
            self.lock.unlock()

            // Stop audio engine
            self.stopAudioEngine()

            // Log file presence after finalize for debugging
            let exists = FileManager.default.fileExists(atPath: recordURL?.path ?? "")
            let size = (try? FileManager.default
                .attributesOfItem(atPath: recordURL?.path ?? "")[.size] as? NSNumber)?
                .intValue ?? 0
            self.logHandler?(DebugLog(
                event: "Recording Finalized",
                details: [
                    "path": recordURL?.path ?? "nil",
                    "exists": String(exists),
                    "size_bytes": "\(size)"
                ]
            ))

            // Ensure the finalized file is usable; otherwise surface an error immediately
            let resolvedResult: Result<URL, Error>
            switch result {
            case .success(let url):
                if exists && size > 0 {
                    resolvedResult = .success(url)
                } else {
                    resolvedResult = .failure(AudioEngineError.fileNotFound)
                }
            case .failure:
                resolvedResult = result
            }

            completion(resolvedResult)
        }
    }

    /// Cancels recording and stops the audio engine
    public func cancelRecording() {
        lock.lock()
        defer { lock.unlock() }

        if let fileWriter = audioFileWriter {
            fileWriter.cancel()
            audioFileWriter = nil
        }

        isRecording = false
        isPreBuffering = false
        recordingStartTime = nil
        hasReceivedAudioBuffer = false
        hasLoggedAudioLevel = false
        maxObservedLevel = -120

        stopAudioEngine()

        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
            recordingURL = nil
        }
    }

    /// Gets the current audio level in decibels
    /// - Returns: Current level in dB
    public func getCurrentAudioLevel() -> Float? {
        lock.lock()
        defer { lock.unlock() }

        // Return the level calculated in processAudioBuffer
        guard isPreBuffering || isRecording else {
            return nil
        }
        return currentAudioLevel
    }

    /// Gets the current recording duration
    /// - Returns: Duration in seconds
    public func getRecordingDuration() -> TimeInterval {
        lock.lock()
        let startTime = recordingStartTime
        let recording = isRecording
        lock.unlock()

        guard recording, let start = startTime else {
            return 0
        }

        return Date().timeIntervalSince(start)
    }

    /// Returns the loudest level observed since the current pre-buffer/recording started
    public func getMaxObservedLevel() -> Float {
        lock.lock()
        let value = maxObservedLevel
        lock.unlock()
        return value
    }

    /// Deletes a recording file
    public func deleteRecording(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    deinit {
        cancelRecording()
    }

    // MARK: - Private Methods

    private func setupAudioTap() throws {
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        // Validate format before installing tap
        guard format.sampleRate > 0 else {
            throw AudioEngineError.engineInitializationFailed(
                "Cannot install tap: invalid format (sampleRate = \(format.sampleRate))"
            )
        }

        inputNode.removeTap(onBus: 0) // Remove any existing tap

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.processAudioBuffer(buffer)
        }
    }

    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        if !hasReceivedAudioBuffer {
            hasReceivedAudioBuffer = true
            logHandler?(DebugLog(
                event: "Audio Engine First Buffer Received",
                details: [
                    "frame_length": "\(buffer.frameLength)",
                    "format_sample_rate": "\(buffer.format.sampleRate)",
                    "channels": "\(buffer.format.channelCount)"
                ]
            ))
        }

        // Update current level
        if let channelData = buffer.floatChannelData, buffer.frameLength > 0 {
            var sumSquares: Float = 0
            let count = min(Int(buffer.frameLength), 512)

            for i in 0..<count {
                let sample = channelData[0][i]
                sumSquares += sample * sample
            }

            let rms = sqrt(sumSquares / Float(count))
            currentAudioLevel = 20 * log10(max(rms, 0.00001))
            maxObservedLevel = max(maxObservedLevel, currentAudioLevel)

            if !hasLoggedAudioLevel {
                hasLoggedAudioLevel = true
                logHandler?(DebugLog(
                    event: "Audio Engine Level Sample",
                    details: [
                        "level_db": String(format: "%.1f", currentAudioLevel),
                        "frame_length": "\(buffer.frameLength)"
                    ]
                ))
            }
        }

        // Write to circular buffer if pre-buffering
        if isPreBuffering {
            circularBuffer?.write(buffer)
        }

        // Write to file if recording
        if isRecording, let fileWriter = audioFileWriter {
            do {
                try fileWriter.write(buffer)
            } catch {
                if !hasLoggedWriteError {
                    hasLoggedWriteError = true
                    logHandler?(DebugLog(
                        event: "Audio File Write Failed",
                        details: ["error": error.localizedDescription]
                    ))
                }
            }
        }
    }

    private func stopAudioEngine() {
        audioEngine.inputNode.removeTap(onBus: 0)

        if audioEngine.isRunning {
            audioEngine.stop()
        }
    }
}
