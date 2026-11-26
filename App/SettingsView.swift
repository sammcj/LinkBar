import CameraKit
import LinkBarUpdater
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pane = Pane.general

    private enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case presets = "Presets"
        case device = "Device"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)
            Group {
                switch pane {
                case .general: GeneralSettings()
                case .presets: PresetSettings()
                case .device: DeviceSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 460, height: 560)
        .tint(model.accent)
    }
}

/// A row of colour swatches. The chosen one has a ring.
private struct AccentPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LabeledContent("Accent colour") {
            HStack(spacing: 8) {
                ForEach(AccentChoice.allCases) { choice in
                    let isSelected = model.preferences.accent == choice.rawValue
                    Button {
                        model.updatePreferences { $0.accent = choice.rawValue }
                    } label: {
                        Circle()
                            .fill(choice.swatch)
                            .frame(width: 16, height: 16)
                            .padding(3)
                            .overlay(Circle().strokeBorder(.primary.opacity(isSelected ? 0.7 : 0), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .help(choice.title)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchesAtLogin = false
    @State private var loginError: String?

    private static let stickyChoices: [ControlCategory] = [.mode, .framing, .image, .audio]

    var body: some View {
        Form {
            Section {
                Toggle("Open LinkBar at login", isOn: loginBinding)
                if let loginError {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle("Show live preview", isOn: preferenceBinding(\.showPreview))
                AccentPicker()
            }
            Section {
                ForEach(Self.stickyChoices, id: \.self) { group in
                    Toggle(group.title, isOn: stickyBinding(group))
                }
            } header: {
                Text("Restore when the camera starts")
            } footer: {
                Text(
                    "The camera forgets its mode each time it starts. LinkBar puts back your last choice for the groups switched on here."
                )
            }
            Section {
                Toggle("Show experimental controls", isOn: preferenceBinding(\.showExperimental))
            } footer: {
                Text(
                    "Controls worked out from the official app that have not been confirmed on this camera model. Each one is marked with a flask."
                )
            }
            if model.updater.hasFeed {
                UpdateSettings(updater: model.updater)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchesAtLogin = model.launchesAtLogin }
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { launchesAtLogin },
            set: { enabled in
                loginError = model.setLaunchesAtLogin(enabled)
                launchesAtLogin = model.launchesAtLogin
            }
        )
    }

    private func preferenceBinding(_ keyPath: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.preferences[keyPath: keyPath] },
            set: { value in model.updatePreferences { $0[keyPath: keyPath] = value } }
        )
    }

    private func stickyBinding(_ group: ControlCategory) -> Binding<Bool> {
        Binding(
            get: { model.preferences.stickyGroups.contains(group) },
            set: { model.setSticky(group, $0) }
        )
    }
}

/// Shown only in a build with an update feed. The update service answers only requests that carry a tester's key.
private struct UpdateSettings: View {
    let updater: LinkBarUpdater
    @State private var checksAutomatically = false
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        Section {
            if updater.hasToken {
                LabeledContent(versionTitle) {
                    Button(updater.availableVersion == nil ? "Check Now" : "Install…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckNow)
                }
                Toggle("Check automatically", isOn: automaticBinding)
                LabeledContent("Access key") {
                    HStack(spacing: 8) {
                        Label("Saved", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                        Button("Remove") { attempt { try updater.removeToken() } }
                    }
                }
            } else {
                LabeledContent("Access key") {
                    HStack(spacing: 6) {
                        SecureField("Access key", text: $draft, prompt: Text("Paste your key"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(save)
                        Button("Save", action: save).disabled(draft.isEmpty)
                    }
                }
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Updates")
        } footer: {
            if !updater.hasToken {
                Text("LinkBar updates itself once it has the key you were sent with this build.")
            }
        }
        .onAppear { checksAutomatically = updater.automaticallyChecksForUpdates }
    }

    private var versionTitle: String {
        updater.availableVersion.map { "LinkBar \($0) is available" } ?? "LinkBar \(LinkBarVersion.current)"
    }

    /// Sparkle keeps the setting and does not announce changes to it, so the switch shows a copy.
    private var automaticBinding: Binding<Bool> {
        Binding(
            get: { checksAutomatically },
            set: { enabled in
                updater.automaticallyChecksForUpdates = enabled
                checksAutomatically = updater.automaticallyChecksForUpdates
            }
        )
    }

    private func save() {
        attempt {
            try updater.saveToken(draft)
            draft = ""
            checksAutomatically = updater.automaticallyChecksForUpdates
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PresetSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.presets.isEmpty {
            ContentUnavailableView(
                "No presets",
                systemImage: "square.stack",
                description: Text("Save one with the + button in the menu bar window.")
            )
        } else {
            List {
                ForEach(model.presets) { preset in
                    PresetRow(preset: preset)
                }
                .onMove { model.movePresets(from: $0, to: $1) }
                .onDelete { offsets in
                    offsets.map { model.presets[$0] }.forEach(model.deletePreset)
                }
            }
        }
    }
}

private struct PresetRow: View {
    @Environment(AppModel.self) private var model
    let preset: Preset
    @State private var name = ""

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .onSubmit { model.renamePreset(preset, to: name.trimmingCharacters(in: .whitespaces)) }
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Apply") { model.applyPreset(preset) }
                .disabled(!model.isConnected)
            Button(role: .destructive) {
                model.deletePreset(preset)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete preset")
        }
        .onAppear { name = preset.name }
        .onChange(of: preset.name) { _, new in name = new }
    }

    private var summary: String {
        preset.settings.sorted { $0.key < $1.key }
            .map { id, value in "\(model.descriptor(id)?.title ?? id.rawValue) \(value)" }
            .joined(separator: " · ")
    }
}

private struct DeviceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let info = model.info {
            Form {
                LabeledContent("Model", value: info.model)
                LabeledContent("Firmware", value: info.firmware ?? "Unknown")
                LabeledContent("Serial number", value: info.serial ?? "None")
                LabeledContent("Driver", value: info.driver)
                LabeledContent("USB", value: info.linkSpeed?.title ?? "Unknown")
                LabeledContent("In use", value: model.isStreaming.map { $0 ? "Yes" : "No" } ?? "Unknown")
            }
            .formStyle(.grouped)
            .textSelection(.enabled)
        } else {
            ContentUnavailableView("No camera", systemImage: "web.camera", description: Text("Plug in a USB camera."))
        }
    }
}
