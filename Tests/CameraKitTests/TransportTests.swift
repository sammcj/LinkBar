import CameraKitTestSupport
import Foundation
import Testing

@testable import CameraKit

@Suite struct TopologyTests {
    /// A configuration descriptor with one video control interface holding a terminal, a processing unit and an extension unit.
    private static let descriptor: [UInt8] = {
        let configuration: [UInt8] = [9, 0x02, 0, 0, 2, 1, 0, 0x80, 50]
        let controlInterface: [UInt8] = [9, 0x04, 3, 0, 1, 0x0E, 0x01, 0, 0]
        let cameraTerminal: [UInt8] = [18, 0x24, 0x02, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0x20, 0x7a, 0x02]
        let processingUnit: [UInt8] = [11, 0x24, 0x05, 5, 1, 0, 0, 2, 0x5f, 0x14, 0]
        let guid: [UInt8] = [
            0x2d, 0x67, 0xf1, 0xfa, 0x1b, 0xb7, 0x93, 0x47, 0x8c, 0x91, 0x7b, 0x1c, 0x9b, 0x7f, 0x95, 0xf8,
        ]
        let extensionUnit: [UInt8] = [29, 0x24, 0x06, 9] + guid + [11, 1, 5, 4, 0xff, 0xff, 0xff, 0xff, 0]
        let streamingInterface: [UInt8] = [9, 0x04, 4, 0, 0, 0x0E, 0x02, 0, 0]
        // A unit under the streaming interface must be ignored.
        let strayUnit: [UInt8] = [11, 0x24, 0x05, 77, 1, 0, 0, 2, 0xff, 0xff, 0]
        return configuration + controlInterface + cameraTerminal + processingUnit + extensionUnit + streamingInterface
            + strayUnit
    }()

    @Test func descriptorWalkFindsUnitsOfTheControlInterface() throws {
        let topology = try UVCTopology(configurationDescriptor: Self.descriptor)
        #expect(topology.controlInterface == 3)
        #expect(topology.cameraTerminal == UVCTopology.Unit(id: 1, controls: [0x20, 0x7a, 0x02]))
        #expect(topology.processingUnit == UVCTopology.Unit(id: 5, controls: [0x5f, 0x14]))
        #expect(topology.extensionUnits.count == 1)
        #expect(topology.extensionUnit(guid: "faf1672d-b71b-4793-8c91-7b1c9b7f95f8")?.id == 9)
    }

    @Test func descriptorWithoutVideoControlIsRejected() {
        #expect(throws: CameraError.self) {
            try UVCTopology(configurationDescriptor: [
                9, 0x02, 0, 0, 1, 1, 0, 0x80, 50, 9, 0x04, 0, 0, 1, 0x03, 0, 0, 0,
            ])
        }
    }

    @Test func advertisedBitsAreReadAcrossBytes() {
        let unit = UVCTopology.Unit(id: 1, controls: [0x20, 0x7a, 0x02])
        #expect(unit.advertises(bit: 9))
        #expect(unit.advertises(bit: 17))
        #expect(!unit.advertises(bit: 1))
        #expect(!unit.advertises(bit: 40))
    }
}

@Suite struct ProbeFixtureTests {
    private let dump = Fixtures.link2CPro

    @Test func fixtureDescribesTheLink2CPro() {
        #expect(dump.topology.controlInterface == 0)
        #expect(dump.topology.cameraTerminal?.id == 1)
        #expect(dump.topology.processingUnit?.id == 5)
        #expect(dump.topology.extensionUnits.map(\.id) == [9, 10, 11])
        #expect(dump.scan.entries.count == 96)
        let videoMode = dump.scan.entries.first { $0.unit == 9 && $0.selector == 2 }
        #expect(videoMode?.length == 61)
        #expect(videoMode?.bytes?.count == 61)
        #expect(dump.standard["zoom abs"]?.maximum == [0x90, 0x01])
    }

    @Test func scanOfTheFakeCameraMatchesTheFixture() {
        let scan = SelectorScan.capture(transport: FakeTransport(dump: dump), device: dump.scan.device)
        #expect(scan == dump.scan)
    }

    @Test func diffReportsChangedSelectorsAndDropsDrift() throws {
        let before = dump.scan
        var after = before
        var idle = before
        let audio = try #require(after.entries.firstIndex { $0.unit == 10 && $0.selector == 0x1f })
        after.entries[audio].data = "02"
        let drifting = try #require(after.entries.firstIndex { $0.unit == 9 && $0.selector == 0x19 })
        after.entries[drifting].data = "a0 00"
        idle.entries[drifting].data = "9e 00"

        #expect(
            before.changes(to: after).map(\.address) == [
                ControlAddress(unit: 9, selector: 0x19), ControlAddress(unit: 10, selector: 0x1f),
            ])
        let filtered = before.changes(to: after, ignoringDriftIn: idle)
        #expect(filtered.map(\.address) == [ControlAddress(unit: 10, selector: 0x1f)])
        #expect(filtered.first?.after?.data == "02")
    }

    @Test func scanFilesLoadFromJSONAndProbeText() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = folder.appending(path: "scan.json")
        try JSONEncoder().encode(dump.scan).write(to: json)
        #expect(try SelectorScan(contentsOf: json) == dump.scan)

        let junk = folder.appending(path: "junk.txt")
        try Data("not a scan".utf8).write(to: junk)
        #expect(throws: CameraError.self) { try SelectorScan(contentsOf: junk) }
    }
}

@Suite struct StandardControlTests {
    private let transport = FakeTransport(dump: Fixtures.link2CPro)

    @Test func onlyAdvertisedAndAnsweringControlsAreOffered() {
        let controls = UVCStandardControls(transport: transport)
        let ids = Set(controls.descriptors.map(\.id))
        #expect(
            ids == [
                .zoom, .focusAuto, .focusDistance, .brightness, .contrast, .saturation, .sharpness, .whiteBalanceAuto,
                .whiteBalanceTemperature,
            ])
        let zoom = controls.descriptors.first { $0.id == .zoom }
        #expect(zoom?.kind == .range(min: 1, max: 4, step: 0.01))
        let temperature = controls.descriptors.first { $0.id == .whiteBalanceTemperature }
        #expect(temperature?.kind == .range(min: 2000, max: 10000, step: 1))
        #expect(temperature?.overriddenBy == .whiteBalanceAuto)
    }

    @Test func defaultsComeFromTheCamera() {
        let transport = FakeTransport(
            topology: Fixtures.link2CPro.topology,
            controls: [
                ControlAddress(unit: 5, selector: 0x02): .init(
                    current: [70, 0], minimum: [0, 0], maximum: [100, 0], defaultValue: [50, 0]),
                ControlAddress(unit: 5, selector: 0x03): .init(current: [50, 0], minimum: [0, 0], maximum: [100, 0]),
                ControlAddress(unit: 5, selector: 0x0B): .init(current: [0], defaultValue: [1]),
            ])
        let defaults = Dictionary(
            uniqueKeysWithValues: UVCStandardControls(transport: transport).descriptors.map { ($0.id, $0.defaultValue) }
        )
        #expect(defaults[.brightness] == .number(50))
        #expect(defaults[.whiteBalanceAuto] == .bool(true))
        #expect(defaults[.contrast] == .some(nil))
    }

    @Test func zoomIsAMultiplierOnTheWire() throws {
        let controls = UVCStandardControls(transport: transport)
        #expect(try controls.read(.zoom) == .number(1))
        #expect(try controls.write(.zoom, .number(2.5)) == .number(2.5))
        #expect(
            transport.writes.last
                == FakeTransport.Write(address: ControlAddress(unit: 1, selector: 0x0B), bytes: [0xfa, 0x00]))
        #expect(try controls.write(.zoom, .number(99)) == .number(4))
    }

    @Test func togglesAndRangesWriteLittleEndian() throws {
        let controls = UVCStandardControls(transport: transport)
        #expect(try controls.write(.whiteBalanceAuto, .bool(false)) == .bool(false))
        #expect(try controls.write(.whiteBalanceTemperature, .number(5600)) == .number(5600))
        #expect(transport[ControlAddress(unit: 5, selector: 0x0A)] == [0xe0, 0x15])
        #expect(throws: CameraError.self) { try controls.read(.gain) }
    }

    @Test func antiFlickerAppearsWhenTheCameraAnswers() throws {
        transport[ControlAddress(unit: 5, selector: 0x05)] = [0x01]
        let controls = UVCStandardControls(transport: transport)
        #expect(try controls.read(.antiFlicker) == .choice("50hz"))
        #expect(try controls.write(.antiFlicker, .choice("60hz")) == .choice("60hz"))
        #expect(transport[ControlAddress(unit: 5, selector: 0x05)] == [0x02])
    }

    @Test func genericDriverServesAnyUVCCamera() async throws {
        let device = USBDeviceInfo(registryID: 7, vendorID: 0x046d, productID: 0x0825, name: "Other camera")
        let connector = CameraConnector(factories: [])
        let controller = try connector.open(device, transport: transport)
        #expect(controller.info.driver == "Generic UVC")
        #expect(controller.info.model == "Other camera")
        let report = await controller.apply([.brightness: .number(60), .zoom: .number(2)], streaming: false)
        #expect(report.applied == [.brightness: .number(60), .zoom: .number(2)])
        #expect(await controller.snapshot()[.brightness] == .number(60))
    }
}

@Suite struct IdentityTests {
    private let device = Fixtures.link2CProDevice

    @Test func captureIDsFollowTheSystemFormat() {
        #expect(CameraIdentity.captureUniqueID(for: device) == "0x14200002e1a4c05")
        #expect(CameraIdentity.captureModelFragment(for: device) == "VendorID_11802 ProductID_19461")
        #expect(device.usbID == "2e1a:4c05")
        #expect(DeviceInfo(device: device, driver: "Test").storageKey == "2e1a:4c05")
        #expect(DeviceInfo(device: device, driver: "Test", serial: "ABC").storageKey == "ABC")
        #expect(USBLinkSpeed.high.title == "USB 2 (480 Mb/s)")
        #expect(USBLinkSpeed(bitsPerSecond: 10_000_000_000).title == "USB 3 (10 Gb/s)")
    }

    @Test func exactMatchBeatsModelMatch() {
        let candidates = [
            (uid: "0x99900002e1a4c05", model: "UVC Camera VendorID_11802 ProductID_19461"),
            (uid: "0x14200002E1A4C05", model: "UVC Camera VendorID_11802 ProductID_19461"),
            (uid: "built-in", model: "FaceTime HD Camera"),
        ]
        let match = CameraIdentity.bestMatch(for: device, in: candidates, uniqueID: \.uid, modelID: \.model)
        #expect(match?.uid == "0x14200002E1A4C05")
        let onlyModel = CameraIdentity.bestMatch(
            for: device, in: [candidates[0], candidates[2]], uniqueID: \.uid, modelID: \.model)
        #expect(onlyModel?.uid == "0x99900002e1a4c05")
        #expect(CameraIdentity.bestMatch(for: device, in: [candidates[2]], uniqueID: \.uid, modelID: \.model) == nil)
    }

    @Test func microphoneMatchesByUSBIDOrName() {
        #expect(HostAudioControls.matches(modelUID: "Insta360 Link 2C Pro:2E1A:4C05", name: "x", device: device))
        #expect(HostAudioControls.matches(modelUID: "", name: "Insta360 Link 2C Pro", device: device))
        #expect(!HostAudioControls.matches(modelUID: "Yeti:B58E:9E84", name: "Yeti", device: device))
    }

    @Test func cameraSelectionPrefersAQueryThenTheFirst() throws {
        let other = USBDeviceInfo(registryID: 2, vendorID: 1, productID: 2, name: "Desk camera", serial: "ABC")
        let connector = CameraConnector(factories: [])
        #expect(try connector.select("ABC", from: [device, other]) == other)
        #expect(try connector.select("desk", from: [device, other]) == other)
        #expect(try connector.select(nil, from: [other, device]) == other)
        #expect(throws: CameraError.self) { try connector.select("nothing", from: [device]) }
        #expect(throws: CameraError.self) { try connector.select(nil, from: []) }
    }
}
