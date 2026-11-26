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
    private var corner: CGFloat { isDetached ? 0 : Theme.cardCorner }

    var body: some View {
        ZStack {
            Color.black
            Image(systemName: "web.camera")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            switch access {
            case .authorized:
                PreviewLayerView(videoLayer: model.preview.videoLayer, anchor: anchor)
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
            if !isDetached, access == .authorized {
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
                .padding(6)
                .help("Open the preview in its own window")
                .accessibilityLabel("Open larger preview")
            }
        }
        .onHover { isHovering = $0 }
        // Starting is all this does. The model stops the capture when the last preview goes off screen.
        .task(id: PreviewTarget(device: model.selected, access: access, isOpen: isOnScreen)) {
            // A read-only model belongs to the snapshot tool, which must not open the camera's video.
            guard !model.isReadOnly, access == .authorized, isOnScreen, let device = model.selected else {
                return
            }
            model.preview.start(device)
        }
        .onDisappear {
            // Detaching moves the video to the other window, which keeps the capture running.
            if !isDetached, !model.isPreviewDetached { model.preview.stop() }
        }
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

    init() {
        videoLayer = AVCaptureVideoPreviewLayer(session: session)
        // The panes are 16:9 like the camera's video, so filling them crops nothing in the usual formats.
        videoLayer.videoGravity = .resizeAspectFill
    }
    private let queue = DispatchQueue(label: "linkbar.preview")
    private let log = Logger(subsystem: "LinkBar", category: "preview")

    func start(_ device: USBDeviceInfo) {
        queue.async { [session, log] in
            let cameras = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.external], mediaType: .video, position: .unspecified
            ).devices
            guard
                let camera = CameraIdentity.bestMatch(
                    for: device, in: cameras, uniqueID: \.uniqueID, modelID: \.modelID),
                let input = try? AVCaptureDeviceInput(device: camera)
            else { return }
            // A second preview on screen, such as the detached window, shares the session already running.
            let current = session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device.uniqueID }
            if session.isRunning, current == [camera.uniqueID] { return }
            // A camera sends one video format to every app using it. A session left to choose picks its own,
            // and the change stops the picture in a call for seconds. With the device locked, the session
            // takes the format already in use.
            let before = camera.activeFormat
            let locked = (try? camera.lockForConfiguration()) != nil
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if session.canAddInput(input) { session.addInput(input) }
            session.commitConfiguration()
            if locked { camera.activeFormat = before }
            if !session.isRunning { session.startRunning() }
            if locked { camera.unlockForConfiguration() }
            let (was, now) = (Self.describe(before), Self.describe(camera.activeFormat))
            log.info(
                "Preview started. Format before \(was, privacy: .public), after \(now, privacy: .public), locked \(locked)"
            )
        }
    }

    private static func describe(_ format: AVCaptureDevice.Format) -> String {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let code = format.formatDescription.mediaSubType.description
        return "\(size.width)x\(size.height) \(code)"
    }

    func stop() {
        queue.async { [session] in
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
    let videoLayer: AVCaptureVideoPreviewLayer
    let anchor: ScreenAnchor

    func makeNSView(context: Context) -> VideoHostView {
        let view = VideoHostView()
        anchor.view = view
        // Taking the layer moves it out of the pane that had it.
        view.layer?.addSublayer(videoLayer)
        view.fitVideo()
        return view
    }

    func updateNSView(_ view: VideoHostView, context: Context) {}

    static func dismantleNSView(_ view: VideoHostView, coordinator: ()) {
        // The other pane may have taken the layer already.
        if let videoLayer = view.layer?.sublayers?.first { videoLayer.removeFromSuperlayer() }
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
