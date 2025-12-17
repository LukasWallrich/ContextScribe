import Foundation

/// Stubbed AudioCaptureService: audio processing disabled.
/// Preserves public API but performs no real recording.
public final class AudioCaptureService: NSObject {

    public enum AudioCaptureError: LocalizedError {
        case microphonePermissionDenied
        case recordingFailed(String)
        case noRecordingInProgress
        case fileNotFound

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "Microphone permission denied or disabled."
            case .recordingFailed(let reason):
                return "Recording failed: \(reason)"
            case .noRecordingInProgress:
                return "No recording in progress"
            case .fileNotFound:
                return "Recording file not found"
            }
        }
    }

    public private(set) var isRecording = false

    public override init() {
        super.init()
    }

    /// Always returns false since audio capture is disabled
    public func checkMicrophonePermission() async -> Bool {
        return false
    }

    /// Stub start: always throws to indicate recording is not available
    public func startRecording() throws {
        throw AudioCaptureError.recordingFailed("Audio capture disabled")
    }

    /// Stub stop: never returns a file
    public func stopRecording() throws -> URL {
        throw AudioCaptureError.noRecordingInProgress
    }

    /// Stub cancel: no-op
    public func cancelRecording() {
        isRecording = false
    }

    public func getRecordingDuration() -> TimeInterval { 0 }

    public func getCurrentAudioLevel() -> Float? { nil }

    public func deleteRecording(at url: URL) {}
}
