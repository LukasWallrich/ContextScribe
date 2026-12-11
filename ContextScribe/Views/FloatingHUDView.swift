import SwiftUI
import AppKit

// MARK: - HUD View Model

/// ViewModel to manage HUD state and avoid recreating NSHostingView on every update
final class HUDViewModel: ObservableObject {
    @Published var state: FloatingHUDWindow.HUDState = .hidden
    @Published var audioLevel: Float = -120
    @Published var levelHistory: [Float] = []

    var onModeSelected: ((String) -> Void)?
    var onCancelRequested: (() -> Void)?
    var onRetryRequested: (() -> Void)?
}

/// Floating HUD window that displays recording and processing status
public class FloatingHUDWindow: NSWindow {

    // MARK: - HUD States

    public enum HUDState: Equatable {
        case preBuffering              // NEW: Waiting for voice
        case recording(profile: String, availableModes: [String], partialText: String? = nil)
        case inactivityPrompt          // NEW: "Still recording?" prompt
        case transcribing              // Transcription phase
        case refining                  // Refinement phase
        case success
        case successWithWarning(message: String)
        case addedToBuffer(count: Int)              // Dictation appended to accumulation buffer
        case accumulationToggled(active: Bool, count: Int)  // Accumulation mode turned on/off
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
            case let (.recording(p1, m1, t1), .recording(p2, m2, t2)):
                return p1 == p2 && m1 == m2 && t1 == t2
            case (.inactivityPrompt, .inactivityPrompt):
                return true
            case (.transcribing, .transcribing):
                return true
            case (.refining, .refining):
                return true
            case (.success, .success):
                return true
            case let (.successWithWarning(m1), .successWithWarning(m2)):
                return m1 == m2
            case let (.addedToBuffer(c1), .addedToBuffer(c2)):
                return c1 == c2
            case let (.accumulationToggled(a1, c1), .accumulationToggled(a2, c2)):
                return a1 == a2 && c1 == c2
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

    private let viewModel = HUDViewModel()
    private var hostingView: NSHostingView<HUDContentView>?
    private var isPositionFixed = false

    // Bumped on every setState. A delayed auto-hide captures the value current when it was
    // scheduled and only fires if it still matches, so a newer state (e.g. a fresh recording)
    // can't be clobbered by a stale auto-hide from a previous state.
    private var stateGeneration = 0
    private let offsetFromCursor: CGFloat
    private let cursorPositionService: CursorPositionService
    public var onModeSelected: ((String) -> Void)? {
        didSet { viewModel.onModeSelected = onModeSelected }
    }
    public var onCancelRequested: (() -> Void)? {
        didSet { viewModel.onCancelRequested = onCancelRequested }
    }
    public var onRetryRequested: (() -> Void)? {
        didSet { viewModel.onRetryRequested = onRetryRequested }
    }

    // Audio level tracking for waveform visualization (managed by viewModel)
    private let maxHistoryCount = 60  // Increased to fill 300px width (approx 52 bars)

    // MARK: - Initialization

    public init(
        offsetFromCursor: CGFloat = AppConfig.UI.hudOffsetFromCursor,
        cursorPositionService: CursorPositionService = CursorPositionService()
    ) {
        self.offsetFromCursor = offsetFromCursor
        self.cursorPositionService = cursorPositionService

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
        self.level = .statusBar // Higher level to ensure it's above most windows
        self.collectionBehavior = [.canJoinAllSpaces, .stationary]

        // Create a single hosting view with the view model. Do not recreate this view on updates.
        let root = HUDContentView(viewModel: viewModel)
        let hosting = NSHostingView(rootView: root)
        self.hostingView = hosting
        self.contentView = hosting

        // Fix the window width so the view wraps text instead of resizing.
        // HUDContentView uses a fixed internal width; set an initial content size and do not change it on audio ticks.
        let fixedWidth: CGFloat = 300
        let initialHeight = hosting.fittingSize.height
        self.setContentSize(NSSize(width: fixedWidth, height: initialHeight))
    }

    private func updateInteractivity() {
        // Allow mouse events during recording, transcribing, refining (for mode selection and cancel button)
        // and error state (for retry button)
        switch viewModel.state {
        case .recording, .transcribing, .refining, .error:
            self.ignoresMouseEvents = false
        default:
            self.ignoresMouseEvents = true
        }
    }

    // MARK: - Public Methods

    /// Updates the HUD state and shows/hides accordingly
    /// - Parameter state: New HUD state
    public func setState(_ state: HUDState) {
        stateGeneration &+= 1
        let generation = stateGeneration
        let previousState = viewModel.state

        // Fresh waveform for each recording session (including pre-buffer)
        if isAudioState(state) && !isAudioState(previousState) {
            clearAudioLevels()
            isPositionFixed = false // Reset position lock for new session
        }

        // Update the view model and let SwiftUI perform efficient diffs
        viewModel.state = state
        updateInteractivity()

        // Only animate show/hide when visibility actually changes. Frequent partial-text
        // updates should not re-run the fade animation (that caused HUD flicker).
        let wasVisible = self.isVisible
        if state.shouldShow {
            if !wasVisible {
                show()
            }
        } else {
            if wasVisible {
                hide()
            }
            isPositionFixed = false // Reset when hidden
        }

        // Auto-hide success/error states after delay. Each closure only hides if no newer
        // setState has run since it was scheduled (see `stateGeneration`).
        if case .success = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self, self.stateGeneration == generation else { return }
                self.setState(.hidden)
            }
        } else if case .successWithWarning = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, self.stateGeneration == generation else { return }
                self.setState(.hidden)
            }
        } else if case .addedToBuffer = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, self.stateGeneration == generation else { return }
                self.setState(.hidden)
            }
        } else if case .accumulationToggled = state {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self, self.stateGeneration == generation else { return }
                self.setState(.hidden)
            }
        } else if case .error = state {
            // Longer timeout when retry is available to give users time to click
            let errorTimeout: TimeInterval = (onRetryRequested != nil) ? 5.0 : 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + errorTimeout) { [weak self] in
                guard let self = self, self.stateGeneration == generation else { return }
                self.setState(.hidden)
            }
        }
    }

    private func isAudioState(_ state: HUDState) -> Bool {
        switch state {
        case .preBuffering, .recording, .inactivityPrompt:
            return true
        default:
            return false
        }
    }

    /// Updates the audio level for waveform visualization
    /// - Parameter level: Current audio level in dB
    public func updateAudioLevel(_ level: Float) {
        // Update the view model so SwiftUI diffs only the changed parts.
        viewModel.audioLevel = level

        viewModel.levelHistory.append(level)
        if viewModel.levelHistory.count > maxHistoryCount {
            viewModel.levelHistory.removeFirst()
        }
    }

    /// Clears the audio level history (called when recording stops)
    public func clearAudioLevels() {
        viewModel.audioLevel = -120
        viewModel.levelHistory.removeAll()
    }

    /// Shows the HUD window
    private func show() {
        if !isPositionFixed {
            positionWindow()
            isPositionFixed = true
        }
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

    /// Positions the window using waterfall strategy:
    /// 1. Priority A: Near text cursor (if Accessibility permission granted and cursor detectable)
    /// 2. Priority B: Near mouse cursor (current behavior)
    /// 3. Priority C: Screen center-bottom (ultimate fallback)
    private func positionWindow() {
        var origin: CGPoint
        var referencePoint: CGPoint

        // Priority A: Try cursor position
        if let cursorPosition = cursorPositionService.getCursorPosition() {
            referencePoint = cursorPosition
            origin = CGPoint(
                x: cursorPosition.x + offsetFromCursor,
                y: cursorPosition.y - AppConfig.UI.cursorOffsetBelow
            )
        }
        // Priority B: Fall back to mouse
        else if let mousePosition = getMousePosition() {
            referencePoint = mousePosition
            origin = CGPoint(
                x: mousePosition.x + offsetFromCursor,
                y: mousePosition.y - offsetFromCursor
            )
        }
        // Priority C: Ultimate fallback - center bottom of screen
        else {
            referencePoint = getCenterBottomPosition()
            origin = referencePoint
        }

        // Adjust to keep window on screen
        origin = adjustOriginToFitScreen(origin, referencePoint: referencePoint)

        self.setFrameOrigin(origin)
    }

    /// Get mouse cursor position
    /// - Returns: Mouse position in screen coordinates, or nil if at (0,0)
    private func getMousePosition() -> CGPoint? {
        let mouseLocation = NSEvent.mouseLocation

        // Treat (0,0) as invalid - very rare but possible edge case
        if mouseLocation.x == 0 && mouseLocation.y == 0 {
            return nil
        }

        return mouseLocation
    }

    /// Get center-bottom position of main screen
    /// - Returns: Center bottom position for HUD
    private func getCenterBottomPosition() -> CGPoint {
        guard let screen = NSScreen.main else {
            // Absolute fallback if no screen found (shouldn't happen)
            return CGPoint(x: 400, y: 300)
        }

        let screenFrame = screen.visibleFrame
        let windowFrame = self.frame

        return CGPoint(
            x: screenFrame.midX - (windowFrame.width / 2),
            y: screenFrame.minY + 100  // 100px from bottom
        )
    }

    /// Adjusts origin to keep window on screen
    /// - Parameters:
    ///   - origin: Proposed origin point
    ///   - referencePoint: The point we're positioning relative to (for smart adjustment)
    /// - Returns: Adjusted origin that keeps window fully visible
    private func adjustOriginToFitScreen(
        _ origin: CGPoint,
        referencePoint: CGPoint
    ) -> CGPoint {
        guard let screen = NSScreen.main else {
            return origin
        }

        var adjusted = origin
        let screenFrame = screen.visibleFrame
        let windowFrame = self.frame

        // Adjust if too far right - flip to left of reference point
        if adjusted.x + windowFrame.width > screenFrame.maxX {
            adjusted.x = referencePoint.x - windowFrame.width - offsetFromCursor
        }

        // Adjust if too far down/below screen - flip to above reference point
        if adjusted.y - windowFrame.height < screenFrame.minY {
            adjusted.y = referencePoint.y + offsetFromCursor
        }

        // Ensure not off left edge
        adjusted.x = max(adjusted.x, screenFrame.minX)

        // Ensure not off top edge
        adjusted.y = min(adjusted.y, screenFrame.maxY)

        // Final bounds check - ensure window is fully on screen
        if adjusted.x + windowFrame.width > screenFrame.maxX {
            adjusted.x = screenFrame.maxX - windowFrame.width
        }

        if adjusted.y - windowFrame.height < screenFrame.minY {
            adjusted.y = screenFrame.minY + windowFrame.height
        }

        return adjusted
    }

    // Note: content view is created once in setupWindow and observes `viewModel`.
    // We intentionally avoid recreating the hosting view on updates to prevent flicker.
}

// MARK: - HUD Content View

struct HUDContentView: View {
    @ObservedObject var viewModel: HUDViewModel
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
                        if case .recording(_, let availableModes, _) = viewModel.state, !availableModes.isEmpty {
                            // Clickable mode selector
                            Menu {
                                ForEach(availableModes, id: \.self) { mode in
                                        Button(mode) {
                                            viewModel.onModeSelected?(mode)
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
                            .menuIndicator(.hidden)
                            .fixedSize()
                        } else {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                // Cancel button for recording and processing states
                if shouldShowCancelButton {
                    Button(action: {
                        viewModel.onCancelRequested?()
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }

                // Retry button for error states when audio was saved
                if shouldShowRetryButton {
                    Button(action: {
                        viewModel.onRetryRequested?()
                    }) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.title3)
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.plain)
                    .help("Retry")
                }
            }

            // Show waveform during preBuffering, recording, and inactivityPrompt states
            if shouldShowWaveform {
                VStack(spacing: 4) {
                    if case .recording(_, _, let partialText) = viewModel.state, let text = partialText, !text.isEmpty {
                        VStack {
                            Spacer(minLength: 0)
                            Text(text)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(height: 45, alignment: .bottom)
                        .clipped()
                        .padding(.horizontal, 4)
                    }

                    WaveformView(
                        levelHistory: viewModel.levelHistory,
                        isActive: isRecordingState,
                        isProcessing: isProcessingState,
                        processingColor: processingColor
                    )
                    .padding(.horizontal, 4)
                }
            }
        }
        .frame(width: 300)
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
        switch viewModel.state {
        case .preBuffering, .recording, .inactivityPrompt, .transcribing, .refining:
            return true
        default:
            return false
        }
    }

    private var isRecordingState: Bool {
        if case .recording = viewModel.state {
            return true
        }
        return false
    }

    private var isProcessingState: Bool {
        switch viewModel.state {
        case .transcribing, .refining:
            return true
        default:
            return false
        }
    }

    private var processingColor: Color {
        switch viewModel.state {
        case .transcribing:
            return .blue
        case .refining:
            return .purple
        default:
            return .blue
        }
    }

    private var shouldShowCancelButton: Bool {
        switch viewModel.state {
        case .recording, .transcribing, .refining:
            return true
        default:
            return false
        }
    }

    private var shouldShowRetryButton: Bool {
        if case .error = viewModel.state {
            return viewModel.onRetryRequested != nil
        }
        return false
    }

    private var icon: Image {
        switch viewModel.state {
        case .preBuffering:
            return Image(systemName: "mic.circle")         // NEW: Waiting
        case .recording:
            return Image(systemName: "waveform.circle.fill")
        case .inactivityPrompt:
            return Image(systemName: "waveform.circle")    // NEW: Paused
        case .transcribing:
            return Image(systemName: "waveform.and.mic")
        case .refining:
            return Image(systemName: "sparkles")
        case .success:
            return Image(systemName: "checkmark.circle.fill")
        case .successWithWarning:
            return Image(systemName: "exclamationmark.triangle.fill")
        case .addedToBuffer:
            return Image(systemName: "tray.and.arrow.down.fill")
        case .accumulationToggled(let active, _):
            return Image(systemName: active ? "tray.full.fill" : "tray")
        case .error:
            return Image(systemName: "exclamationmark.circle.fill")
        case .hidden:
            return Image(systemName: "circle")
        }
    }

    private var iconColor: Color {
        switch viewModel.state {
        case .preBuffering:
            return .gray                   // NEW: Gray waiting
        case .recording:
            return .red
        case .inactivityPrompt:
            return Color(red: 1.0, green: 0.65, blue: 0.0)  // NEW: Amber
        case .transcribing:
            return .blue
        case .refining:
            return .purple
        case .success:
            return .green
        case .successWithWarning:
            return .orange
        case .addedToBuffer, .accumulationToggled:
            return .blue
        case .error:
            return .red
        case .hidden:
            return .gray
        }
    }

    private var borderColor: Color {
        switch viewModel.state {
        case .preBuffering:
            return .gray.opacity(0.2)              // NEW: Gray border
        case .recording:
            return .red.opacity(0.3)
        case .inactivityPrompt:
            return Color(red: 1.0, green: 0.65, blue: 0.0).opacity(0.3)  // NEW: Amber border
        case .transcribing:
            return .blue.opacity(0.3)
        case .refining:
            return .purple.opacity(0.3)
        case .success:
            return .green.opacity(0.3)
        case .successWithWarning:
            return .orange.opacity(0.3)
        case .addedToBuffer, .accumulationToggled:
            return .blue.opacity(0.3)
        case .error:
            return .red.opacity(0.3)
        case .hidden:
            return .clear
        }
    }

    private var title: String {
        switch viewModel.state {
        case .preBuffering:
            return "Ready to record..."   // NEW
        case .recording:
            return "Listening..."
        case .inactivityPrompt:
            return "Still recording?"     // NEW
        case .transcribing:
            return "Transcribing..."
        case .refining:
            return "Refining..."
        case .success:
            return "Done"
        case .successWithWarning:
            return "Done (with warning)"
        case .addedToBuffer:
            return "Added to buffer"
        case .accumulationToggled(let active, _):
            return active ? "Accumulating" : "Accumulation off"
        case .error:
            return "Error"
        case .hidden:
            return ""
        }
    }

    private var subtitle: String? {
        switch viewModel.state {
        case .preBuffering:
            return "Waiting for voice..."  // NEW
        case .recording(let profile, _, _):
            return profile
        case .inactivityPrompt:
            return "Release or double-tap hotkey to stop"
        case .transcribing:
            return "Converting speech to text"
        case .refining:
            return "Polishing output"
        case .success:
            return nil
        case .successWithWarning(let message):
            return message
        case .addedToBuffer(let count):
            return count == 1 ? "1 note" : "\(count) notes"
        case .accumulationToggled(_, let count):
            guard count > 0 else { return nil }
            return count == 1 ? "1 note in buffer" : "\(count) notes in buffer"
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
    let isProcessing: Bool
    var processingColor: Color = .blue

    // Convert dB to normalized 0-1 range
    // Typical range: -60dB (silence) to 0dB (max)
    private func normalizedLevel(_ db: Float) -> CGFloat {
        let minDB: Float = -60
        let maxDB: Float = 0
        let clamped = max(minDB, min(maxDB, db))
        return CGFloat((clamped - minDB) / (maxDB - minDB))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isProcessing)) { timeline in
            GeometryReader { geometry in
                let barWidth: CGFloat = 3
                let spacing: CGFloat = 2
                let totalBarWidth = barWidth + spacing
                let maxBars = Int(geometry.size.width / totalBarWidth)
                let phase = isProcessing ? wavePhase(from: timeline.date) : 0

                HStack(spacing: spacing) {
                    if isProcessing {
                        // Animated traveling wave during processing
                        ForEach(0..<maxBars, id: \.self) { index in
                            let waveHeight = processingBarHeight(
                                barIndex: index, totalBars: maxBars,
                                phase: phase, maxHeight: geometry.size.height
                            )
                            RoundedRectangle(cornerRadius: 1)
                                .fill(processingColor.opacity(0.5 + 0.5 * (waveHeight / geometry.size.height)))
                                .frame(width: barWidth, height: waveHeight)
                        }
                    } else {
                        let levels = processedLevels(from: levelHistory, maxCount: maxBars)
                        ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                            let normalized = normalizedLevel(level)
                            let barHeight = max(2, geometry.size.height * normalized)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(barColor(forNormalizedLevel: normalized))
                                .frame(width: barWidth, height: barHeight)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(height: 24)
    }

    private func wavePhase(from date: Date) -> CGFloat {
        let period: Double = 2.0
        let elapsed = date.timeIntervalSinceReferenceDate
        return CGFloat(elapsed.truncatingRemainder(dividingBy: period) / period) * 2 * .pi
    }

    /// Compute bar height for the processing wave animation.
    /// Uses two overlapping sine waves for an organic look.
    private func processingBarHeight(barIndex: Int, totalBars: Int, phase: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let position = CGFloat(barIndex) / CGFloat(max(1, totalBars - 1))
        let wave1 = sin(position * 2 * .pi + phase)
        let wave2 = sin(position * 3 * .pi + phase * 1.3) * 0.5
        let combined = (wave1 + wave2) / 1.5 // normalize to roughly -1...1
        let normalized = (combined + 1) / 2  // map to 0...1
        let minHeight: CGFloat = 3
        return minHeight + (maxHeight - minHeight) * normalized
    }

    private func processedLevels(from history: [Float], maxCount: Int) -> [Float] {
        if history.count >= maxCount {
            return Array(history.suffix(maxCount))
        } else {
            // Pad with silence at the end to fill the width
            let paddingNeeded = max(0, maxCount - history.count)
            return history + Array(repeating: Float(-60), count: paddingNeeded)
        }
    }

    private func barColor(forNormalizedLevel normalized: CGFloat) -> Color {
        // Keep inactive states subdued
        if !isActive {
            return Color.gray.opacity(0.4 + 0.3 * Double(normalized))
        }

        // Treat very quiet values as idle
        if normalized < 0.12 {
            return Color.gray.opacity(0.5)
        }

        // Start color ramp once we get into speaking range (-45dB and above)
        let rampStart: CGFloat = 0.25
        let rampProgress = max(0, min(1, (normalized - rampStart) / (1 - rampStart)))

        // Ease the ramp so red appears only at higher peaks
        let adjusted = pow(Double(rampProgress), 1.35)

        // Hue from green (0.33) through yellow to red (0.0)
        let hue = 0.33 - (0.33 * Double(adjusted))
        let brightness = 0.85 + 0.1 * Double(1 - adjusted)
        return Color(hue: hue, saturation: 0.9, brightness: brightness)
    }
}

// MARK: - Preview

// Simple previews using HUDViewModel
#Preview {
    VStack(spacing: 20) {
        HUDContentView(viewModel: {
            let vm = HUDViewModel()
            vm.state = .recording(profile: "Email", availableModes: ["Standard", "Email", "Code", "Chat"], partialText: "I am writing an email to...")
            vm.audioLevel = -35
            vm.levelHistory = [-50, -45, -40, -35, -30, -28, -35, -42, -50, -55, -45, -38, -32, -28, -25, -30, -38, -45, -50, -55]
            return vm
        }())

        HUDContentView(viewModel: {
            let vm = HUDViewModel()
            vm.state = .transcribing
            return vm
        }())

        HUDContentView(viewModel: {
            let vm = HUDViewModel()
            vm.state = .success
            return vm
        }())
    }
    .padding(40)
    .background(Color.gray.opacity(0.1))
}
