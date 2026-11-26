import Foundation

public struct DeviceInfo: Sendable, Equatable, Codable {
    public var model: String
    public var driver: String
    public var vendorID: UInt16
    public var productID: UInt16
    public var serial: String?
    public var firmware: String?
    public var linkSpeed: USBLinkSpeed?

    public init(
        device: USBDeviceInfo,
        model: String? = nil,
        driver: String,
        serial: String? = nil,
        firmware: String? = nil
    ) {
        self.model = model ?? device.name
        self.driver = driver
        vendorID = device.vendorID
        productID = device.productID
        self.serial = device.serial ?? serial
        self.firmware = firmware
        linkSpeed = device.speed
    }

    /// Key for this camera's presets and sticky settings. Cameras without a serial number share one per model.
    public var storageKey: String {
        serial ?? USBDeviceInfo.hex4(vendorID) + ":" + USBDeviceInfo.hex4(productID)
    }
}

/// Something that offers controls: a camera driver, or the Mac's own audio settings for the camera's microphone.
public protocol ControlSource: Actor {
    nonisolated var controls: [ControlDescriptor] { get }
    /// Controls the source cannot report right now are left out of the result.
    func read(_ ids: Set<ControlID>) async throws -> CameraSettings
    /// Writes one control, waits for it to settle and returns the value read back.
    func write(_ id: ControlID, _ value: ControlValue) async throws -> ControlValue
}

public protocol CameraDriver: ControlSource {
    nonisolated var info: DeviceInfo { get }
}

public protocol CameraDriverFactory: Sendable {
    var name: String { get }
    /// Decides from registry data alone, so listing cameras sends nothing to them.
    func matches(_ device: USBDeviceInfo) -> Bool
    /// Blocks while it probes the camera. `CameraConnector` calls it off the caller's executor.
    func makeDriver(for device: USBDeviceInfo, transport: any ControlTransport) throws -> any CameraDriver
}

/// How a driver waits for the camera. Tests swap in a clock that does not sleep.
public struct SettleClock: Sendable {
    public var sleep: @Sendable (Duration) -> Void

    public init(sleep: @escaping @Sendable (Duration) -> Void) { self.sleep = sleep }

    /// Blocks the calling thread. Drivers run on their own queue, so this holds up nothing else
    /// and keeps a write and its readback together.
    public static let blocking = SettleClock { duration in
        let (seconds, attoseconds) = duration.components
        Thread.sleep(forTimeInterval: Double(seconds) + Double(attoseconds) / 1e18)
    }

    public static let instant = SettleClock { _ in }
}

/// Exposes the standard controls of any UVC camera.
public actor GenericUVCDriver: CameraDriver {
    public nonisolated let info: DeviceInfo
    public nonisolated let controls: [ControlDescriptor]
    private let standard: UVCStandardControls
    private let queue = DispatchSerialQueue(label: "camerakit.driver.generic")

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(device: USBDeviceInfo, transport: any ControlTransport) {
        standard = UVCStandardControls(transport: transport)
        controls = standard.descriptors
        info = DeviceInfo(device: device, driver: GenericUVCDriverFactory.driverName)
    }

    public func read(_ ids: Set<ControlID>) throws -> CameraSettings {
        var settings: CameraSettings = [:]
        for id in ids where standard.handles(id) {
            settings[id] = try? standard.read(id)
        }
        return settings
    }

    public func write(_ id: ControlID, _ value: ControlValue) throws -> ControlValue {
        try standard.write(id, value)
    }
}

public struct GenericUVCDriverFactory: CameraDriverFactory {
    static let driverName = "Generic UVC"

    public init() {}

    public var name: String { Self.driverName }
    public func matches(_ device: USBDeviceInfo) -> Bool { true }

    public func makeDriver(for device: USBDeviceInfo, transport: any ControlTransport) throws -> any CameraDriver {
        GenericUVCDriver(device: device, transport: transport)
    }
}
