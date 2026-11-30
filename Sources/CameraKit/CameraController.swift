import Foundation

public struct ApplyReport: Sendable, Equatable {
    /// Values the camera reported after each write.
    public var applied: CameraSettings = [:]
    /// Controls held until an app starts using the camera.
    public var deferred: Set<ControlID> = []
    public var failures: [ControlID: String] = [:]
    /// Controls the camera is moving by itself. Nothing was written and `applied` holds the live value.
    public var ignored: Set<ControlID> = []

    public init() {}
}

/// Makes one camera match a desired set of settings.
///
/// Writes go in stage order, and controls that need a running stream wait until one starts.
public actor CameraController {
    public nonisolated let info: DeviceInfo
    public nonisolated let controls: [ControlDescriptor]

    private let sources: [any ControlSource]
    private let owners: [ControlID: Int]
    private let descriptors: [ControlID: ControlDescriptor]
    private var pending: CameraSettings = [:]

    public init(driver: any CameraDriver, extras: [any ControlSource] = []) {
        info = driver.info
        sources = [driver] + extras
        var owners: [ControlID: Int] = [:]
        var descriptors: [ControlID: ControlDescriptor] = [:]
        var controls: [ControlDescriptor] = []
        for (index, source) in sources.enumerated() {
            for descriptor in source.controls where owners[descriptor.id] == nil {
                owners[descriptor.id] = index
                descriptors[descriptor.id] = descriptor
                controls.append(descriptor)
            }
        }
        self.owners = owners
        self.descriptors = descriptors
        self.controls = controls
    }

    public nonisolated func descriptor(for id: ControlID) -> ControlDescriptor? {
        controls.first { $0.id == id }
    }

    /// What picking a value by hand sets: the value, and the defaults its option brings on this camera.
    ///
    /// The defaults come only with a change to the option. Picking the option the camera is already on
    /// leaves what the user has since chosen alone.
    public nonisolated func choosing(
        _ id: ControlID, _ value: ControlValue, from current: ControlValue?
    ) -> CameraSettings {
        var settings: CameraSettings = [id: value]
        guard value != current, case .choice(let chosen) = value,
            case .choice(let options)? = descriptor(for: id)?.kind,
            let option = options.first(where: { $0.id == chosen })
        else { return settings }
        for (other, preset) in option.defaults where descriptor(for: other) != nil && other != id {
            settings[other] = preset
        }
        return settings
    }

    /// Settings waiting for a stream.
    public var pendingSettings: CameraSettings { pending }

    /// Reads every control the camera can report right now.
    public func snapshot() async -> CameraSettings {
        await read(Set(descriptors.keys))
    }

    public func read(_ ids: Set<ControlID>) async -> CameraSettings {
        var settings: CameraSettings = [:]
        for (index, source) in sources.enumerated() {
            let wanted = ids.filter { owners[$0] == index }
            guard !wanted.isEmpty, let values = try? await source.read(wanted) else { continue }
            settings.merge(values) { _, new in new }
        }
        return settings
    }

    public func apply(_ settings: CameraSettings, streaming: Bool) async -> ApplyReport {
        var report = ApplyReport()
        // Within a stage, a control that another one overrides goes last, so "auto" is switched off before
        // the manual value is written.
        func order(_ id: ControlID) -> (Int, Int, String) {
            let descriptor = descriptors[id]
            return (descriptor?.stage.rawValue ?? Int.max, descriptor?.overriddenBy == nil ? 0 : 1, id.rawValue)
        }
        let ordered = settings.keys.sorted { order($0) < order($1) }
        var modeWaiting = pending.keys.contains { descriptors[$0]?.stage == .mode && settings[$0] == nil }

        for id in ordered {
            guard let value = settings[id] else { continue }
            guard let descriptor = descriptors[id], let owner = owners[id] else {
                report.failures[id] = CameraError.unknownControl(id).localizedDescription
                continue
            }
            if descriptor.needsStream, !streaming {
                // An idle camera that already holds the value has nothing to wait for.
                if let live = (try? await sources[owner].read([id]))?[id], live.isClose(to: value) {
                    report.applied[id] = live
                    pending[id] = nil
                    continue
                }
                pending[id] = value
                report.deferred.insert(id)
                modeWaiting = modeWaiting || descriptor.stage == .mode
                continue
            }
            do {
                report.applied[id] = try await sources[owner].write(id, try descriptor.validate(value))
                pending[id] = nil
                // A mode change resets zoom and framing when it lands, so they are written again after it.
                if modeWaiting, descriptor.stage == .zoom || descriptor.stage == .framing {
                    pending[id] = value
                }
            } catch CameraError.cameraControlled(_, let live) {
                pending[id] = nil
                report.ignored.insert(id)
                report.applied[id] = live
            } catch CameraError.needsStream {
                pending[id] = value
                report.deferred.insert(id)
                modeWaiting = modeWaiting || descriptor.stage == .mode
            } catch {
                report.failures[id] = error.localizedDescription
            }
        }
        return report
    }

    /// Call when an app starts using the camera. Applies sticky settings, then anything that was waiting.
    ///
    /// Controls that already hold the wanted value are skipped, so an unchanged camera sees no writes.
    public func streamStarted(sticky: CameraSettings = [:]) async -> ApplyReport {
        let wanted = sticky.merging(pending) { _, waiting in waiting }
        guard !wanted.isEmpty else { return ApplyReport() }
        let live = await read(Set(wanted.keys))
        var changed = wanted.filter { id, value in
            guard let current = live[id] else { return true }
            return !current.isClose(to: value)
        }
        // A mode change resets zoom and framing when it lands, so they follow it even if they match now.
        if changed.keys.contains(where: { descriptors[$0]?.stage == .mode }) {
            for (id, value) in wanted where descriptors[id]?.stage == .zoom || descriptors[id]?.stage == .framing {
                changed[id] = value
            }
        }
        // Values the camera already holds are reported too, so the caller stops waiting for them.
        var settled: CameraSettings = [:]
        for id in wanted.keys where changed[id] == nil {
            pending[id] = nil
            settled[id] = live[id]
        }
        var report = await apply(changed, streaming: true)
        report.applied.merge(settled) { written, _ in written }
        return report
    }

    /// The current values worth saving as a preset.
    ///
    /// Controls under an active "auto" toggle are left out, because writing them back would fight the camera.
    /// So is any group a preset does not cover.
    public func presetSettings(groups: Set<ControlCategory>, includeExperimental: Bool) async -> CameraSettings {
        let live = await snapshot()
        let groups = groups.intersection(ControlCategory.presetGroups)
        return live.filter { id, _ in
            guard let descriptor = descriptors[id], groups.contains(descriptor.group) else { return false }
            if descriptor.experimental, !includeExperimental { return false }
            if let override = descriptor.overriddenBy, live[override] == .bool(true) { return false }
            return true
        }
    }
}

extension ControlValue {
    /// Equality with a tolerance for values the camera rounds.
    public func isClose(to other: ControlValue, tolerance: Double = 0.006) -> Bool {
        switch (self, other) {
        case (.number(let lhs), .number(let rhs)):
            abs(lhs - rhs) <= tolerance
        case (.point(let lx, let ly), .point(let rx, let ry)):
            abs(lx - rx) <= tolerance && abs(ly - ry) <= tolerance
        default:
            self == other
        }
    }
}

extension CameraSettings {
    /// True while `live` holds every value here, within the rounding a camera does. Empty settings are held
    /// by nothing.
    public func isHeld(by live: CameraSettings) -> Bool {
        !isEmpty && allSatisfy { id, value in live[id]?.isClose(to: value) == true }
    }

    /// Keeps the controls that belong to the given groups.
    public func filtered(to groups: Set<ControlCategory>, using controls: [ControlDescriptor]) -> CameraSettings {
        let allowed = Set(controls.filter { groups.contains($0.group) }.map(\.id))
        return filter { allowed.contains($0.key) }
    }
}
