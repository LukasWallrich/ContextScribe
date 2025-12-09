import Foundation
import AVFoundation

/// Service for capturing audio from the microphone
public final class AudioCaptureService: NSObject {

    // MARK: - Errors

    public enum AudioCaptureError: LocalizedError {
        case microphonePermissionDenied
        case recordingFailed(String)
        case noRecordingInProgress
        case fileNotFound

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "Microphone permission denied. Please enable in System Settings."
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

    private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var recordingStartTime: Date?

    public private(set) var isRecording = false

    // MARK: - Public Methods

    /// Checks if microphone permission is granted
    /// - Returns: true if permission is granted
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

    /// Starts recording audio
    /// - Throws: AudioCaptureError if recording fails to start
    public func startRecording() throws {
        guard !isRecording else {
            return // Already recording
        }

        // Create temporary file URL
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = "recording-\(UUID().uuidString).m4a"
        let fileURL = tempDir.appendingPathComponent(fileName)

        // Configure recording settings for m4a @ 16kHz mono
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: AppConfig.Audio.sampleRate,
            AVNumberOfChannelsKey: AppConfig.Audio.audioChannels,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        // Create and start recorder
        let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true

        guard recorder.record() else {
            throw AudioCaptureError.recordingFailed("Failed to start recording")
        }

        audioRecorder = recorder
        recordingURL = fileURL
        recordingStartTime = Date()
        isRecording = true
    }

    /// Stops recording and returns the audio file URL
    /// - Returns: URL of the recorded audio file
    /// - Throws: AudioCaptureError if no recording is in progress
    public func stopRecording() throws -> URL {
        guard isRecording, let recorder = audioRecorder, let url = recordingURL else {
            throw AudioCaptureError.noRecordingInProgress
        }

        recorder.stop()

        isRecording = false
        audioRecorder = nil

        // Verify file exists
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioCaptureError.fileNotFound
        }

        return url
    }

    /// Cancels the current recording and deletes the file
    public func cancelRecording() {
        guard isRecording else { return }

        audioRecorder?.stop()

        // Clean up file
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }

        isRecording = false
        audioRecorder = nil
        recordingURL = nil
        recordingStartTime = nil
    }

    /// Gets the current recording duration in seconds
    /// - Returns: Duration in seconds, or 0 if not recording
    public func getRecordingDuration() -> TimeInterval {
        guard isRecording, let startTime = recordingStartTime else {
            return 0
        }
        return Date().timeIntervalSince(startTime)
    }

    /// Gets the current audio level in decibels
    /// - Returns: Average power in dB, or nil if not recording
    public func getCurrentAudioLevel() -> Float? {
        guard isRecording, let recorder = audioRecorder else {
            return nil
        }

        recorder.updateMeters()
        return recorder.averagePower(forChannel: 0)
    }

    /// Deletes a recording file
    /// - Parameter url: URL of the file to delete
    public func deleteRecording(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - AVAudioRecorderDelegate

extension AudioCaptureService: AVAudioRecorderDelegate {
    public func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag {
            // Recording failed
            isRecording = false
            audioRecorder = nil
        }
    }

    public func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        // Handle encoding errors
        isRecording = false
        audioRecorder = nil
    }
}
