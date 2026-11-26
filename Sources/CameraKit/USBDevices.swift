import Foundation
import IOKit

/// The speed of the USB link the camera negotiated.
public struct USBLinkSpeed: Sendable, Codable, Hashable {
    public let bitsPerSecond: Int

    public init(bitsPerSecond: Int) { self.bitsPerSecond = bitsPerSecond }

    public static let high = USBLinkSpeed(bitsPerSecond: 480_000_000)
    public static let superSpeed = USBLinkSpeed(bitsPerSecond: 5_000_000_000)

    public var title: String {
        switch bitsPerSecond {
        case ..<12_000_000: "USB 1.1 (1.5 Mb/s)"
        case ..<480_000_000: "USB 1.1 (12 Mb/s)"
        case ..<5_000_000_000: "USB 2 (480 Mb/s)"
        default: "USB 3 (\(bitsPerSecond / 1_000_000_000) Gb/s)"
        }
    }

}

/// A USB camera as the IORegistry describes it. Reading this sends nothing to the device.
public struct USBDeviceInfo: Sendable, Hashable, Identifiable {
    public let registryID: UInt64
    public let vendorID: UInt16
    public let productID: UInt16
    public let name: String
    public let serial: String?
    public let locationID: UInt32
    public let speed: USBLinkSpeed?
    public let releaseNumber: UInt16

    public init(
        registryID: UInt64,
        vendorID: UInt16,
        productID: UInt16,
        name: String,
        serial: String? = nil,
        locationID: UInt32 = 0,
        speed: USBLinkSpeed? = nil,
        releaseNumber: UInt16 = 0
    ) {
        self.registryID = registryID
        self.vendorID = vendorID
        self.productID = productID
        self.name = name
        self.serial = serial
        self.locationID = locationID
        self.speed = speed
        self.releaseNumber = releaseNumber
    }

    public var id: UInt64 { registryID }

    public var usbID: String { Self.hex4(vendorID) + ":" + Self.hex4(productID) }

    static func hex4(_ value: UInt16) -> String {
        let text = String(value, radix: 16)
        return String(repeating: "0", count: 4 - text.count) + text
    }
}

public enum USBCameraDiscovery {
    /// Every attached USB device with a video control interface.
    public static func cameras() -> [USBDeviceInfo] {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("IOUSBHostInterface")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var found: [UInt64: USBDeviceInfo] = [:]
        while case let interface = IOIteratorNext(iterator), interface != 0 {
            defer { IOObjectRelease(interface) }
            guard number(interface, "bInterfaceClass") == 0x0E, number(interface, "bInterfaceSubClass") == 0x01
            else { continue }
            var device: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(interface, kIOServicePlane, &device) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(device) }
            if let info = deviceInfo(device) { found[info.registryID] = info }
        }
        return found.values.sorted { ($0.name, $0.locationID) < ($1.name, $1.locationID) }
    }

    /// Yields whenever a USB video interface appears or goes away. Call `cameras()` again on each event.
    public static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let watcher = HotplugWatcher { continuation.yield() }
            continuation.onTermination = { _ in watcher.stop() }
        }
    }

    private static func deviceInfo(_ device: io_registry_entry_t) -> USBDeviceInfo? {
        guard let vendor = number(device, "idVendor"), let product = number(device, "idProduct") else { return nil }
        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(device, &registryID) == KERN_SUCCESS else { return nil }
        let name = string(device, "USB Product Name") ?? string(device, "kUSBProductString") ?? "USB camera"
        let serial = string(device, "USB Serial Number") ?? string(device, "kUSBSerialNumberString")
        let speed = number(device, "UsbLinkSpeed").map(USBLinkSpeed.init(bitsPerSecond:))
        return USBDeviceInfo(
            registryID: registryID,
            vendorID: UInt16(truncatingIfNeeded: vendor),
            productID: UInt16(truncatingIfNeeded: product),
            name: name,
            serial: serial?.isEmpty == false ? serial : nil,
            locationID: UInt32(truncatingIfNeeded: number(device, "locationID") ?? 0),
            speed: speed,
            releaseNumber: UInt16(truncatingIfNeeded: number(device, "bcdDevice") ?? 0)
        )
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> AnyObject? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        (property(entry, key) as? NSNumber)?.intValue
    }

    private static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
        property(entry, key) as? String
    }
}

/// Owns the IOKit notification port behind `USBCameraDiscovery.changes()`.
private final class HotplugWatcher: @unchecked Sendable {
    private let port: IONotificationPortRef
    private let queue = DispatchQueue(label: "camerakit.hotplug")
    private let onChange: @Sendable () -> Void
    private var iterators: [io_iterator_t] = []

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, queue)
        queue.sync {
            for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(
                    port,
                    kind,
                    IOServiceMatching("IOUSBHostInterface"),
                    { context, iterator in
                        guard let context else { return }
                        let watcher = Unmanaged<HotplugWatcher>.fromOpaque(context).takeUnretainedValue()
                        HotplugWatcher.drain(iterator)
                        watcher.onChange()
                    },
                    Unmanaged.passUnretained(self).toOpaque(),
                    &iterator
                )
                guard status == KERN_SUCCESS else { continue }
                // The notification only arms once the iterator has been emptied.
                Self.drain(iterator)
                iterators.append(iterator)
            }
        }
    }

    func stop() {
        queue.sync {
            for iterator in iterators { IOObjectRelease(iterator) }
            iterators = []
            IONotificationPortDestroy(port)
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }
}
