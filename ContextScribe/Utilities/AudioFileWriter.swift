import Foundation
import AVFoundation

/// Writes PCM audio buffers to a file using AVAudioFile
public final class AudioFileWriter {

    // MARK: - Error Types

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

    private var audioFile: AVAudioFile?
    public let outputURL: URL
    private let lock = NSLock()
    private var _isActive = false
    private var finalized = false

    // MARK: - Public Properties

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isActive
    }

    // MARK: - Initialization

    /// Creates an audio file writer for PCM output (recommended: `.wav`)
    /// - Parameters:
    ///   - outputURL: File URL to write to
    ///   - format: Audio format to write (should match buffers passed to `write(_:)`)
    public init(outputURL: URL, format: AVAudioFormat) throws {
        self.outputURL = outputURL

        // Create directory if needed
        let directory = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Use LinearPCM for compatibility across devices and for stable uploads to transcription APIs.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        do {
            // File type is inferred from the file extension (e.g. `.wav`).
            self.audioFile = try AVAudioFile(
                forWriting: outputURL,
                settings: settings,
                commonFormat: .pcmFormatInt16,  // Use Int16 PCM
                interleaved: true
            )
            _isActive = true
        } catch {
            throw AudioFileWriterError.writerInitializationFailed(error.localizedDescription)
        }
    }

    // MARK: - Public Methods

    /// Writes an audio buffer to the file
    /// - Parameter buffer: PCM buffer to write
    public func write(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock()
        defer { lock.unlock() }

        guard _isActive, let file = audioFile else {
            throw AudioFileWriterError.writeFailed("Writer not active")
        }

        guard !finalized else {
            throw AudioFileWriterError.writeFailed("Writer already finalized")
        }

        do {
            try file.write(from: buffer)
        } catch {
            throw AudioFileWriterError.writeFailed(error.localizedDescription)
        }
    }

    /// Finalizes the file and returns the URL
    /// - Parameter completion: Completion handler with result
    public func finalize(completion: @escaping (Result<URL, Error>) -> Void) {
        lock.lock()

        guard !finalized else {
            lock.unlock()
            completion(.failure(AudioFileWriterError.fileNotFound))
            return
        }

        finalized = true
        _isActive = false

        // Close the file by releasing reference
        audioFile = nil

        lock.unlock()

        // Verify file exists and has content
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: outputURL.path) {
            // Check file size
            if let attributes = try? fileManager.attributesOfItem(atPath: outputURL.path),
               let fileSize = attributes[.size] as? NSNumber,
               fileSize.intValue > 0 {
                completion(.success(outputURL))
            } else {
                completion(.failure(AudioFileWriterError.fileNotFound))
            }
        } else {
            completion(.failure(AudioFileWriterError.fileNotFound))
        }
    }

    /// Cancels writing and deletes the partial file
    public func cancel() {
        lock.lock()
        _isActive = false
        audioFile = nil
        finalized = true
        lock.unlock()

        // Delete partial file
        try? FileManager.default.removeItem(at: outputURL)
    }

    deinit {
        if !finalized {
            cancel()
        }
    }
}
