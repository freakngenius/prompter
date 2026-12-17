// Generates the 1024 px iOS app icon: dark background, three script lines, a record button.
// Usage: swift Scripts/make-icon.swift Prompter/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size = 1024
let s = CGFloat(size)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// iOS icons must be opaque: no alpha channel.
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

// Background: vertical gradient, darker at the bottom (CoreGraphics y grows upward).
let bg = CGGradient(colorsSpace: space, colors: [color(0.18, 0.18, 0.20), color(0.08, 0.08, 0.09)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])

// Soft purple glow behind the text lines.
let glow = CGGradient(colorsSpace: space, colors: [color(0.49, 0.46, 0.95, 0.35), color(0.49, 0.46, 0.95, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s / 2, y: s * 0.64), startRadius: 0,
                       endCenter: CGPoint(x: s / 2, y: s * 0.64), endRadius: s * 0.5, options: [])

// Three script lines, the middle one bright: the line being read.
for (i, (width, alpha)) in [(0.50, 0.45), (0.64, 1.0), (0.42, 0.45)].enumerated() {
    let h = s * 0.058
    let y = s * 0.74 - CGFloat(i) * s * 0.12
    let rect = CGRect(x: s / 2 - s * width / 2, y: y, width: s * width, height: h)
    ctx.setFillColor(color(1, 1, 1, alpha))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
    ctx.fillPath()
}

// Record button: white ring, red dot.
let center = CGPoint(x: s / 2, y: s * 0.26)
let ring = s * 0.135
ctx.setStrokeColor(color(1, 1, 1))
ctx.setLineWidth(s * 0.026)
ctx.strokeEllipse(in: CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2))
let dot = s * 0.098
ctx.setFillColor(color(0.95, 0.29, 0.29))
ctx.fillEllipse(in: CGRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2))

let image = ctx.makeImage()!
let url = URL(fileURLWithPath: out)
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else {
    print("failed to write \(out)")
    exit(1)
}
print("wrote \(out)")
