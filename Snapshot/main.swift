import AppKit
import CameraKit
import SwiftUI

// Renders LinkBar's popover to PNG files, so a design change can be checked without opening the app.
// It reads the attached camera for real values and never writes to it.

let folder = URL(
    fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/snapshots", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let model = AppModel(readOnly: true)

func snapshot(_ name: String, dark: Bool, _ view: some View) throws {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let content =
        view
        .environment(model)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)
        // The window is never the key window, and controls in a window that is not key are drawn grey.
        .environment(\.controlActiveState, .key)
    let host = NSHostingView(rootView: content)
    host.appearance = appearance
    // Off screen, so nothing flashes up while the pictures are taken.
    let window = NSWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: 10, height: 10), styleMask: .borderless, backing: .buffered,
        defer: false)
    window.appearance = appearance
    window.contentView = host
    window.setContentSize(host.fittingSize)
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let file = folder.appending(path: "\(name)-\(dark ? "dark" : "light").png")
    try bitmap.representation(using: .png, properties: [:])?.write(to: file)
    print(file.path(percentEncoded: false))
    window.orderOut(nil)
}

/// The popover as the app hosts it, taken to a short page and back. The content must end at the top of a
/// window that fits it.
func snapshotAfterNavigation() async throws {
    let window = NSWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: 10, height: 10), styleMask: .borderless, backing: .buffered,
        defer: false)
    let content = PopoverContent.make(model: model, showSettings: ShowSettingsAction()) { window.setContentSize($0) }
    window.contentView = content.backing
    window.setContentSize(content.host.fittingSize)
    window.orderFrontRegardless()
    for page in [PopoverPage.main, .detail(.mode), .main] {
        model.page = page
        try? await Task.sleep(for: .milliseconds(400))
        print("page \(page): window \(window.frame.size), host \(content.host.frame), fits \(content.host.fittingSize)")
    }
    guard let bitmap = content.host.bitmapImageRepForCachingDisplay(in: content.host.bounds) else { return }
    content.host.cacheDisplay(in: content.host.bounds, to: bitmap)
    let file = folder.appending(path: "popover-after-back.png")
    try bitmap.representation(using: .png, properties: [:])?.write(to: file)
    print(file.path(percentEncoded: false))
    window.orderOut(nil)
}

/// The menu bar glyph in both states, at 2x, black as a template image is drawn on a light menu bar.
func snapshotMenuBarIcon() throws {
    for streaming in [false, true] {
        let image = MenuBarIcon.image(streaming: streaming)
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        bitmap.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        let file = folder.appending(path: "menubar-\(streaming ? "streaming" : "idle").png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: file)
        print(file.path(percentEncoded: false))
    }
}

Task {
    // The camera takes a moment to open and report its settings.
    for _ in 0..<40 where !model.isConnected { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(800))
    do {
        try snapshotMenuBarIcon()
        try await snapshotAfterNavigation()
        for accent in [AccentChoice.orange, .purple] {
            model.accentOverride = accent
            try snapshot("popover-\(accent.rawValue)", dark: false, PopoverView())
        }
        model.accentOverride = nil
        for dark in [false, true] {
            try snapshot("popover", dark: dark, PopoverView())
            model.page = .detail(.image)
            try snapshot("popover-image", dark: dark, PopoverView())
            model.page = .savePreset
            try snapshot("popover-preset", dark: dark, PopoverView())
            model.page = .main
            model.popoverOpened(holdingPreview: true)
            try snapshot("popover-held", dark: dark, PopoverView())
            model.popoverClosed()
            try snapshot("settings", dark: dark, SettingsView())
        }
    } catch {
        print("snapshot failed: \(error.localizedDescription)")
        exit(1)
    }
    exit(0)
}
application.run()
