import Foundation
import AppKit
import ApplicationServices

/// Service for detecting the text cursor (caret) position using Accessibility APIs
///
/// This service attempts to query the focused UI element for its text cursor position.
/// Returns nil gracefully when:
/// - No accessibility permission is granted
/// - No frontmost application exists
/// - No focused element with text selection is found
/// - The focused element doesn't support text attributes (e.g., Electron apps, Chrome)
/// - The cursor position is invalid (e.g., (0,0) or off-screen)
public final class CursorPositionService {

    // MARK: - Properties

    /// Cached permission status to avoid repeated system calls
    private var cachedPermissionStatus: Bool?

    /// Time when permission was last checked
    private var lastPermissionCheck: Date?

    /// How long to cache permission status (seconds)
    private let permissionCacheDuration: TimeInterval

    // MARK: - Initialization

    /// Initialize the cursor position service
    /// - Parameter permissionCacheDuration: How long to cache permission checks (default: 5s)
    public init(permissionCacheDuration: TimeInterval = 5.0) {
        self.permissionCacheDuration = permissionCacheDuration
    }

    // MARK: - Public Methods

    /// Get the current text cursor position in screen coordinates
    ///
    /// This method queries the Accessibility API to find the text cursor position
    /// in the currently focused application. It will return nil if:
    /// - Accessibility permission is not granted
    /// - No text field is currently focused
    /// - The focused application doesn't support text cursor position queries
    /// - The returned position is invalid
    ///
    /// - Returns: CGPoint in screen coordinates, or nil if unavailable
    public func getCursorPosition() -> CGPoint? {
        // Check permission first
        guard hasPermission() else {
            return nil
        }

        // Get cursor bounds from Accessibility API
        guard let bounds = getSelectedTextBounds() else {
            return nil
        }

        // Convert bounds to cursor position
        let position = convertBoundsToCursorPosition(bounds)

        // Validate position
        guard isValidCursorPosition(position) else {
            return nil
        }

        return position
    }

    /// Refresh the cached permission status
    ///
    /// Call this method when settings change or when permission might have been granted.
    /// This forces a fresh permission check on the next `getCursorPosition()` call.
    public func refreshPermissionStatus() {
        cachedPermissionStatus = nil
        lastPermissionCheck = nil
    }

    // MARK: - Private Methods

    /// Check if accessibility permission is granted (with caching)
    ///
    /// Permission checks are cached for the duration specified in `permissionCacheDuration`
    /// to avoid repeated system calls which can be expensive.
    ///
    /// - Returns: true if permission is granted, false otherwise
    private func hasPermission() -> Bool {
        // Check if cache is valid
        if let cached = cachedPermissionStatus,
           let lastCheck = lastPermissionCheck,
           Date().timeIntervalSince(lastCheck) < permissionCacheDuration {
            return cached
        }

        // Query system for permission
        let permitted = AccessibilityHelper.checkPermission()

        // Update cache
        cachedPermissionStatus = permitted
        lastPermissionCheck = Date()

        return permitted
    }

    /// Get the bounds for the selected text range using Accessibility API
    ///
    /// This method:
    /// 1. Gets the currently focused UI element
    /// 2. Queries for the selected text range (kAXSelectedTextRangeAttribute)
    /// 3. Queries for the bounds of that range (kAXBoundsForRangeParameterizedAttribute)
    /// 4. Extracts the CGRect from the returned AXValue
    ///
    /// - Returns: CGRect bounds in screen coordinates, or nil if unavailable
    private func getSelectedTextBounds() -> CGRect? {
        // Get the focused element
        guard let element = AccessibilityHelper.getFocusedElement() else {
            return nil
        }

        // Try to get selected text range
        var rangeValue: CFTypeRef?
        let rangeResult = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeValue
        )

        guard rangeResult == .success,
              let rangeValue = rangeValue else {
            return nil
        }

        // Get bounds for that range (parameterized attribute)
        var boundsValue: CFTypeRef?
        let boundsResult = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsValue
        )

        guard boundsResult == .success,
              let boundsValue = boundsValue else {
            return nil
        }

        // Extract CGRect from AXValue
        var bounds = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &bounds) else {
            return nil
        }

        return bounds
    }

    /// Convert text bounds to cursor position
    ///
    /// The Accessibility API reports bounds in a top-left screen origin (y grows
    /// downward). Callers of this service (HUD positioning via `setFrameOrigin`)
    /// and the on-screen validity check both work in Cocoa coordinates, whose
    /// origin is at the bottom-left of the primary screen with y increasing
    /// upward. Convert here at the boundary so both operate in the same space.
    ///
    /// - Parameter bounds: Text selection bounds in AX (top-left origin) coordinates
    /// - Returns: Cursor position in Cocoa (bottom-left origin) screen coordinates
    private func convertBoundsToCursorPosition(_ bounds: CGRect) -> CGPoint {
        // Flip y using the primary screen height. The primary screen is the one
        // at index 0 (it defines the origin of the global coordinate space).
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaY = primaryScreenHeight - bounds.minY
        return CGPoint(x: bounds.minX, y: cocoaY)
    }

    /// Validate that cursor position is reasonable
    ///
    /// Some apps may return invalid positions like (0,0) or positions that are
    /// completely off-screen. This method validates that the position is usable.
    ///
    /// - Parameter point: Position to validate
    /// - Returns: true if position is valid
    private func isValidCursorPosition(_ point: CGPoint) -> Bool {
        // (0,0) is likely an error - macOS screen coordinates shouldn't be absolute zero
        // We allow (x=0 OR y=0) but not both, as cursor could legitimately be at screen edge
        guard point.x > 0 || point.y > 0 else {
            return false
        }

        // Ensure position is within some screen bounds
        // The cursor should be visible on at least one of the user's screens
        let isWithinScreen = NSScreen.screens.contains { screen in
            screen.frame.contains(point)
        }

        return isWithinScreen
    }
}
