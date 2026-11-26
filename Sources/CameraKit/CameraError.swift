import Foundation

public enum CameraError: Error, Equatable, Sendable {
    case unknownControl(ControlID)
    case invalidValue(ControlID, reason: String)
    /// The camera accepted the write and will not apply it until an app uses its video.
    case needsStream(ControlID)
    /// The camera did not report the written value back.
    case notApplied(ControlID, detail: String)
    /// The camera is moving this control by itself, so nothing was written. Carries the value it holds.
    case cameraControlled(ControlID, live: ControlValue?)
    case requestFailed(ControlAddress, code: Int32)
    case malformedResponse(String)
    case deviceNotFound(String)
    case forbidden(String)
    case unsupported(String)
}

extension CameraError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unknownControl(let id):
            "This camera has no control named \(id)."
        case .invalidValue(let id, let reason):
            "Invalid value for \(id): \(reason)."
        case .needsStream(let id):
            "\(id) applies only while an app is using the camera."
        case .notApplied(let id, let detail):
            "The camera did not apply \(id): \(detail)."
        case .cameraControlled(let id, _):
            "The camera is controlling \(id) right now, so it was left alone."
        case .requestFailed(let address, let code):
            "USB request to unit \(address.unit) selector \(address.selector) failed (\(Self.hex(code)))."
        case .malformedResponse(let detail):
            "Unexpected data from the camera: \(detail)."
        case .deviceNotFound(let detail):
            "Camera not found: \(detail)."
        case .forbidden(let detail):
            "Refused: \(detail)."
        case .unsupported(let detail):
            "Not supported: \(detail)."
        }
    }

    static func hex(_ code: Int32) -> String {
        "0x" + String(UInt32(bitPattern: code), radix: 16)
    }
}
