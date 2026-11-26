@preconcurrency import AVFoundation
import AppKit
import CameraKit
import OSLog
import SwiftUI

/// Live video from the camera. Capture runs only while the popover is on screen.
struct PreviewPane: View {
    @Environment(AppModel.self) private var model
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        ZStack {
            Color.black
            Image(systemName: "web.camera")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.25))
            switch access {
            case .authorized:
                PreviewLayerView(session: model.preview.session)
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
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous).strokeBorder(Theme.hairline))
        // Starting is all this does. The model stops the capture itself when the popover closes.
        .task(id: PreviewTarget(device: model.selected, access: access, isOpen: model.isPopoverOpen)) {
            // A read-only model belongs to the snapshot tool, which must not open the camera's video.
            guard !model.isReadOnly, access == .authorized, model.isPopoverOpen, let device = model.selected else {
                return
            }
            model.preview.start(device)
        }
        .onDisappear { model.preview.stop() }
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
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            if session.canAddInput(input) { session.addInput(input) }
            session.commitConfiguration()
            guard !session.isRunning else { return }
            // A camera sends one video format to every app using it. A session left to choose picks its own,
            // and the change stops the picture in a call for seconds. With the device locked, the session
            // starts on the format already in use.
            let before = camera.activeFormat
            let locked = (try? camera.lockForConfiguration()) != nil
            if locked { camera.activeFormat = before }
            session.startRunning()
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

private struct PreviewLayerView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        // The pane is 16:9 like the camera's video, so filling it crops nothing in the usual formats.
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
