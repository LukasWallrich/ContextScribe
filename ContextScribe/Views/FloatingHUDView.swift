import SwiftUI
import AppKit

/// Floating HUD window that displays recording and processing status
public class FloatingHUDWindow: NSWindow {

    // MARK: - HUD States

    public enum HUDState {
        case recording(profile: String)
        case processing
        case success
        case error(message: String)
        case hidden

        var shouldShow: Bool {
            if case .hidden = self {
                return false
            }
            return true
        }
    }

    // MARK: - Properties

    private var hudState: HUDState = .hidden
    private let offsetFromCursor: CGFloat

    // MARK: - Initialization

    public init(offsetFromCursor: CGFloat = AppConfig.UI.hudOffsetFromCursor) {
        self.offsetFromCursor = offsetFromCursor

        // Create window with transparent background
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        setupWindow()
    }

    private func setupWindow() {
        // Window properties
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .stationary]
        self.ignoresMouseEvents = true

        // Set initial content
        updateContent()
    }

    // MARK: - Public Methods

    /// Updates the HUD state and shows/hides accordingly
    /// - Parameter state: New HUD state
    public func setState(_ state: HUDState) {
        hudState = state
        updateContent()

        if state.shouldShow {
            show()
        } else {
            hide()
        }

        // Auto-hide success/error states after delay
        if case .success = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.setState(.hidden)
            }
        } else if case .error = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.setState(.hidden)
            }
        }
    }

    /// Shows the HUD window
    private func show() {
        positionWindow()
        self.orderFrontRegardless()
        self.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            self.animator().alphaValue = 1.0
        }
    }

    /// Hides the HUD window
    private func hide() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            self.animator().alphaValue = 0
        } completionHandler: {
            self.orderOut(nil)
        }
    }

    /// Positions the window near the mouse cursor
    private func positionWindow() {
        let mouseLocation = NSEvent.mouseLocation
        var origin = mouseLocation

        // Offset from cursor
        origin.x += offsetFromCursor
        origin.y -= offsetFromCursor

        // Ensure window stays on screen
        if let screen = NSScreen.main {
            let screenFrame = screen.visibleFrame
            let windowFrame = self.frame

            // Adjust if too far right
            if origin.x + windowFrame.width > screenFrame.maxX {
                origin.x = mouseLocation.x - windowFrame.width - offsetFromCursor
            }

            // Adjust if too far down
            if origin.y - windowFrame.height < screenFrame.minY {
                origin.y = mouseLocation.y + offsetFromCursor
            }
        }

        self.setFrameOrigin(origin)
    }

    /// Updates the window content based on current state
    private func updateContent() {
        let hostingView = NSHostingView(rootView: HUDContentView(state: hudState))
        self.contentView = hostingView

        // Adjust window size based on content
        let size = hostingView.fittingSize
        self.setContentSize(size)
    }
}

// MARK: - HUD Content View

struct HUDContentView: View {
    let state: FloatingHUDWindow.HUDState

    var body: some View {
        HStack(spacing: 12) {
            // Icon
            icon
                .font(.title2)
                .foregroundColor(iconColor)

            // Text
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundColor(.primary)

                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var icon: Image {
        switch state {
        case .recording:
            return Image(systemName: "waveform.circle.fill")
        case .processing:
            return Image(systemName: "hourglass")
        case .success:
            return Image(systemName: "checkmark.circle.fill")
        case .error:
            return Image(systemName: "exclamationmark.circle.fill")
        case .hidden:
            return Image(systemName: "circle")
        }
    }

    private var iconColor: Color {
        switch state {
        case .recording:
            return .red
        case .processing:
            return .blue
        case .success:
            return .green
        case .error:
            return .red
        case .hidden:
            return .gray
        }
    }

    private var borderColor: Color {
        switch state {
        case .recording:
            return .red.opacity(0.3)
        case .processing:
            return .blue.opacity(0.3)
        case .success:
            return .green.opacity(0.3)
        case .error:
            return .red.opacity(0.3)
        case .hidden:
            return .clear
        }
    }

    private var title: String {
        switch state {
        case .recording:
            return "Listening..."
        case .processing:
            return "Thinking..."
        case .success:
            return "Done"
        case .error:
            return "Error"
        case .hidden:
            return ""
        }
    }

    private var subtitle: String? {
        switch state {
        case .recording(let profile):
            return profile
        case .error(let message):
            return message
        default:
            return nil
        }
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 20) {
        HUDContentView(state: .recording(profile: "Email"))
        HUDContentView(state: .processing)
        HUDContentView(state: .success)
        HUDContentView(state: .error(message: "Connection failed"))
    }
    .padding(40)
    .background(Color.gray.opacity(0.1))
}
