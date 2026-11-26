import AppKit

/// The menu bar glyph: the front of a Link 2C on its mount. Solid while an app uses the camera, an outline
/// otherwise. Drawn in code so both states share one shape, on the 18 pt grid of a standard menu bar image,
/// with edges on half points so they land on whole pixels at 2x.
enum MenuBarIcon {
    static func image(streaming: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let lens = NSPoint(x: 9, y: 7.25)
            if streaming {
                let body = NSBezierPath(
                    roundedRect: NSRect(x: 1.5, y: 3.5, width: 15, height: 7.5), xRadius: 2.5, yRadius: 2.5)
                body.appendOval(in: circle(lens, radius: 2.5))
                body.windingRule = .evenOdd
                body.fill()
                NSBezierPath(ovalIn: circle(lens, radius: 1)).fill()
            } else {
                // Inset by half the line width, so the outline's outer edge matches the solid body.
                let body = NSBezierPath(
                    roundedRect: NSRect(x: 2.25, y: 4.25, width: 13.5, height: 6), xRadius: 1.75, yRadius: 1.75)
                body.lineWidth = 1.5
                body.stroke()
                NSBezierPath(ovalIn: circle(lens, radius: 1.75)).fill()
            }
            let stem = NSBezierPath()
            stem.move(to: NSPoint(x: 7.75, y: 11))
            stem.line(to: NSPoint(x: 10.25, y: 11))
            stem.line(to: NSPoint(x: 10.75, y: 13.5))
            stem.line(to: NSPoint(x: 7.25, y: 13.5))
            stem.close()
            stem.fill()
            NSBezierPath(roundedRect: NSRect(x: 5.5, y: 13.5, width: 7, height: 1.5), xRadius: 0.75, yRadius: 0.75)
                .fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "LinkBar"
        return image
    }

    private static func circle(_ centre: NSPoint, radius: CGFloat) -> NSRect {
        NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
    }
}
