import Foundation

public enum UVCRequest: UInt8, Sendable {
    case setCur = 0x01
    case getCur = 0x81
    case getMin = 0x82
    case getMax = 0x83
    case getRes = 0x84
    case getLen = 0x85
    case getInfo = 0x86
    case getDef = 0x87
}

/// A control on one unit or terminal of the video control interface.
public struct ControlAddress: Hashable, Sendable, Codable {
    public var unit: UInt8
    public var selector: UInt8

    public init(unit: UInt8, selector: UInt8) {
        self.unit = unit
        self.selector = selector
    }
}

/// UVC control requests to one camera. Calls block for up to a second, so drivers run them on their own queue.
public protocol ControlTransport: Sendable {
    var topology: UVCTopology { get }
    func get(_ request: UVCRequest, _ address: ControlAddress, length: Int) throws -> [UInt8]
    func set(_ address: ControlAddress, _ bytes: [UInt8]) throws
}

extension ControlTransport {
    public func current(_ address: ControlAddress, length: Int) throws -> [UInt8] {
        try get(.getCur, address, length: length)
    }

    /// The payload length the camera reports for an extension unit control.
    public func length(of address: ControlAddress) throws -> Int {
        let bytes = try get(.getLen, address, length: 2)
        guard bytes.count == 2 else { throw CameraError.malformedResponse("GET_LEN returned \(bytes.count) bytes") }
        return Int(ByteCodec.unsigned(bytes))
    }

    /// Bit 0 means the control supports GET, bit 1 means it supports SET.
    public func info(of address: ControlAddress) throws -> UInt8 {
        try get(.getInfo, address, length: 1).first ?? 0
    }
}

/// Little-endian integer packing used by UVC payloads.
public enum ByteCodec {
    public static func unsigned(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var value: UInt64 = 0
        for (index, byte) in bytes.prefix(8).enumerated() {
            value |= UInt64(byte) << (8 * UInt64(index))
        }
        return value
    }

    public static func signed(_ bytes: some Collection<UInt8>) -> Int64 {
        let count = min(bytes.count, 8)
        guard count > 0 else { return 0 }
        let raw = unsigned(bytes)
        guard count < 8 else { return Int64(bitPattern: raw) }
        let signBit: UInt64 = 1 << (UInt64(count) * 8 - 1)
        return raw & signBit == 0 ? Int64(raw) : Int64(raw) - Int64(signBit << 1)
    }

    public static func bytes(_ value: Int64, count: Int) -> [UInt8] {
        let raw = UInt64(bitPattern: value)
        return (0..<count).map { UInt8(truncatingIfNeeded: raw >> (8 * UInt64($0))) }
    }

    public static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { byte in
            let text = String(byte, radix: 16)
            return text.count == 1 ? "0" + text : text
        }.joined(separator: " ")
    }

    public static func bytes(hex text: String) -> [UInt8]? {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" })
        var result: [UInt8] = []
        for token in tokens {
            let digits = token.hasPrefix("0x") ? token.dropFirst(2) : Substring(token)
            guard let byte = UInt8(digits, radix: 16) else { return nil }
            result.append(byte)
        }
        return result
    }
}
