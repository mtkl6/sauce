import AppKit

enum Mark {
    // All coordinates are in a 100-point, bottom-left origin square.
    static func draw(template: Bool) {
        if !template {
            let square = NSBezierPath(roundedRect: NSRect(x: 5, y: 5, width: 90, height: 90),
                                      xRadius: 21, yRadius: 21)
            let top = NSColor(srgbRed: 1, green: 0.43, blue: 0.20, alpha: 1)
            let bottom = NSColor(srgbRed: 0.86, green: 0.10, blue: 0.085, alpha: 1)
            NSGradient(starting: top, ending: bottom)?.draw(in: square, angle: -78)
            NSColor.white.withAlphaComponent(0.25).setStroke()
            square.lineWidth = 0.9
            square.stroke()
        }
        let drop = NSBezierPath()
        drop.move(to: NSPoint(x: 58, y: 84))
        drop.curve(to: NSPoint(x: 23, y: 43), controlPoint1: NSPoint(x: 54, y: 71),
                   controlPoint2: NSPoint(x: 23, y: 62))
        drop.curve(to: NSPoint(x: 50, y: 17), controlPoint1: NSPoint(x: 22, y: 28),
                   controlPoint2: NSPoint(x: 35, y: 17))
        drop.curve(to: NSPoint(x: 77, y: 44), controlPoint1: NSPoint(x: 66, y: 17),
                   controlPoint2: NSPoint(x: 77, y: 28))
        drop.curve(to: NSPoint(x: 58, y: 84), controlPoint1: NSPoint(x: 77, y: 60),
                   controlPoint2: NSPoint(x: 61, y: 94))
        drop.close()
        for rect in [NSRect(x: 34, y: 46, width: 32, height: 6.5),
                     NSRect(x: 42, y: 33.5, width: 24, height: 6.5)] {
            drop.append(NSBezierPath(roundedRect: rect, xRadius: 3.25, yRadius: 3.25))
        }
        drop.windingRule = .evenOdd
        if template {
            let scale = AffineTransform(scale: 1.38)
            drop.transform(using: scale)
            drop.transform(using: AffineTransform(translationByX: -19, byY: -19))
            NSColor.black.setFill()
        } else {
            NSColor.white.setFill()
        }
        drop.fill()
    }

    private struct CacheKey: Hashable {
        let size: Int
        let template: Bool
    }
    private static let cacheLock = NSLock()
    private static var imageCache: [CacheKey: NSImage] = [:]

    static func image(_ size: CGFloat, template: Bool = false) -> NSImage {
        let key = CacheKey(size: Int((size * 2).rounded()), template: template)
        cacheLock.lock()
        if let cached = imageCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current?.cgContext.scaleBy(x: rect.width / 100, y: rect.height / 100)
            draw(template: template)
            return true
        }
        image.isTemplate = template
        cacheLock.lock()
        imageCache[key] = image
        cacheLock.unlock()
        return image
    }
}

#if BUILD_ICON
@main struct Icon {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for factor in 1...2 {
                let pixels = size * factor
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let s = CGFloat(pixels) / 100
                NSGraphicsContext.current?.cgContext.scaleBy(x: s, y: s)
                Mark.draw(template: false)
                NSGraphicsContext.restoreGraphicsState()
                let suffix = factor == 1 ? "" : "@2x"
                let file = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
        }
    }
}
#endif
