@preconcurrency import AVFoundation
import CameraKit

/// A frame size and rate a camera is sending.
nonisolated struct VideoFormat: Equatable, Sendable {
    var width: Int
    var height: Int
    /// Zero when the camera does not say.
    var frameRate: Int

    var title: String { frameRate > 0 ? "\(width)x\(height), \(frameRate) fps" : "\(width)x\(height)" }
    /// Width over height, or nil for a format that reports no size.
    var aspect: Double? { width > 0 && height > 0 ? Double(width) / Double(height) : nil }
}

/// The camera's video format as AVFoundation sees it. LinkBar only reads it. An app that sets a format holds
/// Chrome-based browsers at that format for as long as the app runs, even after it lets go of the camera.
nonisolated enum CaptureFormats {
    /// The capture device for a USB camera. Blocks while the system looks.
    static func camera(for device: USBDeviceInfo) -> AVCaptureDevice? {
        let cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .video, position: .unspecified
        ).devices
        return CameraIdentity.bestMatch(for: device, in: cameras, uniqueID: \.uniqueID, modelID: \.modelID)
    }

    /// What the camera is sending, or last sent when no app is using it.
    static func current(of camera: AVCaptureDevice) -> VideoFormat {
        let size = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        let duration = camera.activeVideoMinFrameDuration.seconds
        // Cameras report rates such as 29.97, which shows as 30.
        let rate = duration.isFinite && duration > 0 ? Int((1 / duration).rounded()) : 0
        return VideoFormat(width: Int(size.width), height: Int(size.height), frameRate: rate)
    }
}
