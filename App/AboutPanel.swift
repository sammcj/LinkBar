import AppKit

enum AboutPanel {
    static func show() {
        // LinkBar has no Dock icon, so the panel would open behind the frontmost app without this.
        NSApp.activate()
        let credits = NSAttributedString(
            string: "Menu bar controls for Insta360 Link cameras.",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
