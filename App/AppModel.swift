import CameraDrivers
import CameraKit
import Foundation
import LinkBarUpdater
import OSLog
import Observation
import ServiceManagement

/// The state behind every window: the attached camera, its live settings and the saved presets.
@Observable
final class AppModel {
    private(set) var cameras: [USBDeviceInfo] = []
    private(set) var selected: USBDeviceInfo?
    private(set) var info: DeviceInfo?
    private(set) var controls: [ControlDescriptor] = []
    private(set) var live: CameraSettings = [:]
    /// Controls the camera will take once an app starts using its video.
    private(set) var waiting: Set<ControlID> = []
    private(set) var failures: [ControlID: String] = [:]
    /// Nil when the system cannot say whether the camera is in use.
    private(set) var isStreaming: Bool?
    private(set) var presets: [Preset] = []
    /// The preset put on the camera when the app starts.
    private(set) var launchPresetID: UUID?
    /// Cameras that have had their launch preset in this run, by storage key. Unplugging one and plugging it
    /// back in must not undo what the user has changed since.
    @ObservationIgnored private var launchPresetApplied: Set<String> = []
    private(set) var preferences = Preferences()
    /// The popover's preview captures video only while the popover is on screen.
    private(set) var isPopoverOpen = false
    /// The popover was opened without its preview. The camera stays off until the user asks for the video.
    private(set) var isPreviewHeld = false
    /// A pinned popover stays open when the user clicks elsewhere. Not saved: it is a choice for now.
    var isPinned = false
    /// The preview has a window of its own. The popover then shows none and stays pinned, so the user can
    /// move between the two.
    private(set) var isPreviewDetached = false
    /// Where on screen the detached preview grows from.
    @ObservationIgnored private(set) var previewOrigin: CGRect?
    @ObservationIgnored private var pinnedBeforeDetach = false
    /// Set while a system prompt the popover asked for is up, so answering it does not close the popover.
    var holdsOpen = false
    var page = PopoverPage.main
    /// Made when a preview starts and released when the last one stops, so a closed popover holds no capture
    /// session or video layer.
    private(set) var preview: PreviewCapture?
    /// What the camera is sending while a preview runs.
    private(set) var previewVideo: VideoFormat?
    /// Counts captures, so a report from one already stopped is ignored.
    @ObservationIgnored private var previewGeneration = 0
    /// Width over height of the camera's video. The preview panes take this shape, and keep it after the preview
    /// stops.
    private(set) var previewAspect = 16.0 / 9
    /// Does nothing in a build without an update feed, which is every build but a release.
    @ObservationIgnored let updater = LinkBarUpdater(tokens: KeychainUpdateTokenStore())
    /// Shown in place of the saved accent. The snapshot tool sets it to picture the other colours.
    var accentOverride: AccentChoice?
    private(set) var connectionError: String?
    /// Set when the settings file cannot be read or written, so nothing the user changes is being saved.
    private(set) var storeError: String?

    private let connector = CameraDrivers.connector
    private let store = SettingsStore()
    private let log = Logger(subsystem: "LinkBar", category: "model")
    private var controller: CameraController?
    private var sticky: CameraSettings = [:]
    private var outbox: CameraSettings = [:]
    private var isDraining = false
    /// Choices from the burst of writes in progress. They reach the settings file when the burst ends.
    private var unsaved: CameraSettings = [:]
    /// A stream has started and the drain loop still has to put sticky settings back.
    private var reconcileDue = false
    private var reconcileRetries = 0
    private var reconcileTask: Task<Void, Never>?
    private var hotplugTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var storeWatcher: FileWatcher?

    /// A read-only model shows the camera's state and never writes to it. The snapshot tool uses one.
    let isReadOnly: Bool

    init(readOnly: Bool = false) {
        isReadOnly = readOnly
        reloadStore()
        watchStore()
        hotplugTask = Task { [weak self] in
            await self?.refreshCameras()
            for await _ in USBCameraDiscovery.changes() {
                // The video interface appears a moment before the camera answers requests.
                try? await Task.sleep(for: .milliseconds(600))
                await self?.refreshCameras()
            }
        }
    }

    var isConnected: Bool { controller != nil }

    // MARK: Reading state

    func descriptor(_ id: ControlID) -> ControlDescriptor? {
        controls.first { $0.id == id }
    }

    /// Controls to show for a group. Experimental ones stay hidden until the user asks for them.
    func visibleControls(in group: ControlCategory) -> [ControlDescriptor] {
        controls.filter { $0.group == group && (!$0.experimental || preferences.showExperimental) }
    }

    func number(_ id: ControlID) -> Double? {
        if case .number(let value) = live[id] { value } else { nil }
    }

    func flag(_ id: ControlID) -> Bool {
        live[id] == .bool(true)
    }

    func choice(_ id: ControlID) -> String? {
        if case .choice(let value) = live[id] { value } else { nil }
    }

    /// True while an "auto" toggle owns the control.
    func isOverridden(_ descriptor: ControlDescriptor) -> Bool {
        descriptor.overriddenBy.map(flag) ?? false
    }

    // MARK: Cameras

    func refreshCameras() async {
        cameras = connector.cameras()
        if let selected, !cameras.contains(selected) { disconnect() }
        if controller == nil, let preferred = try? connector.select(nil, from: cameras) {
            await connect(preferred)
        }
    }

    func connect(_ device: USBDeviceInfo, attempt: Int = 0) async {
        disconnect()
        selected = device
        do {
            let controller = try await connector.open(device)
            // Another connect can start while this one is opening. The later one wins.
            guard selected == device, self.controller == nil else { return }
            self.controller = controller
            info = controller.info
            controls = controller.controls
            connectionError = nil
            reloadStore()
            await refresh()
            guard self.controller === controller else { return }
            applyLaunchPreset()
            watchStream(of: device)
        } catch {
            guard selected == device, controller == nil else { return }
            connectionError = error.localizedDescription
            log.error(
                "Could not open \(device.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            // A camera that has just been plugged in or woken can refuse the first attempt.
            guard attempt < 2 else { return }
            try? await Task.sleep(for: .seconds(2))
            if selected == device, controller == nil, cameras.contains(device) {
                await connect(device, attempt: attempt + 1)
            }
        }
    }

    private func disconnect() {
        // The detached preview outlives the popover's, so it cannot be left to stop the capture.
        stopPreview()
        streamTask?.cancel()
        streamTask = nil
        reconcileTask?.cancel()
        reconcileDue = false
        controller = nil
        selected = nil
        info = nil
        controls = []
        live = [:]
        waiting = []
        failures = [:]
        outbox = [:]
        unsaved = [:]
        connectionError = nil
        isStreaming = nil
    }

    func refresh() async {
        guard let controller else { return }
        let snapshot = await controller.snapshot()
        guard self.controller === controller else { return }
        // A value the user just chose and the camera has not taken yet stays on screen.
        let chosen = live.filter { waiting.contains($0.key) || outbox[$0.key] != nil }
        live = snapshot.merging(chosen) { _, chosen in chosen }
    }

    func popoverOpened(holdingPreview: Bool = false) {
        isPopoverOpen = true
        isPreviewHeld = holdingPreview
        reloadStore()
        Task { await refresh() }
    }

    func releasePreview() {
        isPreviewHeld = false
    }

    func popoverClosed() {
        isPopoverOpen = false
        isPreviewHeld = false
        page = .main
        if !isPreviewDetached { stopPreview() }
    }

    func detachPreview(from origin: CGRect?) {
        guard !isPreviewDetached else { return }
        // Asking for the bigger preview is asking for the video.
        isPreviewHeld = false
        previewOrigin = origin
        pinnedBeforeDetach = isPinned
        isPinned = true
        isPreviewDetached = true
    }

    func previewWindowClosed() {
        isPreviewDetached = false
        isPinned = pinnedBeforeDetach
        // The popover's preview takes the capture back when it is on screen to show it.
        if !(isPopoverOpen && isConnected && preferences.showPreview) { stopPreview() }
    }

    /// The popover and the detached window share one capture, so starting from the second joins the first.
    func startPreview(_ device: USBDeviceInfo) {
        if preview == nil {
            previewGeneration += 1
            let generation = previewGeneration
            preview = PreviewCapture { [weak self] video in
                // In order, and only from the capture still in use. A stopped one can report once more.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.previewGeneration == generation else { return }
                        self.previewVideo = video
                        if let aspect = video.aspect { self.previewAspect = aspect }
                    }
                }
            }
        }
        preview?.start(device)
    }

    func stopPreview() {
        preview?.stop()
        preview = nil
        previewVideo = nil
        previewGeneration += 1
    }

    // MARK: Writing

    /// Records what the user wants and writes it. While one write is in flight, later values for the same
    /// control replace each other, so dragging a slider sends the camera only the latest position.
    func set(_ id: ControlID, to value: ControlValue) {
        // Picking an option by hand can bring defaults with it: auto framing starts on head framing.
        apply(controller?.choosing(id, value, from: live[id]) ?? [id: value])
    }

    /// Sets a slider value snapped to the control's step. A drag that stays on one step sends nothing.
    func setNumber(_ id: ControlID, to value: Double) {
        guard case .number(let snapped)? = try? descriptor(id)?.validate(.number(value)) else { return }
        if let current = number(id), abs(current - snapped) < 1e-9 { return }
        set(id, to: .number(snapped))
    }

    func apply(_ settings: CameraSettings) {
        guard !isReadOnly, controller != nil, !settings.isEmpty else { return }
        live.merge(settings) { _, new in new }
        outbox.merge(settings) { _, new in new }
        unsaved.merge(settings) { _, new in new }
        // Remembered straight away, so a stream that starts during the write puts back this choice and not
        // the one before it.
        sticky.merge(settings.filtered(to: preferences.stickyGroups, using: controls)) { _, new in new }
        drain()
    }

    /// What a reset puts back for a group. Empty when the camera already holds every default.
    func resetSettings(for group: ControlCategory) -> CameraSettings {
        visibleControls(in: group).resetSettings(from: live)
    }

    /// Moves the view by a fraction of the frame.
    func nudge(x: Double = 0, y: Double = 0) {
        guard case .point(let currentX, let currentY) = live[.framingCentre] ?? .point(x: 0, y: 0) else { return }
        set(.framingCentre, to: .point(x: currentX + x, y: currentY + y))
    }

    /// The one place that writes to the camera. User changes and the sticky settings put back at stream start
    /// go through the same loop, so the two never overlap.
    private func drain() {
        guard !isReadOnly, !isDraining, let controller else { return }
        isDraining = true
        Task {
            var needsRefresh = false
            while self.controller === controller, !outbox.isEmpty || reconcileDue {
                if reconcileDue {
                    reconcileDue = false
                    let report = await controller.streamStarted(sticky: sticky)
                    guard self.controller === controller else { break }
                    absorb(report)
                    needsRefresh = true
                    // The camera can ignore a mode write while its stream is still starting.
                    let settled = report.deferred.isEmpty && report.failures.isEmpty
                    if !settled, reconcileRetries > 0, isStreaming == true {
                        scheduleReconcile(after: .milliseconds(1500), retries: reconcileRetries - 1)
                    }
                } else {
                    let batch = outbox
                    outbox = [:]
                    let report = await controller.apply(batch, streaming: isStreaming ?? true)
                    guard self.controller === controller else { break }
                    absorb(report)
                    // A mode change resets zoom and framing, which the report does not cover. A failed write
                    // leaves the optimistic value on screen. Both need a fresh read of the camera.
                    let changedMode = batch.keys.contains { descriptor($0)?.stage == .mode }
                    needsRefresh = needsRefresh || changedMode || !report.failures.isEmpty
                    for (id, value) in batch where outbox[id] == nil {
                        // What the camera settled on is remembered, so a clamped value is not asked for again.
                        // A write it refused or ignored is not a choice to keep.
                        let kept = report.failures[id] == nil && !report.ignored.contains(id)
                        unsaved[id] = kept ? (report.applied[id] ?? value) : nil
                    }
                }
            }
            isDraining = false
            if self.controller === controller {
                saveSticky()
                if needsRefresh { await refresh() }
            }
            if !outbox.isEmpty || reconcileDue { drain() }
        }
    }

    private func absorb(_ report: ApplyReport) {
        for (id, value) in report.applied where outbox[id] == nil { live[id] = value }
        waiting.formUnion(report.deferred)
        waiting.subtract(report.applied.keys)
        for id in report.applied.keys { failures[id] = nil }
        failures.merge(report.failures) { _, new in new }
    }

    /// Saved once per burst of changes, so a slider drag is one write to disk.
    private func saveSticky() {
        let chosen = unsaved
        unsaved = [:]
        if !chosen.isEmpty, let key = info?.storageKey {
            do {
                try store.recordSticky(chosen, camera: key, controls: controls)
            } catch {
                storeError = error.localizedDescription
                log.error("Could not save sticky settings: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        // Reloading also drops a value the camera refused from the copy held in memory.
        reloadStore()
    }

    // MARK: Stream

    private func watchStream(of device: USBDeviceInfo) {
        isStreaming = nil
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            // The video system can list the camera a little after USB does. Its first call also loads
            // plug-ins, so it stays off the main actor.
            var monitor: StreamMonitor?
            for _ in 0..<5 where monitor == nil {
                monitor = await Task.detached { StreamMonitor(device: device) }.value
                if monitor == nil { try? await Task.sleep(for: .seconds(1)) }
                if Task.isCancelled { return }
            }
            guard let monitor else { return }
            for await running in monitor.updates() {
                if Task.isCancelled { return }
                self?.streamChanged(running)
            }
        }
    }

    private func streamChanged(_ running: Bool) {
        guard running != isStreaming else { return }
        isStreaming = running
        reconcileTask?.cancel()
        reconcileDue = false
        if running {
            // Every new stream starts in normal mode. The camera ignores mode writes for a moment while it
            // starts, so the first attempt waits and one more follows if it does not take.
            scheduleReconcile(after: .milliseconds(800), retries: 1)
        } else {
            Task { await refresh() }
        }
    }

    private func scheduleReconcile(after delay: Duration, retries: Int) {
        reconcileTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, isStreaming == true else { return }
            reconcileRetries = retries
            reconcileDue = true
            drain()
        }
    }

    // MARK: Presets and preferences

    /// True while the camera holds everything the preset sets, so it stops being true with the first change.
    func isActive(_ preset: Preset) -> Bool {
        preset.settings(for: controls).isHeld(by: live)
    }

    func applyPreset(_ preset: Preset) {
        apply(preset.settings(for: controls))
    }

    func savePreset(named name: String, groups: Set<ControlCategory>, includeExperimental: Bool? = nil) async {
        guard let controller, let key = info?.storageKey else { return }
        let settings = await controller.presetSettings(
            groups: groups, includeExperimental: includeExperimental ?? preferences.showExperimental)
        guard !settings.isEmpty else { return }
        updateStore { $0[camera: key].savePreset(named: name, settings: settings) }
    }

    /// Saves the camera's current values over a preset, for the same groups it was first saved with.
    func updatePreset(_ preset: Preset) async {
        let groups = Set(preset.settings.keys.compactMap { descriptor($0)?.group })
        guard !groups.isEmpty else { return }
        // Experimental controls the preset holds stay in it while they are hidden.
        let experimental = preset.settings.keys.contains { descriptor($0)?.experimental == true }
        await savePreset(
            named: preset.name, groups: groups, includeExperimental: preferences.showExperimental || experimental)
    }

    func deletePreset(_ preset: Preset) {
        guard let key = info?.storageKey else { return }
        updateStore { $0[camera: key].removePreset(id: preset.id) }
    }

    /// Nil leaves the camera as it is when the app starts.
    func setLaunchPreset(_ preset: Preset?) {
        guard let key = info?.storageKey else { return }
        updateStore { $0[camera: key].launchPresetID = preset?.id }
    }

    /// Once for each camera in a run of the app, the first time it connects.
    private func applyLaunchPreset() {
        guard let key = info?.storageKey, launchPresetApplied.insert(key).inserted else { return }
        if let preset = presets.first(where: { $0.id == launchPresetID }) { applyPreset(preset) }
    }

    func renamePreset(_ preset: Preset, to name: String) {
        guard let key = info?.storageKey, !name.isEmpty else { return }
        updateStore { contents in
            guard let index = contents[camera: key].presets.firstIndex(where: { $0.id == preset.id }) else { return }
            contents[camera: key].presets[index].name = name
        }
    }

    func movePresets(from source: IndexSet, to destination: Int) {
        guard let key = info?.storageKey else { return }
        updateStore { $0[camera: key].presets.move(fromOffsets: source, toOffset: destination) }
    }

    func updatePreferences(_ change: (inout Preferences) -> Void) {
        updateStore { change(&$0.preferences) }
    }

    func setSticky(_ group: ControlCategory, _ isSticky: Bool) {
        updateStore { contents in
            if isSticky {
                contents.preferences.stickyGroups.insert(group)
            } else {
                contents.preferences.stickyGroups.remove(group)
                // Old choices for the group must not come back if it is made sticky again later.
                for key in contents.cameras.keys {
                    let kept = contents.cameras[key]?.sticky.filter { id, _ in descriptor(id)?.group != group }
                    contents.cameras[key]?.sticky = kept ?? [:]
                }
            }
        }
    }

    private func updateStore(_ change: (inout StoreContents) -> Void) {
        guard !isReadOnly else { return }
        do {
            try store.update(change)
        } catch {
            // Nothing was saved, so there is nothing to reload, and a reload would clear the message.
            storeError = error.localizedDescription
            log.error("Could not save settings: \(error.localizedDescription, privacy: .public)")
            return
        }
        reloadStore()
    }

    private func reloadStore() {
        let contents: StoreContents
        do {
            contents = try store.load()
            storeError = nil
        } catch {
            // A hand edit can break the file. It is left alone, and the user is told nothing is being saved.
            storeError = error.localizedDescription
            return
        }
        preferences = contents.preferences
        let record = info.map { contents[camera: $0.storageKey] } ?? CameraRecord()
        presets = record.presets
        launchPresetID = record.launchPresetID
        // Choices from a burst still being written are not in the file yet.
        sticky = record.sticky.merging(unsaved) { _, new in new }
            .filtered(to: preferences.stickyGroups, using: controls)
    }

    /// The CLI writes the same file, so the app reloads when it changes.
    private func watchStore() {
        let folder = store.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storeWatcher = FileWatcher(directory: folder) { [weak self] in
            Task { @MainActor in self?.reloadStore() }
        }
    }

    // MARK: Launch at login

    var launchesAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns an error message when the system refuses.
    func setLaunchesAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Calls back when anything in a folder is written, renamed or deleted.
nonisolated final class FileWatcher: @unchecked Sendable {
    private let source: any DispatchSourceFileSystemObject

    init?(directory: URL, onChange: @escaping @Sendable () -> Void) {
        let descriptor = open(directory.path(percentEncoded: false), O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
