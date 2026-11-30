import AppKit
import SwiftUI

/// The menu bar icon and the window it opens. The window closes when the user clicks anywhere else, unless
/// they have pinned it.
final class MenuBarController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = PopoverPanel()
    private var host: NSView?
    private let showSettings: () -> Void
    private var outsideClicks: Any?
    private var rightClicks: Any?
    private var closedAt: TimeInterval = 0
    /// Where the window hangs from. Its content changes height, and the top edge must not move when it does.
    private var topLeft = NSPoint.zero
    private var isResizing = false
    private var iconUpdates: Task<Void, Never>?

    private static let gapBelowMenuBar: CGFloat = 6
    private static let screenMargin: CGFloat = 8

    init(model: AppModel, showSettings: @escaping () -> Void) {
        self.model = model
        self.showSettings = showSettings
        super.init()

        statusItem.button?.image = MenuBarIcon.image(streaming: false)
        statusItem.button?.appearsDisabled = true
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)

        // A right click opens the window with the camera left off. The button's own action is for the left
        // click only, and stays as it is.
        rightClicks = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self, event.window === statusItem.button?.window else { return event }
            toggleWindow(holdingPreview: true)
            return nil
        }

        panel.delegate = self
        panel.onEscape = { [weak self] in self?.close() }

        iconUpdates = Task { [weak self, model] in
            for await (connected, streaming) in Observations({ (model.isConnected, model.isStreaming == true) }) {
                guard let button = self?.statusItem.button else { return }
                button.image = MenuBarIcon.image(streaming: streaming)
                // Dimmed, as macOS draws a menu bar item that has nothing to act on.
                button.appearsDisabled = !connected
            }
        }
    }

    @objc private func toggle() {
        toggleWindow(holdingPreview: false)
    }

    private func toggleWindow(holdingPreview: Bool) {
        if panel.isVisible {
            close()
        } else if ProcessInfo.processInfo.systemUptime - closedAt > 0.25 {
            // A click on the icon can first close the window by taking focus from it. That click must not
            // open it again.
            show(holdingPreview: holdingPreview)
        }
    }

    private func show(holdingPreview: Bool) {
        model.popoverOpened(holdingPreview: holdingPreview)
        if host == nil { buildContent() }
        placeUnderIcon()
        panel.makeKeyAndOrderFront(nil)
        // Clicks in other apps. Losing focus covers most of them. This catches the rest.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.closeUnlessPinned() }
        }
    }

    private func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        model.popoverClosed()
        // A closed window keeps no view tree, as a live one still takes part in every AppKit update cycle.
        // Released a turn later, as the close can come from inside one of the tree's own button actions.
        DispatchQueue.main.async { [weak self] in
            guard let self, !panel.isVisible else { return }
            panel.contentView = nil
            host = nil
        }
        closedAt = ProcessInfo.processInfo.systemUptime
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    private func buildContent() {
        let content = PopoverContent.make(model: model, showSettings: ShowSettingsAction(perform: showSettings)) {
            [weak self] in self?.resize(to: $0)
        }
        host = content.host
        panel.contentView = content.backing
    }

    private func closeUnlessPinned() {
        if !model.isPinned, !model.holdsOpen { close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        closeUnlessPinned()
    }

    func windowDidMove(_ notification: Notification) {
        // The user dragged a pinned window. It hangs from its new place from now on. A move made by
        // `resize` is not that: the frame it lands on can be rounded or held on screen.
        guard !isResizing else { return }
        topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    private func placeUnderIcon() {
        guard let icon = statusItem.button?.window, let screen = icon.screen ?? NSScreen.main else { return }
        let size = contentSize
        let visible = screen.visibleFrame
        let left = min(
            max(icon.frame.midX - size.width / 2, visible.minX + Self.screenMargin),
            visible.maxX - size.width - Self.screenMargin)
        topLeft = NSPoint(x: left, y: icon.frame.minY - Self.gapBelowMenuBar)
        resize(to: size)
    }

    /// The size the content wants. Before its first layout the popover's own width and a likely height stand in.
    private var contentSize: CGSize {
        host?.layoutSubtreeIfNeeded()
        let size = host?.fittingSize ?? .zero
        return size.width > 0 && size.height > 0 ? size : CGSize(width: PopoverLayout.width, height: 640)
    }

    /// Windows are placed by their bottom left corner. This one hangs from the menu bar, so the frame is
    /// worked out downwards from the top left corner it was given.
    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let height = size.height.rounded(.up)
        var frame = NSRect(x: topLeft.x, y: topLeft.y - height, width: size.width, height: height)
        // A tall page in a window that was dragged low moves up for as long as it needs to.
        if let floor = (panel.screen ?? NSScreen.main)?.visibleFrame.minY {
            frame.origin.y = max(frame.origin.y, floor + Self.screenMargin)
        }
        guard frame != panel.frame else { return }
        isResizing = true
        defer { isResizing = false }
        panel.setFrame(frame, display: false)
    }
}

/// The view tree inside the popover's window. The snapshot tool builds the same one to check it.
enum PopoverContent {
    private static let corner: CGFloat = 16

    /// `onSize` is told the size the content wants, first and whenever it changes. The window is then
    /// resized to it. Nothing here resizes the window itself.
    static func make(
        model: AppModel, showSettings: ShowSettingsAction, onSize: @escaping (CGSize) -> Void
    ) -> (backing: NSView, host: NSView) {
        let content = PopoverView()
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                onSize($0)
            }
            // The hosting view is always as big as the window. While the window catches up with a change
            // of page, the content stays at the top of it.
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(model)
            .environment(\.showSettings, showSettings)
        let host = NSHostingView(rootView: content)
        // The content's size is reported for `fittingSize` only. Below the priority at which Auto Layout
        // may resize a window (500), and above the one it measures a fitting size at (50).
        host.sizingOptions = [.intrinsicContentSize]
        let measuringOnly = NSLayoutConstraint.Priority(100)
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            host.setContentCompressionResistancePriority(measuringOnly, for: axis)
            host.setContentHuggingPriority(measuringOnly, for: axis)
        }

        let backing = NSVisualEffectView()
        backing.material = .popover
        backing.blendingMode = .behindWindow
        backing.state = .active
        backing.maskImage = roundedMask(radius: corner)
        host.frame = backing.bounds
        host.autoresizingMask = [.width, .height]
        backing.addSubview(host)
        return (backing, host)
    }

    /// A stretchable rounded rectangle. The backing view and the window's shadow both take their shape from it.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A borderless window that can still take the keyboard, so sliders and text fields in it work, and that
/// does not bring the rest of the app forward when clicked.
private final class PopoverPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The panel can hold the keyboard while another app is in front. A shortcut typed then was still
        // typed at LinkBar, so Cmd+Q quits it and Cmd+W closes the panel, as in any window.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "q":
                NSApp.terminate(nil)
                return true
            case "w":
                onEscape?()
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
