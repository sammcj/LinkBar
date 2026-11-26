import Foundation

/// Matches a USB camera to the names other frameworks give the same device.
public enum CameraIdentity {
    /// The unique ID AVFoundation and CoreMediaIO give a UVC camera: location ID, then vendor and product ID.
    public static func captureUniqueID(for device: USBDeviceInfo) -> String {
        "0x" + String(device.locationID, radix: 16) + USBDeviceInfo.hex4(device.vendorID)
            + USBDeviceInfo.hex4(device.productID)
    }

    /// The model ID shared by every camera of the same product.
    public static func captureModelFragment(for device: USBDeviceInfo) -> String {
        "VendorID_\(device.vendorID) ProductID_\(device.productID)"
    }

    /// Picks the entry for the device. An exact unique ID wins over a model match, which cannot tell twins apart.
    public static func bestMatch<Candidate>(
        for device: USBDeviceInfo,
        in candidates: [Candidate],
        uniqueID: (Candidate) -> String,
        modelID: (Candidate) -> String
    ) -> Candidate? {
        let wanted = captureUniqueID(for: device)
        if let exact = candidates.first(where: { uniqueID($0).lowercased() == wanted }) { return exact }
        let fragment = captureModelFragment(for: device)
        return candidates.first { modelID($0).contains(fragment) }
    }
}
