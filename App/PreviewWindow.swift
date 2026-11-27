import AppKit
import SwiftUI

/// The preview in a window of its own that the user can resize. It grows out of the popover's preview,
/// which is hidden while this window is open. AppKit saves its size and place between launches.
final class PreviewWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?
    private var updates: Task<Void, Never>?
    private var shapeUpdates: Task<Void, Never>?

    private static let defaultWidth: CGFloat = 960
    private static let minimumWidth: CGFloat = 320

    init(model: AppModel) {
        self.model = model
        super.init()
        updates = Task { [weak self, model] in
            for await detached in Observations({ model.isPreviewDetached }) where detached {
                self?.show()
            }
        }
        shapeUpdates = Task { [weak self, model] in
            for await aspect in Observations({ model.previewAspect }) { self?.fit(aspect) }
        }
    }

    /// Takes the video's shape, keeping the window's width and top edge.
    private func fit(_ aspect: Double) {
        guard let window else { return }
        window.contentAspectRatio = NSSize(width: aspect, height: 1)
        window.contentMinSize = NSSize(width: Self.minimumWidth, height: (Self.minimumWidth / aspect).rounded())
        // Full screen has its own layout. The ratio set above applies once the window leaves it.
        guard !window.styleMask.contains(.fullScreen) else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let height = (content.width / aspect).rounded()
        guard abs(height - content.height) >= 1 else { return }
        let fitted = NSRect(x: content.minX, y: content.maxY - height, width: content.width, height: height)
        window.setFrame(window.frameRect(forContentRect: fitted), display: true)
    }

    private func show() {
        let window = window ?? makeWindow()
        self.window = window
        if window.contentView == nil { window.contentView = makeContent() }
        NSApp.activate()
        guard !window.isVisible, let origin = model.previewOrigin else {
            window.makeKeyAndOrderFront(nil)
            return
        }
        // The saved frame, or the default one on first use. The window starts over the small preview and
        // grows to it.
        let target = window.frame
        window.setFrame(origin, display: false)
        window.makeKeyAndOrderFront(nil)
        window.setFrame(target, display: true, animate: true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(
                origin: .zero, size: NSSize(width: Self.defaultWidth, height: Self.defaultWidth / model.previewAspect)),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "LinkBar Preview"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        // LinkBar has no Dock icon, so a window that went behind others or into the Dock could not be found
        // again. It floats instead, and has no minimise button.
        window.level = .floating
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = makeContent()
        window.center()
        // Puts back the frame saved under this name, if there is one, and saves every change from now on.
        window.setFrameAutosaveName("PreviewWindow")
        self.window = window
        fit(model.previewAspect)
        return window
    }

    private func makeContent() -> NSView {
        let host = NSHostingView(rootView: PreviewPane(isDetached: true).ignoresSafeArea().environment(model))
        // The window's size is the user's to set. The video fills whatever it is given.
        host.sizingOptions = []
        return host
    }

    func windowWillClose(_ notification: Notification) {
        // Takes the preview layer off the shared capture session until the window opens again.
        window?.contentView = nil
        model.previewWindowClosed()
    }
}
