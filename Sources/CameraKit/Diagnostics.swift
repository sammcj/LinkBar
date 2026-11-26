import Foundation

/// The value of every extension unit selector at one moment. Two scans are compared to find what a feature changes.
public struct SelectorScan: Codable, Sendable, Equatable {
    public struct Unit: Codable, Sendable, Equatable {
        public var id: UInt8
        public var guid: String
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var unit: UInt8
        public var selector: UInt8
        public var length: Int
        /// Bit 0 is GET, bit 1 is SET.
        public var info: UInt8
        /// Space-separated hex, or nil when the selector cannot be read.
        public var data: String?

        public var address: ControlAddress { ControlAddress(unit: unit, selector: selector) }
        public var bytes: [UInt8]? { data.flatMap(ByteCodec.bytes(hex:)) }
    }

    public struct Change: Sendable, Equatable {
        public var address: ControlAddress
        public var before: Entry?
        public var after: Entry?
    }

    public var device: String
    public var firmware: String?
    public var units: [Unit]
    public var entries: [Entry]

    public init(device: String, firmware: String? = nil, units: [Unit], entries: [Entry]) {
        self.device = device
        self.firmware = firmware
        self.units = units
        self.entries = entries
    }

    /// Reads every selector of every extension unit. Sends GET requests only.
    public static func capture(
        transport: any ControlTransport,
        device: String,
        firmware: String? = nil
    ) -> SelectorScan {
        var entries: [Entry] = []
        for unit in transport.topology.extensionUnits {
            let selectorCount = max(unit.controls.count * 8, 32)
            for selector in 1...UInt8(min(selectorCount, 255)) {
                let address = ControlAddress(unit: unit.id, selector: selector)
                guard let length = try? transport.length(of: address) else { continue }
                let info = (try? transport.info(of: address)) ?? 0
                var data: String?
                if info & 1 != 0, length > 0, length <= 1024,
                    let bytes = try? transport.current(address, length: length)
                {
                    data = ByteCodec.hex(bytes)
                }
                entries.append(Entry(unit: unit.id, selector: selector, length: length, info: info, data: data))
            }
        }
        let units = transport.topology.extensionUnits.map { Unit(id: $0.id, guid: $0.guid) }
        return SelectorScan(device: device, firmware: firmware, units: units, entries: entries)
    }

    /// Selectors whose length or data differ. Pass an idle scan as `drift` to drop selectors that change on their own.
    public func changes(to other: SelectorScan, ignoringDriftIn drift: SelectorScan? = nil) -> [Change] {
        let drifting = Set(drift.map { changes(to: $0).map(\.address) } ?? [])
        let before = Dictionary(entries.map { ($0.address, $0) }) { first, _ in first }
        let after = Dictionary(other.entries.map { ($0.address, $0) }) { first, _ in first }
        return Set(before.keys).union(after.keys)
            .filter { !drifting.contains($0) && !Self.sameValue(before[$0], after[$0]) }
            .sorted { ($0.unit, $0.selector) < ($1.unit, $1.selector) }
            .map { Change(address: $0, before: before[$0], after: after[$0]) }
    }

    private static func sameValue(_ lhs: Entry?, _ rhs: Entry?) -> Bool {
        lhs?.length == rhs?.length && lhs?.data == rhs?.data
    }
}

extension SelectorScan {
    /// Reads a scan saved as JSON by `linkctl diag scan`, or the text printed by the original `uvcprobe` tool.
    public init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        if let scan = try? JSONDecoder().decode(SelectorScan.self, from: data) {
            self = scan
            return
        }
        guard let text = String(data: data, encoding: .utf8), let dump = ProbeDump(text: text) else {
            throw CameraError.malformedResponse("\(url.lastPathComponent) is not a scan")
        }
        self = dump.scan
    }
}

/// The text output of the original `uvcprobe` tool, parsed. Kept so old captures still compare against new scans.
public struct ProbeDump: Sendable, Equatable {
    public struct StandardValue: Sendable, Equatable {
        public var current: [UInt8]
        public var minimum: [UInt8]
        public var maximum: [UInt8]
    }

    public var topology: UVCTopology
    public var scan: SelectorScan
    /// Standard control readings by the name the tool printed, such as "zoom abs".
    public var standard: [String: StandardValue]

    public init?(text: String) {
        var deviceName = "unknown"
        var controlInterface: UInt8 = 0
        var cameraTerminal: UVCTopology.Unit?
        var processingUnit: UVCTopology.Unit?
        var extensionUnits: [UVCTopology.ExtensionUnit] = []
        var entries: [SelectorScan.Entry] = []
        var standard: [String: StandardValue] = [:]
        var currentUnit: UInt8?

        func field(_ line: Substring, _ name: String) -> Substring? {
            guard let range = line.range(of: name + "=") else { return nil }
            let rest = line[range.upperBound...]
            if let next = rest.range(of: #" +[A-Za-z]+="#, options: .regularExpression) {
                return rest[..<next.lowerBound]
            }
            return rest
        }
        func bytes(_ text: Substring?) -> [UInt8] { text.flatMap { ByteCodec.bytes(hex: String($0)) } ?? [] }
        func word(_ text: Substring?) -> Substring? { text?.split(separator: " ").first }

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("Device: ") {
                let rest = line.dropFirst("Device: ".count)
                deviceName = String(rest[..<(rest.range(of: " vid=")?.lowerBound ?? rest.endIndex)])
            } else if line.hasPrefix("Extension unit id=") {
                guard let id = word(field(line, "id")).flatMap({ UInt8($0) }), let guid = word(field(line, "guid"))
                else { return nil }
                let count = word(field(line, "numControls")).flatMap { UInt8($0) } ?? 0
                extensionUnits.append(
                    UVCTopology.ExtensionUnit(
                        id: id, guid: String(guid), controlCount: count, controls: bytes(field(line, "bmControls")))
                )
            } else if line.hasPrefix("Camera terminal id=") {
                guard let id = word(field(line, "id")).flatMap({ UInt8($0) }) else { return nil }
                cameraTerminal = UVCTopology.Unit(id: id, controls: bytes(field(line, "bmControls")))
            } else if line.hasPrefix("Processing unit id=") {
                guard let id = word(field(line, "id")).flatMap({ UInt8($0) }) else { return nil }
                processingUnit = UVCTopology.Unit(id: id, controls: bytes(field(line, "bmControls")))
            } else if line.hasPrefix("VideoControl interface=") {
                controlInterface = word(field(line, "interface")).flatMap { UInt8($0) } ?? 0
            } else if line.hasPrefix("Extension unit "), line.hasSuffix(" selectors:") {
                currentUnit = line.split(separator: " ").dropFirst(2).first.flatMap { UInt8($0) }
            } else if line.hasPrefix("  sel ") {
                let parts = line.split(separator: " ")
                guard let unit = currentUnit, parts.count >= 6, let selector = UInt8(parts[1]),
                    let length = Int(parts[3]), let info = UInt8(parts[5], radix: 16)
                else { return nil }
                entries.append(
                    SelectorScan.Entry(unit: unit, selector: selector, length: length, info: info, data: nil))
            } else if line.hasPrefix("      "), !entries.isEmpty {
                let more = line.trimmingCharacters(in: .whitespaces)
                let index = entries.count - 1
                entries[index].data = entries[index].data.map { $0 + " " + more } ?? more
            } else if line.hasPrefix("  "), let current = line.range(of: " cur=") {
                let name = line[..<current.lowerBound].trimmingCharacters(in: .whitespaces)
                standard[name] = StandardValue(
                    current: bytes(field(line, "cur")),
                    minimum: bytes(field(line, "min")),
                    maximum: bytes(field(line, "max"))
                )
            }
        }

        guard !extensionUnits.isEmpty || cameraTerminal != nil || processingUnit != nil else { return nil }
        topology = UVCTopology(
            controlInterface: controlInterface,
            cameraTerminal: cameraTerminal,
            processingUnit: processingUnit,
            extensionUnits: extensionUnits
        )
        scan = SelectorScan(
            device: deviceName,
            units: extensionUnits.map { SelectorScan.Unit(id: $0.id, guid: $0.guid) },
            entries: entries
        )
        self.standard = standard
    }
}
