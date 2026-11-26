import ArgumentParser
import CameraDrivers
import CameraKit
import Foundation

struct PresetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "preset",
        abstract: "Save and restore groups of settings. Presets are shared with the LinkBar app.",
        subcommands: [PresetList.self, PresetSave.self, PresetApply.self, PresetDelete.self]
    )
}

extension ControlCategory: ExpressibleByArgument {}

struct PresetList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List presets for the camera.")

    @OptionGroup var options: CameraOptions
    @Flag(help: "Print JSON.") var json = false

    func run() async throws {
        let session = try await Session.open(options)
        let device = session.device
        let presets = try SettingsStore().load()[camera: session.controller.info.storageKey].presets
        if json {
            try printJSON(presets)
        } else if presets.isEmpty {
            print("No presets saved for \(device.name).")
        } else {
            for preset in presets {
                let summary = preset.settings.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                print("\(preset.name)  \(summary.joined(separator: " "))")
            }
        }
    }
}

struct PresetSave: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "save",
        abstract: "Save the camera's current settings under a name. An existing preset of that name is replaced."
    )

    @OptionGroup var options: CameraOptions
    @Argument var name: String
    @Option(
        name: .long, parsing: .upToNextOption,
        help: "Groups to include: mode, framing, image, audio. Default: all four.")
    var include: [ControlCategory] = [.mode, .framing, .image, .audio]
    @Flag(help: "Include controls whose encoding has not been confirmed on hardware.") var experimental = false

    func run() async throws {
        let session = try await Session.open(options)
        let settings = await session.controller.presetSettings(groups: Set(include), includeExperimental: experimental)
        guard !settings.isEmpty else { throw ValidationError("The camera reported nothing to save for those groups.") }
        try SettingsStore().update {
            $0[camera: session.controller.info.storageKey].savePreset(named: name, settings: settings)
        }
        print("Saved \"\(name)\" with \(settings.count) settings.")
    }
}

struct PresetApply: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "apply", abstract: "Apply a saved preset.")

    @OptionGroup var options: CameraOptions
    @Argument var name: String

    func run() async throws {
        let session = try await Session.open(options)
        guard let preset = try SettingsStore().load()[camera: session.controller.info.storageKey].preset(named: name)
        else {
            throw ValidationError("No preset named \"\(name)\" for \(session.device.name).")
        }
        // Saving an experimental control into a preset was the opt-in.
        // A preset saved by an older version can name a control that has since been removed.
        let known = preset.settings.filter { session.controller.descriptor(for: $0.key) != nil }
        try await session.apply(known, allowExperimental: true)
    }
}

struct PresetDelete: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a saved preset.")

    @OptionGroup var options: CameraOptions
    @Argument var name: String

    func run() async throws {
        let session = try await Session.open(options)
        let device = session.device
        let key = session.controller.info.storageKey
        let removed = try SettingsStore().update { contents -> Bool in
            guard let preset = contents[camera: key].preset(named: name) else { return false }
            contents[camera: key].presets.removeAll { $0.id == preset.id }
            return true
        }
        guard removed else { throw ValidationError("No preset named \"\(name)\" for \(device.name).") }
        print("Deleted \"\(name)\".")
    }
}
