import CoreMediaIO
import Foundation

/// Reports whether any app is using the camera's video. Reading this does not start the camera.
public struct StreamMonitor: Sendable {
    private let deviceID: CMIODeviceID

    public init?(device: USBDeviceInfo) {
        let candidates = Self.allDevices().map { id in
            (
                id: id,
                uid: Self.string(id, kCMIODevicePropertyDeviceUID) ?? "",
                model: Self.string(id, kCMIODevicePropertyModelUID) ?? ""
            )
        }
        guard let match = CameraIdentity.bestMatch(for: device, in: candidates, uniqueID: \.uid, modelID: \.model)
        else { return nil }
        deviceID = match.id
    }

    public var isRunning: Bool { Self.isRunning(deviceID) }

    /// Yields the current state, then every change.
    public func updates() -> AsyncStream<Bool> {
        let deviceID = deviceID
        // Every change is kept. A stop between two starts means a new stream, which a consumer must not miss.
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let listener = Listener(deviceID: deviceID) { continuation.yield(Self.isRunning(deviceID)) }
            continuation.yield(Self.isRunning(deviceID))
            continuation.onTermination = { _ in listener.stop() }
        }
    }

    private final class Listener: @unchecked Sendable {
        private let deviceID: CMIODeviceID
        private let queue = DispatchQueue(label: "camerakit.stream-monitor")
        private let block: CMIOObjectPropertyListenerBlock

        init(deviceID: CMIODeviceID, onChange: @escaping @Sendable () -> Void) {
            self.deviceID = deviceID
            block = { _, _ in onChange() }
            var address = StreamMonitor.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectAddPropertyListenerBlock(deviceID, &address, queue, block)
        }

        func stop() {
            var address = StreamMonitor.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectRemovePropertyListenerBlock(deviceID, &address, queue, block)
        }
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func isRunning(_ deviceID: CMIODeviceID) -> Bool {
        var address = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var running: UInt32 = 0
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        let status = CMIOObjectGetPropertyData(deviceID, &address, 0, nil, size, &used, &running)
        return status == 0 && running != 0
    }

    private static func allDevices() -> [CMIODeviceID] {
        var address = address(kCMIOHardwarePropertyDevices)
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return [] }
        return Array(devices.prefix(Int(used) / MemoryLayout<CMIODeviceID>.size))
    }

    private static func string(_ deviceID: CMIODeviceID, _ selector: Int) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(deviceID, &address, 0, nil, size, &used, &value) == 0 else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
