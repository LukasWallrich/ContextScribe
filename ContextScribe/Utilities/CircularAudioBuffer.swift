import Foundation
import AVFoundation

/// Ring buffer for pre-recording audio samples with thread-safe operations
public final class CircularAudioBuffer {
    // MARK: - Properties

    private let capacity: Int
    private var buffers: [AVAudioPCMBuffer] = []
    private var totalFramesStored: Int64 = 0
    private let lock = NSLock()
    private var currentFormat: AVAudioFormat?

    // MARK: - Initialization

    /// Creates a circular buffer with specified duration
    /// - Parameter duration: Buffer duration in seconds (default: 1.5s)
    /// - Parameter sampleRate: Sample rate in Hz (default: 16000)
    public init(duration: TimeInterval = 1.5, sampleRate: Float = 16000) {
        // Store roughly duration seconds worth of buffers
        // Each buffer is typically 4096 frames, so calculate how many we need
        let framesPerBuffer = 4096
        let totalFrames = Int(Float(sampleRate) * Float(duration))
        self.capacity = max(1, (totalFrames + framesPerBuffer - 1) / framesPerBuffer)
    }

    // MARK: - Public Methods

    /// Writes audio samples to the circular buffer
    /// - Parameter buffer: AVAudioPCMBuffer to add
    /// - Note: Creates a copy of the buffer since the original may be reused by the audio engine
    public func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        // Update format on first write
        if currentFormat == nil {
            currentFormat = buffer.format
        }

        // Create a copy of the buffer since the original is only valid during the tap callback
        guard let bufferCopy = copyBuffer(buffer) else {
            return
        }

        // Add buffer to array (maintaining circular property)
        buffers.append(bufferCopy)

        // Keep only the most recent `capacity` buffers
        if buffers.count > capacity {
            buffers.removeFirst()
        }

        // Track total frames for debugging
        totalFramesStored += Int64(buffer.frameLength)
    }

    /// Creates a deep copy of an audio buffer
    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameCapacity) else {
            return nil
        }
        copy.frameLength = buffer.frameLength

        // Copy the audio data
        if let srcData = buffer.floatChannelData, let dstData = copy.floatChannelData {
            for channel in 0..<Int(buffer.format.channelCount) {
                memcpy(dstData[channel], srcData[channel], Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }
        } else if let srcData = buffer.int16ChannelData, let dstData = copy.int16ChannelData {
            for channel in 0..<Int(buffer.format.channelCount) {
                memcpy(dstData[channel], srcData[channel], Int(buffer.frameLength) * MemoryLayout<Int16>.size)
            }
        } else if let srcData = buffer.int32ChannelData, let dstData = copy.int32ChannelData {
            for channel in 0..<Int(buffer.format.channelCount) {
                memcpy(dstData[channel], srcData[channel], Int(buffer.frameLength) * MemoryLayout<Int32>.size)
            }
        }

        return copy
    }

    /// Retrieves all buffered audio samples and clears the buffer
    /// - Returns: Array of AVAudioPCMBuffer containing pre-recorded audio
    public func flush() -> [AVAudioPCMBuffer] {
        lock.lock()
        defer { lock.unlock() }

        let result = buffers
        buffers.removeAll()
        totalFramesStored = 0
        return result
    }

    /// Clears all buffered samples without returning them
    public func clear() {
        lock.lock()
        defer { lock.unlock() }

        buffers.removeAll()
        totalFramesStored = 0
    }

    /// Returns the current audio format
    /// - Returns: AVAudioFormat if buffers have been written, nil otherwise
    public func getFormat() -> AVAudioFormat? {
        lock.lock()
        defer { lock.unlock() }

        return currentFormat
    }

    /// Calculates the average audio level from buffered samples
    /// - Returns: Average power in dB, or nil if no samples
    public func getCurrentLevel() -> Float? {
        lock.lock()
        defer { lock.unlock() }

        guard !buffers.isEmpty,
              let lastBuffer = buffers.last,
              lastBuffer.frameLength > 0 else {
            return nil
        }

        var sumSquares: Float = 0
        var sampleCount: Int = 0

        // Calculate RMS from last few samples in the buffer
        if let floatChannelData = lastBuffer.floatChannelData {
            let channelData = floatChannelData[0]
            let framesToAnalyze = min(Int(lastBuffer.frameLength), 2048)

            for i in stride(from: Int(lastBuffer.frameLength) - framesToAnalyze, to: Int(lastBuffer.frameLength), by: 1) {
                let sample = channelData[i]
                sumSquares += sample * sample
                sampleCount += 1
            }
        }

        guard sampleCount > 0 else { return nil }

        let rms = sqrt(sumSquares / Float(sampleCount))
        let db = 20 * log10(max(rms, 0.00001)) // Avoid log(0)

        return db
    }

    /// Returns the total number of frames currently buffered
    /// - Returns: Total frame count
    public var totalFrames: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return totalFramesStored
    }

    /// Returns the number of buffers currently stored
    /// - Returns: Buffer count
    public var bufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return buffers.count
    }

    /// Checks if buffer has any samples
    /// - Returns: true if buffer is empty
    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return buffers.isEmpty
    }
}
