import CameraKit

public enum Insta360 {
    public static let vendorID: UInt16 = 0x2e1a

    /// The three vendor extension units. Unit IDs come from the descriptor, looked up by GUID.
    public enum UnitRole: Sendable, Hashable, CaseIterable {
        case primary, secondary, tertiary

        public var guid: String {
            switch self {
            case .primary: "FAF1672D-B71B-4793-8C91-7B1C9B7F95F8"
            case .secondary: "E307E649-4618-A3FF-82FC-2D8B5F216773"
            case .tertiary: "A8BD5DF2-1A98-474E-8DD0-D92672D194FA"
            }
        }

        public init?(guid: String) {
            guard let role = Self.allCases.first(where: { $0.guid == guid.uppercased() }) else { return nil }
            self = role
        }
    }

    public struct Selector: Sendable, Hashable {
        public let role: UnitRole
        public let selector: UInt8

        public init(_ role: UnitRole, _ selector: UInt8) {
            self.role = role
            self.selector = selector
        }
    }

    static let videoMode = Selector(.primary, 0x02)
    static let deviceInfo = Selector(.primary, 0x03)
    static let serialNumber = Selector(.primary, 0x0c)
    static let featureMask = Selector(.primary, 0x1b)
    static let hostPTZ = Selector(.secondary, 0x13)
    /// Byte 3 is 1 while an app has the video open.
    static let deviceStatus = Selector(.primary, 0x0b)
    /// The zoom in use, in hundredths. Idle, it holds the zoom of the last stream.
    static let storedZoom = Selector(.secondary, 0x1e)
}

public enum VideoMode: UInt8, Sendable, CaseIterable {
    case normal = 0
    case tracking = 1
    case whiteboard = 4
    case overhead = 5
    case deskView = 6
    case autoFraming = 7

    /// The camera reports this while a mode change waits for a stream.
    static let pending: UInt8 = 0xff

    public var option: ControlOption {
        switch self {
        case .normal: ControlOption("normal", "Normal")
        case .tracking: ControlOption("tracking", "Tracking")
        case .whiteboard: ControlOption("whiteboard", "Whiteboard")
        case .overhead: ControlOption("overhead", "Overhead")
        case .deskView: ControlOption("deskview", "DeskView")
        case .autoFraming:
            ControlOption("auto-framing", "Auto framing", defaults: [.compositionStyle: .choice("head")])
        }
    }

    public init?(optionID: String) {
        guard let mode = Self.allCases.first(where: { $0.option.id == optionID }) else { return nil }
        self = mode
    }
}

/// What differs between Insta360 models.
public struct DeviceProfile: Sendable {
    public let productID: UInt16
    public let model: String
    /// A fixed lens pans and tilts by moving a digital crop.
    public let fixedLens: Bool
    public let modes: [VideoMode]
    /// Firmware the protocol was confirmed on.
    public let verifiedFirmware: String

    public static let link2CPro = DeviceProfile(
        productID: 0x4c05,
        model: "Insta360 Link 2C Pro",
        fixedLens: true,
        modes: [.normal, .autoFraming, .whiteboard, .deskView],
        verifiedFirmware: "v0.3.5.8"
    )

    /// Gimbal models are not listed until someone can test them.
    public static let all: [DeviceProfile] = [.link2CPro]

    public static func profile(for productID: UInt16) -> DeviceProfile? {
        all.first { $0.productID == productID }
    }
}
