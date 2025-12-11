import AppKit

/// Loads the ContextScribe logo as a menu bar icon
struct MenuBarIconGenerator {
    /// Creates a menu bar icon from the logo PNG file
    /// - Returns: An NSImage suitable for use in NSStatusBar
    static func createMenuBarIcon() -> NSImage {
        // Try to load the logo PNG from the bundle
        if let logoImage = loadLogoImage() {
            return logoImage
        }

        // Fallback: draw a simplified icon
        return drawFallbackIcon()
    }

    private static func loadLogoImage() -> NSImage? {
        // Look in both the SwiftPM resource bundle and the main bundle
        let bundles: [Bundle] = [
            Bundle.module,
            Bundle.main
        ]

        // Try multiple possible paths for the icon file
        let possibleNames = ["MenuBarIcon", "AppIcon", "ContextScribeLogo"]
        for bundle in bundles {
            for name in possibleNames {
                if let image = bundle.image(forResource: NSImage.Name(name)) {
                    return scaleImageForMenuBar(image)
                }
            }

            if let url = bundle.url(forResource: "MenuBarIcon", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                return scaleImageForMenuBar(image)
            }
        }

        return nil
    }

    private static func scaleImageForMenuBar(_ image: NSImage) -> NSImage {
        let menuBarSize = NSSize(width: 22, height: 22)
        let scaledImage = NSImage(size: menuBarSize)

        scaledImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: menuBarSize),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .sourceOver,
                   fraction: 1.0)
        scaledImage.unlockFocus()

        scaledImage.isTemplate = false
        return scaledImage
    }

    private static func drawFallbackIcon() -> NSImage {
        // Logo colors: Pink/Magenta to Purple gradient
        let pinkColor = NSColor(srgbRed: 0.99, green: 0.33, blue: 0.65, alpha: 1.0) // #FD54A6
        let purpleColor = NSColor(srgbRed: 0.65, green: 0.35, blue: 0.91, alpha: 1.0) // #A65AE8
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)

        image.lockFocus()

        // Draw sound waves (left side) - vertical bars in pink
        let waveX = 2.5
        let waveStartY = 4.0
        let waveHeight = 10.0

        // Four vertical wave bars with varying heights
        let waveWidths: [CGFloat] = [1.5, 2.5, 1.5]
        let waveHeights: [CGFloat] = [6.0, 10.0, 6.0]

        pinkColor.setFill()
        for (index, waveWidth) in waveWidths.enumerated() {
            let barX = waveX + CGFloat(index) * 1.8
            let barHeight = waveHeights[index]
            let barY = waveStartY + (waveHeight - barHeight) / 2

            let waveRect = NSRect(x: barX, y: barY, width: waveWidth, height: barHeight)
            let wavePath = NSBezierPath(roundedRect: waveRect, xRadius: waveWidth / 2, yRadius: waveWidth / 2)
            wavePath.fill()
        }

        // Draw document shape (right side) - simplified page in purple gradient
        let docX = 9.5
        let docY = 3.0
        let docWidth = 5.5
        let docHeight = 12.0
        let cornerRadius = 1.0

        // Document body - rounded rectangle
        let docRect = NSRect(x: docX, y: docY, width: docWidth, height: docHeight)
        let docPath = NSBezierPath(roundedRect: docRect, xRadius: cornerRadius, yRadius: cornerRadius)

        purpleColor.setFill()
        docPath.fill()

        // Document fold/corner (top right) - small triangle in darker shade
        let foldPath = NSBezierPath()
        foldPath.move(to: NSPoint(x: docX + docWidth - cornerRadius, y: docY))
        foldPath.line(to: NSPoint(x: docX + docWidth, y: docY + cornerRadius))
        foldPath.line(to: NSPoint(x: docX + docWidth - cornerRadius, y: docY + cornerRadius))
        foldPath.close()

        NSColor(srgbRed: 0.55, green: 0.25, blue: 0.85, alpha: 1.0).setFill() // Darker purple
        foldPath.fill()

        image.unlockFocus()

        // Don't use template mode - we want the gradient colors to show
        image.isTemplate = false

        return image
    }
}
