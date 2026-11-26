import Foundation

/// The parts of a USB configuration descriptor that control requests need.
public struct UVCTopology: Sendable, Equatable {
    public struct Unit: Sendable, Equatable {
        public var id: UInt8
        /// bmControls from the descriptor, least significant byte first.
        public var controls: [UInt8]

        public init(id: UInt8, controls: [UInt8]) {
            self.id = id
            self.controls = controls
        }

        public func advertises(bit: Int) -> Bool {
            let index = bit / 8
            return index < controls.count && controls[index] & (1 << UInt8(bit % 8)) != 0
        }
    }

    public struct ExtensionUnit: Sendable, Equatable {
        public var id: UInt8
        /// Upper-case GUID in registry format.
        public var guid: String
        public var controlCount: UInt8
        public var controls: [UInt8]

        public init(id: UInt8, guid: String, controlCount: UInt8, controls: [UInt8]) {
            self.id = id
            self.guid = guid.uppercased()
            self.controlCount = controlCount
            self.controls = controls
        }
    }

    public var controlInterface: UInt8
    public var cameraTerminal: Unit?
    public var processingUnit: Unit?
    public var extensionUnits: [ExtensionUnit]

    public init(
        controlInterface: UInt8,
        cameraTerminal: Unit? = nil,
        processingUnit: Unit? = nil,
        extensionUnits: [ExtensionUnit] = []
    ) {
        self.controlInterface = controlInterface
        self.cameraTerminal = cameraTerminal
        self.processingUnit = processingUnit
        self.extensionUnits = extensionUnits
    }

    public func extensionUnit(guid: String) -> ExtensionUnit? {
        let wanted = guid.uppercased()
        return extensionUnits.first { $0.guid == wanted }
    }

    /// Walks a configuration descriptor and keeps the first video control interface.
    public init(configurationDescriptor bytes: [UInt8]) throws {
        let videoClass: UInt8 = 0x0E
        let controlSubclass: UInt8 = 0x01
        let interfaceDescriptor: UInt8 = 0x04
        let classSpecificInterface: UInt8 = 0x24

        var controlInterface: UInt8?
        var insideControlInterface = false
        var cameraTerminal: Unit?
        var processingUnit: Unit?
        var extensionUnits: [ExtensionUnit] = []

        var offset = 0
        while offset + 2 <= bytes.count {
            let length = Int(bytes[offset])
            guard length >= 2, offset + length <= bytes.count else { break }
            let descriptor = Array(bytes[offset..<offset + length])
            offset += length

            if descriptor[1] == interfaceDescriptor, length >= 9 {
                let isControl = descriptor[5] == videoClass && descriptor[6] == controlSubclass
                // Later alternate settings and other interfaces must not add units to the first one.
                insideControlInterface = isControl && (controlInterface == nil || controlInterface == descriptor[2])
                if insideControlInterface { controlInterface = descriptor[2] }
                continue
            }
            guard insideControlInterface, descriptor[1] == classSpecificInterface, length >= 4 else { continue }

            switch descriptor[2] {
            case 0x02 where length >= 15:
                let size = Int(descriptor[14])
                guard 15 + size <= length else { continue }
                cameraTerminal = Unit(id: descriptor[3], controls: Array(descriptor[15..<15 + size]))
            case 0x05 where length >= 8:
                let size = Int(descriptor[7])
                guard 8 + size <= length else { continue }
                processingUnit = Unit(id: descriptor[3], controls: Array(descriptor[8..<8 + size]))
            case 0x06 where length >= 24:
                let pins = Int(descriptor[21])
                guard 23 + pins <= length else { continue }
                let size = Int(descriptor[22 + pins])
                guard 23 + pins + size <= length else { continue }
                extensionUnits.append(
                    ExtensionUnit(
                        id: descriptor[3],
                        guid: Self.guid(Array(descriptor[4..<20])),
                        controlCount: descriptor[20],
                        controls: Array(descriptor[23 + pins..<23 + pins + size])
                    )
                )
            default:
                continue
            }
        }

        guard let controlInterface else {
            throw CameraError.unsupported("the device has no video control interface")
        }
        self.init(
            controlInterface: controlInterface,
            cameraTerminal: cameraTerminal,
            processingUnit: processingUnit,
            extensionUnits: extensionUnits
        )
    }

    /// The first three GUID fields are little-endian on the wire.
    static func guid(_ raw: [UInt8]) -> String {
        let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]
        let hex = order.map { index -> String in
            let text = String(raw[index], radix: 16, uppercase: true)
            return text.count == 1 ? "0" + text : text
        }
        let groups = [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]]
        return groups.map { $0.joined() }.joined(separator: "-")
    }
}
