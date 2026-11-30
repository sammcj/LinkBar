import Foundation
import Testing

@testable import CameraKit

/// A driver that records writes and refuses the mode while "idle", like the real camera.
private actor ScriptedDriver: CameraDriver {
    nonisolated let info = DeviceInfo(
        device: USBDeviceInfo(registryID: 1, vendorID: 1, productID: 2, name: "Scripted"), driver: "Test")
    nonisolated let controls: [ControlDescriptor] = [
        ControlDescriptor(
            id: .mode, title: "Mode", group: .mode,
            kind: .choice([
                ControlOption("normal", "Normal"),
                ControlOption(
                    "auto-framing", "Auto framing", defaults: [.brightness: .number(60), "lens.cover": .bool(true)]),
            ]),
            stage: .mode, needsStream: true),
        ControlDescriptor(
            id: .zoom, title: "Zoom", group: .framing, kind: .range(min: 1, max: 4, step: 0.01), stage: .zoom),
        ControlDescriptor(id: .framingCentre, title: "Framing", group: .framing, kind: .point, stage: .framing),
        ControlDescriptor(
            id: .brightness, title: "Brightness", group: .image, kind: .range(min: 0, max: 100, step: 1), stage: .image),
        ControlDescriptor(
            id: .audioMode, title: "Audio mode", group: .audio, kind: .choice([ControlOption("wide", "Wide")]),
            stage: .audio),
    ]

    var values: CameraSettings = [.mode: .choice("normal"), .zoom: .number(1), .brightness: .number(50)]
    var writes: [ControlID] = []
    var idle = false
    var failing: Set<ControlID> = []
    var cameraControlled: Set<ControlID> = []

    func setIdle(_ idle: Bool) { self.idle = idle }
    func fail(_ id: ControlID) { failing.insert(id) }
    func letTheCameraControl(_ id: ControlID) { cameraControlled.insert(id) }
    func resetWrites() { writes = [] }

    func read(_ ids: Set<ControlID>) -> CameraSettings { values.filter { ids.contains($0.key) } }

    func write(_ id: ControlID, _ value: ControlValue) throws -> ControlValue {
        if failing.contains(id) { throw CameraError.notApplied(id, detail: "scripted failure") }
        if cameraControlled.contains(id) { throw CameraError.cameraControlled(id, live: values[id]) }
        if id == .mode, idle { throw CameraError.needsStream(id) }
        writes.append(id)
        values[id] = value
        return value
    }
}

@Suite struct ControllerTests {
    private let everything: CameraSettings = [
        .audioMode: .choice("wide"), .brightness: .number(70), .framingCentre: .point(x: 0.2, y: 0),
        .zoom: .number(2), .mode: .choice("auto-framing"),
    ]

    @Test func writesGoInStageOrder() async {
        let driver = ScriptedDriver()
        let controller = CameraController(driver: driver)
        let report = await controller.apply(everything, streaming: true)
        #expect(await driver.writes == [.mode, .zoom, .framingCentre, .brightness, .audioMode])
        #expect(report.applied == everything)
        #expect(report.deferred.isEmpty && report.failures.isEmpty)
    }

    @Test func pickingAnOptionByHandBringsItsDefaults() {
        let controller = CameraController(driver: ScriptedDriver())
        let autoFraming = ControlValue.choice("auto-framing")
        // This camera has no lens cover control, so that default is left out.
        #expect(
            controller.choosing(.mode, autoFraming, from: .choice("normal"))
                == [.mode: autoFraming, .brightness: .number(60)])
        // Picking the option again must not undo what the user has changed since.
        #expect(controller.choosing(.mode, autoFraming, from: autoFraming) == [.mode: autoFraming])
        #expect(controller.choosing(.mode, .choice("normal"), from: autoFraming) == [.mode: .choice("normal")])
        #expect(controller.choosing(.zoom, .number(2), from: .number(1)) == [.zoom: .number(2)])
    }

    @Test func modeWaitsForAStreamAndTakesFramingWithIt() async {
        let driver = ScriptedDriver()
        let controller = CameraController(driver: driver)
        let report = await controller.apply(everything, streaming: false)

        #expect(report.deferred == [.mode])
        // Zoom and framing are written now and kept, because the mode change will reset them.
        #expect(await driver.writes == [.zoom, .framingCentre, .brightness, .audioMode])
        #expect(Set(await controller.pendingSettings.keys) == [.mode, .zoom, .framingCentre])

        await driver.resetWrites()
        let started = await controller.streamStarted()
        // The mode change resets zoom and framing, so both follow it.
        #expect(await driver.writes == [.mode, .zoom, .framingCentre])
        #expect(Set(started.applied.keys) == [.mode, .zoom, .framingCentre])
        #expect(await controller.pendingSettings.isEmpty)
    }

    @Test func aControlTheCameraIsMovingIsReportedAsIgnoredWithItsLiveValue() async {
        let driver = ScriptedDriver()
        await driver.letTheCameraControl(.zoom)
        let controller = CameraController(driver: driver)
        let report = await controller.apply([.zoom: .number(3), .brightness: .number(70)], streaming: true)
        #expect(await driver.writes == [.brightness])
        #expect(report.ignored == [.zoom])
        #expect(report.applied == [.zoom: .number(1), .brightness: .number(70)])
        #expect(report.failures.isEmpty)
    }

    @Test func anIdleCameraThatAlreadyHoldsTheValueHasNothingToWaitFor() async {
        let driver = ScriptedDriver()
        let controller = CameraController(driver: driver)
        let report = await controller.apply([.mode: .choice("normal")], streaming: false)
        #expect(report.deferred.isEmpty)
        #expect(report.applied == [.mode: .choice("normal")])
        #expect(await driver.writes.isEmpty)
        #expect(await controller.pendingSettings.isEmpty)
    }

    @Test func aDriverThatFindsTheCameraIdleDefersTheWrite() async {
        let driver = ScriptedDriver()
        await driver.setIdle(true)
        let controller = CameraController(driver: driver)
        // The caller believed a stream was running. The camera knows better.
        let report = await controller.apply([.mode: .choice("auto-framing"), .zoom: .number(3)], streaming: true)
        #expect(report.deferred == [.mode])
        #expect(report.applied == [.zoom: .number(3)])
        #expect(Set(await controller.pendingSettings.keys) == [.mode, .zoom])
    }

    @Test func stickySettingsAreAppliedAtStreamStartOnlyWhenTheyDiffer() async {
        let driver = ScriptedDriver()
        let controller = CameraController(driver: driver)
        let sticky: CameraSettings = [.mode: .choice("normal"), .zoom: .number(1.004), .brightness: .number(80)]
        let report = await controller.streamStarted(sticky: sticky)
        #expect(await driver.writes == [.brightness])
        #expect(report.applied == [.mode: .choice("normal"), .zoom: .number(1), .brightness: .number(80)])
    }

    @Test func pendingValuesWinOverStickyOnes() async {
        let driver = ScriptedDriver()
        let controller = CameraController(driver: driver)
        _ = await controller.apply([.mode: .choice("auto-framing")], streaming: false)
        let report = await controller.streamStarted(sticky: [.mode: .choice("normal")])
        #expect(report.applied == [.mode: .choice("auto-framing")])
    }

    @Test func failuresAreReportedAndTheRestStillApplies() async {
        let driver = ScriptedDriver()
        await driver.fail(.zoom)
        let controller = CameraController(driver: driver)
        let report = await controller.apply(
            [.zoom: .number(2), .brightness: .number(10), "no.such.control": .bool(true), .mode: .number(3)],
            streaming: true)
        #expect(report.applied == [.brightness: .number(10)])
        #expect(Set(report.failures.keys) == [.zoom, "no.such.control", .mode])
    }

    @Test func presetsLeaveAudioOut() async {
        let controller = CameraController(driver: ScriptedDriver())
        _ = await controller.apply(everything, streaming: true)
        let saved = await controller.presetSettings(
            groups: Set(ControlCategory.allCases), includeExperimental: true)
        #expect(saved == everything.filter { $0.key != .audioMode })
    }

    @Test func settingsFilterByGroup() {
        let controls = ScriptedDriver().controls
        #expect(
            everything.filtered(to: [.framing], using: controls) == [
                .zoom: .number(2), .framingCentre: .point(x: 0.2, y: 0),
            ])
        #expect(everything.filtered(to: [.mode, .audio], using: controls).count == 2)
    }
}

@Suite struct StoreTests {
    private func temporaryStore() -> SettingsStore {
        SettingsStore(
            url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(
                path: "settings.json"))
    }

    @Test func aMissingFileReadsAsDefaults() throws {
        let contents = try temporaryStore().load()
        #expect(contents == StoreContents())
        #expect(contents.preferences.stickyGroups == [.mode, .framing])
    }

    @Test func presetsAndStickySettingsRoundTrip() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        try store.update { contents in
            contents[camera: "SERIAL"].savePreset(
                named: "Desk", settings: [.zoom: .number(1.5), .mode: .choice("deskview")])
            contents[camera: "SERIAL"].sticky = [.framingCentre: .point(x: 0.1, y: 0.2)]
            contents.preferences.stickyGroups = [.audio]
        }
        let loaded = try store.load()
        #expect(
            loaded[camera: "SERIAL"].preset(named: "desk")?.settings == [
                .zoom: .number(1.5), .mode: .choice("deskview"),
            ])
        #expect(loaded[camera: "SERIAL"].sticky == [.framingCentre: .point(x: 0.1, y: 0.2)])
        #expect(loaded.preferences.stickyGroups == [.audio])
        #expect(loaded[camera: "OTHER"] == CameraRecord())
    }

    @Test func savingAPresetTwiceReplacesIt() {
        var record = CameraRecord()
        record.savePreset(named: "Desk", settings: [.zoom: .number(1)])
        let id = record.presets[0].id
        record.savePreset(named: "desk", settings: [.zoom: .number(2)])
        #expect(record.presets.count == 1)
        #expect(record.presets[0].id == id)
        #expect(record.presets[0].settings == [.zoom: .number(2)])
    }

    @Test func launchPresetRoundTripsAndGoesWithItsPreset() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        try store.update { contents in
            contents[camera: "SERIAL"].savePreset(named: "Desk", settings: [.zoom: .number(1.5)])
            contents[camera: "SERIAL"].savePreset(named: "Wide", settings: [.zoom: .number(1)])
            contents[camera: "SERIAL"].launchPresetID = contents[camera: "SERIAL"].presets[0].id
        }
        var record = try store.load()[camera: "SERIAL"]
        #expect(record.launchPreset?.name == "Desk")
        record.removePreset(id: record.presets[1].id)
        #expect(record.launchPreset?.name == "Desk")
        record.removePreset(id: record.presets[0].id)
        #expect(record.presets.isEmpty)
        #expect(record.launchPresetID == nil)
    }

    @Test func handEditedFilesWithCommentsLoad() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = """
            {
              // presets for the desk camera
              cameras: {
                "SERIAL": {
                  presets: [
                    { id: "5B6C9D38-6C2B-4C0B-9A52-6D1B1A0F2F10", name: "Wide", settings: { zoom: 1, "audio.mode": "wide", }, },
                  ],
                },
              },
            }
            """
        try Data(text.utf8).write(to: store.url)
        let loaded = try store.load()
        #expect(loaded[camera: "SERIAL"].presets.first?.settings == [.zoom: .number(1), .audioMode: .choice("wide")])
        #expect(loaded.preferences == Preferences())
    }

    @Test func aCorruptFileIsAnErrorRatherThanSilentDataLoss() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ cameras: [".utf8).write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(throws: (any Error).self) { try store.update { $0.preferences.showPreview = false } }
        #expect(try String(contentsOf: store.url, encoding: .utf8) == "{ cameras: [")
    }
}

@Test func preferencesKeepTheAccentThroughASave() throws {
    let saved = try JSONEncoder().encode(Preferences(accent: "teal"))
    #expect(try JSONDecoder().decode(Preferences.self, from: saved).accent == "teal")
}
