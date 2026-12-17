// Fits Prompter's square iOS icon art to the macOS icon shape. iOS draws its own rounded corners, so the
// art is a full-bleed square; a Mac icon carries its shape, margin and shadow in the image, and every size
// in the iconset gets the same one from here. Usage: make-icon <art.png> <out.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else { fatalError("Usage: make-icon <art.png> <out.png>") }
guard let art = NSImage(contentsOfFile: args[1]) else { fatalError("Could not read the icon art at \(args[1]).") }
let size = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { fatalError("Could not make a bitmap.") }
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

// Apple's macOS icon grid: an 824 square body, 100 in from each edge, with a soft shadow below.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0x000000, 0.5)
shadow.shadowBlurRadius = 24
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
color(0x111214).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
shape.addClip()
art.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

// A faint rim keeps the dark body from melting into a dark Dock or desktop.
let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
rim.lineWidth = 4
color(0x3a3d42, 0.7).setStroke()
rim.stroke()

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Could not encode the PNG.") }
try png.write(to: URL(fileURLWithPath: args[2]))
