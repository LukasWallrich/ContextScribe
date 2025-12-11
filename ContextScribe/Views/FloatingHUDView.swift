import SwiftUI
import AppKit

/// Floating HUD window that displays recording and processing status
public class FloatingHUDWindow: NSWindow {

    // MARK: - HUD States

    public enum HUDState: Equatable {
        case preBuffering              // NEW: Waiting for voice
        case recording(profile: String, availableModes: [String])
        case inactivityPrompt          // NEW: "Still recording?" prompt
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

        public static func == (lhs: HUDState, rhs: HUDState) -> Bool {
            switch (lhs, rhs) {
            case (.preBuffering, .preBuffering):
                return true
            case let (.recording(p1, m1), .recording(p2, m2)):
                return p1 == p2 && m1 == m2
            case (.inactivityPrompt, .inactivityPrompt):
                return true
            case (.processing, .processing):
                return true
            case (.success, .success):
                return true
            case let (.error(m1), .error(m2)):
                return m1 == m2
            case (.hidden, .hidden):
                return true
            default:
                return false
            }
        }
    }

    // MARK: - Properties

    private var hudState: HUDState = .hidden
    private let offsetFromCursor: CGFloat
    public var onModeSelected: ((String) -> Void)?

    // Audio level tracking for waveform visualization
    private var currentAudioLevel: Float = -120
    private var levelHistory: [Float] = []
    private let maxHistoryCount = 30  // 3 seconds at 10Hz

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

        // Set initial content
        updateContent()
    }

    private func updateInteractivity() {
        // Only allow mouse events when recording (so user can click to change mode)
        if case .recording = hudState {
            self.ignoresMouseEvents = false
        } else {
            self.ignoresMouseEvents = true
        }
    }

    // MARK: - Public Methods

    /// Updates the HUD state and shows/hides accordingly
    /// - Parameter state: New HUD state
    public func setState(_ state: HUDState) {
        hudState = state
        updateContent()
        updateInteractivity()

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

    /// Updates the audio level for waveform visualization
    /// - Parameter level: Current audio level in dB
    public func updateAudioLevel(_ level: Float) {
        currentAudioLevel = level

        // Maintain rolling history for waveform
        levelHistory.append(level)
        if levelHistory.count > maxHistoryCount {
            levelHistory.removeFirst()
        }

        // Only update content if HUD is showing audio-related state
        switch hudState {
        case .preBuffering, .recording, .inactivityPrompt:
            updateContent()
        default:
            break
        }
    }

    /// Clears the audio level history (called when recording stops)
    public func clearAudioLevels() {
        currentAudioLevel = -120
        levelHistory.removeAll()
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
        let hostingView = NSHostingView(rootView: HUDContentView(
            state: hudState,
            audioLevel: currentAudioLevel,
            levelHistory: levelHistory,
            onModeSelected: onModeSelected
        ))
        self.contentView = hostingView

        // Adjust window size based on content
        let size = hostingView.fittingSize
        self.setContentSize(size)
    }
}

// MARK: - HUD Content View

struct HUDContentView: View {
    let state: FloatingHUDWindow.HUDState
    let audioLevel: Float
    let levelHistory: [Float]
    let onModeSelected: ((String) -> Void)?
    @State private var showingModeMenu = false

    var body: some View {
        VStack(spacing: 8) {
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
                        if case .recording(_, let availableModes) = state, !availableModes.isEmpty {
                            // Clickable mode selector
                            Menu {
                                ForEach(availableModes, id: \.self) { mode in
                                    Button(mode) {
                                        onModeSelected?(mode)
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(subtitle)
                                        .font(.caption)
                                    Image(systemName: "chevron.down")
                                        .font(.caption2)
                                }
                                .foregroundColor(.blue)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        } else {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()
            }

            // Show waveform during preBuffering, recording, and inactivityPrompt states
            if shouldShowWaveform {
                WaveformView(
                    levelHistory: levelHistory,
                    isActive: isRecordingState
                )
                .padding(.horizontal, 4)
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

    // Computed properties for waveform visibility
    private var shouldShowWaveform: Bool {
        switch state {
        case .preBuffering, .recording, .inactivityPrompt:
            return true
        default:
            return false
        }
    }

    private var isRecordingState: Bool {
        if case .recording = state {
            return true
        }
        return false
    }

    private var icon: Image {
        switch state {
        case .preBuffering:
            return Image(systemName: "mic.circle")         // NEW: Waiting
        case .recording:
            return Image(systemName: "waveform.circle.fill")
        case .inactivityPrompt:
            return Image(systemName: "waveform.circle")    // NEW: Paused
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
        case .preBuffering:
            return .gray                   // NEW: Gray waiting
        case .recording:
            return .red
        case .inactivityPrompt:
            return Color(red: 1.0, green: 0.65, blue: 0.0)  // NEW: Amber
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
        case .preBuffering:
            return .gray.opacity(0.2)              // NEW: Gray border
        case .recording:
            return .red.opacity(0.3)
        case .inactivityPrompt:
            return Color(red: 1.0, green: 0.65, blue: 0.0).opacity(0.3)  // NEW: Amber border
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
        case .preBuffering:
            return "Ready to record..."   // NEW
        case .recording:
            return "Listening..."
        case .inactivityPrompt:
            return "Still recording?"     // NEW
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
        case .preBuffering:
            return "Waiting for voice..."  // NEW
        case .recording(let profile, _):
            return profile
        case .inactivityPrompt:
            return "Release Fn to stop"    // NEW
        case .error(let message):
            return message
        default:
            return nil
        }
    }
}

// MARK: - Waveform View

struct WaveformView: View {
    let levelHistory: [Float]
    let isActive: Bool

    // Convert dB to normalized 0-1 range
    // Typical range: -60dB (silence) to 0dB (max)
    private func normalizedLevel(_ db: Float) -> CGFloat {
        let minDB: Float = -60
        let maxDB: Float = 0
        let clamped = max(minDB, min(maxDB, db))
        return CGFloat((clamped - minDB) / (maxDB - minDB))
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                // Show placeholder bars if no history yet
                let levels = levelHistory.isEmpty ? Array(repeating: Float(-60), count: 20) : levelHistory

                ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                    let normalized = normalizedLevel(level)
                    let barHeight = max(2, geometry.size.height * normalized)

                    RoundedRectangle(cornerRadius: 1)
                        .fill(barColor(for: level))
                        .frame(width: 3, height: barHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 24)
    }

    private func barColor(for level: Float) -> Color {
        if level > -20 {
            return .red                          // Loud/clipping
        } else if level > -40 {
            return isActive ? .green : .gray     // Normal speaking
        } else {
            return .gray.opacity(0.5)            // Quiet/silence
        }
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 20) {
        HUDContentView(
            state: .recording(profile: "Email", availableModes: ["Standard", "Email", "Code", "Chat"]),
            audioLevel: -35,
            levelHistory: [-50, -45, -40, -35, -30, -28, -35, -42, -50, -55, -45, -38, -32, -28, -25, -30, -38, -45, -50, -55],
            onModeSelected: { _ in }
        )
        HUDContentView(state: .processing, audioLevel: -60, levelHistory: [], onModeSelected: nil)
        HUDContentView(state: .success, audioLevel: -60, levelHistory: [], onModeSelected: nil)
        HUDContentView(state: .error(message: "Connection failed"), audioLevel: -60, levelHistory: [], onModeSelected: nil)
    }
    .padding(40)
    .background(Color.gray.opacity(0.1))
}
