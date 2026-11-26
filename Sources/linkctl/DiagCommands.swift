import ArgumentParser
import CameraDrivers
import CameraKit
import Foundation

struct Diag: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Inspect the camera's raw controls. Used to work out what a setting does on the wire.",
        subcommands: [Probe.self, Scan.self, Diff.self, Raw.self, MicLatency.self]
    )
}

/// A byte written as decimal or as hex with a 0x prefix.
struct ByteArgument: ExpressibleByArgument {
    let value: UInt8

    init?(argument: String) {
        let lowered = argument.lowercased()
        let parsed = lowered.hasPrefix("0x") ? UInt8(lowered.dropFirst(2), radix: 16) : UInt8(lowered)
        guard let parsed else { return nil }
        value = parsed
    }
}

private func openTransport(_ options: CameraOptions) throws -> (device: USBDeviceInfo, transport: USBControlTransport) {
    let device = try CameraDrivers.connector.select(options.camera)
    return (device, try USBControlTransport(device: device))
}

struct Probe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the camera's units, standard controls and vendor selectors. Sends read requests only.")

    @OptionGroup var options: CameraOptions

    func run() async throws {
        let (device, transport) = try openTransport(options)
        let topology = transport.topology
        print("\(device.name)  \(device.usbID)  \(device.speed?.title ?? "")")
        print("video control interface \(topology.controlInterface)")
        if let terminal = topology.cameraTerminal {
            print("camera terminal \(terminal.id)  controls \(ByteCodec.hex(terminal.controls))")
        }
        if let unit = topology.processingUnit {
            print("processing unit \(unit.id)  controls \(ByteCodec.hex(unit.controls))")
        }
        for unit in topology.extensionUnits {
            print("extension unit \(unit.id)  \(unit.guid)")
        }

        print("\nStandard controls")
        let standard = UVCStandardControls(transport: transport)
        for descriptor in standard.descriptors {
            let value = (try? standard.read(descriptor.id)).map(\.description) ?? "-"
            let name = descriptor.id.rawValue.padding(toLength: 32, withPad: " ", startingAt: 0)
            print("  \(name) \(value)  (\(descriptor.expectedInput))")
        }

        let scan = SelectorScan.capture(transport: transport, device: device.name)
        for unit in scan.units {
            print("\nExtension unit \(unit.id)")
            for entry in scan.entries where entry.unit == unit.id {
                let access = (entry.info & 1 != 0 ? "GET" : "   ") + (entry.info & 2 != 0 ? " SET" : "    ")
                let selector = "0x" + ByteCodec.hex([entry.selector])
                let length = String(entry.length).padding(toLength: 4, withPad: " ", startingAt: 0)
                print("  \(selector)  len \(length) \(access)  \(Self.shortened(entry.data))")
            }
        }
    }

    private static func shortened(_ data: String?) -> String {
        guard let data else { return "" }
        return data.count > 95 ? data.prefix(95) + " ..." : data
    }
}

struct Scan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read every vendor selector and save the values as JSON. Sends read requests only.",
        discussion: """
            To find what a feature changes: scan, change the feature in another app, scan again, then scan a third
            time without touching anything. 'linkctl diag diff before.json after.json --idle idle.json' shows
            the selectors that moved because of the feature.

            Scans include the serial number. Remove it before sharing a scan.
            """
    )

    @OptionGroup var options: CameraOptions
    @Option(name: .shortAndLong, help: "File to write. Prints to standard output when left out.") var out: String?

    func run() async throws {
        let (device, transport) = try openTransport(options)
        let scan = SelectorScan.capture(transport: transport, device: device.name)
        guard let out else { return try printJSON(scan) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(scan).write(to: URL(filePath: out), options: .atomic)
        print("Saved \(scan.entries.count) selectors to \(out).")
    }
}

struct Diff: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Compare two scans. Reads files only.",
        discussion: "Each file is a scan saved by 'linkctl diag scan' or the text output of the old uvcprobe tool."
    )

    @Argument var before: String
    @Argument var after: String
    @Option(help: "A scan taken while nothing changed. Selectors that differ in it are treated as noise.") var idle:
        String?

    func run() async throws {
        let first = try SelectorScan(contentsOf: URL(filePath: before))
        let second = try SelectorScan(contentsOf: URL(filePath: after))
        let drift = try idle.map { try SelectorScan(contentsOf: URL(filePath: $0)) }
        let changes = first.changes(to: second, ignoringDriftIn: drift)
        guard !changes.isEmpty else { return print("No differences.") }
        for change in changes {
            print("unit \(change.address.unit) selector 0x\(ByteCodec.hex([change.address.selector]))")
            print("  before  \(Self.describe(change.before))")
            print("  after   \(Self.describe(change.after))")
        }
    }

    private static func describe(_ entry: SelectorScan.Entry?) -> String {
        guard let entry else { return "(absent)" }
        return "len \(entry.length)  \(entry.data ?? "(not readable)")"
    }
}

struct Raw: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Read or write one control by unit and selector.", subcommands: [RawGet.self, RawSet.self])
}

struct RawGet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one control.")

    @OptionGroup var options: CameraOptions
    @Argument(help: "Unit ID, as shown by 'linkctl diag probe'.") var unit: ByteArgument
    @Argument(help: "Selector, decimal or 0x hex.") var selector: ByteArgument
    @Option(help: "Bytes to ask for. Default: the length the camera reports.") var length: Int?

    func run() async throws {
        let (_, transport) = try openTransport(options)
        let address = ControlAddress(unit: unit.value, selector: selector.value)
        let wanted = try length ?? transport.length(of: address)
        print(ByteCodec.hex(try transport.current(address, length: wanted)))
    }
}

struct RawSet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Write one control. For reverse engineering only.",
        discussion: """
            Needs --unsafe. Selectors that change the USB mode, storage mode or factory state are always refused,
            and so are vendor selectors with no known function. The payload is padded with zeros to the length
            the camera reports.
            """
    )

    @OptionGroup var options: CameraOptions
    @Flag(name: .customLong("unsafe"), help: "Confirm that a wrong value can leave the camera in a bad state.")
    var allowUnsafe = false
    @Argument(help: "Unit ID, as shown by 'linkctl diag probe'.") var unit: ByteArgument
    @Argument(help: "Selector, decimal or 0x hex.") var selector: ByteArgument
    @Argument(help: "Payload bytes in hex, such as: 01 00") var bytes: [String]

    func run() async throws {
        guard allowUnsafe else { throw ValidationError("Raw writes need --unsafe.") }
        guard var payload = ByteCodec.bytes(hex: bytes.joined(separator: " ")), !payload.isEmpty else {
            throw ValidationError("The payload must be hex bytes, such as: 01 00")
        }
        let (device, transport) = try openTransport(options)
        let address = ControlAddress(unit: unit.value, selector: selector.value)

        let topology = transport.topology
        if let extensionUnit = topology.extensionUnits.first(where: { $0.id == unit.value }) {
            guard CameraDrivers.allowsRawWrite(to: device, unitGUID: extensionUnit.guid, selector: selector.value)
            else {
                throw CameraError.forbidden(
                    "unit \(unit.value) selector 0x\(ByteCodec.hex([selector.value])) is not on the list of selectors safe to write"
                )
            }
            // Only extension unit controls report a length.
            let reported = try transport.length(of: address)
            guard payload.count <= reported else {
                throw ValidationError(
                    "The camera reports \(reported) bytes for this control. \(payload.count) were given.")
            }
            payload += [UInt8](repeating: 0, count: reported - payload.count)
        } else if ![topology.cameraTerminal?.id, topology.processingUnit?.id].contains(unit.value) {
            throw CameraError.forbidden("unit \(unit.value) is not a control unit of this camera")
        }
        try transport.set(address, payload)
        let readback = (try? transport.current(address, length: payload.count)).map { ByteCodec.hex($0) }
        print("wrote  \(ByteCodec.hex(payload))")
        print("reads  \(readback ?? "(not readable)")")
    }
}
