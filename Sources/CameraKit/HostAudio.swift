import CoreAudio
import Foundation

/// Input volume and mute for the camera's microphone. These are settings on the Mac, stored by CoreAudio.
public actor HostAudioControls: ControlSource {
    public nonisolated let controls: [ControlDescriptor]
    private let deviceID: AudioDeviceID
    private let volumeElement: AudioObjectPropertyElement?
    private let muteElement: AudioObjectPropertyElement?

    /// Returns nil when the camera has no microphone the Mac can see.
    public init?(device: USBDeviceInfo) {
        guard let deviceID = Self.inputDevice(for: device) else { return nil }
        self.deviceID = deviceID
        volumeElement = Self.settableElement(deviceID, kAudioDevicePropertyVolumeScalar)
        muteElement = Self.settableElement(deviceID, kAudioDevicePropertyMute)

        var controls: [ControlDescriptor] = []
        if muteElement != nil {
            controls.append(
                ControlDescriptor(id: .audioMute, title: "Mute microphone", group: .audio, kind: .toggle, stage: .audio)
            )
        }
        if volumeElement != nil {
            controls.append(
                ControlDescriptor(
                    id: .audioInputVolume,
                    title: "Input volume",
                    group: .audio,
                    kind: .range(min: 0, max: 1, step: 0.01),
                    stage: .audio
                )
            )
        }
        guard !controls.isEmpty else { return nil }
        self.controls = controls
    }

    public func read(_ ids: Set<ControlID>) throws -> CameraSettings {
        var settings: CameraSettings = [:]
        if ids.contains(.audioInputVolume), let volumeElement,
            let volume: Float32 = Self.value(deviceID, kAudioDevicePropertyVolumeScalar, volumeElement)
        {
            settings[.audioInputVolume] = .number((Double(volume) * 100).rounded() / 100)
        }
        if ids.contains(.audioMute), let muteElement,
            let muted: UInt32 = Self.value(deviceID, kAudioDevicePropertyMute, muteElement)
        {
            settings[.audioMute] = .bool(muted != 0)
        }
        return settings
    }

    public func write(_ id: ControlID, _ value: ControlValue) throws -> ControlValue {
        switch (id, value) {
        case (.audioInputVolume, .number(let volume)):
            guard let volumeElement else { throw CameraError.unknownControl(id) }
            try Self.set(deviceID, kAudioDevicePropertyVolumeScalar, volumeElement, Float32(volume), id: id)
        case (.audioMute, .bool(let muted)):
            guard let muteElement else { throw CameraError.unknownControl(id) }
            try Self.set(deviceID, kAudioDevicePropertyMute, muteElement, UInt32(muted ? 1 : 0), id: id)
        default:
            throw CameraError.unknownControl(id)
        }
        guard let readback = try read([id])[id] else { throw CameraError.notApplied(id, detail: "no value read back") }
        return readback
    }

    /// The name CoreAudio gives the camera's microphone, for capture tools.
    public nonisolated var deviceUID: String? {
        Self.string(deviceID, kAudioDevicePropertyDeviceUID)
    }

    /// True when the pair identifies the microphone of the given USB device.
    static func matches(modelUID: String, name: String, device: USBDeviceInfo) -> Bool {
        let usbID = (USBDeviceInfo.hex4(device.vendorID) + ":" + USBDeviceInfo.hex4(device.productID)).uppercased()
        return modelUID.uppercased().contains(usbID) || name == device.name
    }

    private static func inputDevice(for device: USBDeviceInfo) -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal, element: 0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return nil }

        return devices.first { candidate in
            guard hasInput(candidate) else { return false }
            let transport: UInt32? = value(
                candidate, kAudioDevicePropertyTransportType, 0, scope: kAudioObjectPropertyScopeGlobal)
            guard transport == kAudioDeviceTransportTypeUSB else { return false }
            return matches(
                modelUID: string(candidate, kAudioDevicePropertyModelUID) ?? "",
                name: string(candidate, kAudioObjectPropertyName) ?? "",
                device: device
            )
        }
    }

    private static func hasInput(_ deviceID: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput, element: 0)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Devices expose volume and mute on the main element or per channel. Channel 1 covers a mono microphone.
    private static func settableElement(
        _ deviceID: AudioDeviceID,
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectPropertyElement? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = address(selector, scope: kAudioDevicePropertyScopeInput, element: element)
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &address),
                AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue
            {
                return element
            }
        }
        return nil
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func value<Value: BitwiseCopyable>(
        _ deviceID: AudioDeviceID,
        _ selector: AudioObjectPropertySelector,
        _ element: AudioObjectPropertyElement,
        scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeInput
    ) -> Value? {
        var address = address(selector, scope: scope, element: element)
        var size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buffer -> Value? in
            guard let pointer = buffer.baseAddress else { return nil }
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, pointer) == noErr,
                size == UInt32(MemoryLayout<Value>.size)
            else { return nil }
            return pointer.pointee
        }
    }

    private static func set<Value: BitwiseCopyable>(
        _ deviceID: AudioDeviceID,
        _ selector: AudioObjectPropertySelector,
        _ element: AudioObjectPropertyElement,
        _ value: Value,
        id: ControlID
    ) throws {
        var address = address(selector, scope: kAudioDevicePropertyScopeInput, element: element)
        var value = value
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value)
        guard status == noErr else { throw CameraError.notApplied(id, detail: "CoreAudio error \(status)") }
    }

    private static func string(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector, scope: kAudioObjectPropertyScopeGlobal, element: 0)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
