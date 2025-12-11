import Foundation
import ServiceManagement

/// Service to manage Launch at Login functionality using macOS 13.0+ SMAppService
public class LaunchAtLoginService {

    public static let shared = LaunchAtLoginService()

    private init() {}

    /// Enables the app to launch at login
    /// - Throws: Error if registration fails
    public func enable() throws {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            switch service.status {
            case .enabled:
                return
            case .requiresApproval:
                throw LaunchAtLoginError.requiresApproval
            default:
                break
            }

            do {
                try service.register()
            } catch {
                if service.status == .requiresApproval {
                    throw LaunchAtLoginError.requiresApproval
                }
                throw error
            }
        } else {
            // Fallback for older macOS (though we target 13.0+)
            throw LaunchAtLoginError.unsupportedOS
        }
    }

    /// Disables launch at login
    /// - Throws: Error if unregistration fails
    public func disable() throws {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            if service.status == .enabled {
                try service.unregister()
            }
        } else {
            throw LaunchAtLoginError.unsupportedOS
        }
    }

    /// Checks if launch at login is currently enabled
    /// - Returns: true if enabled, false otherwise
    public func isEnabled() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    /// Indicates whether macOS requires the user to approve the login item in Settings
    public func requiresUserApproval() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .requiresApproval
        }
        return false
    }

    /// Current status of the launch item
    public var status: String {
        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled:
                return "Enabled"
            case .notRegistered:
                return "Not Registered"
            case .notFound:
                return "Not Found"
            case .requiresApproval:
                return "Requires Approval"
            @unknown default:
                return "Unknown"
            }
        }
        return "Unsupported"
    }
}

public enum LaunchAtLoginError: Error, LocalizedError {
    case unsupportedOS
    case registrationFailed
    case unregistrationFailed
    case requiresApproval

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Launch at Login requires macOS 13.0 or later"
        case .registrationFailed:
            return "Failed to enable Launch at Login"
        case .unregistrationFailed:
            return "Failed to disable Launch at Login"
        case .requiresApproval:
            return "macOS needs your approval in System Settings → General → Login Items → Allow ContextScribe under \"Allow in Background\"."
        }
    }
}
