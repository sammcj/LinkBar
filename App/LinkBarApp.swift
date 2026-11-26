import AppKit

/// LinkBar is an AppKit shell around SwiftUI views. It owns the menu bar icon, its window and the settings
/// window directly, because a pinned window that stays open is not something a SwiftUI menu bar scene offers.
@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var settings: SettingsWindowController?
    private var menuBar: MenuBarController?
    private var preview: PreviewWindowController?

    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        // The application holds its delegate weakly.
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = SettingsWindowController(model: model)
        self.settings = settings
        menuBar = MenuBarController(model: model) { settings.show() }
        preview = PreviewWindowController(model: model)
        NSApp.mainMenu = mainMenu(settings: settings)
    }

    /// The menu bar is only visible while the settings window is open, but its key equivalents are what make
    /// copy and paste work in text fields.
    private func mainMenu(settings: SettingsWindowController) -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "About LinkBar", action: #selector(showAbout), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(SettingsWindowController.show), keyEquivalent: ",")
            .target = settings
        app.addItem(.separator())
        app.addItem(withTitle: "Quit LinkBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let main = NSMenu()
        for menu in [app, edit, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    @objc private func showAbout() {
        AboutPanel.show()
    }
}
