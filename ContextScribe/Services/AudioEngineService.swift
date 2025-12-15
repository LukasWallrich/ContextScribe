import Foundation
import AVFoundation
import Combine
import CoreAudio
import AudioToolbox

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
    private var bufferCount: Int = 0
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
    /// - Parameter preferredDeviceID: Optional device ID for audio input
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
        bufferCount = 0

        // IMPORTANT: Start engine FIRST to initialize audio hardware
        // On macOS, inputNode.outputFormat() returns invalid format (sampleRate=0) before engine starts
        do {
            try audioEngine.start()
        } catch {
            throw AudioEngineError.engineInitializationFailed(error.localizedDescription)
        }

        // NOW get format - it will be valid after engine starts
        var format = inputNode.outputFormat(forBus: 0)

        // Validate format
        guard format.sampleRate > 0 else {
            audioEngine.stop()
            throw AudioEngineError.engineInitializationFailed(
                "Invalid audio format: sampleRate = \(format.sampleRate)"
            )
        }

        // If a specific device is requested, configure it now that engine is initialized
        var actualDeviceID: String?
        if let deviceID = preferredDeviceID {
            // 1. Remove existing tap FIRST (critical - must be before stop)
            audioEngine.inputNode.removeTap(onBus: 0)

            // 2. Stop engine
            audioEngine.stop()

            // 3. Reset engine to clear ALL internal state (this is the key fix!)
            audioEngine.reset()

            // 4. Configure the requested input device via Core Audio
            do {
                actualDeviceID = try configureAudioInputDevice(deviceID)
            } catch {
                // Log but continue - will use default device
                logHandler?(DebugLog(
                    event: "Device config failed",
                    details: ["error": error.localizedDescription]
                ))
            }

            // 5. Wait for Core Audio propagation (300ms for Bluetooth reliability)
            Thread.sleep(forTimeInterval: 0.3)

            // 6. Prepare engine (allocates resources for new configuration)
            audioEngine.prepare()

            // 7. Start engine with retry
            var startError: Error?
            for attempt in 1...3 {
                do {
                    try audioEngine.start()
                    startError = nil
                    break  // Success
                } catch {
                    startError = error
                    if attempt < 3 {
                        Thread.sleep(forTimeInterval: 0.1 * Double(attempt))
                        audioEngine.reset()
                        audioEngine.prepare()
                    }
                }
            }

            // 8. Verify engine is running
            guard audioEngine.isRunning else {
                throw AudioEngineError.engineInitializationFailed(
                    "Engine failed to start: \(startError?.localizedDescription ?? "unknown")"
                )
            }

            // 9. Get new format after device change
            format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                audioEngine.stop()
                throw AudioEngineError.engineInitializationFailed(
                    "Invalid format after device change: sampleRate = \(format.sampleRate)"
                )
            }
        }

        // Initialize circular buffer with actual sample rate
        let sampleRate = Float(format.sampleRate)
        circularBuffer = CircularAudioBuffer(duration: AppConfig.Audio.preBufferDuration, sampleRate: sampleRate)

        // Setup audio tap with valid format
        try setupAudioTap(format: format)

        isPreBuffering = true
        isRecording = false
        recordingStartTime = nil

        // Verify which device is actually being used
        let verifiedDeviceUID = getCurrentInputDeviceUID()

        logHandler?(DebugLog(
            event: "Audio Engine Pre-Buffering",
            details: [
                "input_sample_rate": String(format.sampleRate),
                "input_channels": "\(format.channelCount)",
                "engine_running": String(audioEngine.isRunning),
                "default_input_device": defaultDevice?.localizedName ?? "Unknown",
                "default_input_uid": defaultDevice?.uniqueID ?? "Unknown",
                "requested_device_id": preferredDeviceID ?? "None (using default)",
                "actual_device_id": actualDeviceID ?? "None (using default)",
                "verified_device_uid": verifiedDeviceUID ?? "Unknown",
                "device_match": String((actualDeviceID ?? defaultDevice?.uniqueID) == verifiedDeviceUID)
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

        // Stop audio engine BEFORE finalizing file to ensure clean state
        stopAudioEngine()

        // Finalize the file
        writer.finalize { result in
            self.lock.lock()
            self.isRecording = false
            self.isPreBuffering = false
            self.recordingStartTime = nil
            self.hasReceivedAudioBuffer = false
            self.hasLoggedAudioLevel = false
            self.maxObservedLevel = -120
            self.bufferCount = 0
            self.audioFileWriter = nil
            self.recordingURL = nil
            self.lock.unlock()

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
        bufferCount = 0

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

    private func setupAudioTap(format: AVAudioFormat) throws {
        let inputNode = audioEngine.inputNode

        // Always remove existing tap first
        inputNode.removeTap(onBus: 0)

        // CRITICAL: Verify engine is running before tap installation
        guard audioEngine.isRunning else {
            throw AudioEngineError.engineInitializationFailed(
                "Cannot install tap: engine not running"
            )
        }

        // Log pre-tap state for debugging
        logHandler?(DebugLog(
            event: "Installing Audio Tap",
            details: [
                "engine_running": "\(audioEngine.isRunning)",
                "format_sample_rate": "\(format.sampleRate)",
                "input_format_sample_rate": "\(inputNode.outputFormat(forBus: 0).sampleRate)"
            ]
        ))

        // Install tap with nil format (uses node's native format)
        // This should not throw if engine is properly reset and running
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            self?.processAudioBuffer(buffer)
        }
    }

    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        // Increment buffer counter
        bufferCount += 1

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

        // Log buffer flow every 50 buffers (~1 second at 48kHz with 4096 buffer size)
        if isPreBuffering && bufferCount % 50 == 0 {
            logHandler?(DebugLog(
                event: "Pre-Buffer Flow Check",
                details: [
                    "buffers_received": "\(bufferCount)",
                    "total_frames": "\(circularBuffer?.totalFrames ?? 0)",
                    "buffer_count": "\(circularBuffer?.bufferCount ?? 0)",
                    "current_level_db": String(format: "%.1f", currentAudioLevel),
                    "max_level_db": String(format: "%.1f", maxObservedLevel),
                    "frame_length": "\(buffer.frameLength)"
                ]
            ))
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

    /// Completely resets the audio engine to a clean state
    private func resetAudioEngineCompletely() {
        // Order matters:
        // 1. Remove tap (while engine may still be running)
        audioEngine.inputNode.removeTap(onBus: 0)

        // 2. Stop engine
        if audioEngine.isRunning {
            audioEngine.stop()
        }

        // 3. Reset clears the entire audio graph
        audioEngine.reset()

        // 4. Clear our state
        circularBuffer = nil
        currentAudioLevel = -120
        hasReceivedAudioBuffer = false
        hasLoggedAudioLevel = false
    }

    /// Configures the audio input device using the device ID
    /// - Parameter deviceID: The unique ID of the device to configure
    /// - Returns: The actual device ID that was configured
    /// - Throws: AudioEngineError if configuration fails
    private func configureAudioInputDevice(_ deviceID: String) throws -> String {
        // Find the device by its unique ID
        guard let device = AVCaptureDevice.init(uniqueID: deviceID) else {
            throw AudioEngineError.recordingFailed("Audio device not found: \(deviceID)")
        }

        guard device.hasMediaType(.audio) else {
            throw AudioEngineError.recordingFailed("Device is not an audio input device: \(device.localizedName)")
        }

        guard device.isConnected else {
            throw AudioEngineError.recordingFailed("Audio device is not connected: \(device.localizedName)")
        }

        // Convert AVCaptureDevice uniqueID to AudioDeviceID
        guard let audioDeviceID = getAudioDeviceID(from: deviceID) else {
            logHandler?(DebugLog(
                event: "Audio Input Device Selection",
                details: [
                    "selected_device_name": device.localizedName,
                    "selected_device_id": device.uniqueID,
                    "note": "Could not map device ID to Core Audio device; using system default"
                ]
            ))
            return device.uniqueID
        }

        // Set the input device using Core Audio
        var success = false
        var defaultInputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var mutableAudioDeviceID = audioDeviceID
        let error = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableAudioDeviceID
        )

        success = (error == noErr)

        logHandler?(DebugLog(
            event: "Audio Input Device Selection",
            details: [
                "selected_device_name": device.localizedName,
                "selected_device_id": device.uniqueID,
                "core_audio_device_id": "\(audioDeviceID)",
                "configuration_success": success ? "true" : "false",
                "error_code": success ? "none" : "\(error)"
            ]
        ))

        if !success {
            // Don't throw error - allow recording to continue with default device
            logHandler?(DebugLog(
                event: "Failed to Set Default Input Device",
                details: [
                    "device_name": device.localizedName,
                    "error_code": "\(error)",
                    "note": "Continuing with system default device"
                ]
            ))
        }

        return device.uniqueID
    }

    /// Gets the UID of the current default input device from Core Audio
    /// - Returns: The device UID string, or nil if unable to query
    private func getCurrentInputDeviceUID() -> String? {
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID: AudioDeviceID = 0
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let error = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard error == noErr else { return nil }

        // Get the UID of this device
        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        let uidString: UnsafeMutablePointer<CFString?> = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
        defer { uidString.deallocate() }
        var uidSize = UInt32(MemoryLayout<CFString?>.size)
        let uidError = AudioObjectGetPropertyData(
            deviceID,
            &uidAddress,
            0,
            nil,
            &uidSize,
            uidString
        )

        guard uidError == noErr, let uidCF = uidString.pointee else {
            return nil
        }

        return uidCF as String
    }

    /// Converts a AVCaptureDevice uniqueID to a Core Audio AudioDeviceID
    /// - Parameter uniqueID: The AVCaptureDevice's uniqueID
    /// - Returns: The corresponding AudioDeviceID, or nil if not found
    private func getAudioDeviceID(from uniqueID: String) -> AudioDeviceID? {
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        var error = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &dataSize
        )

        guard error == noErr else { return nil }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)

        error = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )

        guard error == noErr else { return nil }

        // Find the device whose UID matches the uniqueID
        for deviceID in deviceIDs {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )

            let uidString: UnsafeMutablePointer<CFString?> = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
            defer { uidString.deallocate() }
            var uidSize = UInt32(MemoryLayout<CFString?>.size)
            error = AudioObjectGetPropertyData(
                deviceID,
                &uidAddress,
                0,
                nil,
                &uidSize,
                uidString
            )

            if error == noErr, let uidCF = uidString.pointee {
                let uid = uidCF as String
                if uid == uniqueID {
                    return deviceID
                }
            }
        }

        return nil
    }
}
