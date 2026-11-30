import ArgumentParser
import CameraDrivers
import CameraKit
import Foundation

struct Format: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show or set the video format the camera sends to the next app that starts its video.",
        discussion: """
            Apps that pick their own format still get theirs. Setting it while an app is using the video changes \
            that app's video.
            """
    )

    @OptionGroup var options: CameraOptions
    @Argument(help: "A format such as 1080p60 or 1920x1080@60. Omit to show the current one.")
    var format: String?

    func validate() throws {
        if let format, VideoFormat(format) == nil {
            throw ValidationError("\"\(format)\" is not a format. Use one such as 1080p60 or 1920x1080@60.")
        }
    }

    func run() throws {
        let device = try CameraDrivers.connector.select(options.camera)
        guard let camera = CaptureFormats.camera(for: device) else {
            throw CameraError.deviceNotFound("macOS lists no video device for \(device.name)")
        }
        if let wanted = format.flatMap(VideoFormat.init) {
            guard try CaptureFormats.set(wanted, on: camera) else {
                printError("The camera has no \(format ?? "") format.")
                throw ExitCode.failure
            }
        }
        print(CaptureFormats.current(of: camera).title)
    }
}
