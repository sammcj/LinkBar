import ArgumentParser
import CameraDrivers
import CameraKit
import Foundation

@main
struct LinkCtl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "linkctl",
        abstract: "Control an Insta360 Link camera, or any UVC camera.",
        version: LinkBarVersion.current,
        subcommands: [
            Status.self, List.self, Controls.self, Get.self, SetControl.self, Zoom.self, Pan.self, Tilt.self,
            Centre.self, Mode.self, Format.self, PresetCommand.self, Diag.self,
        ]
    )
}

/// Exit code when a setting was accepted and is waiting for a stream.
let deferredExitCode = ExitCode(2)

struct CameraOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Serial number or part of the name. Needed only with several cameras.")
    var camera: String?
}

/// One open camera for the length of a command.
struct Session {
    let device: USBDeviceInfo
    let controller: CameraController
    /// Nil when the system cannot say whether the camera is in use.
    let streaming: Bool?

    static func open(_ options: CameraOptions) async throws -> Session {
        let connector = CameraDrivers.connector
        let device = try connector.select(options.camera)
        return Session(
            device: device,
            controller: try await connector.open(device),
            streaming: StreamMonitor(device: device)?.isRunning
        )
    }

    func descriptor(_ name: String) throws -> ControlDescriptor {
        guard let descriptor = controller.descriptor(for: ControlID(name)) else {
            throw CameraError.unknownControl(ControlID(name))
        }
        return descriptor
    }

    /// Writes settings, prints what the camera reports and records sticky choices.
    func apply(_ settings: CameraSettings, allowExperimental: Bool = false) async throws {
        if !allowExperimental {
            let experimental = settings.keys.filter { controller.descriptor(for: $0)?.experimental == true }.sorted()
            guard experimental.isEmpty else {
                let names = experimental.map(\.rawValue).joined(separator: ", ")
                throw ValidationError(
                    "\(names): the encoding has not been confirmed on hardware. Pass --experimental to write it.")
            }
        }
        // With no stream information, try the write. The driver reports an idle camera itself.
        let report = await controller.apply(settings, streaming: streaming ?? true)
        // What the camera settled on is remembered, so a clamped value is not asked for again at every stream.
        var chosen: CameraSettings = [:]
        for (id, value) in settings where report.failures[id] == nil && !report.ignored.contains(id) {
            chosen[id] = report.applied[id] ?? value
        }
        do {
            try SettingsStore().recordSticky(
                chosen, camera: controller.info.storageKey, controls: controller.controls)
        } catch {
            printError("The choice was not saved for the next stream: \(error.localizedDescription)")
        }
        for (id, value) in report.applied.sorted(by: { $0.key < $1.key }) where !report.ignored.contains(id) {
            print("\(id) = \(value)")
        }
        for id in report.ignored.sorted() {
            let live = report.applied[id].map { " It is at \($0)." } ?? ""
            printError("\(id): unchanged. The camera is controlling it right now.\(live)")
        }
        for (id, message) in report.failures.sorted(by: { $0.key < $1.key }) {
            printError("\(id): \(message)")
        }
        for id in report.deferred.sorted() {
            printError("\(id): not applied. The camera changes this only while an app is using its video.")
        }
        if !report.failures.isEmpty { throw ExitCode.failure }
        // A command that changed nothing has not done what was asked. A preset with some ignored parts has.
        if !report.ignored.isEmpty, report.ignored == Set(settings.keys) { throw ExitCode.failure }
        if !report.deferred.isEmpty { throw deferredExitCode }
    }
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the camera and every setting it reports.")

    @OptionGroup var options: CameraOptions
    @Flag(help: "Print JSON.") var json = false

    private struct Output: Encodable {
        let device: DeviceInfo
        let streaming: Bool?
        let settings: CameraSettings
    }

    func run() async throws {
        let session = try await Session.open(options)
        let settings = await session.controller.snapshot()
        let info = session.controller.info
        if json {
            try printJSON(Output(device: info, streaming: session.streaming, settings: settings))
            return
        }
        print("\(info.model)  [\(info.driver) driver]")
        if let firmware = info.firmware { print("firmware   \(firmware)") }
        if let serial = info.serial { print("serial     \(serial)") }
        if let speed = info.linkSpeed { print("link       \(speed.title)") }
        print("in use     \(session.streaming.map { $0 ? "yes" : "no" } ?? "unknown")")
        for group in ControlCategory.allCases {
            let rows = session.controller.controls.filter { $0.group == group }
            guard !rows.isEmpty else { continue }
            print("\n\(group.title)")
            for descriptor in rows {
                let value = settings[descriptor.id].map(\.description) ?? "-"
                let name = descriptor.id.rawValue.padding(toLength: 32, withPad: " ", startingAt: 0)
                print("  \(name) \(value)")
            }
        }
    }
}

struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List attached cameras and the driver for each.")

    @Flag(help: "Print JSON.") var json = false

    private struct Row: Encodable {
        let name: String
        let usbID: String
        let serial: String?
        let driver: String
        let link: String?
    }

    func run() async throws {
        let connector = CameraDrivers.connector
        let rows = connector.cameras().map {
            Row(
                name: $0.name, usbID: $0.usbID, serial: $0.serial, driver: connector.driverName(for: $0),
                link: $0.speed?.title)
        }
        if json {
            try printJSON(rows)
        } else if rows.isEmpty {
            print("No USB camera is attached.")
        } else {
            for row in rows {
                print("\(row.name)  \(row.usbID)  serial \(row.serial ?? "-")  \(row.driver) driver  \(row.link ?? "")")
            }
        }
    }
}

struct Controls: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the controls this camera offers and the values each accepts.")

    @OptionGroup var options: CameraOptions

    func run() async throws {
        let session = try await Session.open(options)
        for descriptor in session.controller.controls {
            var notes: [String] = []
            if descriptor.needsStream { notes.append("needs a running stream") }
            if descriptor.experimental { notes.append("experimental") }
            let name = descriptor.id.rawValue.padding(toLength: 32, withPad: " ", startingAt: 0)
            print("\(name) \(descriptor.expectedInput)" + (notes.isEmpty ? "" : "  [\(notes.joined(separator: ", "))]"))
        }
    }
}

struct Get: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print one control.")

    @OptionGroup var options: CameraOptions
    @Argument(help: "Control ID, as shown by 'linkctl controls'.") var control: String

    func run() async throws {
        let session = try await Session.open(options)
        let descriptor = try session.descriptor(control)
        guard let value = await session.controller.read([descriptor.id])[descriptor.id] else {
            throw CameraError.notApplied(descriptor.id, detail: "the camera does not report a value right now")
        }
        print(value)
    }
}

struct SetControl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "Set one control.")

    @OptionGroup var options: CameraOptions
    @Flag(help: "Allow controls whose encoding has not been confirmed on hardware.") var experimental = false
    @Argument(help: "Control ID, as shown by 'linkctl controls'.") var control: String
    @Argument(parsing: .allUnrecognized, help: "New value. A point is written x,y.") var value: [String]

    func run() async throws {
        let session = try await Session.open(options)
        let descriptor = try session.descriptor(control)
        let parsed = try descriptor.parse(value.joined(separator: " "))
        try await session.apply([descriptor.id: parsed], allowExperimental: experimental)
    }
}

struct Zoom: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Set zoom as a multiplier, such as 1.5.")

    @OptionGroup var options: CameraOptions
    @Argument var multiplier: Double

    func run() async throws {
        try await Session.open(options).apply([.zoom: .number(multiplier)])
    }
}

/// Moves one axis of the framing point and leaves the other where it is.
private func moveFraming(_ options: CameraOptions, x: Double? = nil, y: Double? = nil) async throws {
    let session = try await Session.open(options)
    guard session.controller.descriptor(for: .framingCentre) != nil else {
        throw CameraError.unknownControl(.framingCentre)
    }
    var current = (x: 0.0, y: 0.0)
    if case .point(let liveX, let liveY) = await session.controller.read([.framingCentre])[.framingCentre] {
        current = (liveX, liveY)
    }
    try await session.apply([.framingCentre: .point(x: x ?? current.x, y: y ?? current.y)])
}

/// A percentage that may be negative. ArgumentParser reads a leading "-" as an option, so the words are
/// taken as written and parsed here.
struct PercentArgument: ParsableArguments {
    @Argument(parsing: .allUnrecognized, help: "Percent of the frame, from -100 to 100.")
    var words: [String] = []

    func fraction() throws -> Double {
        guard words.count == 1, let percent = Double(words[0]), (-100...100).contains(percent) else {
            throw ValidationError("Expected one number from -100 to 100.")
        }
        return percent / 100
    }
}

struct Pan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move the view left or right. -100 is the left edge of the frame, 100 the right.",
        discussion: "How far the view can move depends on zoom. At 1x it cannot move at all."
    )

    @OptionGroup var options: CameraOptions
    @OptionGroup var percent: PercentArgument

    func run() async throws {
        try await moveFraming(options, x: try percent.fraction())
    }
}

struct Tilt: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move the view up or down. 100 is the top edge of the frame, -100 the bottom.")

    @OptionGroup var options: CameraOptions
    @OptionGroup var percent: PercentArgument

    func run() async throws {
        try await moveFraming(options, y: try percent.fraction())
    }
}

struct Centre: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move the view back to the middle of the frame.", aliases: ["center"])

    @OptionGroup var options: CameraOptions

    func run() async throws {
        try await moveFraming(options, x: 0, y: 0)
    }
}

struct Mode: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Switch mode: normal, auto-framing, whiteboard or deskview.",
        discussion: "The camera changes mode only while an app is using its video. Exit code 2 means it was idle."
    )

    @OptionGroup var options: CameraOptions
    @Argument var mode: String

    func run() async throws {
        let session = try await Session.open(options)
        let wanted = try session.descriptor(ControlID.mode.rawValue).parse(mode)
        let current = await session.controller.read([.mode])[.mode]
        // A mode can bring defaults for experimental controls. The driver chose those values, so they are let through.
        try await session.apply(session.controller.choosing(.mode, wanted, from: current), allowExperimental: true)
    }
}
