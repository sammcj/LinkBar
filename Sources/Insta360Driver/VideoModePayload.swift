import CameraKit

/// The video mode control on the primary unit. It also carries the crop centre of a fixed-lens camera.
struct VideoModePayload: Equatable {
    static let baseLength = 56
    private static let cropOffset = 0x26

    var bytes: [UInt8]

    /// Nil while a mode change is pending or the camera reports a mode this code does not know.
    var mode: VideoMode? { bytes.first.flatMap(VideoMode.init(rawValue:)) }

    var isPending: Bool { bytes.first == VideoMode.pending }

    /// Crop centre as the camera stores it: 0 to 65535 across the frame, x to the right and y down.
    var cropCentre: (x: UInt16, y: UInt16)? {
        guard bytes.count >= Self.cropOffset + 4 else { return nil }
        let x = UInt16(ByteCodec.unsigned(bytes[Self.cropOffset..<Self.cropOffset + 2]))
        let y = UInt16(ByteCodec.unsigned(bytes[Self.cropOffset + 2..<Self.cropOffset + 4]))
        return (x, y)
    }

    /// The payload that switches mode.
    ///
    /// A zero-filled payload can reset position, so the defaults the official controller sends are always included.
    /// The camera reports a longer control than the base layout on some models, and expects zero padding to that length.
    static func request(mode: VideoMode, fixedLens: Bool, reportedLength: Int) -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: max(baseLength, min(reportedLength, 256)))
        payload[0] = mode.rawValue
        func put(_ value: Int32, at offset: Int) {
            payload.replaceSubrange(offset..<offset + 4, with: ByteCodec.bytes(Int64(value), count: 4))
        }
        // On a fixed lens this field is the crop centre, and 0xffff leaves each axis where it is.
        put(fixedLens ? -1 : 3610, at: cropOffset)
        put(3610, at: 0x2a)
        put(3610, at: 0x2e)
        if mode != .whiteboard { put(-29_491_200, at: 0x32) }
        return payload
    }
}

/// Maps the normalised framing point to the crop centre of a fixed-lens camera.
enum CropFraming {
    static let centre = 0x7fff
    /// The camera stops 1% of the frame short of each edge.
    private static let edgeMargin = 655

    /// How far the crop centre can move from the middle at a zoom level. Zero at 1x.
    static func travel(zoom: Double) -> Int {
        max(0, Int(Double(centre) * (1 - 1 / max(zoom, 1))) - edgeMargin)
    }

    /// The camera ignores a request outside its travel, so the offset is clamped first.
    static func ratio(_ normalised: Double, zoom: Double) -> UInt16 {
        let limit = travel(zoom: zoom)
        let offset = min(max(Int((normalised * Double(centre)).rounded()), -limit), limit)
        return UInt16(centre + offset)
    }

    static func normalised(_ ratio: UInt16) -> Double {
        (Double(ratio) - Double(centre)) / Double(centre)
    }

    /// The 8-byte host PTZ request: zoom, crop x, crop y, then two constant bytes.
    static func request(x: Double, y: Double, zoom: Double) -> (bytes: [UInt8], x: UInt16, y: UInt16) {
        let zoomUnits = Int64((zoom * 100).rounded())
        let cropX = ratio(x, zoom: zoom)
        // The framing point has y up. The camera has y down.
        let cropY = ratio(-y, zoom: zoom)
        let bytes =
            ByteCodec.bytes(zoomUnits, count: 2) + ByteCodec.bytes(Int64(cropX), count: 2)
            + ByteCodec.bytes(Int64(cropY), count: 2) + [0x14, 0x14]
        return (bytes, cropX, cropY)
    }

    static func point(x: UInt16, y: UInt16) -> ControlValue {
        .point(x: round3(normalised(x)), y: round3(-normalised(y)))
    }

    private static func round3(_ value: Double) -> Double {
        let rounded = (value * 1000).rounded() / 1000
        return rounded == 0 ? 0 : rounded
    }
}

enum DeviceInfoPayload {
    /// The firmware version is one of several NUL-separated ASCII strings in the device info control.
    static func firmware(in bytes: [UInt8]) -> String? {
        let runs = bytes.split { $0 < 0x20 || $0 > 0x7e }.map { String(decoding: $0, as: UTF8.self) }
        for run in runs {
            if let match = run.firstMatch(of: /^v\d+(\.\d+)+/) { return String(match.output.0) }
        }
        return nil
    }

    /// The serial number control holds ASCII padded with zeros. The camera has no USB serial string.
    static func serial(in bytes: [UInt8]) -> String? {
        let text = String(decoding: bytes.prefix { $0 >= 0x21 && $0 <= 0x7e }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }
}
