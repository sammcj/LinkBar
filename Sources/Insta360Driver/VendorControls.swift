import CameraKit
import Foundation

extension ControlID {
    public static let exposureAuto: ControlID = "image.exposure.auto"
    public static let exposureCompensation: ControlID = "image.exposure.compensation"
    public static let exposureISO: ControlID = "image.exposure.iso"
    public static let exposureShutter: ControlID = "image.exposure.shutter"
    public static let hdr: ControlID = "image.hdr"
    public static let mirror: ControlID = "image.mirror"
    public static let flipVertical: ControlID = "image.flipVertical"
    public static let filter: ControlID = "insta360.filter"
    public static let compositionStyle: ControlID = "insta360.compositionStyle"
    public static let hostMicVolume: ControlID = "insta360.hostMicVolume"
}

/// A vendor control that is one small value at one selector.
///
/// An entry is experimental until its effect has been seen on a real camera. `confirmed` lists the ones that have.
/// The encodings come from the official controller, version 2.2.5.
struct VendorControl: Sendable {
    enum Codec: Sendable {
        case flag(on: UInt8, off: UInt8)
        /// A little-endian integer of the given width that names one option.
        case options(bytes: Int, table: [UInt16: String])
        /// A little-endian integer the camera sets freely, shown as the closest of a list of values.
        case nearestOption(bytes: Int, values: [UInt16])
        /// A little-endian integer. The control value is the integer divided by `scale`.
        case scaled(bytes: Int, signed: Bool, scale: Double)
        /// One bit of the 16-bit feature mask, changed by read, modify, write so other features keep their state.
        case maskBit(Int)
    }

    let descriptor: ControlDescriptor
    let address: Insta360.Selector
    let codec: Codec

    func decode(_ bytes: [UInt8]) -> ControlValue? {
        switch codec {
        case .flag(let on, _):
            return bytes.first.map { .bool($0 == on) }
        case .options(let count, let table):
            guard bytes.count >= count else { return nil }
            return table[UInt16(truncatingIfNeeded: ByteCodec.unsigned(bytes.prefix(count)))].map(ControlValue.choice)
        case .nearestOption(let count, let values):
            guard bytes.count >= count else { return nil }
            let raw = Double(ByteCodec.unsigned(bytes.prefix(count)))
            guard raw > 0 else { return nil }
            // Shutter speeds are spaced by ratio, so the closest one is the closest on a log scale.
            return values.min { abs(log(Double($0) / raw)) < abs(log(Double($1) / raw)) }
                .map { .choice(String($0)) }
        case .scaled(let count, let signed, let scale):
            guard bytes.count >= count else { return nil }
            let raw = signed ? ByteCodec.signed(bytes.prefix(count)) : Int64(ByteCodec.unsigned(bytes.prefix(count)))
            return .number(Double(raw) / scale)
        case .maskBit(let bit):
            guard bytes.count >= 2 else { return nil }
            return .bool(ByteCodec.unsigned(bytes.prefix(2)) & (1 << UInt64(bit)) != 0)
        }
    }

    /// Builds the payload to write. `current` is the value on the camera now, which sets the length to send.
    func encode(_ value: ControlValue, current: [UInt8]) throws -> [UInt8] {
        var payload = current
        func put(_ bytes: [UInt8]) throws {
            guard payload.count >= bytes.count else {
                throw CameraError.malformedResponse("\(descriptor.id) is \(payload.count) bytes on this camera")
            }
            payload = bytes + [UInt8](repeating: 0, count: payload.count - bytes.count)
        }
        switch (codec, value) {
        case (.flag(let on, let off), .bool(let flag)):
            try put([flag ? on : off])
        case (.options(let count, let table), .choice(let option)):
            guard let raw = table.first(where: { $0.value == option })?.key else {
                throw CameraError.invalidValue(descriptor.id, reason: "expected \(descriptor.expectedInput)")
            }
            try put(ByteCodec.bytes(Int64(raw), count: count))
        case (.nearestOption(let count, let values), .choice(let option)):
            guard let raw = UInt16(option), values.contains(raw) else {
                throw CameraError.invalidValue(descriptor.id, reason: "expected \(descriptor.expectedInput)")
            }
            try put(ByteCodec.bytes(Int64(raw), count: count))
        case (.scaled(let count, _, let scale), .number(let number)):
            // The official controller truncates rather than rounds. Rounding first avoids 0.3 * 100 becoming 29.
            try put(ByteCodec.bytes(Int64((number * scale).rounded()), count: count))
        case (.maskBit(let bit), .bool(let flag)):
            guard payload.count >= 2 else {
                throw CameraError.malformedResponse("feature mask is \(payload.count) bytes")
            }
            var mask = ByteCodec.unsigned(payload.prefix(2))
            if flag { mask |= 1 << UInt64(bit) } else { mask &= ~(1 << UInt64(bit)) }
            payload.replaceSubrange(0..<2, with: ByteCodec.bytes(Int64(mask), count: 2))
        default:
            throw CameraError.invalidValue(descriptor.id, reason: "expected \(descriptor.expectedInput)")
        }
        return payload
    }
}

extension VendorControl {
    private static func choice(
        _ id: ControlID,
        _ title: String,
        _ group: ControlCategory,
        _ address: Insta360.Selector,
        _ options: [(UInt8, String, String)],
        stage: ApplyStage? = nil,
        defaultValue: ControlValue? = nil
    ) -> VendorControl {
        VendorControl(
            descriptor: ControlDescriptor(
                id: id,
                title: title,
                group: group,
                kind: .choice(options.map { ControlOption($0.1, $0.2) }),
                stage: stage ?? (group == .audio ? .audio : .image),
                experimental: !confirmed.contains(id),
                defaultValue: defaultValue
            ),
            address: address,
            codec: .options(bytes: 1, table: Dictionary(uniqueKeysWithValues: options.map { (UInt16($0.0), $0.1) }))
        )
    }

    private static func toggle(
        _ id: ControlID,
        _ title: String,
        _ group: ControlCategory,
        _ address: Insta360.Selector,
        _ codec: Codec,
        defaultValue: ControlValue? = nil
    ) -> VendorControl {
        VendorControl(
            descriptor: ControlDescriptor(
                id: id,
                title: title,
                group: group,
                kind: .toggle,
                stage: group == .audio ? .audio : .image,
                experimental: !confirmed.contains(id),
                defaultValue: defaultValue
            ),
            address: address,
            codec: codec
        )
    }

    private static func number(
        _ id: ControlID,
        _ title: String,
        _ address: Insta360.Selector,
        range: ClosedRange<Double>,
        step: Double,
        codec: Codec,
        defaultValue: ControlValue? = nil
    ) -> VendorControl {
        VendorControl(
            descriptor: ControlDescriptor(
                id: id,
                title: title,
                group: .image,
                kind: .range(min: range.lowerBound, max: range.upperBound, step: step),
                stage: .image,
                experimental: !confirmed.contains(id),
                overriddenBy: id == .exposureCompensation ? nil : .exposureAuto,
                defaultValue: defaultValue
            ),
            address: address,
            codec: codec
        )
    }

    /// Controls whose effect has been seen on the Link 2C Pro, firmware v0.3.5.8.
    private static let confirmed: Set<ControlID> = [
        .exposureAuto, .exposureCompensation, .exposureISO, .exposureShutter, .hdr, .mirror, .flipVertical, .filter,
        .compositionStyle, .hostMicVolume,
    ]

    /// Shutter speeds the official controller offers, as the denominator of the exposure time in seconds.
    private static let shutterDenominators: [UInt16] = [
        30, 40, 50, 60, 80, 100, 120, 160, 200, 240, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200,
        4000, 5000, 6400, 8000,
    ]

    /// Controls for the Link 2C Pro and Link 2 Pro family.
    static let registry: [VendorControl] = [
        choice(
            .audioMode, "Audio mode", .audio, Insta360.Selector(.secondary, 0x1f),
            [(0, "standard", "Standard"), (1, "wide", "Wide"), (2, "focus", "Focus"), (3, "original", "Original")]
        ),
        toggle(
            .audioNoiseReduction, "AI noise reduction", .audio, Insta360.Selector(.primary, 0x07), .flag(on: 1, off: 0)),
        toggle(
            .exposureAuto, "Auto exposure", .image, Insta360.Selector(.primary, 0x1e), .flag(on: 2, off: 1),
            defaultValue: .bool(true)),
        number(
            .exposureCompensation, "Exposure (EV)", Insta360.Selector(.primary, 0x09),
            range: -3...3, step: 0.1, codec: .scaled(bytes: 2, signed: true, scale: 100), defaultValue: .number(0)
        ),
        number(
            .exposureISO, "ISO", Insta360.Selector(.primary, 0x19),
            range: 100...3200, step: 1, codec: .scaled(bytes: 2, signed: false, scale: 1)
        ),
        VendorControl(
            descriptor: ControlDescriptor(
                id: .exposureShutter,
                title: "Shutter",
                group: .image,
                kind: .choice(shutterDenominators.map { ControlOption(String($0), "1/\($0) s") }),
                stage: .image,
                experimental: !confirmed.contains(.exposureShutter),
                overriddenBy: .exposureAuto
            ),
            address: Insta360.Selector(.primary, 0x1d),
            // In auto exposure the camera picks speeds between the listed ones.
            codec: .nearestOption(bytes: 2, values: shutterDenominators)
        ),
        toggle(.hdr, "HDR", .image, Insta360.featureMask, .maskBit(2), defaultValue: .bool(false)),
        toggle(.mirror, "Mirror", .image, Insta360.featureMask, .maskBit(3), defaultValue: .bool(false)),
        toggle(
            .flipVertical, "Flip vertically", .image, Insta360.featureMask, .maskBit(12), defaultValue: .bool(false)),
        choice(
            .filter, "Filter", .image, Insta360.Selector(.secondary, 0x16),
            [
                (0, "none", "None"), (3, "portrait", "Portrait"), (4, "daylight", "Daylight"),
                (5, "vintage1", "Vintage 1"), (6, "vintage2", "Vintage 2"), (7, "neon", "Neon"), (8, "clear", "Clear"),
            ],
            defaultValue: .choice("none")
        ),
        choice(
            .compositionStyle, "Auto framing composition", .mode, Insta360.Selector(.primary, 0x13),
            [(1, "head", "Head"), (2, "half-body", "Half body"), (3, "whole-body", "Whole body")],
            stage: .image
        ),
        toggle(.hostMicVolume, "Let the Mac set microphone volume", .audio, Insta360.featureMask, .maskBit(15)),
    ]
}

/// Which vendor selectors may be written.
public enum Insta360WriteGuard {
    /// These change the USB mode, storage mode or factory state. Nothing writes them, with or without `--unsafe`.
    static let neverWrite: Set<Insta360.Selector> = [
        Insta360.Selector(.primary, 0x04),  // gimbal firmware command
        Insta360.Selector(.primary, 0x0a),  // storage mode
        Insta360.Selector(.primary, 0x0e),  // factory default
        Insta360.Selector(.primary, 0x11),  // USB class switch
        Insta360.Selector(.secondary, 0x0c),  // restore factory settings
        Insta360.Selector(.secondary, 0x1d),  // storage open count
    ]

    /// Selectors with a known function that is safe to experiment with. A raw write to anything else is refused,
    /// because unknown selectors include serial number, licence, key and firmware commands.
    static let rawWritable: Set<Insta360.Selector> = {
        let primary: [UInt8] = [
            0x02, 0x05, 0x06, 0x07, 0x08, 0x09, 0x10, 0x12, 0x13, 0x15, 0x16, 0x18, 0x19, 0x1b, 0x1d, 0x1e,
        ]
        let secondary: [UInt8] = [
            0x03, 0x04, 0x05, 0x07, 0x09, 0x0f, 0x13, 0x14, 0x15, 0x16, 0x17, 0x1a, 0x1b, 0x1c, 0x1f,
        ]
        let tertiary: [UInt8] = [0x04, 0x05, 0x06, 0x07, 0x1b, 0x1c, 0x1f]
        return Set(
            primary.map { Insta360.Selector(.primary, $0) } + secondary.map { Insta360.Selector(.secondary, $0) }
                + tertiary.map { Insta360.Selector(.tertiary, $0) }
        )
    }()

    /// Decides whether a raw write to an extension unit of an Insta360 camera may go ahead.
    public static func allowsRawWrite(unitGUID: String, selector: UInt8) -> Bool {
        guard let role = Insta360.UnitRole(guid: unitGUID) else { return false }
        let target = Insta360.Selector(role, selector)
        return rawWritable.contains(target) && !neverWrite.contains(target)
    }
}
