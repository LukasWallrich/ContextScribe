import Foundation
import AVFoundation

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
                return "Engine init failed: \(reason)"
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
    /// - Parameter preferredDeviceID: Ignored (device selection disabled for reliability)
    public func startPreBuffering(preferredDeviceID: String? = nil) throws {
        lock.lock()
        guard !isPreBuffering && !isRecording else {
            lock.unlock()
            throw AudioEngineError.engineInitializationFailed("Already running")
        }
        lock.unlock()

        try engineQueue.sync {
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
            try configureEngine()
            try startEngineInternal()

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
                    "device_id": "System Default",
                    "engine_running": String(engine.isRunning)
                ]
            ))

            // Wait for first buffer (with timeout)
            firstBufferWaiter = DispatchSemaphore(value: 0)

            // Monitor engine health
            monitorEngineHealth()
        }

        // Wait for first buffer outside engineQueue to avoid deadlock
        if let waiter = firstBufferWaiter {
            let timeout = DispatchTime.now() + .seconds(2)
            if waiter.wait(timeout: timeout) == .timedOut {
                logHandler?(DebugLog(
                    event: "Pre-Buffering Warning",
                    details: ["message": "No audio buffer received within 2 seconds"]
                ))
            }
            firstBufferWaiter = nil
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

        engineQueue.sync {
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
        let level = currentAudioLevel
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

            // Device selection is disabled; always restart if we're active.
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
            try configureEngine()
            try startEngineInternal()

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

    private func configureEngine() throws {
        let engine = AVAudioEngine()
        self.audioEngine = engine

        let inputNode = engine.inputNode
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
        var writer: AudioFileWriter?
        var copiedBuffer: AVAudioPCMBuffer?

        lock.lock()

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

        // Calculate RMS level (float preferred; fall back to int16)
        if buffer.frameLength > 0 {
            if let channelData = buffer.floatChannelData {
                var sumSquares: Float = 0
                let count = min(Int(buffer.frameLength), 512)
                for i in 0..<count {
                    let sample = channelData[0][i]
                    sumSquares += sample * sample
                }
                let rms = sqrt(sumSquares / Float(count))
                currentAudioLevel = 20 * log10(max(rms, 0.00001))
            } else if let int16Data = buffer.int16ChannelData {
                var sumSquares: Float = 0
                let count = min(Int(buffer.frameLength), 512)
                for i in 0..<count {
                    let sample = Float(int16Data[0][i]) / Float(Int16.max)
                    sumSquares += sample * sample
                }
                let rms = sqrt(sumSquares / Float(count))
                currentAudioLevel = 20 * log10(max(rms, 0.00001))
            }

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

        if isRecording, let activeWriter = audioFileWriter {
            writer = activeWriter
            copiedBuffer = copyPCMBuffer(buffer)
        }

        lock.unlock()

        guard let writer, let copiedBuffer else { return }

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
