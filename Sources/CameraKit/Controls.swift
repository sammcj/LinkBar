import Foundation

/// Names one camera setting. Well-known IDs are declared below; vendor-only controls use a namespaced ID.
public struct ControlID: Hashable, Sendable, Comparable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public var description: String { rawValue }
    public static func < (lhs: ControlID, rhs: ControlID) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension ControlID: Codable, CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var codingKey: any CodingKey { Key(stringValue: rawValue) }
    public init?<T: CodingKey>(codingKey: T) { rawValue = codingKey.stringValue }
}

extension ControlID {
    public static let mode: ControlID = "mode"
    /// Zoom as a multiplier, 1.0 for the widest view.
    public static let zoom: ControlID = "zoom"
    /// Centre of the view. Each axis runs from -1 to 1 across the full frame, x to the right and y up.
    public static let framingCentre: ControlID = "framing.centre"

    public static let brightness: ControlID = "image.brightness"
    public static let contrast: ControlID = "image.contrast"
    public static let saturation: ControlID = "image.saturation"
    public static let sharpness: ControlID = "image.sharpness"
    public static let hue: ControlID = "image.hue"
    public static let gamma: ControlID = "image.gamma"
    public static let gain: ControlID = "image.gain"
    public static let backlightCompensation: ControlID = "image.backlightCompensation"
    public static let whiteBalanceAuto: ControlID = "image.whiteBalance.auto"
    public static let whiteBalanceTemperature: ControlID = "image.whiteBalance.temperature"
    public static let antiFlicker: ControlID = "image.antiFlicker"
    public static let focusAuto: ControlID = "focus.auto"
    public static let focusDistance: ControlID = "focus.distance"

    public static let audioMode: ControlID = "audio.mode"
    public static let audioNoiseReduction: ControlID = "audio.noiseReduction"
    public static let audioInputVolume: ControlID = "audio.inputVolume"
    public static let audioMute: ControlID = "audio.mute"
}

public enum ControlValue: Sendable, Equatable {
    case bool(Bool)
    case number(Double)
    case choice(String)
    case point(x: Double, y: Double)
}

extension ControlValue: Codable {
    private enum PointKeys: String, CodingKey { case x, y }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if let value = try? single.decode(Bool.self) {
                self = .bool(value)
                return
            }
            if let value = try? single.decode(Double.self) {
                self = .number(value)
                return
            }
            if let value = try? single.decode(String.self) {
                self = .choice(value)
                return
            }
        }
        let point = try decoder.container(keyedBy: PointKeys.self)
        self = .point(x: try point.decode(Double.self, forKey: .x), y: try point.decode(Double.self, forKey: .y))
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .choice(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .point(let x, let y):
            var container = encoder.container(keyedBy: PointKeys.self)
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
        }
    }
}

extension ControlValue: CustomStringConvertible {
    public var description: String {
        switch self {
        case .bool(let value): value ? "on" : "off"
        case .number(let value): Self.format(value)
        case .choice(let value): value
        case .point(let x, let y): "\(Self.format(x)),\(Self.format(y))"
        }
    }

    static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)).grouping(.never).locale(Locale(identifier: "en_AU")))
    }
}

/// One live snapshot, one desired state or one preset. A missing key means "leave it alone".
public typealias CameraSettings = [ControlID: ControlValue]

public enum ControlCategory: String, Sendable, Codable, CaseIterable, Comparable {
    case mode, framing, image, audio, device

    public var title: String {
        switch self {
        case .mode: "Mode"
        case .framing: "Framing"
        case .image: "Image"
        case .audio: "Audio"
        case .device: "Device"
        }
    }

    public static func < (lhs: ControlCategory, rhs: ControlCategory) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    /// The groups a preset saves and sets. Audio is left out, so picking a preset for the picture never
    /// changes the microphone.
    public static let presetGroups: Set<ControlCategory> = [.mode, .framing, .image]
}

/// Write order. A mode change resets zoom and framing, so later stages are written after earlier ones.
public enum ApplyStage: Int, Sendable, Comparable, CaseIterable {
    case mode, zoom, framing, image, audio

    public static func < (lhs: ApplyStage, rhs: ApplyStage) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct ControlOption: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// Other controls set along with this option when a person picks it, such as head framing with auto
    /// framing. A preset or a sticky setting that names the option brings its own values instead.
    public let defaults: CameraSettings

    public init(_ id: String, _ title: String, defaults: CameraSettings = [:]) {
        self.id = id
        self.title = title
        self.defaults = defaults
    }
}

public enum ControlKind: Sendable, Equatable {
    case toggle
    case range(min: Double, max: Double, step: Double)
    case choice([ControlOption])
    case point
}

public struct ControlDescriptor: Sendable, Equatable, Identifiable {
    public let id: ControlID
    public let title: String
    public let group: ControlCategory
    public let kind: ControlKind
    public let stage: ApplyStage
    /// The camera applies this control only while an app is using its video.
    public let needsStream: Bool
    /// The value encoding comes from disassembly and has not been confirmed on hardware.
    public let experimental: Bool
    /// A toggle that takes this control over while it is on (white balance temperature under auto white balance).
    public let overriddenBy: ControlID?
    /// What a reset to defaults writes. Nil when the camera gives none and there is no safe choice.
    public let defaultValue: ControlValue?

    public init(
        id: ControlID,
        title: String,
        group: ControlCategory,
        kind: ControlKind,
        stage: ApplyStage,
        needsStream: Bool = false,
        experimental: Bool = false,
        overriddenBy: ControlID? = nil,
        defaultValue: ControlValue? = nil
    ) {
        self.id = id
        self.title = title
        self.group = group
        self.kind = kind
        self.stage = stage
        self.needsStream = needsStream
        self.experimental = experimental
        self.overriddenBy = overriddenBy
        self.defaultValue = defaultValue
    }
}

extension [ControlDescriptor] {
    /// The defaults that differ from `current`. A control taken over by a toggle whose default is on is left
    /// out, because the toggle sets it.
    public func resetSettings(from current: CameraSettings) -> CameraSettings {
        var settings: CameraSettings = [:]
        for descriptor in self {
            guard let wanted = descriptor.defaultValue else { continue }
            if let owner = descriptor.overriddenBy, first(where: { $0.id == owner })?.defaultValue != .bool(false) {
                continue
            }
            if let live = current[descriptor.id], live.isClose(to: wanted) { continue }
            settings[descriptor.id] = wanted
        }
        return settings
    }
}

extension ControlDescriptor {
    /// Checks the value type, clamps a number to the range and snaps it to the step.
    public func validate(_ value: ControlValue) throws -> ControlValue {
        switch (kind, value) {
        case (.toggle, .bool):
            return value
        case (.range(let min, let max, let step), .number(let number)):
            guard number.isFinite else { throw CameraError.invalidValue(id, reason: "not a finite number") }
            let clamped = Swift.min(Swift.max(number, min), max)
            guard step > 0 else { return .number(clamped) }
            let snapped = min + ((clamped - min) / step).rounded() * step
            return .number(Swift.min(snapped, max))
        case (.choice(let options), .choice(let option)):
            guard options.contains(where: { $0.id == option }) else {
                let valid = options.map(\.id).joined(separator: ", ")
                throw CameraError.invalidValue(id, reason: "expected one of: \(valid)")
            }
            return value
        case (.point, .point(let x, let y)):
            guard x.isFinite, y.isFinite else { throw CameraError.invalidValue(id, reason: "not a finite point") }
            return .point(x: Swift.min(Swift.max(x, -1), 1), y: Swift.min(Swift.max(y, -1), 1))
        default:
            throw CameraError.invalidValue(id, reason: "expected \(expectedInput)")
        }
    }

    /// Reads a value typed on the command line.
    public func parse(_ text: String) throws -> ControlValue {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parsed: ControlValue? =
            switch kind {
            case .toggle:
                switch trimmed.lowercased() {
                case "on", "true", "1", "yes": .bool(true)
                case "off", "false", "0", "no": .bool(false)
                default: nil
                }
            case .range:
                Double(trimmed).map(ControlValue.number)
            case .choice:
                .choice(trimmed)
            case .point:
                Self.parsePoint(trimmed)
            }
        guard let parsed else { throw CameraError.invalidValue(id, reason: "expected \(expectedInput)") }
        return try validate(parsed)
    }

    public var expectedInput: String {
        switch kind {
        case .toggle: "on or off"
        case .range(let min, let max, _): "a number from \(ControlValue.format(min)) to \(ControlValue.format(max))"
        case .choice(let options): "one of: " + options.map(\.id).joined(separator: ", ")
        case .point: "x,y with each from -1 to 1"
        }
    }

    private static func parsePoint(_ text: String) -> ControlValue? {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let x = parts[0], let y = parts[1] else { return nil }
        return .point(x: x, y: y)
    }
}
