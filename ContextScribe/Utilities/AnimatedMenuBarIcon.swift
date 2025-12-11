import Foundation
import AppKit

/// Manages animated menu bar icon with pulsating states
public final class AnimatedMenuBarIcon {
    // MARK: - Types

    public enum IconState {
        case idle
        case preBuffering    // Dim slow pulse
        case recording       // Bright fast pulse
        case recordingPaused // Amber slow pulse
        case processing      // Solid
        case success         // Green flash
        case error           // Red shake
    }

    // MARK: - Properties

    private weak var statusItem: NSStatusItem?
    private var animationTimer: Timer?
    private var animationProgress: Double = 0
    private var currentState: IconState = .idle
    private var shakeOffset: CGFloat = 0
    private let lock = NSLock()

    private let baseIcon: NSImage
    private let templateIcon: NSImage
    private let baseColor = NSColor(srgbRed: 0.99, green: 0.33, blue: 0.65, alpha: 1.0) // Pink
    private let ambientColor = NSColor(srgbRed: 0.99, green: 0.65, blue: 0.33, alpha: 1.0) // Amber
    private let processingColor = NSColor(srgbRed: 0.33, green: 0.65, blue: 0.99, alpha: 1.0) // Blue
    private let successColor = NSColor(srgbRed: 0.33, green: 0.99, blue: 0.65, alpha: 1.0) // Green
    private let errorColor = NSColor(srgbRed: 0.99, green: 0.33, blue: 0.33, alpha: 1.0) // Red

    // Animation parameters
    private let preBufferingPulseCycle: TimeInterval = 2.0 // 2 second cycle
    private let recordingPulseCycle: TimeInterval = 1.0    // 1 second cycle
    private let pausedPulseCycle: TimeInterval = 1.5       // 1.5 second cycle

    // MARK: - Initialization

    /// Creates an animated menu bar icon controller
    /// - Parameter statusItem: The NSStatusItem to update
    public init(statusItem: NSStatusItem?, baseIcon: NSImage) {
        self.statusItem = statusItem
        self.baseIcon = baseIcon

        if let templateCopy = baseIcon.copy() as? NSImage {
            templateCopy.isTemplate = true
            self.templateIcon = templateCopy
        } else {
            baseIcon.isTemplate = true
            self.templateIcon = baseIcon
        }

        updateIcon(for: .idle)
    }

    // MARK: - Public Methods

    /// Starts pulsating animation for a given state
    /// - Parameter state: The icon state to animate
    public func startPulsing(state: IconState) {
        lock.lock()
        defer { lock.unlock() }

        currentState = state
        animationProgress = 0
        startAnimationTimer()
    }

    /// Stops animation and returns to static icon
    public func stopPulsing() {
        lock.lock()
        defer { lock.unlock() }

        currentState = .idle
        stopAnimationTimer()
        updateIcon(for: .idle)
    }

    /// Sets a static icon state without animation
    public func setState(_ state: IconState) {
        lock.lock()
        defer { lock.unlock() }

        currentState = state
        stopAnimationTimer()
        updateIcon(for: state)
    }

    /// Shows a brief success flash animation
    public func flash(color: NSColor) {
        lock.lock()
        defer { lock.unlock() }

        currentState = .success
        animationProgress = 0
        startAnimationTimer()
    }

    /// Shows a brief error shake animation
    public func shake() {
        lock.lock()
        defer { lock.unlock() }

        currentState = .error
        animationProgress = 0
        startAnimationTimer()
    }

    deinit {
        stopAnimationTimer()
    }

    // MARK: - Private Methods

    private func startAnimationTimer() {
        stopAnimationTimer()

        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.033, repeats: true) { [weak self] _ in
            self?.animationTick()
        }
    }

    private func stopAnimationTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func animationTick() {
        lock.lock()
        defer { lock.unlock() }

        let pulseCycle = pulseCycleForState(currentState)

        // Advance animation
        animationProgress += 0.033 / pulseCycle

        // Handle different states
        switch currentState {
        case .idle:
            stopAnimationTimer()

        case .preBuffering:
            if animationProgress >= 1.0 {
                animationProgress = 0
            }
            updatePulsingIcon(minOpacity: 0.5, maxOpacity: 0.7, color: baseColor)

        case .recording:
            if animationProgress >= 1.0 {
                animationProgress = 0
            }
            updatePulsingIcon(minOpacity: 0.7, maxOpacity: 1.0, color: baseColor)

        case .recordingPaused:
            if animationProgress >= 1.0 {
                animationProgress = 0
            }
            updatePulsingIcon(minOpacity: 0.6, maxOpacity: 0.8, color: ambientColor)

        case .processing:
            updateIcon(for: .processing)
            stopAnimationTimer()

        case .success:
            if animationProgress >= 0.3 {
                updateIcon(for: .idle)
                stopAnimationTimer()
            } else {
                updateIcon(for: .success)
            }

        case .error:
            if animationProgress >= 0.4 {
                updateIcon(for: .idle)
                stopAnimationTimer()
            } else {
                // Shake effect
                shakeOffset = sin(animationProgress * .pi * 10) * 2
                updateIcon(for: .error, shakeOffset: shakeOffset)
            }
        }
    }

    private func updatePulsingIcon(minOpacity: CGFloat, maxOpacity: CGFloat, color: NSColor) {
        // Sine wave for smooth pulsing: sin(0..2π) = 0..1..0
        let sine = sin(animationProgress * 2 * .pi)
        let normalized = (sine + 1) / 2 // Convert -1..1 to 0..1

        let opacity = minOpacity + (normalized * (maxOpacity - minOpacity))
        let pulsingColor = NSColor(
            srgbRed: color.redComponent,
            green: color.greenComponent,
            blue: color.blueComponent,
            alpha: opacity
        )

        DispatchQueue.main.async {
            self.updateIcon(for: self.currentState, customColor: pulsingColor)
        }
    }

    private func updateIcon(for state: IconState, customColor: NSColor? = nil, shakeOffset: CGFloat = 0) {
        let button = statusItem?.button
        let color = colorForState(state, customColor: customColor)

        if state == .idle {
            button?.image = baseIcon
            button?.contentTintColor = nil
        } else {
            button?.image = shiftedIcon(templateIcon, offsetX: shakeOffset)
            button?.contentTintColor = color
        }
    }

    private func shiftedIcon(_ image: NSImage, offsetX: CGFloat) -> NSImage {
        guard offsetX != 0 else { return image }

        let shifted = NSImage(size: image.size)
        shifted.lockFocus()
        let drawRect = NSRect(origin: NSPoint(x: offsetX, y: 0), size: image.size)
        image.draw(in: drawRect, from: NSRect(origin: .zero, size: image.size), operation: .sourceOver, fraction: 1.0)
        shifted.unlockFocus()
        shifted.isTemplate = image.isTemplate
        return shifted
    }

    private func pulseCycleForState(_ state: IconState) -> TimeInterval {
        switch state {
        case .preBuffering:
            return preBufferingPulseCycle
        case .recording:
            return recordingPulseCycle
        case .recordingPaused:
            return pausedPulseCycle
        default:
            return 1.0
        }
    }

    private func colorForState(_ state: IconState, customColor: NSColor?) -> NSColor {
        if let customColor {
            return customColor
        }

        switch state {
        case .idle:
            return baseColor
        case .preBuffering:
            return baseColor
        case .recording:
            return baseColor
        case .recordingPaused:
            return ambientColor
        case .processing:
            return processingColor
        case .success:
            return successColor
        case .error:
            return errorColor
        }
    }
}
