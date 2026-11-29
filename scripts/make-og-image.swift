import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

// Run on macOS: swift scripts/make-og-image.swift
// Composite the real website assets; keep all coordinates in a 1200 x 630 canvas.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("docs/assets", isDirectory: true)
let width = 1200
let height = 630
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: 0, space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.interpolationQuality = .high
context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))

func image(_ name: String) -> CGImage {
    let source = CGImageSourceCreateWithURL(assets.appendingPathComponent(name) as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, nil)!
}

func color(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func text(_ string: String, x: CGFloat, baseline: CGFloat, size: CGFloat,
          weight: NSFont.Weight = .regular, rgb: UInt32 = 0x1d1d1f,
          tracking: CGFloat = 0, maxWidth: CGFloat) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color(rgb), .kern: tracking
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    let measuredWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
    precondition(measuredWidth <= maxWidth, "Text exceeds its column: \(string)")
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x, y: CGFloat(height) - baseline)
    CTLineDraw(line, context)
}

func drawPhone(screenshot: CGImage, frame: CGImage, x: CGFloat, y: CGFloat, width: CGFloat) {
    // Same source-pixel geometry as the website's SVGs, converted to Core Graphics' y axis.
    let scale = width / 712
    let phoneHeight = width * 1454 / 712
    context.saveGState()
    context.clip(to: CGRect(x: x, y: CGFloat(height) - y - phoneHeight, width: width, height: phoneHeight))
    context.translateBy(x: x - 160 * scale, y: CGFloat(height) - y - (1526 - 40) * scale)
    context.scaleBy(x: scale, y: scale)

    context.saveGState()
    let mask = CGRect(x: 188, y: 1526 - 64 - 1406, width: 654, height: 1406)
    context.addPath(CGPath(roundedRect: mask, cornerWidth: 112, cornerHeight: 106, transform: nil))
    context.clip()
    let screen = CGRect(x: 192, y: 1526 - 68 - 1398, width: 646, height: 1398)
    context.clip(to: screen)
    let fillScale = max(screen.width / CGFloat(screenshot.width), screen.height / CGFloat(screenshot.height))
    let size = CGSize(width: CGFloat(screenshot.width) * fillScale, height: CGFloat(screenshot.height) * fillScale)
    context.draw(screenshot, in: CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                       width: size.width, height: size.height))
    context.restoreGState()
    context.draw(frame, in: CGRect(x: 0, y: 0, width: 1031, height: 1526))
    context.restoreGState()
}

let iconRect = CGRect(x: 64, y: height - 64 - 48, width: 48, height: 48)
context.saveGState()
context.addPath(CGPath(roundedRect: iconRect, cornerWidth: 12, cornerHeight: 12, transform: nil))
context.clip()
context.draw(image("icon.png"), in: iconRect)
context.restoreGState()

text("GlassTube", x: 128, baseline: 100, size: 34, weight: .semibold, tracking: -1, maxWidth: 500)
text("Your videos.", x: 64, baseline: 265, size: 60, weight: .semibold, tracking: -2, maxWidth: 584)
text("Beautifully native.", x: 64, baseline: 333, size: 60, weight: .semibold, tracking: -2, maxWidth: 584)
text("Subscriptions in order.", x: 64, baseline: 395, size: 25, weight: .medium, rgb: 0x6e6e73, tracking: -0.5, maxWidth: 584)
text("A player built for iOS.", x: 64, baseline: 430, size: 25, weight: .medium, rgb: 0x6e6e73, tracking: -0.5, maxWidth: 584)
text("mannan.dev/glasstube", x: 64, baseline: 566, size: 19, rgb: 0x6e6e73, maxWidth: 584)

let frame = image("iphone-frame.png")
drawPhone(screenshot: image("subscriptions.png"), frame: frame, x: 712, y: 112, width: 198)
drawPhone(screenshot: image("player-portrait.png"), frame: frame, x: 938, y: 112, width: 198)

let destinationURL = assets.appendingPathComponent("og-image.png")
let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, [
    kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72
] as CFDictionary)
precondition(CGImageDestinationFinalize(destination), "Could not write OG image")
print("Created \(destinationURL.path) (\(width) × \(height), opaque sRGB PNG)")
