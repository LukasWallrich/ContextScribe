import Foundation
import AVFoundation
import ApplicationServices

/// Describes the current authorization state for a capability
public enum PermissionStatus: Equatable {
    case granted
    case denied
    case notDetermined

    public var isGranted: Bool {
        if case .granted = self { return true }
        return false
    }
}

/// Central place to query and request permissions required by the app
public struct PermissionService {

    public init() {}

    // MARK: - Microphone

    /// Current microphone authorization status
    public func microphoneStatus() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }

    /// Requests microphone access if needed
    @MainActor
    public func requestMicrophonePermission() async -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? .granted : .denied
        default:
            return .denied
        }
    }

    // MARK: - Accessibility

    /// Current accessibility/automation permission status
    public func accessibilityStatus() -> PermissionStatus {
        return AccessibilityHelper.checkPermission() ? .granted : .denied
    }

    /// Triggers the system prompt for accessibility access
    @MainActor
    public func requestAccessibilityPermission() -> PermissionStatus {
        AccessibilityHelper.requestPermission()
        return accessibilityStatus()
    }
}
