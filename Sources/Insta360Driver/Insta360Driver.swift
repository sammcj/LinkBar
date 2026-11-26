import CameraKit
import Foundation

/// Driver for fixed-lens Insta360 Link cameras.
///
/// Standard controls go through `UVCStandardControls`. Modes, framing and the vendor registry are added on top.
/// Every wait the camera needs happens in here, so callers never sleep.
public actor Insta360Driver: CameraDriver {
    public nonisolated let info: DeviceInfo
    public nonisolated let controls: [ControlDescriptor]

    private let transport: any ControlTransport
    private let profile: DeviceProfile
    private let standard: UVCStandardControls
    private let units: [Insta360.UnitRole: UInt8]
    private let vendor: [ControlID: VendorControl]
    private let hasFraming: Bool
    private let clock: SettleClock
    private let queue = DispatchSerialQueue(label: "insta360.driver")

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init(
        device: USBDeviceInfo,
        transport: any ControlTransport,
        profile: DeviceProfile,
        clock: SettleClock = .blocking
    ) throws {
        self.transport = transport
        self.profile = profile
        self.clock = clock

        var units: [Insta360.UnitRole: UInt8] = [:]
        for role in Insta360.UnitRole.allCases {
            units[role] = transport.topology.extensionUnit(guid: role.guid)?.id
        }
        guard units[.primary] != nil else {
            throw CameraError.unsupported("\(device.name) has no Insta360 control unit")
        }
        self.units = units

        func address(_ selector: Insta360.Selector) -> ControlAddress? {
            units[selector.role].map { ControlAddress(unit: $0, selector: selector.selector) }
        }

        // A camera that was just plugged in can take a moment to answer. Everything below probes it once, so
        // wait for the video mode control first. Without this a slow start would drop controls and the serial.
        if let videoMode = address(Insta360.videoMode) {
            // A request can take a second to time out, so the wait is bounded by time as well as by count.
            let deadline = ContinuousClock.now + .seconds(3)
            var attempts = 0
            while (try? transport.length(of: videoMode)) == nil {
                attempts += 1
                guard attempts < 10, ContinuousClock.now < deadline else {
                    throw CameraError.unsupported("\(device.name) is not answering control requests")
                }
                clock.sleep(.milliseconds(300))
            }
        }

        let standard = UVCStandardControls(transport: transport)
        self.standard = standard
        hasFraming = profile.fixedLens && units[.secondary] != nil && standard.handles(.zoom)

        // Only controls the camera answers for are offered.
        var vendor: [ControlID: VendorControl] = [:]
        var vendorDescriptors: [ControlDescriptor] = []
        for control in VendorControl.registry {
            guard let target = address(control.address), (try? transport.length(of: target)) != nil else { continue }
            vendor[control.descriptor.id] = control
            vendorDescriptors.append(control.descriptor)
        }
        self.vendor = vendor

        var controls = [
            ControlDescriptor(
                id: .mode,
                title: "Mode",
                group: .mode,
                kind: .choice(profile.modes.map(\.option)),
                stage: .mode,
                needsStream: true
            )
        ]
        // This camera holds zoom and the crop only while an app is using its video. Idle, it takes a zoom
        // write, drops it again within seconds and ignores the crop.
        controls += standard.descriptors.filter { $0.id == .zoom }.map {
            ControlDescriptor(
                id: $0.id, title: $0.title, group: $0.group, kind: $0.kind, stage: $0.stage, needsStream: true)
        }
        if hasFraming {
            controls.append(
                ControlDescriptor(
                    id: .framingCentre, title: "Framing", group: .framing, kind: .point, stage: .framing,
                    needsStream: true)
            )
        }
        controls += standard.descriptors.filter { $0.id != .zoom }
        controls += vendorDescriptors
        self.controls = controls

        func payload(_ selector: Insta360.Selector) -> [UInt8] {
            guard let target = address(selector), let length = try? transport.length(of: target),
                let bytes = try? transport.current(target, length: length)
            else { return [] }
            return bytes
        }
        info = DeviceInfo(
            device: device,
            model: profile.model,
            driver: Insta360DriverFactory.driverName,
            serial: DeviceInfoPayload.serial(in: payload(Insta360.serialNumber)),
            firmware: DeviceInfoPayload.firmware(in: payload(Insta360.deviceInfo))
        )
    }

    public func read(_ ids: Set<ControlID>) throws -> CameraSettings {
        var settings: CameraSettings = [:]
        let needsModePayload = ids.contains(.mode) || ids.contains(.framingCentre)
        let modePayload = needsModePayload ? try? readModePayload() : nil
        // Several controls are bits of one feature mask, which is fetched once.
        var fetched: [ControlAddress: [UInt8]?] = [:]

        for id in ids {
            switch id {
            case .mode:
                if let mode = modePayload?.mode { settings[id] = .choice(mode.option.id) }
            case .framingCentre:
                if hasFraming, let centre = modePayload?.cropCentre {
                    settings[id] = CropFraming.point(x: centre.x, y: centre.y)
                }
            case .zoom:
                settings[id] = zoomKeptWhileIdle() ?? (try? standard.read(id))
            default:
                if standard.handles(id) {
                    settings[id] = try? standard.read(id)
                } else if let control = vendor[id], let target = try? address(control.address) {
                    // A failed read is remembered too, so a control that stalls is asked once.
                    if fetched[target] == nil { fetched.updateValue(try? readRaw(control).bytes, forKey: target) }
                    settings[id] = (fetched[target] ?? nil).flatMap(control.decode)
                }
            }
        }
        return settings
    }

    public func write(_ id: ControlID, _ value: ControlValue) throws -> ControlValue {
        switch (id, value) {
        case (.mode, .choice(let option)):
            guard let mode = VideoMode(optionID: option), profile.modes.contains(mode) else {
                throw CameraError.invalidValue(id, reason: "this camera has no \(option) mode")
            }
            try writeMode(mode)
            return value
        case (.zoom, _) where hasFraming && autoFramingIsOn:
            throw CameraError.cameraControlled(id, live: try? standard.read(.zoom))
        case (.framingCentre, .point(let x, let y)) where hasFraming:
            if autoFramingIsOn { throw CameraError.cameraControlled(id, live: try? read([id])[id]) }
            return try writeFraming(x: x, y: y)
        default:
            if standard.handles(id) { return try standard.write(id, value) }
            if let control = vendor[id] { return try writeVendor(control, value) }
            throw CameraError.unknownControl(id)
        }
    }

    // MARK: Mode

    private func address(_ selector: Insta360.Selector) throws -> ControlAddress {
        guard let unit = units[selector.role] else {
            throw CameraError.unsupported("the camera has no \(selector.role) control unit")
        }
        return ControlAddress(unit: unit, selector: selector.selector)
    }

    private func readModePayload() throws -> VideoModePayload {
        let target = try address(Insta360.videoMode)
        let length = try transport.length(of: target)
        guard length > 0, length <= 256 else {
            throw CameraError.malformedResponse("video mode control is \(length) bytes")
        }
        return VideoModePayload(bytes: try transport.current(target, length: length))
    }

    /// Auto framing moves the zoom and the crop by itself. A manual write would fight it, so `write` sends
    /// nothing and throws `cameraControlled`.
    private var autoFramingIsOn: Bool {
        (try? readModePayload())?.mode == .autoFraming
    }

    /// The camera changes mode only while an app is using its video.
    ///
    /// A streaming camera settles within about two seconds. An idle one accepts the write, keeps reporting
    /// "pending" and starts its next stream in normal mode, which is reported as `needsStream`.
    private func writeMode(_ mode: VideoMode) throws {
        let target = try address(Insta360.videoMode)
        let reported = (try? transport.length(of: target)) ?? VideoModePayload.baseLength
        let request = VideoModePayload.request(mode: mode, fixedLens: profile.fixedLens, reportedLength: reported)
        try transport.set(target, request)

        clock.sleep(.milliseconds(350))
        var last: VideoModePayload?
        for _ in 0..<30 {
            last = try? readModePayload()
            if last?.mode == mode { return }
            clock.sleep(.milliseconds(100))
        }
        guard let last else { throw CameraError.notApplied(.mode, detail: "the mode could not be read back") }
        if last.isPending { throw CameraError.needsStream(.mode) }
        let reportedMode = last.mode?.option.title ?? "an unknown mode"
        throw CameraError.notApplied(.mode, detail: "the camera stayed in \(reportedMode)")
    }

    // MARK: Zoom

    /// The camera keeps the zoom of its last stream and starts the next one with it. Idle, the zoom control
    /// reads 1x all the same, so the kept value is the one to report. Nil while a stream is open.
    private func zoomKeptWhileIdle() -> ControlValue? {
        guard let status = try? bytes(at: Insta360.deviceStatus), status.count > 3, status[3] == 0,
            let kept = try? bytes(at: Insta360.storedZoom), kept.count >= 2
        else { return nil }
        let hundredths = UInt16(kept[0]) | UInt16(kept[1]) << 8
        return try? controls.first { $0.id == .zoom }?.validate(.number(Double(hundredths) / 100))
    }

    private func bytes(at selector: Insta360.Selector) throws -> [UInt8] {
        let target = try address(selector)
        return try transport.current(target, length: try transport.length(of: target))
    }

    // MARK: Framing

    /// Moves the digital crop. Travel depends on zoom and is zero at 1x, so the value read back can differ
    /// from the one asked for.
    private func writeFraming(x: Double, y: Double) throws -> ControlValue {
        guard case .number(let zoom) = try standard.read(.zoom) else {
            throw CameraError.malformedResponse("zoom is not a number")
        }
        let request = CropFraming.request(x: x, y: y, zoom: zoom)
        try transport.set(try address(Insta360.hostPTZ), request.bytes)

        // The new centre shows up in the mode payload up to 0.6 s after the write.
        var centre: (x: UInt16, y: UInt16)?
        for _ in 0..<10 {
            centre = (try? readModePayload())?.cropCentre
            if let centre, abs(Int(centre.x) - Int(request.x)) <= 2, abs(Int(centre.y) - Int(request.y)) <= 2 {
                break
            }
            clock.sleep(.milliseconds(100))
        }
        guard let centre else {
            throw CameraError.notApplied(.framingCentre, detail: "the centre could not be read back")
        }
        return CropFraming.point(x: centre.x, y: centre.y)
    }

    // MARK: Vendor registry

    private func readRaw(_ control: VendorControl) throws -> (address: ControlAddress, bytes: [UInt8]) {
        let target = try address(control.address)
        let length = try transport.length(of: target)
        return (target, try transport.current(target, length: length))
    }

    private func readVendor(_ control: VendorControl) throws -> ControlValue {
        guard let value = control.decode(try readRaw(control).bytes) else {
            throw CameraError.malformedResponse("\(control.descriptor.id) holds a value this driver does not know")
        }
        return value
    }

    private func writeVendor(_ control: VendorControl, _ value: ControlValue) throws -> ControlValue {
        let wanted = try control.descriptor.validate(value)
        if control.descriptor.id == .exposureAuto, wanted == .bool(false) {
            holdCurrentExposure()
        }
        var readback: ControlValue?
        // The camera drops a write that arrives within about a second of another one, with no error. A value
        // that does not show up is sent once more after a pause.
        for attempt in 0..<2 {
            if attempt > 0 { clock.sleep(.milliseconds(900)) }
            let current = try readRaw(control)
            try transport.set(current.address, try control.encode(wanted, current: current.bytes))
            for _ in 0..<5 {
                readback = try? readVendor(control)
                if let readback, readback.isClose(to: wanted) { return readback }
                clock.sleep(.milliseconds(60))
            }
        }
        // The camera refuses some values in some video formats. The caller needs to know the write did not stick.
        let detail = readback.map { "the camera reports \($0)" } ?? "no value read back"
        throw CameraError.notApplied(control.descriptor.id, detail: detail)
    }

    /// The official controller writes the ISO and shutter the camera is using back to it before leaving
    /// auto exposure, so manual mode starts from the current picture. A camera that refuses these while auto
    /// is on must still be allowed to leave auto.
    private func holdCurrentExposure() {
        for id in [ControlID.exposureISO, .exposureShutter] {
            guard let control = vendor[id], let current = try? readRaw(control) else { continue }
            try? transport.set(current.address, current.bytes)
        }
    }
}

public struct Insta360DriverFactory: CameraDriverFactory {
    static let driverName = "Insta360"

    private let clock: SettleClock

    public init(clock: SettleClock = .blocking) {
        self.clock = clock
    }

    public var name: String { Self.driverName }

    public func matches(_ device: USBDeviceInfo) -> Bool {
        device.vendorID == Insta360.vendorID && DeviceProfile.profile(for: device.productID) != nil
    }

    public func makeDriver(for device: USBDeviceInfo, transport: any ControlTransport) throws -> any CameraDriver {
        guard let profile = DeviceProfile.profile(for: device.productID) else {
            throw CameraError.unsupported("no profile for \(device.name)")
        }
        return try Insta360Driver(device: device, transport: transport, profile: profile, clock: clock)
    }
}
