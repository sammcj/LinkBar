import Foundation

/// The standard UVC camera terminal and processing unit controls a camera advertises.
///
/// Only controls named in the descriptor's bmControls are touched. Asking for others can stall the request.
public struct UVCStandardControls: Sendable {
    private enum Shape: Sendable {
        case range
        case toggle
        case zoom
        case powerLine
    }

    private enum Owner: Sendable { case cameraTerminal, processingUnit }

    private struct Spec: Sendable {
        let id: ControlID
        let title: String
        let owner: Owner
        let selector: UInt8
        let bit: Int
        let length: Int
        let signed: Bool
        let shape: Shape
        let group: ControlCategory
        let stage: ApplyStage
        var overriddenBy: ControlID? = nil
    }

    private struct Entry: Sendable {
        let spec: Spec
        let address: ControlAddress
        let descriptor: ControlDescriptor
        /// Raw value that maps to 1.0 for zoom.
        let base: Double
    }

    private static let specs: [Spec] = [
        Spec(
            id: .zoom, title: "Zoom", owner: .cameraTerminal, selector: 0x0B, bit: 9, length: 2, signed: false,
            shape: .zoom, group: .framing, stage: .zoom),
        Spec(
            id: .focusAuto, title: "Autofocus", owner: .cameraTerminal, selector: 0x08, bit: 17, length: 1,
            signed: false, shape: .toggle, group: .image, stage: .image),
        Spec(
            id: .focusDistance, title: "Focus", owner: .cameraTerminal, selector: 0x06, bit: 5, length: 2,
            signed: false, shape: .range, group: .image, stage: .image, overriddenBy: .focusAuto),
        Spec(
            id: .brightness, title: "Brightness", owner: .processingUnit, selector: 0x02, bit: 0, length: 2,
            signed: true, shape: .range, group: .image, stage: .image),
        Spec(
            id: .contrast, title: "Contrast", owner: .processingUnit, selector: 0x03, bit: 1, length: 2, signed: false,
            shape: .range, group: .image, stage: .image),
        Spec(
            id: .saturation, title: "Saturation", owner: .processingUnit, selector: 0x07, bit: 3, length: 2,
            signed: false, shape: .range, group: .image, stage: .image),
        Spec(
            id: .sharpness, title: "Sharpness", owner: .processingUnit, selector: 0x08, bit: 4, length: 2,
            signed: false, shape: .range, group: .image, stage: .image),
        Spec(
            id: .hue, title: "Hue", owner: .processingUnit, selector: 0x06, bit: 2, length: 2, signed: true,
            shape: .range, group: .image, stage: .image),
        Spec(
            id: .gamma, title: "Gamma", owner: .processingUnit, selector: 0x09, bit: 5, length: 2, signed: false,
            shape: .range, group: .image, stage: .image),
        Spec(
            id: .gain, title: "Gain", owner: .processingUnit, selector: 0x04, bit: 9, length: 2, signed: false,
            shape: .range, group: .image, stage: .image),
        Spec(
            id: .backlightCompensation, title: "Backlight", owner: .processingUnit, selector: 0x01, bit: 8,
            length: 2, signed: false, shape: .range, group: .image, stage: .image),
        Spec(
            id: .whiteBalanceAuto, title: "Auto white balance", owner: .processingUnit, selector: 0x0B, bit: 12,
            length: 1, signed: false, shape: .toggle, group: .image, stage: .image),
        Spec(
            id: .whiteBalanceTemperature, title: "White balance (K)", owner: .processingUnit, selector: 0x0A, bit: 6,
            length: 2, signed: false, shape: .range, group: .image, stage: .image, overriddenBy: .whiteBalanceAuto),
        Spec(
            id: .antiFlicker, title: "Anti-flicker", owner: .processingUnit, selector: 0x05, bit: 10, length: 1,
            signed: false, shape: .powerLine, group: .image, stage: .image),
    ]

    private static let powerLineOptions = [
        ControlOption("off", "Off"),
        ControlOption("50hz", "50 Hz"),
        ControlOption("60hz", "60 Hz"),
        ControlOption("auto", "Auto"),
    ]

    private let transport: any ControlTransport
    private let entries: [ControlID: Entry]
    public let descriptors: [ControlDescriptor]

    /// Reads the range of every advertised control. Controls that do not answer are left out.
    public init(transport: any ControlTransport) {
        self.transport = transport
        var entries: [ControlID: Entry] = [:]
        var descriptors: [ControlDescriptor] = []
        for spec in Self.specs {
            guard let entry = Self.probe(spec, transport: transport) else { continue }
            entries[spec.id] = entry
            descriptors.append(entry.descriptor)
        }
        self.entries = entries
        self.descriptors = descriptors
    }

    public func handles(_ id: ControlID) -> Bool { entries[id] != nil }

    public func read(_ id: ControlID) throws -> ControlValue {
        guard let entry = entries[id] else { throw CameraError.unknownControl(id) }
        let bytes = try transport.current(entry.address, length: entry.spec.length)
        guard bytes.count == entry.spec.length else {
            throw CameraError.malformedResponse("\(id) returned \(bytes.count) bytes")
        }
        let raw = entry.spec.signed ? ByteCodec.signed(bytes) : Int64(ByteCodec.unsigned(bytes))
        switch entry.spec.shape {
        case .range: return .number(Double(raw))
        case .zoom: return .number(Double(raw) / entry.base)
        case .toggle: return .bool(raw != 0)
        case .powerLine:
            let index = Int(raw)
            guard Self.powerLineOptions.indices.contains(index) else {
                throw CameraError.malformedResponse("\(id) reported \(raw)")
            }
            return .choice(Self.powerLineOptions[index].id)
        }
    }

    /// Writes the control and returns what the camera reports afterwards.
    public func write(_ id: ControlID, _ value: ControlValue) throws -> ControlValue {
        guard let entry = entries[id] else { throw CameraError.unknownControl(id) }
        let raw: Int64
        switch (entry.spec.shape, try entry.descriptor.validate(value)) {
        case (.range, .number(let number)): raw = Int64(number.rounded())
        case (.zoom, .number(let number)): raw = Int64((number * entry.base).rounded())
        case (.toggle, .bool(let flag)): raw = flag ? 1 : 0
        case (.powerLine, .choice(let option)):
            raw = Int64(Self.powerLineOptions.firstIndex { $0.id == option } ?? 0)
        default: throw CameraError.invalidValue(id, reason: "expected \(entry.descriptor.expectedInput)")
        }
        try transport.set(entry.address, ByteCodec.bytes(raw, count: entry.spec.length))
        return try read(id)
    }

    private static func probe(_ spec: Spec, transport: any ControlTransport) -> Entry? {
        let topology = transport.topology
        let unit: UVCTopology.Unit? =
            switch spec.owner {
            case .cameraTerminal: topology.cameraTerminal
            case .processingUnit: topology.processingUnit
            }
        guard let unit, unit.advertises(bit: spec.bit) else { return nil }
        let address = ControlAddress(unit: unit.id, selector: spec.selector)

        func raw(_ request: UVCRequest) -> Double? {
            guard let bytes = try? transport.get(request, address, length: spec.length), bytes.count == spec.length
            else { return nil }
            return Double(spec.signed ? ByteCodec.signed(bytes) : Int64(ByteCodec.unsigned(bytes)))
        }

        let kind: ControlKind
        var base = 1.0
        let fallback = raw(.getDef)
        var defaultValue: ControlValue?
        switch spec.shape {
        case .toggle:
            guard raw(.getCur) != nil else { return nil }
            kind = .toggle
            defaultValue = fallback.map { .bool($0 != 0) }
        case .powerLine:
            guard raw(.getCur) != nil else { return nil }
            let highest = Int(raw(.getMax) ?? 2)
            // No default: the right setting follows the local mains frequency, which a reset must not change.
            kind = .choice(Array(powerLineOptions.prefix(max(3, min(highest + 1, powerLineOptions.count)))))
        case .range, .zoom:
            guard let low = raw(.getMin), let high = raw(.getMax), high > low else { return nil }
            let step = max(raw(.getRes) ?? 1, 1)
            if spec.shape == .zoom, low > 0 { base = low }
            kind = .range(min: low / base, max: high / base, step: step / base)
            if let fallback, (low...high).contains(fallback) { defaultValue = .number(fallback / base) }
        }
        let descriptor = ControlDescriptor(
            id: spec.id,
            title: spec.title,
            group: spec.group,
            kind: kind,
            stage: spec.stage,
            overriddenBy: spec.overriddenBy,
            defaultValue: defaultValue
        )
        return Entry(spec: spec, address: address, descriptor: descriptor, base: base)
    }
}
