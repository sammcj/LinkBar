import Foundation
import Testing

@testable import CameraKit

@Suite struct ControlModelTests {
    @Test func settingsEncodeAsPlainJSON() throws {
        let settings: CameraSettings = [
            .zoom: .number(1.5), .mode: .choice("auto-framing"), .audioMute: .bool(true),
            .framingCentre: .point(x: 0.25, y: -0.5),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(settings), as: UTF8.self)
        #expect(
            json == #"{"audio.mute":true,"framing.centre":{"x":0.25,"y":-0.5},"mode":"auto-framing","zoom":1.5}"#)
        #expect(try JSONDecoder().decode(CameraSettings.self, from: Data(json.utf8)) == settings)
    }

    @Test func resetWritesOnlyDefaultsThatDifferAndLeavesOverriddenControlsToTheirToggle() {
        let descriptors = [
            ControlDescriptor(
                id: .brightness, title: "Brightness", group: .image, kind: .range(min: 0, max: 100, step: 1),
                stage: .image, defaultValue: .number(50)),
            ControlDescriptor(
                id: .contrast, title: "Contrast", group: .image, kind: .range(min: 0, max: 100, step: 1),
                stage: .image, defaultValue: .number(50)),
            ControlDescriptor(
                id: .gain, title: "Gain", group: .image, kind: .range(min: 0, max: 100, step: 1), stage: .image),
            ControlDescriptor(
                id: .whiteBalanceAuto, title: "Auto white balance", group: .image, kind: .toggle, stage: .image,
                defaultValue: .bool(true)),
            ControlDescriptor(
                id: .whiteBalanceTemperature, title: "White balance", group: .image,
                kind: .range(min: 2000, max: 10000, step: 1), stage: .image, overriddenBy: .whiteBalanceAuto,
                defaultValue: .number(4600)),
        ]
        let current: CameraSettings = [
            .brightness: .number(70), .contrast: .number(50), .gain: .number(10), .whiteBalanceAuto: .bool(false),
            .whiteBalanceTemperature: .number(5600),
        ]
        #expect(descriptors.resetSettings(from: current) == [.brightness: .number(50), .whiteBalanceAuto: .bool(true)])
    }

    @Test func rangeValuesAreClampedAndSnapped() throws {
        let zoom = ControlDescriptor(
            id: .zoom, title: "Zoom", group: .framing, kind: .range(min: 1, max: 4, step: 0.5), stage: .zoom)
        #expect(try zoom.validate(.number(9)) == .number(4))
        #expect(try zoom.validate(.number(0)) == .number(1))
        #expect(try zoom.validate(.number(2.3)) == .number(2.5))
        #expect(throws: CameraError.self) { try zoom.validate(.bool(true)) }
        #expect(throws: CameraError.self) { try zoom.validate(.number(.nan)) }
    }

    @Test func commandLineTextParsesByKind() throws {
        let toggle = ControlDescriptor(id: .audioMute, title: "Mute", group: .audio, kind: .toggle, stage: .audio)
        #expect(try toggle.parse("on") == .bool(true))
        #expect(try toggle.parse("false") == .bool(false))
        #expect(throws: CameraError.self) { try toggle.parse("maybe") }

        let point = ControlDescriptor(
            id: .framingCentre, title: "Framing", group: .framing, kind: .point, stage: .framing)
        #expect(try point.parse("0.2, -3") == .point(x: 0.2, y: -1))

        let mode = ControlDescriptor(
            id: .mode, title: "Mode", group: .mode,
            kind: .choice([ControlOption("normal", "Normal"), ControlOption("whiteboard", "Whiteboard")]), stage: .mode)
        #expect(try mode.parse("whiteboard") == .choice("whiteboard"))
        #expect(throws: CameraError.self) { try mode.parse("disco") }
    }

    @Test func aPresetCoversThePictureAndIsHeldWhileItMatches() {
        let controls = [
            ControlDescriptor(
                id: .zoom, title: "Zoom", group: .framing, kind: .range(min: 1, max: 4, step: 0.1), stage: .zoom),
            ControlDescriptor(
                id: .brightness, title: "Brightness", group: .image, kind: .range(min: 0, max: 100, step: 1),
                stage: .image),
            ControlDescriptor(id: .audioMute, title: "Mute", group: .audio, kind: .toggle, stage: .audio),
        ]
        // Saved by an older version: it holds an audio setting, and gamma, which this camera does not have.
        let preset = Preset(
            name: "Desk",
            settings: [.zoom: .number(1.7), .brightness: .number(50), .audioMute: .bool(false), .gamma: .number(100)])
        let covered = preset.settings(for: controls)
        #expect(covered == [.zoom: .number(1.7), .brightness: .number(50)])

        // Muting the microphone is no change to the preset.
        let live: CameraSettings = [.zoom: .number(1.703), .brightness: .number(50), .audioMute: .bool(true)]
        #expect(covered.isHeld(by: live))
        #expect(!covered.isHeld(by: live.merging([.zoom: .number(2)]) { _, new in new }))
        #expect(!covered.isHeld(by: [.zoom: .number(1.7)]))
        #expect(!Preset(name: "Old", settings: [.audioMute: .bool(true)]).settings(for: controls).isHeld(by: live))
    }

    @Test func valuesPrintForTheCommandLine() {
        #expect(ControlValue.number(1.5).description == "1.5")
        #expect(ControlValue.number(4000).description == "4000")
        #expect(ControlValue.bool(false).description == "off")
        #expect(ControlValue.point(x: 0.1, y: -0.25).description == "0.1,-0.25")
    }

    @Test func littleEndianIntegersRoundTrip() {
        #expect(ByteCodec.signed([0xba, 0xff]) == -70)
        #expect(ByteCodec.unsigned([0x90, 0x01]) == 400)
        #expect(ByteCodec.bytes(-29_491_200, count: 4) == [0x00, 0x00, 0x3e, 0xfe])
        #expect(ByteCodec.bytes(hex: "0x1a 0e,00") == [0x1a, 0x0e, 0x00])
        #expect(ByteCodec.bytes(hex: "zz") == nil)
        #expect(ByteCodec.hex([0, 255, 16]) == "00 ff 10")
    }

    @Test func videoFormatsParseByHeightOrFullSizeAndMatchWhatTheCameraSends() {
        let full = VideoFormat(width: 1920, height: 1080, frameRate: 60)
        #expect(VideoFormat("1920x1080@60") == full)
        #expect(VideoFormat("1080P60") == VideoFormat(width: 0, height: 1080, frameRate: 60))
        for bad in ["1080", "1080p", "p60", "1920x1080p60", "1920x@60", "1080p0", "x"] {
            #expect(VideoFormat(bad) == nil, "\(bad)")
        }
        #expect(VideoFormat("1080p60")?.isMet(by: full) == true)
        #expect(VideoFormat("1080p30")?.isMet(by: full) == false)
        #expect(VideoFormat("1280x1080@60")?.isMet(by: full) == false)
    }
}
