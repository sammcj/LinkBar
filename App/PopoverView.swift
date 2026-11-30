import CameraKit
import LinkBarUpdater
import SwiftUI

/// Every child of the popover has a definite size from these, so the window never has to guess a height.
enum PopoverLayout {
    static let width: CGFloat = 340
    static let padding: CGFloat = 12
    static let contentWidth = width - padding * 2
    static let backHeight: CGFloat = 30

    static func previewHeight(aspect: Double) -> CGFloat {
        (contentWidth / aspect).rounded()
    }

    /// How tall a page of rows may be before it scrolls. Only a small screen with many rows gets there.
    static func pageMaxHeight(previewAspect: Double) -> CGFloat {
        // Header, preview, padding and a margin: what a section's page shows besides its rows.
        let chrome = 22 + previewHeight(aspect: previewAspect) + backHeight + padding * 2 + Theme.gap * 3 + 24
        return max(200, (NSScreen.main?.visibleFrame.height ?? 900) - chrome)
    }
}

/// What the popover is showing. The sections and the preset form each take the popover over as a page.
enum PopoverPage: Equatable {
    case main
    case detail(ControlCategory)
    case savePreset

    var title: String? {
        switch self {
        case .main: nil
        case .detail(let group): DetailSection.title(for: group)
        case .savePreset: "New preset"
        }
    }
}

struct PopoverView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            HeaderView()
            if let storeError = model.storeError {
                Label("Settings are not being saved. \(storeError)", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isConnected {
                // Outside the pages, so the video keeps running while the user moves between them.
                if model.preferences.showPreview && !model.isPreviewDetached {
                    PreviewPane()
                        .frame(height: PopoverLayout.previewHeight(aspect: model.previewAspect))
                }
                switch model.page {
                case .main:
                    PresetStrip()
                    ModeTiles()
                    FramingCard()
                    MicrophoneCard()
                    SectionLinks()
                case .detail(let group):
                    DetailPage(group: group)
                case .savePreset:
                    SavePresetPage()
                }
            } else {
                ContentUnavailableView(
                    model.connectionError == nil ? "No camera" : "Camera not available",
                    systemImage: "web.camera",
                    description: Text(model.connectionError ?? "Plug in a USB camera.")
                )
                .frame(height: 180)
            }
        }
        .padding(PopoverLayout.padding)
        .frame(width: PopoverLayout.width)
        .tint(model.accent)
        .onChange(of: model.isConnected) { _, isConnected in
            if !isConnected { model.page = .main }
        }
    }
}

private struct HeaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.showSettings) private var showSettings

    var body: some View {
        HStack(spacing: 8) {
            if let title = model.page.title {
                Button {
                    model.page = .main
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.tint)
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back")
            } else {
                Text(model.info?.model ?? "LinkBar")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let isStreaming = model.isStreaming {
                    StatusBadge(isLive: isStreaming)
                }
            }
            Spacer(minLength: 4)
            Button {
                model.isPinned.toggle()
            } label: {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.isPinned ? "Close when you click elsewhere" : "Keep this window open")
            .accessibilityLabel("Keep open")
            .accessibilityAddTraits(model.isPinned ? .isSelected : [])
            Menu {
                if model.cameras.count > 1 {
                    Picker("Camera", selection: cameraSelection) {
                        ForEach(model.cameras) { camera in
                            Text(camera.name).tag(Optional(camera))
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                }
                if model.updater.isEnabled {
                    Button(updateTitle) { model.updater.checkForUpdates() }
                        .disabled(!model.updater.canCheckNow)
                }
                Button("About LinkBar") { AboutPanel.show() }
                Button("Settings…") { showSettings() }
                Divider()
                Button("Quit LinkBar") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        // An update a scheduled check found, waiting in this menu.
                        if model.updater.availableVersion != nil {
                            Circle().fill(.tint).frame(width: 6, height: 6)
                        }
                    }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        // A pinned window can be dragged by its header to wherever it is wanted.
        .gesture(WindowDragGesture(), isEnabled: model.isPinned)
    }

    private var updateTitle: String {
        model.updater.availableVersion.map { "Install LinkBar \($0)…" } ?? LinkBarUpdater.checkForUpdatesTitle
    }

    private var cameraSelection: Binding<USBDeviceInfo?> {
        Binding(
            get: { model.selected },
            set: { camera in
                guard let camera else { return }
                Task { await model.connect(camera) }
            }
        )
    }
}

private struct PresetStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.presets) { preset in
                    let isActive = model.isActive(preset)
                    Button(preset.name) { model.applyPreset(preset) }
                        .buttonStyle(ChipStyle(isSelected: isActive))
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                        .contextMenu {
                            Button("Update to Current Settings") { Task { await model.updatePreset(preset) } }
                            Toggle(
                                "Set at Launch",
                                isOn: Binding(
                                    get: { model.launchPresetID == preset.id },
                                    set: { model.setLaunchPreset($0 ? preset : nil) }
                                )
                            )
                            Divider()
                            Button("Delete", role: .destructive) { model.deletePreset(preset) }
                        }
                }
                Button {
                    model.page = .savePreset
                } label: {
                    if model.presets.isEmpty {
                        Label("Save as preset", systemImage: "plus")
                    } else {
                        Image(systemName: "plus")
                    }
                }
                .buttonStyle(ChipStyle())
                .help("Save the current settings as a preset")
                .accessibilityLabel("Save preset")
            }
        }
        .frame(height: 26)
    }
}

private struct SavePresetPage: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var groups = ControlCategory.presetGroups
    @FocusState private var isNameFocused: Bool

    private static let choices = ControlCategory.presetGroups.sorted()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isNameFocused)
                .onSubmit(save)
            Text("Include")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            ForEach(Self.choices.filter { !model.visibleControls(in: $0).isEmpty }, id: \.self) { group in
                HStack {
                    Text(group.title)
                        .font(Theme.label)
                    Spacer()
                    Toggle(group.title, isOn: binding(for: group))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel") { model.page = .main }
                    .buttonStyle(ChipStyle())
                Button("Save", action: save)
                    .buttonStyle(ChipStyle(isSelected: true))
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.45)
            }
            .padding(.top, 2)
        }
        .card()
        // Set once the field is in the window. Earlier than that the request is dropped.
        .task { isNameFocused = true }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool { !trimmedName.isEmpty && !groups.isEmpty }

    private func binding(for group: ControlCategory) -> Binding<Bool> {
        Binding(
            get: { groups.contains(group) },
            set: { isOn in
                if isOn { groups.insert(group) } else { groups.remove(group) }
            }
        )
    }

    private func save() {
        guard canSave else { return }
        let name = trimmedName
        let groups = groups
        model.page = .main
        Task { await model.savePreset(named: name, groups: groups) }
    }
}

private struct MicrophoneCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasMute = model.descriptor(.audioMute) != nil
        let hasVolume = model.descriptor(.audioInputVolume) != nil
        let mode = model.visibleControls(in: .audio).first { $0.id == .audioMode }
        if hasMute || hasVolume || mode != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if hasMute {
                        let isMuted = model.flag(.audioMute)
                        Button {
                            model.set(.audioMute, to: .bool(!isMuted))
                        } label: {
                            Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                        }
                        .buttonStyle(RoundButtonStyle(isOn: isMuted))
                        .help(isMuted ? "Unmute the microphone" : "Mute the microphone")
                        .accessibilityLabel("Mute microphone")
                        .accessibilityAddTraits(isMuted ? .isSelected : [])
                    }
                    if hasVolume {
                        Slider(value: volumeBinding, in: 0...1)
                            .controlSize(.small)
                            .disabled(model.flag(.audioMute))
                            .accessibilityLabel("Microphone volume")
                    }
                    if let mode {
                        ChoiceMenu(descriptor: mode)
                            .fixedSize()
                    }
                }
                ForEach([ControlID.audioMute, .audioInputVolume, .audioMode], id: \.self) { ControlIssue(id: $0) }
            }
            .card()
        }
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { model.number(.audioInputVolume) ?? 0 },
            set: { model.setNumber(.audioInputVolume, to: $0) }
        )
    }
}

/// A group of controls that is not needed every day and has a page of its own.
private struct DetailSection: Identifiable {
    let group: ControlCategory
    let rows: [ControlDescriptor]
    var id: ControlCategory { group }

    var title: String { Self.title(for: group) }
    var symbol: String {
        switch group {
        case .image: "camera.filters"
        case .audio: "waveform"
        default: "person.fill.viewfinder"
        }
    }

    static func title(for group: ControlCategory) -> String {
        group == .mode ? "Auto framing" : group.title
    }

    /// Controls that already have a purpose-built place on the main page.
    private static let placedElsewhere: Set<ControlID> = [
        .mode, .zoom, .framingCentre, .audioMute, .audioInputVolume, .audioMode,
    ]

    static func rows(for group: ControlCategory, in model: AppModel) -> [ControlDescriptor] {
        model.visibleControls(in: group).filter { !placedElsewhere.contains($0.id) }
    }

    static func all(in model: AppModel) -> [DetailSection] {
        [ControlCategory.image, .audio, .mode].compactMap { group in
            let rows = rows(for: group, in: model)
            return rows.isEmpty ? nil : DetailSection(group: group, rows: rows)
        }
    }
}

/// One row per section. Each opens that section's page.
private struct SectionLinks: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sections = DetailSection.all(in: model)
        if !sections.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    if section.id != sections.first?.id {
                        Divider().padding(.vertical, 8)
                    }
                    Button {
                        model.page = .detail(section.group)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: section.symbol)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.tint)
                                .frame(width: 18)
                            Text(section.title)
                                .font(Theme.labelStrong)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(height: 20)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .card()
        }
    }
}

/// Every control of one section, under the preview so a change can be seen as it is made.
private struct DetailPage: View {
    @Environment(AppModel.self) private var model
    let group: ControlCategory

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(DetailSection.rows(for: group, in: model)) { ControlRow(descriptor: $0) }
            }
            .card()
            .padding(.horizontal, PopoverLayout.padding)
        }
        // As tall as its rows, up to what the screen has room for. A bare scroll view takes all the height
        // it is offered.
        .frame(maxHeight: PopoverLayout.pageMaxHeight(previewAspect: model.previewAspect))
        .fixedSize(horizontal: false, vertical: true)
        .scrollBounceBehavior(.basedOnSize)
        // The scroll bar, when there is one, sits at the window's edge and not over the controls.
        .padding(.horizontal, -PopoverLayout.padding)
        // Under the rows, where the pointer already is after the last change.
        HStack(spacing: Theme.gap) {
            pageButton("Back", systemImage: "chevron.left") { model.page = .main }
            if group == .image {
                let defaults = model.resetSettings(for: group)
                pageButton("Reset", systemImage: "arrow.counterclockwise") { model.apply(defaults) }
                    .disabled(defaults.isEmpty)
                    .help("Put the image settings back to the camera's defaults")
            }
        }
    }

    private func pageButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Theme.labelStrong)
                .frame(maxWidth: .infinity)
                .frame(height: PopoverLayout.backHeight)
        }
        .buttonStyle(TileStyle(isSelected: false))
    }
}
