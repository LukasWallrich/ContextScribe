import Foundation
import AVFoundation
import CoreAudio

/// Represents an available audio input device
public struct AudioInputDevice: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let isDefault: Bool
}

/// Monitors audio input devices and default input changes
public final class AudioInputDeviceMonitor {
    public var onChange: (([AudioInputDevice], String?) -> Void)?

    private var defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var observers: [NSObjectProtocol] = []

    // Track previous state to avoid spurious onChange calls
    private var lastDevices: [AudioInputDevice] = []
    private var lastDefaultID: String?

    public init() {
        startMonitoring()
    }

    deinit {
        stopMonitoring()
    }

    /// Refreshes the device list immediately
    public func refresh() {
        let defaultID = Self.systemDefaultInputUID()
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInMicrophone, .externalUnknown],
            mediaType: .audio,
            position: .unspecified
        )
        let audioDevices = discoverySession.devices
            .map { device in
                AudioInputDevice(
                    id: device.uniqueID,
                    name: device.localizedName,
                    isDefault: device.uniqueID == defaultID
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault {
                    return lhs.isDefault
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        // Only call onChange if something actually changed
        let devicesChanged = audioDevices != lastDevices
        let defaultChanged = defaultID != lastDefaultID

        if devicesChanged || defaultChanged {
            lastDevices = audioDevices
            lastDefaultID = defaultID

            DispatchQueue.main.async { [weak self, audioDevices, defaultID] in
                self?.onChange?(audioDevices, defaultID)
            }
        }
    }

    /// Starts listening for device and default changes
    private func startMonitoring() {
        let center = NotificationCenter.default

        let connected = center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let device = notification.object as? AVCaptureDevice,
                  device.hasMediaType(.audio) else { return }
            self?.refresh()
        }

        let disconnected = center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let device = notification.object as? AVCaptureDevice,
                  device.hasMediaType(.audio) else { return }
            self?.refresh()
        }

        observers.append(contentsOf: [connected, disconnected])

        // Observe changes to the system default input device
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refresh()
        }
        defaultInputListener = listener
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultInputAddress,
            DispatchQueue.main,
            listener
        )

        refresh()
    }

    /// Stops listening for changes
    private func stopMonitoring() {
        let center = NotificationCenter.default
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()

        if let listener = defaultInputListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultInputAddress,
                DispatchQueue.main,
                listener
            )
            defaultInputListener = nil
        }
    }

    private static func systemDefaultInputUID() -> String? {
        AVCaptureDevice.default(for: .audio)?.uniqueID
    }
}
