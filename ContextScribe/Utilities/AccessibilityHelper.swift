import Foundation
import AppKit
import ApplicationServices

/// Helper for accessing UI element information via macOS Accessibility API
public final class AccessibilityHelper {

    // MARK: - Errors

    public enum AccessibilityError: LocalizedError {
        case permissionDenied
        case noFrontmostApp
        case failedToGetElement(String)

        public var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Accessibility permission denied. Please enable in System Settings > Privacy & Security > Accessibility."
            case .noFrontmostApp:
                return "No frontmost application found"
            case .failedToGetElement(let element):
                return "Failed to get \(element)"
            }
        }
    }

    // MARK: - Permission Check

    /// Checks if accessibility permissions are granted
    /// - Returns: true if granted, false otherwise
    public static func checkPermission() -> Bool {
        return AXIsProcessTrusted()
    }

    /// Requests accessibility permissions (will show system dialog)
    public static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    // MARK: - App Information

    /// Gets the frontmost application
    /// - Returns: NSRunningApplication of the frontmost app
    /// - Throws: AccessibilityError if no frontmost app found
    public static func getFrontmostApplication() throws -> NSRunningApplication {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            throw AccessibilityError.noFrontmostApp
        }
        return app
    }

    /// Gets the bundle ID of the frontmost application
    /// - Returns: Bundle identifier string
    /// - Throws: AccessibilityError if unable to get bundle ID
    public static func getFrontmostBundleID() throws -> String {
        let app = try getFrontmostApplication()
        guard let bundleID = app.bundleIdentifier else {
            throw AccessibilityError.failedToGetElement("bundle ID")
        }
        return bundleID
    }

    /// Gets the name of the frontmost application
    /// - Returns: Application name
    /// - Throws: AccessibilityError if unable to get name
    public static func getFrontmostAppName() throws -> String {
        let app = try getFrontmostApplication()
        guard let name = app.localizedName else {
            throw AccessibilityError.failedToGetElement("app name")
        }
        return name
    }

    // MARK: - Window Information

    /// Gets the title of the frontmost window
    /// - Returns: Window title, or nil if not available
    public static func getFrontmostWindowTitle() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedWindow: CFTypeRef?

        // Get focused window
        let result = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindow
        )

        guard result == .success, let window = focusedWindow else {
            // Try getting any window if focused window is not available
            return getAnyWindowTitle(app: app)
        }

        // Get window title
        var title: CFTypeRef?
        let titleResult = AXUIElementCopyAttributeValue(
            window as! AXUIElement,
            kAXTitleAttribute as CFString,
            &title
        )

        guard titleResult == .success, let windowTitle = title as? String else {
            return nil
        }

        return windowTitle.isEmpty ? nil : windowTitle
    }

    /// Fallback method to get window title from any available window
    /// - Parameter app: The application to get window from
    /// - Returns: Window title, or nil if not available
    private static func getAnyWindowTitle(app: NSRunningApplication) -> String? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var windowsArray: CFTypeRef?

        // Try to get all windows
        let windowsResult = AXUIElementCopyAttributeValue(
            appElement,
            kAXWindowsAttribute as CFString,
            &windowsArray
        )

        guard windowsResult == .success, let windows = windowsArray as? [AXUIElement], !windows.isEmpty else {
            return nil
        }

        // Get title from first window
        for window in windows {
            var title: CFTypeRef?
            let titleResult = AXUIElementCopyAttributeValue(
                window,
                kAXTitleAttribute as CFString,
                &title
            )

            if titleResult == .success, let windowTitle = title as? String, !windowTitle.isEmpty {
                return windowTitle
            }
        }

        return nil
    }

    // MARK: - Focused Element Information

    /// Gets the focused UI element
    /// - Returns: AXUIElement of the focused element, or nil if not available
    public static func getFocusedElement() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedElement: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElement
        )

        guard result == .success else {
            return nil
        }

        return (focusedElement as! AXUIElement)
    }

    /// Checks if the focused element is a secure text field (password field)
    /// - Returns: true if focused element is a secure text field
    public static func isFocusedElementSecure() -> Bool {
        guard let element = getFocusedElement() else {
            return false
        }

        // Check role
        var role: CFTypeRef?
        let roleResult = AXUIElementCopyAttributeValue(
            element,
            kAXRoleAttribute as CFString,
            &role
        )

        if roleResult == .success,
           let roleString = role as? String,
           roleString == kAXTextFieldRole as String {

            // Check subrole for secure text field
            var subrole: CFTypeRef?
            let subroleResult = AXUIElementCopyAttributeValue(
                element,
                kAXSubroleAttribute as CFString,
                &subrole
            )

            if subroleResult == .success,
               let subroleString = subrole as? String,
               subroleString == kAXSecureTextFieldSubrole as String {
                return true
            }
        }

        return false
    }

    /// Gets the role of the focused element
    /// - Returns: Role string, or nil if not available
    public static func getFocusedElementRole() -> String? {
        guard let element = getFocusedElement() else {
            return nil
        }

        var role: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXRoleAttribute as CFString,
            &role
        )

        guard result == .success else {
            return nil
        }

        return role as? String
    }

    /// Gets the subrole of the focused element
    /// - Returns: Subrole string, or nil if not available
    public static func getFocusedElementSubrole() -> String? {
        guard let element = getFocusedElement() else {
            return nil
        }

        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXSubroleAttribute as CFString,
            &subrole
        )

        guard result == .success else {
            return nil
        }

        return subrole as? String
    }
}
