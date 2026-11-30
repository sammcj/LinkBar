import Foundation

public struct Preset: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var settings: CameraSettings

    public init(id: UUID = UUID(), name: String, settings: CameraSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }

    /// What the preset sets on a camera with these controls. A preset saved by an older version can hold
    /// audio settings or a control that has since been removed. Neither is applied.
    public func settings(for controls: [ControlDescriptor]) -> CameraSettings {
        settings.filtered(to: ControlCategory.presetGroups, using: controls)
    }
}

/// Everything saved for one camera, keyed by its serial number in the file.
public struct CameraRecord: Codable, Sendable, Equatable {
    public var presets: [Preset]
    /// The last values chosen for controls in a sticky group. Re-applied whenever a stream starts.
    public var sticky: CameraSettings
    /// The preset the app puts on the camera when it starts. Nil for none.
    public var launchPresetID: UUID?

    public init(presets: [Preset] = [], sticky: CameraSettings = [:], launchPresetID: UUID? = nil) {
        self.presets = presets
        self.sticky = sticky
        self.launchPresetID = launchPresetID
    }

    private enum CodingKeys: String, CodingKey {
        case presets, sticky
        case launchPresetID = "launchPreset"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presets = try container.decodeIfPresent([Preset].self, forKey: .presets) ?? []
        sticky = try container.decodeIfPresent(CameraSettings.self, forKey: .sticky) ?? [:]
        launchPresetID = try container.decodeIfPresent(UUID.self, forKey: .launchPresetID)
    }

    public var launchPreset: Preset? {
        presets.first { $0.id == launchPresetID }
    }

    public mutating func removePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        if launchPresetID == id { launchPresetID = nil }
    }

    public func preset(named name: String) -> Preset? {
        presets.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Replaces a preset with the same name, or appends a new one.
    public mutating func savePreset(named name: String, settings: CameraSettings) {
        if let index = presets.firstIndex(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            presets[index].settings = settings
            presets[index].name = name
        } else {
            presets.append(Preset(name: name, settings: settings))
        }
    }
}

public struct Preferences: Codable, Sendable, Equatable {
    /// Groups whose settings are re-applied each time a stream starts.
    public var stickyGroups: Set<ControlCategory>
    public var showExperimental: Bool
    public var showPreview: Bool
    /// The app's accent colour, by name. "system" follows the macOS accent colour.
    public var accent: String

    public init(
        stickyGroups: Set<ControlCategory> = [.mode, .framing],
        showExperimental: Bool = false,
        showPreview: Bool = true,
        accent: String = "system"
    ) {
        self.stickyGroups = stickyGroups
        self.showExperimental = showExperimental
        self.showPreview = showPreview
        self.accent = accent
    }

    private enum CodingKeys: String, CodingKey { case stickyGroups, showExperimental, showPreview, accent }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences()
        stickyGroups =
            try container.decodeIfPresent(Set<ControlCategory>.self, forKey: .stickyGroups) ?? defaults.stickyGroups
        showExperimental =
            try container.decodeIfPresent(Bool.self, forKey: .showExperimental) ?? defaults.showExperimental
        showPreview = try container.decodeIfPresent(Bool.self, forKey: .showPreview) ?? defaults.showPreview
        accent = try container.decodeIfPresent(String.self, forKey: .accent) ?? defaults.accent
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stickyGroups.sorted(), forKey: .stickyGroups)
        try container.encode(showExperimental, forKey: .showExperimental)
        try container.encode(showPreview, forKey: .showPreview)
        try container.encode(accent, forKey: .accent)
    }
}

public struct StoreContents: Codable, Sendable, Equatable {
    public var version: Int
    public var cameras: [String: CameraRecord]
    public var preferences: Preferences

    public init(version: Int = 1, cameras: [String: CameraRecord] = [:], preferences: Preferences = Preferences()) {
        self.version = version
        self.cameras = cameras
        self.preferences = preferences
    }

    private enum CodingKeys: String, CodingKey { case version, cameras, preferences }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        cameras = try container.decodeIfPresent([String: CameraRecord].self, forKey: .cameras) ?? [:]
        preferences = try container.decodeIfPresent(Preferences.self, forKey: .preferences) ?? Preferences()
    }

    public subscript(camera key: String) -> CameraRecord {
        get { cameras[key] ?? CameraRecord() }
        set { cameras[key] = newValue }
    }
}

/// The one file that holds presets, sticky settings and preferences. The app and the CLI share it.
public struct SettingsStore: Sendable {
    public let url: URL

    public init(url: URL = SettingsStore.defaultURL()) {
        self.url = url
    }

    /// The only place the storage location is decided. A sandboxed build would return an App Group container here.
    public static func defaultURL() -> URL {
        URL.applicationSupportDirectory
            .appending(path: "LinkBar", directoryHint: .isDirectory)
            .appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// A missing file reads as empty contents. Comments and trailing commas from hand edits are accepted.
    public func load() throws -> StoreContents {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return StoreContents() }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        return try decoder.decode(StoreContents.self, from: Data(contentsOf: url))
    }

    public func save(_ contents: StoreContents) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(contents).write(to: url, options: .atomic)
    }

    /// Remembers values the user chose for controls in a sticky group, so they are re-applied when a stream starts.
    public func recordSticky(_ chosen: CameraSettings, camera key: String, controls: [ControlDescriptor]) throws {
        guard !chosen.isEmpty else { return }
        try update { contents in
            let sticky = chosen.filtered(to: contents.preferences.stickyGroups, using: controls)
            guard !sticky.isEmpty else { return }
            contents[camera: key].sticky.merge(sticky) { _, new in new }
        }
    }

    /// Reloads, changes and saves, so edits made by the other process are kept.
    @discardableResult
    public func update<Result>(_ change: (inout StoreContents) throws -> Result) throws -> Result {
        var contents = try load()
        let result = try change(&contents)
        try save(contents)
        return result
    }
}
