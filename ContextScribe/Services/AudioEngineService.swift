import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

/// Manages AVAudioEngine for recording with change handling
public final class AudioEngineService: NSObject {

    // MARK: - Error Types

    public enum AudioEngineError: LocalizedError {
        case microphonePermissionDenied
        case engineInitializationFailed(String)
        case recordingFailed(String)
        case noRecordingInProgress
        case fileNotFound

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "Microphone permission denied or disabled"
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

    // MARK: - Public Properties

    public private(set) var currentAudioLevel: Float = -120
    public var logHandler: ((DebugLog) -> Void)?

    public var isActivelyRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRecording
    }

    public var isEngineRunning: Bool {
        engineQueue.sync {
            return audioEngine?.isRunning ?? false
        }
    }

    public var isInPreBuffering: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPreBuffering
    }

    // MARK: - Private Properties

    private var audioEngine: AVAudioEngine?
    private let engineQueue = DispatchQueue(label: "com.contextscribe.audioengine", qos: .userInitiated)
    private let lock = NSLock()

    // State flags
    private var isPreBuffering = false
    private var isRecording = false
    private var hasReceivedAudioBuffer = false
    private var hasLoggedAudioLevel = false
    private var hasLoggedWriteError = false
    private var isHandlingConfigurationChange = false

    // Audio components
    private var audioFileWriter: AudioFileWriter?
    private var recordingStartTime: Date?
    private var maxObservedLevel: Float = -120
    private var bufferCount: Int64 = 0
    private var preferredInputDeviceUID: String?
    private var activeInputDeviceUID: String?
    private var activeInputDeviceName: String?

    // Format conversion + writing (off the audio thread)
    private let processingQueue = DispatchQueue(label: "com.contextscribe.audioengine.processing", qos: .userInitiated)
    private lazy var targetFormat: AVAudioFormat = {
        // Stable upload format: 16kHz mono PCM (Int16).
        return AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    }()

    // Access on `processingQueue` only
    private var converter: AVAudioConverter?
    private var converterInputSignature: String?

    // Async coordination
    private var firstBufferWaiter: DispatchSemaphore?

    // MARK: - Initialization

    public override init() {
        super.init()

        // Register for configuration change notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )
    }

    /// Check if engine is still running after a delay
    private func monitorEngineHealth() {
        engineQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, let engine = self.audioEngine else { return }

            if !engine.isRunning {
                self.logHandler?(DebugLog(
                    event: "Engine Stopped Unexpectedly",
                    details: [
                        "was_pre_buffering": String(self.isPreBuffering),
                        "was_recording": String(self.isRecording)
                    ]
                ))
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        cancelRecording()
    }

    // MARK: - Public Methods

    /// Checks microphone permission
    public func checkMicrophonePermission() async -> Bool {
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    /// Starts the audio engine and installs a tap (no audio is stored; legacy "pre-buffer" state is just warm-up).
    /// - Parameter preferredDeviceID: Optional CoreAudio device UID (uses system default when nil)
    public func startPreBuffering(preferredDeviceID: String? = nil) throws {
        lock.lock()
        guard !isPreBuffering && !isRecording else {
            lock.unlock()
            throw AudioEngineError.engineInitializationFailed("Already running")
        }
        lock.unlock()

        try engineQueue.sync {
            lock.lock()
            preferredInputDeviceUID = preferredDeviceID
            lock.unlock()

            // Reset state
            audioFileWriter = nil
            hasReceivedAudioBuffer = false
            hasLoggedAudioLevel = false
            hasLoggedWriteError = false
            currentAudioLevel = -120
            maxObservedLevel = -120
            bufferCount = 0
            resetConverter()

            // Configure and start engine
            do {
                try configureEngine(preferredInputDeviceUID: preferredDeviceID)
            } catch {
                // If a preferred device was requested but caused engine init failure, fall back to default.
                if preferredDeviceID != nil {
                    logHandler?(DebugLog(
                        event: "Preferred Input Device Init Failed (Falling Back)",
                        details: ["error": error.localizedDescription]
                    ))
                    if let engine = audioEngine {
                        teardownEngine(engine)
                    }
                    try configureEngine(preferredInputDeviceUID: nil)
                } else {
                    throw error
                }
            }

            do {
                try startEngineInternal()
            } catch {
                // If engine start fails with a preferred device selected, retry using system default.
                if preferredDeviceID != nil {
                    logHandler?(DebugLog(
                        event: "Preferred Input Device Start Failed (Falling Back)",
                        details: ["error": error.localizedDescription]
                    ))
                    if let engine = audioEngine {
                        teardownEngine(engine)
                    }
                    resetConverter()
                    try configureEngine(preferredInputDeviceUID: nil)
                    try startEngineInternal()
                } else {
                    throw error
                }
            }

            // Install audio tap
            guard let engine = audioEngine else {
                throw AudioEngineError.engineInitializationFailed("Engine is nil")
            }
            setupAudioTap(on: engine.inputNode)

            // Mark pre-buffering active
            lock.lock()
            isPreBuffering = true
            lock.unlock()

            logHandler?(DebugLog(
                event: "Pre-Buffering Started",
                details: [
                    "device_id": activeInputDeviceUID ?? "System Default",
                    "device_name": activeInputDeviceName ?? "System Default",
                    "engine_running": String(engine.isRunning)
                ]
            ))

            // Wait for first buffer (with timeout)
            lock.lock()
            firstBufferWaiter = DispatchSemaphore(value: 0)
            lock.unlock()

            // Monitor engine health
            monitorEngineHealth()
        }

        // Wait for first buffer outside engineQueue to avoid deadlock.
        // Read the waiter under the lock, but never hold the lock across the
        // blocking wait — handleTapBuffer needs the lock to signal it.
        lock.lock()
        let waiter = firstBufferWaiter
        lock.unlock()
        if let waiter {
            let timeout = DispatchTime.now() + .seconds(2)
            if waiter.wait(timeout: timeout) == .timedOut {
                logHandler?(DebugLog(
                    event: "Pre-Buffering Warning",
                    details: ["message": "No audio buffer received within 2 seconds"]
                ))
            }
            lock.lock()
            firstBufferWaiter = nil
            lock.unlock()
        }
    }

    /// Starts recording to file (converts mic input to a stable PCM format and writes off the audio thread)
    /// - Parameter outputURL: File URL to write to
    public func startRecording(outputURL: URL) throws {
        lock.lock()
        guard isPreBuffering else {
            lock.unlock()
            throw AudioEngineError.recordingFailed("Not in pre-buffering state")
        }
        guard !isRecording else {
            lock.unlock()
            throw AudioEngineError.recordingFailed("Already recording")
        }
        lock.unlock()

        try engineQueue.sync {
            do {
                // Create file writer (buffers are converted to `targetFormat` before writing)
                let writer = try AudioFileWriter(outputURL: outputURL, format: targetFormat)
                audioFileWriter = writer

                // Mark recording active
                lock.lock()
                isRecording = true
                isPreBuffering = false
                recordingStartTime = Date()
                lock.unlock()

                logHandler?(DebugLog(
                    event: "Recording Started",
                    details: ["file": outputURL.lastPathComponent]
                ))
            } catch {
                logHandler?(DebugLog(
                    event: "Recording Start Failed",
                    details: ["error": error.localizedDescription]
                ))
                throw AudioEngineError.recordingFailed(error.localizedDescription)
            }
        }
    }

    /// Stops recording and finalizes the file
    /// - Parameter completion: Completion handler with result
    public func stopRecording(completion: @escaping (Result<URL, Error>) -> Void) {
        lock.lock()
        let wasRecording = isRecording
        let writer = audioFileWriter
        isRecording = false
        isPreBuffering = false
        audioFileWriter = nil
        lock.unlock()

        guard wasRecording, let writer = writer else {
            completion(.failure(AudioEngineError.noRecordingInProgress))
            return
        }

        engineQueue.async { [weak self] in
            self?.drainProcessing()
            self?.stopAudioEngine()

            writer.finalize { result in
                completion(result)
            }
        }
    }

    /// Cancels recording without saving
    public func cancelRecording() {
        lock.lock()
        let writer = audioFileWriter
        isRecording = false
        isPreBuffering = false
        audioFileWriter = nil
        lock.unlock()

        engineQueue.sync {
            drainProcessing()
            stopAudioEngine()
        }

        writer?.cancel()
    }

    /// Gets current audio level in dB
    public func getCurrentAudioLevel() -> Float? {
        lock.lock()
        let level = currentAudioLevel
        lock.unlock()
        return level > -120 ? level : nil
    }

    /// Gets recording duration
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

    /// Returns the loudest level observed
    public func getMaxObservedLevel() -> Float {
        lock.lock()
        let value = maxObservedLevel
        lock.unlock()
        return value
    }

    /// Creates a copy of the current recording file for partial transcription
    /// - Returns: URL of the copied file, or nil if not recording
    public func createPartialRecordingCopy() -> URL? {
        lock.lock()
        guard isRecording, let writer = audioFileWriter else {
            lock.unlock()
            return nil
        }
        let currentURL = writer.outputURL
        lock.unlock()

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")

        do {
            // We need to be careful here because the file is being written to.
            // AVAudioFile doesn't always flush immediately.
            // However, for partials, we can just try to copy it.
            if FileManager.default.fileExists(atPath: currentURL.path) {
                try FileManager.default.copyItem(at: currentURL, to: tempURL)
                return tempURL
            }
        } catch {
            logHandler?(DebugLog(
                event: "Partial Copy Failed",
                details: ["error": error.localizedDescription]
            ))
        }

        return nil
    }

    /// Deletes a recording file
    public func deleteRecording(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Private Methods

    @objc private func handleConfigurationChange(_ notification: Notification) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }

            // Guard against concurrent handling
            guard !self.isHandlingConfigurationChange else { return }
            self.isHandlingConfigurationChange = true
            defer { self.isHandlingConfigurationChange = false }

            // Check if we're actively using the engine
            self.lock.lock()
            let isActive = self.isPreBuffering || self.isRecording
            self.lock.unlock()

            guard isActive else {
                // Ignore configuration changes when not recording
                return
            }

            self.logHandler?(DebugLog(
                event: "Audio Configuration Change Detected",
                details: ["engine_running": String(self.audioEngine?.isRunning ?? false)]
            ))

            // Restart to recover from device/route changes; re-applies preferred device when possible.
            self.restartEngine()
        }
    }

    private func restartEngine() {
        guard let engine = audioEngine else { return }

        lock.lock()
        let wasPreBuffering = isPreBuffering
        let wasRecording = isRecording
        lock.unlock()

        // Stop and reset
        teardownEngine(engine)
        resetConverter()

        // Small delay for hardware to settle
        Thread.sleep(forTimeInterval: 0.1)

        // Reconfigure and restart
        do {
            lock.lock()
            let preferredUID = preferredInputDeviceUID
            lock.unlock()

            do {
                try configureEngine(preferredInputDeviceUID: preferredUID)
            } catch {
                if preferredUID != nil {
                    logHandler?(DebugLog(
                        event: "Preferred Input Device Init Failed After Config Change (Falling Back)",
                        details: ["error": error.localizedDescription]
                    ))
                    if let engine = audioEngine {
                        teardownEngine(engine)
                    }
                    try configureEngine(preferredInputDeviceUID: nil)
                } else {
                    throw error
                }
            }

            do {
                try startEngineInternal()
            } catch {
                if preferredUID != nil {
                    logHandler?(DebugLog(
                        event: "Preferred Input Device Start Failed After Config Change (Falling Back)",
                        details: ["error": error.localizedDescription]
                    ))
                    if let engine = audioEngine {
                        teardownEngine(engine)
                    }
                    resetConverter()
                    try configureEngine(preferredInputDeviceUID: nil)
                    try startEngineInternal()
                } else {
                    throw error
                }
            }

            // Restore audio tap
            if let newEngine = audioEngine {
                setupAudioTap(on: newEngine.inputNode)
            }

            logHandler?(DebugLog(
                event: "Engine Restarted After Config Change",
                details: [
                    "pre_buffering": String(wasPreBuffering),
                    "recording": String(wasRecording)
                ]
            ))
        } catch {
            logHandler?(DebugLog(
                event: "Engine Restart Failed",
                details: ["error": error.localizedDescription]
            ))
        }
    }

    private func configureEngine(preferredInputDeviceUID: String?) throws {
        let engine = AVAudioEngine()
        self.audioEngine = engine

        let inputNode = engine.inputNode

        lock.lock()
        activeInputDeviceUID = nil
        activeInputDeviceName = nil
        lock.unlock()

        if let preferredInputDeviceUID {
            if applyPreferredInputDeviceUID(preferredInputDeviceUID, to: inputNode) {
                logHandler?(DebugLog(
                    event: "Preferred Input Device Applied",
                    details: [
                        "device_uid": preferredInputDeviceUID,
                        "device_name": activeInputDeviceName ?? "(unknown)"
                    ]
                ))
            } else {
                logHandler?(DebugLog(
                    event: "Preferred Input Device Not Applied (Using Default)",
                    details: ["device_uid": preferredInputDeviceUID]
                ))
            }
        }

        let inputFormat = inputNode.inputFormat(forBus: 0)
        let outputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioEngineError.engineInitializationFailed("Invalid input format")
        }

        logHandler?(DebugLog(
            event: "Input Format",
            details: [
                "input_sample_rate": String(inputFormat.sampleRate),
                "input_channels": String(inputFormat.channelCount),
                "input_interleaved": String(inputFormat.isInterleaved),
                "output_sample_rate": String(outputFormat.sampleRate),
                "output_channels": String(outputFormat.channelCount),
                "output_interleaved": String(outputFormat.isInterleaved)
            ]
        ))
    }

    private func applyPreferredInputDeviceUID(_ uid: String, to inputNode: AVAudioInputNode) -> Bool {
        guard let deviceID = resolveAudioDeviceID(forUID: uid) else {
            return false
        }

        let name = getDeviceName(deviceID) ?? uid

        guard let audioUnit = inputNode.audioUnit else {
            return false
        }

        var mutableDeviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )

        guard status == noErr else {
            logHandler?(DebugLog(
                event: "Preferred Input Device Set Failed",
                details: [
                    "device_uid": uid,
                    "device_name": name,
                    "osstatus": String(status)
                ]
            ))
            return false
        }

        lock.lock()
        activeInputDeviceUID = uid
        activeInputDeviceName = name
        lock.unlock()

        return true
    }

    private func resolveAudioDeviceID(forUID uid: String) -> AudioDeviceID? {
        // Get all device IDs
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize
        ) == noErr else {
            return nil
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)

        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize, &deviceIDs
        ) == noErr else {
            return nil
        }

        for deviceID in deviceIDs {
            guard hasInputChannels(deviceID), let candidateUID = getDeviceUID(deviceID) else { continue }
            if candidateUID == uid {
                return deviceID
            }
        }

        return nil
    }

    private func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        let bufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferListPointer) == noErr else {
            return false
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        let totalChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0
    }

    private func getDeviceUID(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var uid: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)

        let error = withUnsafeMutablePointer(to: &uid) { uidPointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, uidPointer)
        }

        guard error == noErr, let uid else {
            return nil
        }

        return uid as String
    }

    private func getDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var name: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)

        let error = withUnsafeMutablePointer(to: &name) { namePointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, namePointer)
        }

        guard error == noErr, let name else {
            return nil
        }

        return name as String
    }

    private func startEngineInternal(retryCount: Int = 0) throws {
        guard let engine = audioEngine else {
            throw AudioEngineError.engineInitializationFailed("No engine")
        }

        do {
            try engine.start()
            logHandler?(DebugLog(
                event: "Engine Started Successfully",
                details: [
                    "running": String(engine.isRunning),
                    "attempt": String(retryCount + 1)
                ]
            ))
        } catch {
            logHandler?(DebugLog(
                event: "Engine Start Failed",
                details: [
                    "error": error.localizedDescription,
                    "attempt": String(retryCount + 1)
                ]
            ))

            if retryCount < 3 {
                let delay = 0.1 * Double(retryCount + 1)
                logHandler?(DebugLog(
                    event: "Engine Start Retry",
                    details: [
                        "attempt": String(retryCount + 2),
                        "delay": String(format: "%.1fs", delay)
                    ]
                ))
                Thread.sleep(forTimeInterval: delay)
                try startEngineInternal(retryCount: retryCount + 1)
            } else {
                throw AudioEngineError.engineInitializationFailed(error.localizedDescription)
            }
        }
    }

    private func setupAudioTap(on node: AVAudioNode) {
        node.removeTap(onBus: 0)

        logHandler?(DebugLog(
            event: "Installing Audio Tap",
            details: ["buffer_size": "1024"]
        ))

        // Pass nil format to inherit native format
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer)
        }

        logHandler?(DebugLog(
            event: "Audio Tap Installed",
            details: ["success": "true"]
        ))
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer) {
        // Compute the RMS level BEFORE taking the lock. This is the heavy work
        // in this real-time audio callback and must not be done while holding
        // the shared lock. `computedLevel` is nil when no channel data is present.
        var computedLevel: Float?
        if buffer.frameLength > 0 {
            if let channelData = buffer.floatChannelData {
                var sumSquares: Float = 0
                let count = min(Int(buffer.frameLength), 512)
                for i in 0..<count {
                    let sample = channelData[0][i]
                    sumSquares += sample * sample
                }
                let rms = sqrt(sumSquares / Float(count))
                computedLevel = 20 * log10(max(rms, 0.00001))
            } else if let int16Data = buffer.int16ChannelData {
                var sumSquares: Float = 0
                let count = min(Int(buffer.frameLength), 512)
                for i in 0..<count {
                    let sample = Float(int16Data[0][i]) / Float(Int16.max)
                    sumSquares += sample * sample
                }
                let rms = sqrt(sumSquares / Float(count))
                computedLevel = 20 * log10(max(rms, 0.00001))
            }
        }

        var writer: AudioFileWriter?
        var waiterToSignal: DispatchSemaphore?
        var firstBufferLog: DebugLog?
        var levelSampleLog: DebugLog?

        // Under the lock: only grab/update shared state.
        lock.lock()

        bufferCount += 1

        if !hasReceivedAudioBuffer {
            hasReceivedAudioBuffer = true
            waiterToSignal = firstBufferWaiter
            firstBufferWaiter = nil
            firstBufferLog = DebugLog(
                event: "Audio Engine First Buffer Received",
                details: [
                    "frame_length": "\(buffer.frameLength)",
                    "format_sample_rate": "\(buffer.format.sampleRate)",
                    "channels": "\(buffer.format.channelCount)"
                ]
            )
        }

        if buffer.frameLength > 0 {
            if let computedLevel {
                currentAudioLevel = computedLevel
            }

            maxObservedLevel = max(maxObservedLevel, currentAudioLevel)

            if !hasLoggedAudioLevel {
                hasLoggedAudioLevel = true
                levelSampleLog = DebugLog(
                    event: "Audio Engine Level Sample",
                    details: [
                        "level_db": String(format: "%.1f", currentAudioLevel),
                        "frame_length": "\(buffer.frameLength)"
                    ]
                )
            }
        }

        if isRecording, let activeWriter = audioFileWriter {
            writer = activeWriter
        }

        lock.unlock()

        // Signal the pre-buffer waiter and emit logs OUTSIDE the lock.
        waiterToSignal?.signal()
        if let firstBufferLog { logHandler?(firstBufferLog) }
        if let levelSampleLog { logHandler?(levelSampleLog) }

        guard let writer, let copiedBuffer = copyPCMBuffer(buffer) else { return }

        processingQueue.async { [weak self] in
            self?.convertAndWrite(copiedBuffer, to: writer)
        }
    }

    private func copyPCMBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameCapacity) else {
            return nil
        }
        copy.frameLength = buffer.frameLength

        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let count = min(src.count, dst.count)

        for i in 0..<count {
            guard let srcData = src[i].mData, let dstData = dst[i].mData else { continue }
            memcpy(dstData, srcData, Int(src[i].mDataByteSize))
            dst[i].mDataByteSize = src[i].mDataByteSize
        }

        return copy
    }

    private func convertAndWrite(_ buffer: AVAudioPCMBuffer, to writer: AudioFileWriter) {
        let signature = formatSignature(buffer.format)
        if converter == nil || converterInputSignature != signature {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converterInputSignature = signature
        }

        guard let converter else {
            logHandler?(DebugLog(
                event: "Audio Convert Failed",
                details: ["error": "Could not create AVAudioConverter"]
            ))
            return
        }

        let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
        let outputFrameCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1

        guard let converted = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(outputFrameCapacity, 1)
        ) else { return }

        var error: NSError?
        converter.convert(to: converted, error: &error) { _, outStatus in
            outStatus.pointee = .haveData
            return buffer
        }

        if let error {
            logOnceWriteError(event: "Audio Convert Failed", message: error.localizedDescription)
            return
        }

        do {
            try writer.write(converted)
        } catch {
            logOnceWriteError(event: "Audio File Write Failed", message: error.localizedDescription)
        }
    }

    private func formatSignature(_ format: AVAudioFormat) -> String {
        "\(format.sampleRate)|\(format.channelCount)|\(format.commonFormat.rawValue)|\(format.isInterleaved)"
    }

    private func logOnceWriteError(event: String, message: String) {
        lock.lock()
        let shouldLog = !hasLoggedWriteError
        if shouldLog {
            hasLoggedWriteError = true
        }
        lock.unlock()

        guard shouldLog else { return }
        logHandler?(DebugLog(event: event, details: ["error": message]))
    }

    private func resetConverter() {
        processingQueue.sync {
            converter = nil
            converterInputSignature = nil
        }
    }

    private func drainProcessing() {
        processingQueue.sync { }
    }

    private func stopAudioEngine() {
        guard let engine = audioEngine else { return }
        teardownEngine(engine)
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
}
