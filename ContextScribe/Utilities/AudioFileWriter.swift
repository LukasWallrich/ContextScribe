import Foundation
import AVFoundation

/// Handles writing audio samples to m4a file using AVAudioFile
public final class AudioFileWriter {
    // MARK: - Errors

    public enum AudioFileWriterError: LocalizedError {
        case writerInitializationFailed(String)
        case writeFailed(String)
        case fileNotFound

        public var errorDescription: String? {
            switch self {
            case .writerInitializationFailed(let reason):
                return "Audio file writer initialization failed: \(reason)"
            case .writeFailed(let reason):
                return "Write failed: \(reason)"
            case .fileNotFound:
                return "Output file not found"
            }
        }
    }

    // MARK: - Properties

    private let outputURL: URL
    private var audioFile: AVAudioFile?
    private var isWriting = false
    private let lock = NSLock()
    private var shouldDeleteOnDeinit = true

    // MARK: - Initialization

    /// Creates an audio file writer for m4a output
    /// - Parameters:
    ///   - outputURL: URL where the m4a file will be written
    ///   - format: Audio format for input samples
    /// - Throws: AudioFileWriterError if initialization fails
    public init(outputURL: URL, format: AVAudioFormat) throws {
        self.outputURL = outputURL

        // Remove existing file if it exists
        try? FileManager.default.removeItem(at: outputURL)

        // Try to create an AAC writer first; fall back to ALAC if the codec
        // rejects the chosen sample rate/bitrate combination.
        let aacSettings = AudioFileWriter.aacSettings(for: format)
        let alacFallbackSettings = AudioFileWriter.alacSettings(for: format)

        do {
            let file = try AVAudioFile(forWriting: outputURL, settings: aacSettings)

            self.audioFile = file
            self.isWriting = true
        } catch {
            do {
                let file = try AVAudioFile(forWriting: outputURL, settings: alacFallbackSettings)
                self.audioFile = file
                self.isWriting = true
            } catch let fallbackError {
                let combinedReason = [
                    error.localizedDescription,
                    fallbackError.localizedDescription
                ].joined(separator: " | ALAC fallback: ")
                throw AudioFileWriterError.writerInitializationFailed(combinedReason)
            }
        }
    }

    // MARK: - Public Methods

    /// Writes audio samples to the file
    /// - Parameter buffer: AVAudioPCMBuffer containing audio samples
    /// - Throws: AudioFileWriterError if writing fails
    public func write(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock()
        defer { lock.unlock() }

        guard isWriting else {
            throw AudioFileWriterError.writeFailed("Writer is not active")
        }

        guard let file = audioFile else {
            throw AudioFileWriterError.writeFailed("Audio file is nil")
        }

        do {
            try file.write(from: buffer)
        } catch {
            throw AudioFileWriterError.writeFailed(error.localizedDescription)
        }
    }

    /// Finalizes the audio file and closes the writer
    /// - Parameter completion: Called with the file URL when done, or error
    public func finalize(completion: @escaping (Result<URL, Error>) -> Void) {
        lock.lock()
        defer { lock.unlock() }

        guard isWriting else {
            completion(.failure(AudioFileWriterError.writeFailed("Writer is not active")))
            return
        }

        isWriting = false
        audioFile = nil
        // Preserve the finalized file; deinit should not delete it anymore
        shouldDeleteOnDeinit = false

        // Verify file exists
        if FileManager.default.fileExists(atPath: outputURL.path) {
            completion(.success(outputURL))
        } else {
            completion(.failure(AudioFileWriterError.fileNotFound))
        }
    }

    /// Cancels writing and cleans up resources
    public func cancel() {
        lock.lock()
        defer { lock.unlock() }

        isWriting = false
        audioFile = nil

        // Remove incomplete file
        try? FileManager.default.removeItem(at: outputURL)
    }

    /// Checks if the writer is currently active
    /// - Returns: true if actively writing
    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }

        return isWriting
    }

    // MARK: - Private Helpers

    private static func aacSettings(for format: AVAudioFormat) -> [String: Any] {
        var settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        // Keep bitrate within a range codecs accept for lower sample rates.
        let scaledBitrate = Int(format.sampleRate) * Int(max(format.channelCount, 1)) * 4
        settings[AVEncoderBitRateKey] = min(128_000, max(32_000, scaledBitrate))
        return settings
    }

    private static func alacSettings(for format: AVAudioFormat) -> [String: Any] {
        return [
            AVFormatIDKey: Int(kAudioFormatAppleLossless),
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount)
        ]
    }

    deinit {
        if shouldDeleteOnDeinit {
            cancel()
        }
    }
}
