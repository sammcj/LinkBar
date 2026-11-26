@preconcurrency import AVFoundation
import ArgumentParser
import CameraDrivers
import CameraKit
import Foundation

/// Measures how long the camera's microphone takes to deliver sound after capture starts.
struct MicLatency: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mic-latency",
        abstract: "Time the microphone from capture start to first sound.",
        discussion: """
            Each run starts audio capture and reports two times: when the first buffer arrived, and when the first
            buffer louder than the threshold arrived. Make a steady noise while it runs.

            To test whether an open audio stream keeps the microphone awake, run with --hold 60 in one terminal
            and run the command again in another while the first is holding.
            """
    )

    @OptionGroup var options: CameraOptions
    @Option(help: "Number of measurements.") var runs = 3
    @Option(help: "Seconds to wait between runs, so the microphone can go idle again.") var gap = 8.0
    @Option(help: "Level in dBFS that counts as sound.") var threshold = -55.0
    @Option(help: "Seconds to wait for sound before giving up on a run.") var timeout = 10.0
    @Option(help: "Seconds to keep capturing after the last run.") var hold = 0.0

    func run() async throws {
        let device = try CameraDrivers.connector.select(options.camera)
        guard let uid = HostAudioControls(device: device)?.deviceUID, let microphone = AVCaptureDevice(uniqueID: uid)
        else { throw CameraError.deviceNotFound("\(device.name) has no microphone the Mac can see") }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw CameraError.forbidden("microphone access was denied. Allow it for your terminal in System Settings.")
        }
        let monitor = StreamMonitor(device: device)

        for run in 1...max(runs, 1) {
            let videoInUse = monitor.map { $0.isRunning ? "yes" : "no" } ?? "unknown"
            let probe = try CaptureProbe(microphone: microphone, thresholdDecibels: threshold)
            let result = await probe.measure(timeout: .seconds(timeout))
            let firstBuffer = result.firstBuffer.map(Self.milliseconds) ?? "none"
            let firstSound = result.firstSound.map(Self.milliseconds) ?? "none within \(timeout) s"
            print("run \(run): video in use \(videoInUse), first buffer \(firstBuffer), first sound \(firstSound)")

            let isLast = run == max(runs, 1)
            if isLast, hold > 0 {
                print("holding the microphone open for \(hold) s")
                try await Task.sleep(for: .seconds(hold))
            }
            probe.stop()
            if !isLast { try await Task.sleep(for: .seconds(gap)) }
        }
    }

    private static func milliseconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return "\(Int((Double(seconds) + Double(attoseconds) / 1e18) * 1000)) ms"
    }
}

private final class CaptureProbe: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Result: Sendable {
        var firstBuffer: Duration?
        var firstSound: Duration?
    }

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "linkctl.mic-latency")
    private let threshold: Float
    private let lock = NSLock()
    private var started: ContinuousClock.Instant?
    private var result = Result()

    init(microphone: AVCaptureDevice, thresholdDecibels: Double) throws {
        threshold = Float(pow(10, thresholdDecibels / 20))
        super.init()
        let input = try AVCaptureDeviceInput(device: microphone)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw CameraError.unsupported("the microphone cannot be captured")
        }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func measure(timeout: Duration) async -> Result {
        lock.withLock { started = ContinuousClock.now }
        session.startRunning()
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if lock.withLock({ result.firstSound != nil }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { result }
    }

    func stop() {
        session.stopRunning()
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let now = ContinuousClock.now
        let peak = Self.peak(of: sampleBuffer)
        lock.withLock {
            guard let started else { return }
            if result.firstBuffer == nil { result.firstBuffer = now - started }
            if result.firstSound == nil, peak >= threshold { result.firstSound = now - started }
        }
    }

    /// Largest sample magnitude in the buffer, where 1.0 is full scale.
    private static func peak(of sampleBuffer: CMSampleBuffer) -> Float {
        guard let format = sampleBuffer.formatDescription?.audioStreamBasicDescription else { return 0 }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        var peak: Float = 0
        try? sampleBuffer.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let byteCount = Int(buffer.mDataByteSize)
                if isFloat, format.mBitsPerChannel == 32 {
                    let samples = UnsafeBufferPointer(
                        start: data.assumingMemoryBound(to: Float32.self), count: byteCount / 4)
                    for sample in samples { peak = max(peak, abs(sample)) }
                } else if format.mBitsPerChannel == 16 {
                    let samples = UnsafeBufferPointer(
                        start: data.assumingMemoryBound(to: Int16.self), count: byteCount / 2)
                    for sample in samples { peak = max(peak, abs(Float(sample)) / 32768) }
                } else if format.mBitsPerChannel == 32 {
                    let samples = UnsafeBufferPointer(
                        start: data.assumingMemoryBound(to: Int32.self), count: byteCount / 4)
                    for sample in samples { peak = max(peak, abs(Float(sample)) / 2_147_483_648) }
                }
            }
        }
        return peak
    }
}
