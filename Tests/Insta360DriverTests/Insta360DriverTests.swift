import CameraDrivers
import CameraKit
import CameraKitTestSupport
import Foundation
import Testing

@testable import Insta360Driver

private let primary: UInt8 = 9
private let secondary: UInt8 = 10
private let videoMode = ControlAddress(unit: primary, selector: 0x02)
private let hostPTZ = ControlAddress(unit: secondary, selector: 0x13)
private let zoom = ControlAddress(unit: 1, selector: 0x0B)
private let deviceStatus = ControlAddress(unit: primary, selector: 0x0b)

/// The fixture camera, plus the behaviour the real one shows after a write.
private func simulatedCamera(streaming: Bool) -> FakeTransport {
    let transport = FakeTransport(dump: Fixtures.link2CPro)
    // The fixture was read from an idle camera. Byte 3 of the status is 1 while a stream is open.
    if streaming, var status = transport[deviceStatus], status.count > 3 {
        status[3] = 1
        transport[deviceStatus] = status
    }
    transport.onSet { transport, address, bytes in
        switch address {
        case videoMode:
            // The camera reports "pending" first. It reaches the new mode only while a stream is running.
            var pending = transport[videoMode] ?? []
            pending[0] = 0xff
            transport[videoMode] = pending
            if streaming {
                var settled = pending
                settled[0] = bytes[0]
                transport.settle(videoMode, to: settled, afterReads: 3)
            }
            return true
        case hostPTZ:
            var payload = transport[videoMode] ?? []
            payload.replaceSubrange(0x26..<0x2a, with: bytes[2..<6])
            transport.settle(videoMode, to: payload, afterReads: 2)
            return false
        default:
            return false
        }
    }
    return transport
}

/// A camera that ignores its first requests, as one does just after it is plugged in. Counts reads.
private final class SlowStartTransport: ControlTransport, @unchecked Sendable {
    private let base = simulatedCamera(streaming: true)
    private let lock = NSLock()
    private var failuresLeft: Int
    private var counted: [ControlAddress: Int] = [:]

    init(failures: Int) { failuresLeft = failures }

    var topology: UVCTopology { base.topology }
    func reads(of address: ControlAddress) -> Int { lock.withLock { counted[address] ?? 0 } }

    func get(_ request: UVCRequest, _ address: ControlAddress, length: Int) throws -> [UInt8] {
        try lock.withLock {
            if failuresLeft > 0 {
                failuresLeft -= 1
                throw CameraError.requestFailed(address, code: FakeTransport.stall)
            }
            if request == .getCur { counted[address, default: 0] += 1 }
        }
        return try base.get(request, address, length: length)
    }

    func set(_ address: ControlAddress, _ bytes: [UInt8]) throws { try base.set(address, bytes) }
}

private func makeDriver(_ transport: any ControlTransport) throws -> Insta360Driver {
    try Insta360Driver(device: Fixtures.link2CProDevice, transport: transport, profile: .link2CPro, clock: .instant)
}

@Suite struct PayloadTests {
    @Test func modeRequestCarriesTheDefaultsTheCameraNeeds() {
        let payload = VideoModePayload.request(mode: .autoFraming, fixedLens: true, reportedLength: 61)
        #expect(payload.count == 61)
        #expect(payload[0] == 7)
        #expect(Array(payload[0x26..<0x2a]) == [0xff, 0xff, 0xff, 0xff])
        #expect(Array(payload[0x2a..<0x2e]) == [0x1a, 0x0e, 0x00, 0x00])
        #expect(Array(payload[0x2e..<0x32]) == [0x1a, 0x0e, 0x00, 0x00])
        #expect(Array(payload[0x32..<0x36]) == [0x00, 0x00, 0x3e, 0xfe])
        #expect(payload[0x36...].allSatisfy { $0 == 0 })
    }

    @Test func whiteboardAndGimbalRequestsDiffer() {
        let whiteboard = VideoModePayload.request(mode: .whiteboard, fixedLens: true, reportedLength: 61)
        #expect(Array(whiteboard[0x32..<0x36]) == [0, 0, 0, 0])
        let gimbal = VideoModePayload.request(mode: .normal, fixedLens: false, reportedLength: 0)
        #expect(gimbal.count == 56)
        #expect(Array(gimbal[0x26..<0x2a]) == [0x1a, 0x0e, 0x00, 0x00])
    }

    @Test func cropTravelGrowsWithZoom() {
        #expect(CropFraming.travel(zoom: 1) == 0)
        // 24% of the frame at 2x and 36.5% at 4x, as measured on the camera.
        #expect(abs(Double(CropFraming.travel(zoom: 2)) / 65535 - 0.24) < 0.001)
        #expect(abs(Double(CropFraming.travel(zoom: 4)) / 65535 - 0.365) < 0.001)
        #expect(CropFraming.ratio(1, zoom: 1) == 0x7fff)
        #expect(CropFraming.ratio(-1, zoom: 2) == UInt16(0x7fff - CropFraming.travel(zoom: 2)))
        #expect(CropFraming.ratio(0.1, zoom: 4) == UInt16(0x7fff + 3277))
    }

    @Test func framingRequestPutsYDownAndEndsWithTheConstantBytes() {
        let request = CropFraming.request(x: 0.1, y: 0.2, zoom: 4)
        #expect(request.bytes.count == 8)
        #expect(Array(request.bytes[0..<2]) == [0x90, 0x01])
        #expect(request.x == UInt16(0x7fff + 3277))
        #expect(request.y == UInt16(0x7fff - 6553))
        #expect(Array(request.bytes[6...]) == [0x14, 0x14])
    }

    @Test func firmwareIsFoundInTheDeviceInfoPayload() {
        let info = Fixtures.link2CPro.scan.entries.first { $0.unit == primary && $0.selector == 0x03 }
        #expect(DeviceInfoPayload.firmware(in: info?.bytes ?? []) == "v0.3.5.8")
        #expect(DeviceInfoPayload.firmware(in: [0, 1, 2]) == nil)
    }
}

@Suite struct DriverTests {
    @Test func theDriverDescribesTheCamera() throws {
        let driver = try makeDriver(simulatedCamera(streaming: true))
        #expect(driver.info.model == "Insta360 Link 2C Pro")
        #expect(driver.info.firmware == "v0.3.5.8")
        #expect(driver.info.serial == "XXXXXXXXXXXXXX")
        #expect(driver.info.storageKey == "XXXXXXXXXXXXXX")
        #expect(driver.info.linkSpeed == .high)
        let ids = driver.controls.map(\.id)
        #expect(ids.prefix(3) == [.mode, .zoom, .framingCentre])
        #expect(
            Set(ids).isSuperset(of: [
                .brightness, .audioMode, .audioNoiseReduction, .exposureAuto, .hdr, .exposureShutter,
            ]))
        #expect(Set(ids).count == ids.count)
        let mode = driver.controls.first { $0.id == .mode }
        #expect(mode?.needsStream == true)
        // Idle, the camera drops a zoom write within seconds and ignores the crop.
        #expect(driver.controls.filter(\.needsStream).map(\.id) == [.mode, .zoom, .framingCentre])
        #expect(
            mode?.kind
                == .choice([
                    ControlOption("normal", "Normal"),
                    // Auto framing starts on head framing when the user switches it on.
                    ControlOption("auto-framing", "Auto framing", defaults: [.compositionStyle: .choice("head")]),
                    ControlOption("whiteboard", "Whiteboard"), ControlOption("deskview", "DeskView"),
                ]))
    }

    @Test func liveStateIsReadFromTheFixture() async throws {
        let driver = try makeDriver(simulatedCamera(streaming: true))
        let settings = try await driver.read(Set(driver.controls.map(\.id)))
        #expect(settings[.mode] == .choice("normal"))
        #expect(settings[.zoom] == .number(1))
        #expect(settings[.framingCentre] == .point(x: 0.037, y: -0.109))
        #expect(settings[.brightness] == .number(50))
        #expect(settings[.audioMode] == .choice("standard"))
        #expect(settings[.audioNoiseReduction] == .bool(true))
        #expect(settings[.exposureAuto] == .bool(true))
        #expect(settings[.exposureISO] == .number(157))
        #expect(settings[.exposureShutter] == .choice("100"))
        #expect(settings[.exposureCompensation] == .number(0))
        #expect(settings[.hdr] == .bool(true))
        #expect(settings[.flipVertical] == .bool(false))
        #expect(settings[.filter] == .choice("none"))
    }

    @Test func aStreamingCameraSettlesIntoTheNewMode() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.mode, .choice("auto-framing")) == .choice("auto-framing"))
        let request = try #require(transport.writes.last { $0.address == videoMode })
        #expect(request.bytes.count == 61)
        #expect(request.bytes[0] == 7)
        #expect(try await driver.read([.mode]) == [.mode: .choice("auto-framing")])
    }

    @Test func anIdleCameraReportsThatItNeedsAStream() async throws {
        let driver = try makeDriver(simulatedCamera(streaming: false))
        await #expect(throws: CameraError.needsStream(.mode)) { try await driver.write(.mode, .choice("whiteboard")) }
        // A pending mode is left out of the snapshot.
        #expect(try await driver.read([.mode]) == [:])
    }

    @Test func modesTheCameraLacksAreRefused() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        await #expect(throws: CameraError.self) { try await driver.write(.mode, .choice("tracking")) }
        #expect(transport.writes.isEmpty)
    }

    @Test func framingMovesTheCropWithinItsTravel() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.zoom, .number(2)) == .number(2))

        let result = try await driver.write(.framingCentre, .point(x: 0.25, y: 1))
        let request = try #require(transport.writes.last { $0.address == hostPTZ })
        #expect(Array(request.bytes[0..<2]) == [0xc8, 0x00])
        #expect(Array(request.bytes[6...]) == [0x14, 0x14])
        // y asked for the top edge. At 2x the crop can travel 48% of the way there.
        #expect(result == .point(x: 0.25, y: 0.48))
        #expect(try await driver.read([.framingCentre]) == [.framingCentre: .point(x: 0.25, y: 0.48)])
    }

    @Test func anIdleCameraReportsTheZoomItsNextStreamStartsWith() async throws {
        // Idle, the zoom control reads 1x. The camera has kept 1.5x from its last stream.
        let idle = try makeDriver(simulatedCamera(streaming: false))
        #expect(try await idle.read([.zoom]) == [.zoom: .number(1.5)])
        let streaming = try makeDriver(simulatedCamera(streaming: true))
        #expect(try await streaming.read([.zoom]) == [.zoom: .number(1)])
    }

    @Test func autoFramingKeepsZoomAndFramingToItself() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        _ = try await driver.write(.mode, .choice("auto-framing"))
        let sent = transport.writes.count
        let live = try await driver.read([.zoom, .framingCentre])
        // A manual write would fight the camera, so nothing is sent and the live value is reported.
        await #expect(throws: CameraError.cameraControlled(.zoom, live: live[.zoom])) {
            try await driver.write(.zoom, .number(3))
        }
        await #expect(throws: CameraError.cameraControlled(.framingCentre, live: live[.framingCentre])) {
            try await driver.write(.framingCentre, .point(x: 0.5, y: 0))
        }
        #expect(transport.writes.count == sent)
    }

    @Test func aCameraThatAnswersLateStillOpensWithItsSerialAndControls() throws {
        let driver = try makeDriver(SlowStartTransport(failures: 4))
        #expect(driver.info.serial == "XXXXXXXXXXXXXX")
        #expect(driver.controls.map(\.id).contains(.audioMode))
    }

    @Test func aCameraThatNeverAnswersIsAnError() {
        #expect(throws: CameraError.self) { try makeDriver(SlowStartTransport(failures: .max)) }
    }

    @Test func controlsThatShareTheFeatureMaskFetchItOnce() async throws {
        let transport = SlowStartTransport(failures: 0)
        let driver = try makeDriver(transport)
        let featureMask = ControlAddress(unit: primary, selector: 0x1b)
        let before = transport.reads(of: featureMask)
        let settings = try await driver.read(Set(driver.controls.map(\.id)))
        #expect(settings[.hdr] == .bool(true) && settings[.flipVertical] == .bool(false))
        #expect(transport.reads(of: featureMask) == before + 1)
    }

    @Test func framingCannotMoveAtOneTimesZoom() async throws {
        let driver = try makeDriver(simulatedCamera(streaming: true))
        #expect(try await driver.write(.framingCentre, .point(x: 0.5, y: -0.5)) == .point(x: 0, y: 0))
    }
}

@Suite struct VendorControlTests {
    @Test func audioModeIsOneByteOnTheSecondaryUnit() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.audioMode, .choice("focus")) == .choice("focus"))
        #expect(
            transport.writes == [
                FakeTransport.Write(address: ControlAddress(unit: secondary, selector: 0x1f), bytes: [2])
            ])
        #expect(try await driver.write(.audioNoiseReduction, .bool(false)) == .bool(false))
        #expect(transport[ControlAddress(unit: primary, selector: 0x07)] == [0])
    }

    @Test func exposureCompensationIsSignedHundredths() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.exposureCompensation, .number(-0.7)) == .number(-0.7))
        #expect(transport[ControlAddress(unit: primary, selector: 0x09)] == [0xba, 0xff])
        #expect(try await driver.write(.exposureCompensation, .number(0.3)) == .number(0.3))
        #expect(transport[ControlAddress(unit: primary, selector: 0x09)] == [0x1e, 0x00])
    }

    @Test func featureBitsChangeWithoutDisturbingTheOthers() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        let mask = ControlAddress(unit: primary, selector: 0x1b)
        #expect(transport[mask] == [0xcc, 0x01])
        #expect(try await driver.write(.hdr, .bool(false)) == .bool(false))
        #expect(transport[mask] == [0xc8, 0x01])
        #expect(try await driver.write(.flipVertical, .bool(true)) == .bool(true))
        #expect(transport[mask] == [0xc8, 0x11])
        #expect(try await driver.read([.mirror]) == [.mirror: .bool(true)])
    }

    @Test func leavingAutoExposureFirstHoldsTheCurrentExposure() async throws {
        let transport = simulatedCamera(streaming: true)
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.exposureAuto, .bool(false)) == .bool(false))
        #expect(
            transport.writes == [
                FakeTransport.Write(address: ControlAddress(unit: primary, selector: 0x19), bytes: [0x9d, 0x00]),
                FakeTransport.Write(address: ControlAddress(unit: primary, selector: 0x1d), bytes: [0x64, 0x00]),
                FakeTransport.Write(address: ControlAddress(unit: primary, selector: 0x1e), bytes: [0x01]),
            ])
        #expect(try await driver.write(.exposureShutter, .choice("50")) == .choice("50"))
        #expect(transport[ControlAddress(unit: primary, selector: 0x1d)] == [0x32, 0x00])
        #expect(try await driver.write(.exposureISO, .number(400)) == .number(400))
    }

    @Test func aWriteTheCameraDropsWhileBusyIsSentAgain() async throws {
        let transport = simulatedCamera(streaming: true)
        let compensation = ControlAddress(unit: primary, selector: 0x09)
        // The real camera ignores a write that arrives within about a second of another one.
        transport.onSet { transport, address, _ in
            address == compensation && transport.writes.count { $0.address == compensation } == 1
        }
        let driver = try makeDriver(transport)
        #expect(try await driver.write(.exposureCompensation, .number(1.5)) == .number(1.5))
        #expect(transport[compensation] == [0x96, 0x00])
        #expect(transport.writes.count { $0.address == compensation } == 2)
    }

    @Test func aShutterSpeedBetweenTheListedOnesReadsAsTheNearest() async throws {
        let transport = simulatedCamera(streaming: true)
        transport[ControlAddress(unit: primary, selector: 0x1d)] = [0x7d, 0x00]
        let driver = try makeDriver(transport)
        #expect(try await driver.read([.exposureShutter]) == [.exposureShutter: .choice("120")])
        #expect(try await driver.write(.exposureShutter, .choice("50")) == .choice("50"))
    }

    @Test func aValueTheCameraRefusesIsAnError() async throws {
        let transport = simulatedCamera(streaming: true)
        let audioMode = ControlAddress(unit: secondary, selector: 0x1f)
        // At 4K portrait the camera keeps the Original mode whatever is written.
        transport.onSet { transport, address, _ in
            guard address == audioMode else { return false }
            transport[audioMode] = [3]
            return true
        }
        let driver = try makeDriver(transport)
        await #expect(throws: CameraError.notApplied(.audioMode, detail: "the camera reports original")) {
            try await driver.write(.audioMode, .choice("wide"))
        }
    }
}

@Suite struct WriteSafetyTests {
    @Test func noRegistryEntryPointsAtANeverWriteAddress() {
        for control in VendorControl.registry {
            #expect(!Insta360WriteGuard.neverWrite.contains(control.address), "\(control.descriptor.id)")
            #expect(Insta360WriteGuard.rawWritable.contains(control.address), "\(control.descriptor.id)")
        }
        #expect(Insta360WriteGuard.rawWritable.isDisjoint(with: Insta360WriteGuard.neverWrite))
        #expect(Insta360WriteGuard.rawWritable.contains(Insta360.videoMode))
        #expect(Insta360WriteGuard.rawWritable.contains(Insta360.hostPTZ))
    }

    @Test func registryIDsAreUniqueAndOnlyUnseenControlsAreExperimental() {
        let ids = VendorControl.registry.map(\.descriptor.id)
        #expect(Set(ids).count == ids.count)
        let experimental = Set(VendorControl.registry.filter(\.descriptor.experimental).map(\.descriptor.id))
        #expect(
            experimental == [.audioMode, .audioNoiseReduction, .trackSpeed, .muteInPrivacy, .hostMicVolume])
    }

    @Test func rawWritesAreLimitedToKnownSafeSelectors() {
        let device = Fixtures.link2CProDevice
        let primaryGUID = Insta360.UnitRole.primary.guid
        #expect(CameraDrivers.allowsRawWrite(to: device, unitGUID: primaryGUID, selector: 0x07))
        for selector: UInt8 in [0x04, 0x0a, 0x0e, 0x11, 0x0c, 0x03, 0x1f] {
            #expect(!CameraDrivers.allowsRawWrite(to: device, unitGUID: primaryGUID, selector: selector))
        }
        #expect(
            !CameraDrivers.allowsRawWrite(
                to: device, unitGUID: Insta360.UnitRole.secondary.guid.lowercased(), selector: 0x0c))
        #expect(
            !CameraDrivers.allowsRawWrite(to: device, unitGUID: "00000000-0000-0000-0000-000000000000", selector: 0x07))
    }

    @Test func theDriverNeverWritesOutsideItsRegistry() async throws {
        let transport = simulatedCamera(streaming: true)
        let controller = try CameraDrivers.connector.open(Fixtures.link2CProDevice, transport: transport)
        #expect(controller.info.driver == "Insta360")
        // Opening and reading the camera sends no writes at all.
        _ = await controller.snapshot()
        #expect(transport.writes.isEmpty)

        let secondaryGUID = Insta360.UnitRole.secondary.guid
        _ = await controller.apply(
            [
                .mode: .choice("deskview"), .zoom: .number(2), .framingCentre: .point(x: 0.1, y: 0.1),
                .audioMode: .choice("wide"), .hdr: .bool(false), .filter: .choice("neon"),
            ], streaming: true)
        for write in transport.writes where write.address.unit >= primary {
            let guid = write.address.unit == primary ? Insta360.UnitRole.primary.guid : secondaryGUID
            #expect(Insta360WriteGuard.allowsRawWrite(unitGUID: guid, selector: write.address.selector))
        }
        #expect(transport.writes.count == 6)
    }

    @Test func otherInsta360ModelsFallBackToTheGenericDriver() {
        let gimbal = USBDeviceInfo(registryID: 3, vendorID: 0x2e1a, productID: 0x4c04, name: "Insta360 Link 2")
        #expect(CameraDrivers.connector.driverName(for: gimbal) == "Generic UVC")
        #expect(CameraDrivers.connector.driverName(for: Fixtures.link2CProDevice) == "Insta360")
    }
}
