import CameraKit
import Foundation

/// A camera that exists only in memory. Seeded from a probe of real hardware.
public final class FakeTransport: ControlTransport, @unchecked Sendable {
    public struct Control: Sendable {
        public var current: [UInt8]?
        public var minimum: [UInt8]?
        public var maximum: [UInt8]?
        public var defaultValue: [UInt8]?
        /// Set for extension unit controls, which answer GET_LEN.
        public var reportedLength: Int?
        public var info: UInt8

        public init(
            current: [UInt8]?,
            minimum: [UInt8]? = nil,
            maximum: [UInt8]? = nil,
            defaultValue: [UInt8]? = nil,
            reportedLength: Int? = nil,
            info: UInt8 = 3
        ) {
            self.current = current
            self.minimum = minimum
            self.maximum = maximum
            self.defaultValue = defaultValue
            self.reportedLength = reportedLength
            self.info = info
        }
    }

    public struct Write: Sendable, Equatable {
        public var address: ControlAddress
        public var bytes: [UInt8]

        public init(address: ControlAddress, bytes: [UInt8]) {
            self.address = address
            self.bytes = bytes
        }
    }

    public typealias SetHandler = @Sendable (FakeTransport, ControlAddress, [UInt8]) -> Bool

    /// The error a real camera returns for a control it does not have.
    public static let stall = Int32(bitPattern: 0xe000_404f)

    /// Names the original probe tool printed for standard controls.
    private static let standardNames: [String: (terminal: Bool, selector: UInt8)] = [
        "AE mode": (true, 0x02), "exposure abs": (true, 0x04), "focus abs": (true, 0x06), "focus auto": (true, 0x08),
        "zoom abs": (true, 0x0B), "pantilt abs": (true, 0x0D), "brightness": (false, 0x02), "contrast": (false, 0x03),
        "saturation": (false, 0x07), "sharpness": (false, 0x08), "wb temp": (false, 0x0A), "wb auto": (false, 0x0B),
    ]

    public let topology: UVCTopology
    private let lock = NSLock()
    private var controls: [ControlAddress: Control]
    private var scheduled: [ControlAddress: (readsLeft: Int, bytes: [UInt8])] = [:]
    private var recorded: [Write] = []
    private var handler: SetHandler?

    public init(topology: UVCTopology, controls: [ControlAddress: Control] = [:]) {
        self.topology = topology
        self.controls = controls
    }

    public convenience init(dump: ProbeDump) {
        var controls: [ControlAddress: Control] = [:]
        for entry in dump.scan.entries {
            controls[entry.address] = Control(current: entry.bytes, reportedLength: entry.length, info: entry.info)
        }
        for (name, value) in dump.standard {
            guard let known = Self.standardNames[name] else { continue }
            let unit = known.terminal ? dump.topology.cameraTerminal?.id : dump.topology.processingUnit?.id
            guard let unit else { continue }
            controls[ControlAddress(unit: unit, selector: known.selector)] = Control(
                current: value.current, minimum: value.minimum, maximum: value.maximum)
        }
        self.init(topology: dump.topology, controls: controls)
    }

    public var writes: [Write] { lock.withLock { recorded } }

    public subscript(address: ControlAddress) -> [UInt8]? {
        get { lock.withLock { controls[address]?.current } }
        set {
            lock.withLock {
                if controls[address] == nil {
                    controls[address] = Control(current: newValue)
                } else {
                    controls[address]?.current = newValue
                }
            }
        }
    }

    /// Runs on every SET_CUR. Return true to stop the value being stored as written.
    public func onSet(_ handler: @escaping SetHandler) {
        lock.withLock { self.handler = handler }
    }

    /// Changes a value after it has been read a number of times, the way a camera settles.
    public func settle(_ address: ControlAddress, to bytes: [UInt8], afterReads reads: Int) {
        lock.withLock { scheduled[address] = (reads, bytes) }
    }

    public func get(_ request: UVCRequest, _ address: ControlAddress, length: Int) throws -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        guard let control = controls[address] else { throw CameraError.requestFailed(address, code: Self.stall) }
        let answer: [UInt8]?
        switch request {
        case .getCur:
            guard control.info & 1 != 0 else { throw CameraError.requestFailed(address, code: Self.stall) }
            if let pending = scheduled[address] {
                if pending.readsLeft <= 0 {
                    controls[address]?.current = pending.bytes
                    scheduled[address] = nil
                } else {
                    scheduled[address]?.readsLeft -= 1
                }
            }
            answer = controls[address]?.current
        case .getMin: answer = control.minimum
        case .getMax: answer = control.maximum
        case .getDef: answer = control.defaultValue
        case .getLen: answer = control.reportedLength.map { ByteCodec.bytes(Int64($0), count: 2) }
        case .getInfo: answer = [control.info]
        case .getRes, .setCur: answer = nil
        }
        guard let answer else { throw CameraError.requestFailed(address, code: Self.stall) }
        return Array(answer.prefix(length))
    }

    public func set(_ address: ControlAddress, _ bytes: [UInt8]) throws {
        let handler: SetHandler? = try lock.withLock {
            guard let control = controls[address], control.info & 2 != 0 else {
                throw CameraError.requestFailed(address, code: Self.stall)
            }
            recorded.append(Write(address: address, bytes: bytes))
            return self.handler
        }
        if handler?(self, address, bytes) == true { return }
        self[address] = bytes
    }
}

public enum Fixtures {
    /// Every selector of an Insta360 Link 2C Pro on firmware v0.3.5.8, with serial numbers blanked.
    public static let link2CPro: ProbeDump = {
        guard
            let url = Bundle.module.url(
                forResource: "link-2c-pro-v0.3.5.8.probe", withExtension: "txt", subdirectory: "Fixtures"),
            let text = try? String(contentsOf: url, encoding: .utf8), let dump = ProbeDump(text: text)
        else { fatalError("the Link 2C Pro probe fixture is missing or unreadable") }
        return dump
    }()

    public static let link2CProDevice = USBDeviceInfo(
        registryID: 1,
        vendorID: 0x2e1a,
        productID: 0x4c05,
        name: "Insta360 Link 2C Pro",
        locationID: 0x0142_0000,
        speed: .high,
        releaseNumber: 0x0200
    )
}
