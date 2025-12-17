import Foundation
import AVFoundation

/// Thread-safe circular buffer for storing pre-roll audio
public final class CircularAudioBuffer {

    // MARK: - Properties

    private let lock = NSLock()
    private var buffers: [AVAudioPCMBuffer] = []
    private var storedFormat: AVAudioFormat?
    private var _totalFrames: Int64 = 0
    private let maxFrames: Int64

    // MARK: - Public Properties

    public var totalFrames: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _totalFrames
    }

    public var bufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return buffers.count
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return buffers.isEmpty
    }

    // MARK: - Initialization

    /// Creates a circular buffer with specified duration
    /// - Parameters:
    ///   - duration: Duration in seconds to store (default 1.5s)
    ///   - sampleRate: Expected sample rate (default 16000 Hz)
    public init(duration: TimeInterval = 1.5, sampleRate: Float = 16000) {
        self.maxFrames = Int64(duration * Double(sampleRate))
    }

    // MARK: - Public Methods

    /// Writes a buffer to the circular buffer
    /// - Parameter buffer: Audio buffer to store
    public func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        // Store format from first buffer
        if storedFormat == nil {
            storedFormat = buffer.format
        }

        // Add buffer to storage
        buffers.append(buffer)
        _totalFrames += Int64(buffer.frameLength)

        // Trim oldest buffers if over capacity
        while _totalFrames > maxFrames && !buffers.isEmpty {
            let removed = buffers.removeFirst()
            _totalFrames -= Int64(removed.frameLength)
        }
    }

    /// Flushes all stored buffers and returns them
    /// - Returns: Array of stored audio buffers
    public func flush() -> [AVAudioPCMBuffer] {
        lock.lock()
        defer { lock.unlock() }

        let result = buffers
        buffers.removeAll()
        _totalFrames = 0
        return result
    }

    /// Clears all stored buffers
    public func clear() {
        lock.lock()
        defer { lock.unlock() }

        buffers.removeAll()
        _totalFrames = 0
        storedFormat = nil
    }

    /// Returns the audio format of stored buffers
    /// - Returns: Audio format, or nil if no buffers stored
    public func getFormat() -> AVAudioFormat? {
        lock.lock()
        defer { lock.unlock() }
        return storedFormat
    }

    /// Calculates RMS level from the most recent buffer
    /// - Returns: RMS level in dB, or nil if no buffers
    public func getCurrentLevel() -> Float? {
        lock.lock()
        defer { lock.unlock() }

        guard let lastBuffer = buffers.last,
              let channelData = lastBuffer.floatChannelData,
              lastBuffer.frameLength > 0 else {
            return nil
        }

        // Calculate RMS from last buffer (sample up to 512 frames for efficiency)
        var sumSquares: Float = 0
        let count = min(Int(lastBuffer.frameLength), 512)

        for i in 0..<count {
            let sample = channelData[0][i]
            sumSquares += sample * sample
        }

        let rms = sqrt(sumSquares / Float(count))
        return 20 * log10(max(rms, 0.00001)) // Convert to dB
    }
}
