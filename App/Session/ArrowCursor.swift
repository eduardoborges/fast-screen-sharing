import CoreGraphics
import RFBKit

extension CursorImage {
    /// A Mac-style arrow with a white outline.
    static let arrow = makeArrow()
    /// Bitmap pixels per point in `arrow`.
    static let arrowScale = 3

    var hasVisiblePixels: Bool {
        pixels.contains { $0 >> 24 != 0 }
    }

    private static func makeArrow() -> CursorImage {
        let scale = CGFloat(arrowScale)
        let margin: CGFloat = 3
        let width = 17 * arrowScale
        let height = 25 * arrowScale
        var pixels = [UInt32](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return }
            // Flip to a top-left origin, in points.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: margin, y: margin)

            let path = CGMutablePath()
            path.addLines(between: [
                CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 15.5), CGPoint(x: 3.6, y: 12.2),
                CGPoint(x: 6.2, y: 17.8), CGPoint(x: 8.6, y: 16.8), CGPoint(x: 6.1, y: 11.3),
                CGPoint(x: 11, y: 11.3),
            ])
            path.closeSubpath()

            // Stroke first, so the fill covers the inner half of the line and only a white outline shows.
            context.setShadow(offset: CGSize(width: 0, height: -scale / 2), blur: 1.5 * scale, color: CGColor(gray: 0, alpha: 0.35))
            context.setLineJoin(.round)
            context.setLineWidth(2)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.addPath(path)
            context.strokePath()

            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path)
            context.fillPath()
        }
        let hotspot = Int(margin * scale)
        return CursorImage(width: width, height: height, hotspotX: hotspot, hotspotY: hotspot, pixels: pixels)
    }
}
