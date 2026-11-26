import Foundation

/// Finds cameras and opens them with the first driver that claims each one.
public struct CameraConnector: Sendable {
    public let factories: [any CameraDriverFactory]

    /// Factories are tried in order. `GenericUVCDriverFactory` is added last and accepts any UVC camera.
    public init(factories: [any CameraDriverFactory]) {
        self.factories = factories + [GenericUVCDriverFactory()]
    }

    public func cameras() -> [USBDeviceInfo] {
        USBCameraDiscovery.cameras()
    }

    public func driverName(for device: USBDeviceInfo) -> String {
        factory(for: device).name
    }

    /// Picks a camera by serial number or part of its name. Without a query, a camera with its own driver wins.
    public func select(_ query: String?, from cameras: [USBDeviceInfo]? = nil) throws -> USBDeviceInfo {
        let cameras = cameras ?? self.cameras()
        guard let query, !query.isEmpty else {
            let preferred = cameras.first { !(factory(for: $0) is GenericUVCDriverFactory) } ?? cameras.first
            guard let preferred else { throw CameraError.deviceNotFound("no USB camera is attached") }
            return preferred
        }
        let match =
            cameras.first { $0.serial == query } ?? cameras.first { $0.name.localizedCaseInsensitiveContains(query) }
        guard let match else { throw CameraError.deviceNotFound("nothing matches \"\(query)\"") }
        return match
    }

    /// Opens the camera for control. The camera is not started and no interface is claimed.
    ///
    /// A driver probes every control with blocking USB requests, so the work runs on a dispatch queue.
    public func open(_ device: USBDeviceInfo, includeHostAudio: Bool = true) async throws -> CameraController {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        let transport = try USBControlTransport(device: device)
                        return try open(device, transport: transport, includeHostAudio: includeHostAudio)
                    })
            }
        }
    }

    public func open(
        _ device: USBDeviceInfo,
        transport: any ControlTransport,
        includeHostAudio: Bool = false
    ) throws -> CameraController {
        let driver = try factory(for: device).makeDriver(for: device, transport: transport)
        var extras: [any ControlSource] = []
        if includeHostAudio, let audio = HostAudioControls(device: device) { extras.append(audio) }
        return CameraController(driver: driver, extras: extras)
    }

    private func factory(for device: USBDeviceInfo) -> any CameraDriverFactory {
        factories.first { $0.matches(device) } ?? GenericUVCDriverFactory()
    }
}
