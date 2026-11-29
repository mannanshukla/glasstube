import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation
let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors = [CGColor(red: 0.025, green: 0.075, blue: 0.15, alpha: 1), CGColor(red: 0.10, green: 0.25, blue: 0.35, alpha: 1)]
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0,1])!
c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])
for (rect, alpha) in [(CGRect(x: 157, y: 292, width: 660, height: 480), 0.12), (CGRect(x: 207, y: 252, width: 660, height: 480), 0.23)] {
    let path = CGPath(roundedRect: rect, cornerWidth: 100, cornerHeight: 100, transform: nil)
    c.addPath(path); c.setFillColor(CGColor(red: 0.45, green: 0.87, blue: 1, alpha: alpha)); c.fillPath()
    c.addPath(path); c.setStrokeColor(CGColor(red: 0.65, green: 0.95, blue: 1, alpha: 0.45)); c.setLineWidth(3); c.strokePath()
}
c.setFillColor(CGColor(red: 0.84, green: 0.99, blue: 1, alpha: 1))
c.move(to: CGPoint(x: 452, y: 372)); c.addLine(to: CGPoint(x: 452, y: 622)); c.addQuadCurve(to: CGPoint(x: 483, y: 640), control: CGPoint(x: 452, y: 658)); c.addLine(to: CGPoint(x: 683, y: 519)); c.addQuadCurve(to: CGPoint(x: 683, y: 481), control: CGPoint(x: 718, y: 500)); c.addLine(to: CGPoint(x: 483, y: 354)); c.addQuadCurve(to: CGPoint(x: 452, y: 372), control: CGPoint(x: 452, y: 334)); c.fillPath()
let url = URL(fileURLWithPath: "GlassTube/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, c.makeImage()!, nil)
assert(CGImageDestinationFinalize(output))
