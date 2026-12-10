import AppKit

/// A small template rendition of the app icon: the droid's head with its two ringed eyes, mouth
/// slot and neck ring (10 December; it was the older CRT-and-trajectory artwork before).
/// Template rendering lets macOS supply the correct colour on either menu bar.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            draw()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "3PO"
        return image
    }()

    /// Drawn in an 18-point square with the origin at the bottom left.
    static func draw() {
        NSColor.black.setStroke()
        NSColor.black.setFill()

        // Head: a tall dome narrowing to the jaw.
        let head = NSBezierPath()
        head.move(to: NSPoint(x: 5.0, y: 4.7))
        head.line(to: NSPoint(x: 4.0, y: 10.0))
        head.curve(to: NSPoint(x: 14.0, y: 10.0), controlPoint1: NSPoint(x: 4.0, y: 17.6), controlPoint2: NSPoint(x: 14.0, y: 17.6))
        head.line(to: NSPoint(x: 13.0, y: 4.7))
        head.curve(to: NSPoint(x: 5.0, y: 4.7), controlPoint1: NSPoint(x: 11.4, y: 3.0), controlPoint2: NSPoint(x: 6.6, y: 3.0))
        head.close()
        head.lineWidth = 1.2
        head.lineJoinStyle = .round
        head.stroke()

        // Eyes: a ring with a pupil each.
        for x in [6.9, 11.1] {
            let ring = NSBezierPath(ovalIn: NSRect(x: x - 1.55, y: 9.0 - 1.55, width: 3.1, height: 3.1))
            ring.lineWidth = 0.9
            ring.stroke()
            NSBezierPath(ovalIn: NSRect(x: x - 0.5, y: 9.0 - 0.5, width: 1.0, height: 1.0)).fill()
        }

        // Mouth slot and neck ring.
        NSBezierPath(roundedRect: NSRect(x: 7.9, y: 5.3, width: 2.2, height: 0.9), xRadius: 0.3, yRadius: 0.3).fill()
        let neck = NSBezierPath()
        neck.move(to: NSPoint(x: 6.0, y: 1.5))
        neck.line(to: NSPoint(x: 12.0, y: 1.5))
        neck.lineWidth = 1.3
        neck.lineCapStyle = .round
        neck.stroke()
    }
}
