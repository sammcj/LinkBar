@preconcurrency import AVFoundation
import Foundation

/// A frame size and rate a camera is sending.
public struct VideoFormat: Equatable, Sendable {
    /// Zero for any width, in a format asked for by height alone.
    public var width: Int
    public var height: Int
    /// Zero when the camera does not say.
    public var frameRate: Int

    public init(width: Int, height: Int, frameRate: Int) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
    }

    /// Takes "1080p60" or "1920x1080@60".
    public init?(_ text: String) {
        let lowered = text.lowercased()
        let parts = lowered.split(whereSeparator: { $0 == "p" || $0 == "@" }).map(String.init)
        guard parts.count == 2, let rate = Int(parts[1]), rate > 0 else { return nil }
        let size = parts[0].split(separator: "x").compactMap { Int($0) }
        switch (size.count, lowered.contains("@")) {
        case (1, false): self.init(width: 0, height: size[0], frameRate: rate)
        case (2, true): self.init(width: size[0], height: size[1], frameRate: rate)
        default: return nil
        }
        guard height > 0 else { return nil }
    }

    public var title: String { frameRate > 0 ? "\(width)x\(height), \(frameRate) fps" : "\(width)x\(height)" }
    /// Width over height, or nil for a format that reports no size.
    public var aspect: Double? { width > 0 && height > 0 ? Double(width) / Double(height) : nil }

    /// Whether a camera sending `other` is sending this.
    public func isMet(by other: VideoFormat) -> Bool {
        (width == 0 || width == other.width) && height == other.height && frameRate == other.frameRate
    }
}

/// The camera's video format as AVFoundation sees it.
///
/// A process that sets a format holds Chrome-based browsers at that format for as long as it runs, even after it
/// lets go of the camera. LinkBar only reads it, and leaves setting it to linkctl, which exits straight after.
public enum CaptureFormats {
    /// The capture device for a USB camera. Blocks while the system looks.
    public static func camera(for device: USBDeviceInfo) -> AVCaptureDevice? {
        let cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .video, position: .unspecified
        ).devices
        return CameraIdentity.bestMatch(for: device, in: cameras, uniqueID: \.uniqueID, modelID: \.modelID)
    }

    /// What the camera is sending, or last sent when no app is using it.
    public static func current(of camera: AVCaptureDevice) -> VideoFormat {
        let size = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        let duration = camera.activeVideoMinFrameDuration.seconds
        // Cameras report rates such as 29.97, which shows as 30.
        let rate = duration.isFinite && duration > 0 ? Int((1 / duration).rounded()) : 0
        return VideoFormat(width: Int(size.width), height: Int(size.height), frameRate: rate)
    }

    /// Sets the format without starting the video. The camera keeps it after this process exits, and the next app
    /// to start the video gets it unless it asks for another. Returns false when the camera has no such format.
    public static func set(_ wanted: VideoFormat, on camera: AVCaptureDevice) throws -> Bool {
        let pixels = camera.activeFormat.formatDescription.mediaSubType
        let candidates = camera.formats.compactMap { format -> (AVCaptureDevice.Format, AVFrameRateRange)? in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let offered = VideoFormat(width: Int(size.width), height: Int(size.height), frameRate: wanted.frameRate)
            guard wanted.isMet(by: offered) else { return nil }
            let range = format.videoSupportedFrameRateRanges.first {
                abs($0.maxFrameRate - Double(wanted.frameRate)) < 0.5
            }
            return range.map { (format, $0) }
        }
        // The pixel format the camera already sends, as apps that read the video may depend on it.
        guard
            let (format, range) = candidates.first(where: { $0.0.formatDescription.mediaSubType == pixels })
                ?? candidates.first
        else { return false }
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.activeFormat = format
        camera.activeVideoMinFrameDuration = range.minFrameDuration
        camera.activeVideoMaxFrameDuration = range.minFrameDuration
        return true
    }
}
