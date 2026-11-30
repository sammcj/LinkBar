@preconcurrency import AVFoundation
import AppKit
import CameraKit
import OSLog
import SwiftUI

/// Live video from the camera. Capture runs only while the popover or the detached preview is on screen.
struct PreviewPane: View {
    @Environment(AppModel.self) private var model
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var anchor = ScreenAnchor()
    @State private var isHovering = false
    /// Shown in the preview's own window rather than in the popover.
    var isDetached = false

    private var isOnScreen: Bool { isDetached ? model.isPreviewDetached : model.isPopoverOpen }
    /// Only the popover's preview is held. The detached window opens because the user asked for the video.
    private var isHeld: Bool { !isDetached && model.isPreviewHeld }
    private var corner: CGFloat { isDetached ? 0 : Theme.cardCorner }

    var body: some View {
        ZStack {
            Color.black
            Image(systemName: "web.camera")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            switch access {
            case .authorized:
                if isHeld {
                    showButton
                } else {
                    PreviewLayerView(videoLayer: model.preview?.videoLayer, anchor: anchor)
                }
            case .notDetermined:
                prompt("See what the camera sees while you adjust it.", action: "Show preview") {
                    Task {
                        // The system's question takes the keyboard, which would otherwise close the popover.
                        model.holdsOpen = true
                        defer { model.holdsOpen = false }
                        access = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
                    }
                }
            default:
                prompt("Camera access is off for LinkBar.", action: "Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Theme.hairline))
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if let video = model.previewVideo {
                    Text(video.title)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(.black.opacity(0.35), in: Capsule())
                        .help("The format the camera is sending. The apps using it chose it, never LinkBar.")
                }
                if !isDetached, access == .authorized { detachButton }
            }
            .padding(isDetached ? 10 : 6)
        }
        .onHover { isHovering = $0 }
        // Starting is all this does. The model stops the capture when the last preview goes off screen.
        .task(id: PreviewTarget(device: model.selected, access: access, isOpen: isOnScreen && !isHeld)) {
            // A read-only model belongs to the snapshot tool, which must not open the camera's video.
            guard !model.isReadOnly, access == .authorized, isOnScreen, !isHeld, let device = model.selected else {
                return
            }
            model.startPreview(device)
        }
        .onDisappear {
            // Detaching moves the video to the other window, which keeps the capture running.
            if !isDetached, !model.isPreviewDetached { model.stopPreview() }
        }
    }

    /// Fills the pane, so a click anywhere on it turns the camera on.
    private var showButton: some View {
        Button {
            model.releasePreview()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "play.fill")
                    .font(.system(size: 22))
                Text("Show preview")
                    .font(Theme.labelStrong)
            }
            .foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("The camera is off. Click to turn it on and show the preview.")
    }

    private var detachButton: some View {
        Button {
            model.detachPreview(from: anchor.screenFrame)
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(.black.opacity(isHovering ? 0.6 : 0.35), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Open the preview in its own window")
        .accessibilityLabel("Open larger preview")
    }

    private func prompt(_ message: String, action: String, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(message)
                .font(Theme.label)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action, action: perform)
                .buttonStyle(ChipStyle(isSelected: true))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        // The pane is black in both appearances, so its text and button take the dark colours.
        .environment(\.colorScheme, .dark)
    }

    private struct PreviewTarget: Equatable {
        let device: USBDeviceInfo?
        let access: AVAuthorizationStatus
        let isOpen: Bool
    }
}

/// Owns the capture session. Starting and stopping block, so both run on a private queue.
nonisolated final class PreviewCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    /// The one video layer. The popover and the detached window pass it between them, so it keeps its
    /// connection to the session. A layer made for a session that is already running gets no picture.
    let videoLayer: AVCaptureVideoPreviewLayer
    /// Told the camera's format, first and whenever another app changes it.
    private let onFormat: @Sendable (VideoFormat) -> Void
    /// Touched only on the queue.
    private var formatObservations: [NSKeyValueObservation] = []

    init(onFormat: @escaping @Sendable (VideoFormat) -> Void) {
        self.onFormat = onFormat
        videoLayer = AVCaptureVideoPreviewLayer(session: session)
        // The panes take the video's shape. Bars show only for the moment a change of format takes to reach them,
        // and a crop would hide what framing is judged on.
        videoLayer.videoGravity = .resizeAspect
    }
    /// Shared by every capture, so a new one cannot start before the one it replaces has let go of the camera.
    private static let queue = DispatchQueue(label: "linkbar.preview")
    private let log = Logger(subsystem: "LinkBar", category: "preview")

    /// Starts the preview in whatever format the camera is already sending.
    func start(_ device: USBDeviceInfo) {
        Self.queue.async { [self] in
            guard let camera = CaptureFormats.camera(for: device) else { return }
            // A second preview on screen, such as the detached window, shares the session already running.
            let current = session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.uniqueID }
            if session.isRunning, current == [camera.uniqueID] { return }
            guard let input = try? AVCaptureDeviceInput(device: camera) else { return }
            if !camera.isInUseByAnotherApplication, !Self.preferred.isMet(by: CaptureFormats.current(of: camera)) {
                setPreferredFormat(on: device)
            }
            let was = Self.describe(camera)
            let report = { [onFormat] (camera: AVCaptureDevice) in onFormat(CaptureFormats.current(of: camera)) }
            formatObservations = [
                camera.observe(\.activeFormat, options: [.initial]) { camera, _ in report(camera) },
                camera.observe(\.activeVideoMinFrameDuration) { camera, _ in report(camera) },
            ]
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if session.canAddInput(input) { session.addInput(input) }
            session.commitConfiguration()
            // A starting session puts the camera back to its default frame rate, 25 fps on a Link, under every
            // app using it. It leaves a locked camera alone. The lock is only held and nothing is set. Setting
            // the format, even to the one it already has, holds Chrome-based browsers at that format until
            // LinkBar quits.
            let locked = (try? camera.lockForConfiguration()) != nil
            if !session.inputs.isEmpty { session.startRunning() }
            if locked { camera.unlockForConfiguration() }
            let now = Self.describe(camera)
            log.info(
                "Preview started. Format before \(was, privacy: .public), after \(now, privacy: .public), locked \(locked)"
            )
        }
    }

    /// The format the preview asks for while no other app is using the camera. Apps that start the video later
    /// with no choice of their own get it too.
    static let preferred = VideoFormat(width: 1920, height: 1080, frameRate: 60)

    /// A process that sets the camera's format holds Chrome-based browsers at that format until it exits, so
    /// linkctl sets it and exits. Blocks until it has.
    private func setPreferredFormat(on device: USBDeviceInfo) {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/linkctl")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let wanted = Self.preferred
        let process = Process()
        process.executableURL = helper
        process.arguments =
            ["format", "\(wanted.width)x\(wanted.height)@\(wanted.frameRate)"]
            + (device.serial.map { ["--camera", $0] } ?? [])
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            log.error("linkctl did not start: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard exited.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            log.error("linkctl took too long to set the format and was stopped")
            return
        }
        if process.terminationStatus != 0 {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            log.error("linkctl could not set the format: \(message, privacy: .public)")
        }
    }

    private static func describe(_ camera: AVCaptureDevice) -> String {
        "\(CaptureFormats.current(of: camera).title) \(camera.activeFormat.formatDescription.mediaSubType.description)"
    }

    func stop() {
        Self.queue.async { [self] in
            formatObservations = []
            if session.isRunning { session.stopRunning() }
            session.inputs.forEach(session.removeInput)
        }
    }
}

/// Holds the preview's view, so a window can grow out of the place on screen where it sits.
final class ScreenAnchor {
    weak var view: NSView?

    var screenFrame: CGRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct PreviewLayerView: NSViewRepresentable {
    /// Nil while no capture is running.
    let videoLayer: AVCaptureVideoPreviewLayer?
    let anchor: ScreenAnchor

    func makeNSView(context: Context) -> VideoHostView {
        let view = VideoHostView()
        anchor.view = view
        view.show(videoLayer)
        return view
    }

    func updateNSView(_ view: VideoHostView, context: Context) {
        view.show(videoLayer)
    }

    static func dismantleNSView(_ view: VideoHostView, coordinator: ()) {
        view.show(nil)
    }
}

/// Keeps the shared video layer the size of the pane, without the animation a layer frame change gets.
final class VideoHostView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    private weak var shown: CALayer?

    /// Acts only when the capture changes. The detached window may hold the layer by then, and an unrelated
    /// update here must not take it back.
    func show(_ videoLayer: CALayer?) {
        guard videoLayer !== shown else { return }
        if let shown, shown.superlayer === layer { shown.removeFromSuperlayer() }
        shown = videoLayer
        // Taking the layer moves it out of the pane that had it.
        if let videoLayer { layer?.addSublayer(videoLayer) }
        fitVideo()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitVideo()
    }

    override func layout() {
        super.layout()
        fitVideo()
    }

    func fitVideo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.forEach { $0.frame = bounds }
        CATransaction.commit()
    }
}
