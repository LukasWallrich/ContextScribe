import Foundation
import CoreAudio

/// Represents an available audio input device
public struct AudioInputDevice: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let isDefault: Bool
}

/// Monitors audio input devices and reports changes
public final class AudioInputDeviceMonitor {

    // MARK: - Properties

    public var onChange: (([AudioInputDevice], String?) -> Void)?

    private var lastDevices: [AudioInputDevice] = []
    private var lastDefaultID: String?
    private var deviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultListenerBlock: AudioObjectPropertyListenerBlock?

    // MARK: - Initialization

    public init() {
        setupListeners()
    }

    deinit {
        stopMonitoring()
    }

    // MARK: - Public Methods

    /// Refreshes the device list and notifies if changed
    public func refresh() {
        let (devices, defaultID) = enumerateDevices()

        if devices != lastDevices || defaultID != lastDefaultID {
            lastDevices = devices
            lastDefaultID = defaultID
            DispatchQueue.main.async { [weak self, devices, defaultID] in
                self?.onChange?(devices, defaultID)
            }
        }
    }

    /// Stops monitoring for device changes
    public func stopMonitoring() {
        // Remove device list listener
        if deviceListenerBlock != nil {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                DispatchQueue.main,
                deviceListenerBlock!
            )
            deviceListenerBlock = nil
        }

        // Remove default device listener
        if defaultListenerBlock != nil {
            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddress,
                DispatchQueue.main,
                defaultListenerBlock!
            )
            defaultListenerBlock = nil
        }
    }

    // MARK: - Private Methods

    private func setupListeners() {
        // Listen for device list changes
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        deviceListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refresh()
            }
        }

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            DispatchQueue.main,
            deviceListenerBlock!
        )

        // Listen for default device changes
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        defaultListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refresh()
            }
        }

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            DispatchQueue.main,
            defaultListenerBlock!
        )
    }

    private func enumerateDevices() -> ([AudioInputDevice], String?) {
        // Get all device IDs
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize
        ) == noErr else {
            return ([], nil)
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)

        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize, &deviceIDs
        ) == noErr else {
            return ([], nil)
        }

        // Get default input device
        let defaultID = getDefaultInputDeviceUID()

        // Filter to input devices and build model
        var devices: [AudioInputDevice] = []
        for deviceID in deviceIDs {
            if hasInputChannels(deviceID),
               let uid = getDeviceUID(deviceID),
               let name = getDeviceName(deviceID) {
                devices.append(AudioInputDevice(
                    id: uid,
                    name: name,
                    isDefault: uid == defaultID
                ))
            }
        }

        return (devices, defaultID)
    }

    private func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        let bufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferListPointer) == noErr else {
            return false
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        let totalChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0
    }

    private func getDeviceUID(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var uid: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)

        let error = withUnsafeMutablePointer(to: &uid) { uidPointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, uidPointer)
        }

        guard error == noErr, let uid else {
            return nil
        }

        return uid as String
    }

    private func getDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var name: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)

        let error = withUnsafeMutablePointer(to: &name) { namePointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, namePointer)
        }

        guard error == noErr, let name else {
            return nil
        }

        return name as String
    }

    private func getDefaultInputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID: AudioDeviceID = 0
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &dataSize, &deviceID
        ) == noErr else {
            return nil
        }

        return getDeviceUID(deviceID)
    }
}
