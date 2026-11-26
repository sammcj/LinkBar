import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

/// Control requests on the USB default pipe.
///
/// The device is never opened and no interface is claimed, so the system UVC driver keeps streaming
/// while these requests run beside it.
public final class USBControlTransport: ControlTransport, @unchecked Sendable {
    private typealias DeviceInterface = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface182>?>

    public let topology: UVCTopology
    private let device: DeviceInterface
    private let lock = NSLock()
    private let timeoutMilliseconds: UInt32 = 1000

    public init(device info: USBDeviceInfo) throws {
        let device = try Self.openInterface(registryID: info.registryID, name: info.name)
        do {
            topology = try UVCTopology(configurationDescriptor: Self.configurationDescriptor(device))
        } catch {
            _ = device.pointee?.pointee.Release(device)
            throw error
        }
        self.device = device
    }

    deinit {
        _ = device.pointee?.pointee.Release(device)
    }

    public func get(_ request: UVCRequest, _ address: ControlAddress, length: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: length)
        let received = try send(direction: 0xA1, request: request, address: address, buffer: &buffer)
        return Array(buffer.prefix(received))
    }

    public func set(_ address: ControlAddress, _ bytes: [UInt8]) throws {
        var buffer = bytes
        _ = try send(direction: 0x21, request: .setCur, address: address, buffer: &buffer)
    }

    private func send(
        direction: UInt8,
        request: UVCRequest,
        address: ControlAddress,
        buffer: inout [UInt8]
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let interface = device.pointee?.pointee else { throw CameraError.deviceNotFound("interface released") }

        var transferred: UInt32 = 0
        let status = buffer.withUnsafeMutableBytes { bytes -> IOReturn in
            var packet = IOUSBDevRequestTO(
                bmRequestType: direction,
                bRequest: request.rawValue,
                wValue: UInt16(address.selector) << 8,
                wIndex: UInt16(address.unit) << 8 | UInt16(topology.controlInterface),
                wLength: UInt16(bytes.count),
                pData: bytes.baseAddress,
                wLenDone: 0,
                noDataTimeout: timeoutMilliseconds,
                completionTimeout: timeoutMilliseconds
            )
            let status = interface.DeviceRequestTO(device, &packet)
            transferred = packet.wLenDone
            return status
        }
        guard status == kIOReturnSuccess else { throw CameraError.requestFailed(address, code: status) }
        return Int(transferred)
    }

    private static func openInterface(registryID: UInt64, name: String) throws -> DeviceInterface {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
        guard service != 0 else { throw CameraError.deviceNotFound(name) }
        defer { IOObjectRelease(service) }

        // IOUSBLib.h declares these as macros, which Swift does not import.
        let userClientType = uuid(
            0x9d, 0xc7, 0xb7, 0x80, 0x9e, 0xc0, 0x11, 0xd4, 0xa5, 0x4f, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)
        let plugInType = uuid(
            0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4, 0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f)
        let deviceInterface182 = uuid(
            0x15, 0x2f, 0xc4, 0x96, 0x48, 0x91, 0x11, 0xd5, 0x9d, 0x52, 0x00, 0x0a, 0x27, 0x80, 0x1e, 0x86)

        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let created = IOCreatePlugInInterfaceForService(service, userClientType, plugInType, &plugIn, &score)
        guard created == KERN_SUCCESS, let plugIn, let plugInInterface = plugIn.pointee?.pointee else {
            throw CameraError.deviceNotFound("\(name): no USB plug-in (\(CameraError.hex(created)))")
        }
        defer { _ = plugInInterface.Release(plugIn) }

        var interface: UnsafeMutableRawPointer?
        _ = plugInInterface.QueryInterface(plugIn, CFUUIDGetUUIDBytes(deviceInterface182), &interface)
        guard let interface else { throw CameraError.deviceNotFound("\(name): no USB device interface") }
        return interface.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface182>?.self)
    }

    /// Reads the descriptor copy the kernel already holds, which sends nothing to the device.
    private static func configurationDescriptor(_ device: DeviceInterface) throws -> [UInt8] {
        guard let interface = device.pointee?.pointee else { throw CameraError.deviceNotFound("interface released") }
        var descriptor: IOUSBConfigurationDescriptorPtr?
        let status = interface.GetConfigurationDescriptorPtr(device, 0, &descriptor)
        guard status == kIOReturnSuccess, let descriptor else {
            throw CameraError.malformedResponse("no configuration descriptor (\(CameraError.hex(status)))")
        }
        let total = Int(UInt16(littleEndian: descriptor.pointee.wTotalLength))
        let bytes = UnsafeRawPointer(descriptor).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: total))
    }

    private static func uuid(
        _ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8, _ b5: UInt8, _ b6: UInt8, _ b7: UInt8,
        _ b8: UInt8, _ b9: UInt8, _ b10: UInt8, _ b11: UInt8, _ b12: UInt8, _ b13: UInt8, _ b14: UInt8, _ b15: UInt8
    ) -> CFUUID {
        CFUUIDGetConstantUUIDWithBytes(nil, b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15)
    }
}
