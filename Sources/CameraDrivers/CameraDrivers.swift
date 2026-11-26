import CameraKit
import Insta360Driver

/// Every camera driver LinkBar ships. A new brand is added here once, for the app and the CLI together.
public enum CameraDrivers {
    public static let factories: [any CameraDriverFactory] = [Insta360DriverFactory()]

    public static let connector = CameraConnector(factories: factories)

    /// Refuses raw extension unit writes that could harm a camera. Unknown brands have no rules to check.
    public static func allowsRawWrite(to device: USBDeviceInfo, unitGUID: String, selector: UInt8) -> Bool {
        guard device.vendorID == Insta360.vendorID else { return true }
        return Insta360WriteGuard.allowsRawWrite(unitGUID: unitGUID, selector: selector)
    }
}
