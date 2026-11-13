// Draws the 1024x1024 app icon. Run: swift Scripts/make-app-icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024.0
let space = CGColorSpace(name: CGColorSpace.displayP3)!
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

// Flip to a top-left origin so the numbers below read like a design file.
context.translateBy(x: 0, y: size)
context.scaleBy(x: 1, y: -1)

// Background: deep blue to violet.
let background = CGGradient(colorsSpace: space, colors: [color(0.27, 0.56, 1.0), color(0.20, 0.25, 0.92), color(0.38, 0.16, 0.80)] as CFArray,
                            locations: [0, 0.55, 1])!
context.drawLinearGradient(background, start: CGPoint(x: 120, y: 0), end: CGPoint(x: 900, y: size), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Soft light from the top for depth.
let glow = CGGradient(colorsSpace: space, colors: [color(1, 1, 1, 0.28), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
context.drawRadialGradient(glow, startCenter: CGPoint(x: 380, y: 120), startRadius: 0, endCenter: CGPoint(x: 380, y: 120), endRadius: 620, options: [])

// Display.
let display = CGRect(x: 172, y: 222, width: 680, height: 440)
let displayPath = CGPath(roundedRect: display, cornerWidth: 60, cornerHeight: 60, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: 22), blur: 48, color: color(0.05, 0.03, 0.25, 0.45))
context.addPath(displayPath)
context.setFillColor(color(1, 1, 1, 0.16))
context.fillPath()
context.restoreGState()

// Screen contents: a brighter pane suggesting a desktop.
context.saveGState()
context.addPath(displayPath)
context.clip()
let screen = CGGradient(colorsSpace: space, colors: [color(0.62, 0.86, 1.0, 0.85), color(0.55, 0.62, 1.0, 0.55)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(screen, start: CGPoint(x: display.minX, y: display.minY), end: CGPoint(x: display.maxX, y: display.maxY), options: [])
context.restoreGState()

context.addPath(displayPath)
context.setStrokeColor(color(1, 1, 1, 0.96))
context.setLineWidth(28)
context.strokePath()

// Stand.
context.setFillColor(color(1, 1, 1, 0.96))
context.addPath(CGPath(roundedRect: CGRect(x: 467, y: 668, width: 90, height: 76), cornerWidth: 10, cornerHeight: 10, transform: nil))
context.fillPath()
context.addPath(CGPath(roundedRect: CGRect(x: 357, y: 736, width: 310, height: 38), cornerWidth: 19, cornerHeight: 19, transform: nil))
context.fillPath()

// Pointer.
let tip = CGPoint(x: 548, y: 372)
let arrow = CGMutablePath()
arrow.move(to: tip)
arrow.addLine(to: CGPoint(x: tip.x, y: tip.y + 262))
arrow.addLine(to: CGPoint(x: tip.x + 64, y: tip.y + 202))
arrow.addLine(to: CGPoint(x: tip.x + 112, y: tip.y + 302))
arrow.addLine(to: CGPoint(x: tip.x + 156, y: tip.y + 281))
arrow.addLine(to: CGPoint(x: tip.x + 110, y: tip.y + 183))
arrow.addLine(to: CGPoint(x: tip.x + 194, y: tip.y + 180))
arrow.closeSubpath()
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: 16), blur: 30, color: color(0.05, 0.02, 0.3, 0.5))
context.addPath(arrow)
context.setFillColor(color(1, 1, 1))
context.fillPath()
context.restoreGState()
context.addPath(arrow)
context.setStrokeColor(color(0.13, 0.15, 0.55))
context.setLineWidth(15)
context.setLineJoin(.round)
context.strokePath()

let image = context.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
CGImageDestinationFinalize(destination)
print("wrote \(url.path)")
