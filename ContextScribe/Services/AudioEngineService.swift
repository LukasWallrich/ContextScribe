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

    private var audioEngine = AVAudioEngine()
    private let engineQueue = DispatchQueue(label: "ContextScribe.AudioEngineService.engineQueue")
    private var captureMixer: AVAudioMixerNode?
    private var captureFormat: AVAudioFormat?
    private var firstBufferWaiter: DispatchSemaphore?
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
        try engineQueue.sync {
            lock.lock()
            let alreadyRunning = isPreBuffering || isRecording
            lock.unlock()
            guard !alreadyRunning else {
                throw AudioEngineError.recordingFailed("Audio engine already running")
            }

            // Determine target device UID
            let targetDeviceUID: String
            if let preferred = preferredDeviceID {
                targetDeviceUID = preferred
            } else {
                guard let defaultUID = getCurrentInputDeviceUID() else {
                    throw AudioEngineError.engineInitializationFailed("Could not determine default input device")
                }
                targetDeviceUID = defaultUID
            }

            guard let audioDeviceID = getAudioDeviceID(from: targetDeviceUID) else {
                throw AudioEngineError.engineInitializationFailed("Could not find AudioDeviceID for \(targetDeviceUID)")
            }

            if let isAlive = isDeviceAlive(audioDeviceID), !isAlive {
                throw AudioEngineError.engineInitializationFailed("Selected input device is not alive")
            }

            lock.lock()
            circularBuffer = nil
            captureMixer = nil
            captureFormat = nil
            firstBufferWaiter = nil
            currentAudioLevel = -120
            hasReceivedAudioBuffer = false
            hasLoggedAudioLevel = false
            maxObservedLevel = -120
            bufferCount = 0
            audioFileWriter = nil
            recordingURL = nil
            isPreBuffering = true
            isRecording = false
            recordingStartTime = nil
            lock.unlock()

            var lastError: Error?
            teardownEngine(audioEngine)

            // Rebuild a fresh engine per start to avoid stale node/device state after route changes.
            for attempt in 1...3 {
                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let captureMixer = AVAudioMixerNode()
                engine.attach(captureMixer)

                // Voice Processing (Noise Cancellation)
                if #available(macOS 10.15, *) {
                    logHandler?(DebugLog(
                        event: "Voice Processing Status",
                        details: ["enabled": inputNode.isVoiceProcessingEnabled ? "true" : "false"]
                    ))
                }

                do {
                    let firstBufferSemaphore = DispatchSemaphore(value: 0)
                    lock.lock()
                    self.firstBufferWaiter = firstBufferSemaphore
                    hasReceivedAudioBuffer = false
                    bufferCount = 0
                    lock.unlock()

                    try setCurrentDevice(audioDeviceID, on: inputNode)

                    // Ensure the input is part of an active render chain.
                    engine.connect(inputNode, to: captureMixer, format: nil)
                    engine.connect(captureMixer, to: engine.mainMixerNode, format: nil)
                    engine.mainMixerNode.outputVolume = 0

                    // Install tap BEFORE starting the engine so input chain initialization failures surface
                    // as thrown Errors from `start()`, rather than uncaught NSExceptions later.
                    setupAudioTap(on: captureMixer)

                    engine.prepare()
                    try engine.start()
                    guard engine.isRunning else {
                        throw AudioEngineError.engineInitializationFailed("Engine start returned but engine is not running")
                    }

                    let gotFirstBuffer = firstBufferSemaphore.wait(timeout: .now() + 0.5) == .success
                    guard gotFirstBuffer else {
                        throw AudioEngineError.engineInitializationFailed("No audio buffers received after start")
                    }

                    // Swap in the successfully started engine (the previous engine was already torn down
                    // before attempting to start a new one).
                    audioEngine = engine
                    self.captureMixer = captureMixer

                    let format = captureMixer.outputFormat(forBus: 0)
                    lock.lock()
                    if captureFormat == nil, format.sampleRate > 0 {
                        captureFormat = format
                    }
                    lock.unlock()

                    lock.lock()
                    if circularBuffer == nil, format.sampleRate > 0 {
                        circularBuffer = CircularAudioBuffer(
                            duration: AppConfig.Audio.preBufferDuration,
                            sampleRate: Float(format.sampleRate)
                        )
                    }
                    lock.unlock()

                    let systemDefaultInputUID = getCurrentInputDeviceUID()
                    logHandler?(DebugLog(
                        event: "Audio Engine Started",
                        details: [
                            "target_device_uid": targetDeviceUID,
                            "system_default_input_uid": systemDefaultInputUID ?? "Unknown",
                            "voice_processing": inputNode.isVoiceProcessingEnabled ? "true" : "false",
                            "sample_rate": "\(format.sampleRate)",
                            "channels": "\(format.channelCount)",
                            "engine_running": String(audioEngine.isRunning),
                            "attempt": "\(attempt)"
                        ]
                    ))
                    return
                } catch {
                    lastError = error
                    lock.lock()
                    firstBufferWaiter = nil
                    lock.unlock()
                    teardownEngine(engine)
                    if attempt < 3 {
                        Thread.sleep(forTimeInterval: 0.1 * Double(attempt))
                    }
                }
            }

            lock.lock()
            isPreBuffering = false
            isRecording = false
            lock.unlock()

            throw AudioEngineError.engineInitializationFailed(
                "Engine failed to start: \(lastError?.localizedDescription ?? "unknown")"
            )
        }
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
        let inputFormat = circularBuffer?.getFormat()
            ?? captureFormat
            ?? audioEngine.inputNode.outputFormat(forBus: 0)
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

        lock.lock()
        let didReceiveAnyAudio = hasReceivedAudioBuffer
        lock.unlock()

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
                if exists && size > 0 && didReceiveAnyAudio {
                    resolvedResult = .success(url)
                } else {
                    resolvedResult = .failure(AudioEngineError.recordingFailed("No audio captured"))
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
        let fileWriter = audioFileWriter
        let urlToDelete = recordingURL
        audioFileWriter = nil
        recordingURL = nil
        isRecording = false
        isPreBuffering = false
        recordingStartTime = nil
        hasReceivedAudioBuffer = false
        hasLoggedAudioLevel = false
        maxObservedLevel = -120
        bufferCount = 0
        circularBuffer = nil
        lock.unlock()

        fileWriter?.cancel()
        stopAudioEngine()

        if let urlToDelete {
            try? FileManager.default.removeItem(at: urlToDelete)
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

    private func setupAudioTap(on node: AVAudioNode) {
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            self?.processAudioBuffer(buffer)
        }
    }

    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        if captureFormat == nil, buffer.format.sampleRate > 0 {
            captureFormat = buffer.format
        }

        if isPreBuffering, circularBuffer == nil, buffer.format.sampleRate > 0 {
            circularBuffer = CircularAudioBuffer(
                duration: AppConfig.Audio.preBufferDuration,
                sampleRate: Float(buffer.format.sampleRate)
            )
        }

        // Increment buffer counter
        bufferCount += 1

        if !hasReceivedAudioBuffer {
            hasReceivedAudioBuffer = true
            firstBufferWaiter?.signal()
            firstBufferWaiter = nil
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
        engineQueue.sync {
            teardownEngine(audioEngine)
        }
    }

    /// Completely resets the audio engine to a clean state
    private func resetAudioEngineCompletely() {
        engineQueue.sync {
            teardownEngine(audioEngine)
            audioEngine = AVAudioEngine()
        }

        // 4. Clear our state
        circularBuffer = nil
        currentAudioLevel = -120
        hasReceivedAudioBuffer = false
        hasLoggedAudioLevel = false
    }

    private func teardownEngine(_ engine: AVAudioEngine) {
        engine.inputNode.removeTap(onBus: 0)
        engine.mainMixerNode.removeTap(onBus: 0)
        for node in engine.attachedNodes {
            node.removeTap(onBus: 0)
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
    }

    private func setCurrentDevice(_ deviceID: AudioDeviceID, on inputNode: AVAudioInputNode) throws {
        guard let audioUnit = inputNode.audioUnit else {
            throw AudioEngineError.engineInitializationFailed("Could not access AudioUnit")
        }

        var mutableDeviceID = deviceID
        let error = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )

        guard error == noErr else {
            throw AudioEngineError.engineInitializationFailed("Failed to set device: \(error)")
        }
    }

    private func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let error = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive)
        guard error == noErr else { return nil }
        return alive != 0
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
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var uid: CFString?
        var uidSize = UInt32(MemoryLayout<CFString?>.size)
        let uidError = withUnsafeMutablePointer(to: &uid) { uidPointer in
            AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, uidPointer)
        }

        guard uidError == noErr, let uid else {
            return nil
        }

        return uid as String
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
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )

            var uid: CFString?
            var uidSize = UInt32(MemoryLayout<CFString?>.size)
            error = withUnsafeMutablePointer(to: &uid) { uidPointer in
                AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, uidPointer)
            }

            if error == noErr, let uid, uid as String == uniqueID {
                    return deviceID
            }
        }

        return nil
    }
}
