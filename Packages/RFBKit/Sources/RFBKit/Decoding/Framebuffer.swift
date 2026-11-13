import CoreGraphics
import Foundation

/// Pixel buffer owned by the decoder task. BGRX pixels, rows packed with no padding.
final class Surface {
    private(set) var pixels: UnsafeMutablePointer<UInt32>
    private(set) var width: Int
    private(set) var height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = Self.allocate(width: width, height: height)
    }

    deinit {
        pixels.deallocate()
    }

    var bounds: IntRect { IntRect(x: 0, y: 0, width: width, height: height) }

    func resize(width: Int, height: Int) {
        pixels.deallocate()
        self.width = width
        self.height = height
        pixels = Self.allocate(width: width, height: height)
    }

    @inline(__always)
    func row(_ y: Int) -> UnsafeMutablePointer<UInt32> {
        pixels + y * width
    }

    func fill(_ rect: IntRect, color: UInt32) {
        for y in rect.y..<rect.maxY {
            row(y).advanced(by: rect.x).update(repeating: color, count: rect.width)
        }
    }

    /// Copies a block within the surface, handling overlap (CopyRect).
    func move(from source: IntRect, toX x: Int, y: Int) {
        let rowBytes = source.width * 4
        let rowsInOrder = source.y >= y ? Array(0..<source.height) : Array((0..<source.height).reversed())
        for offset in rowsInOrder {
            let from = row(source.y + offset).advanced(by: source.x)
            let to = row(y + offset).advanced(by: x)
            UnsafeMutableRawPointer(to).copyMemory(from: from, byteCount: rowBytes)
        }
    }

    private static func allocate(width: Int, height: Int) -> UnsafeMutablePointer<UInt32> {
        let count = max(1, width * height)
        let pointer = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
        pointer.initialize(repeating: 0xFF00_0000, count: count)
        return pointer
    }
}

/// Tracks changed areas on a 64-pixel grid, so many small updates collapse into a few uploads.
struct DirtyTiles {
    static let tileSize = 64

    private var width = 0
    private var height = 0
    private var columns = 0
    private var rows = 0
    private var tiles: [Bool] = []
    private(set) var isEmpty = true

    init(width: Int = 0, height: Int = 0) {
        reset(width: width, height: height)
    }

    mutating func reset(width: Int, height: Int) {
        self.width = width
        self.height = height
        columns = (width + Self.tileSize - 1) / Self.tileSize
        rows = (height + Self.tileSize - 1) / Self.tileSize
        tiles = Array(repeating: false, count: columns * rows)
        isEmpty = true
    }

    mutating func mark(_ rect: IntRect) {
        let clipped = rect.intersection(IntRect(x: 0, y: 0, width: width, height: height))
        guard !clipped.isEmpty else { return }
        let firstColumn = clipped.x / Self.tileSize
        let lastColumn = (clipped.maxX - 1) / Self.tileSize
        for row in (clipped.y / Self.tileSize)...((clipped.maxY - 1) / Self.tileSize) {
            for column in firstColumn...lastColumn {
                tiles[row * columns + column] = true
            }
        }
        isEmpty = false
    }

    mutating func markAll() {
        mark(IntRect(x: 0, y: 0, width: width, height: height))
    }

    /// Returns the dirty area as rectangles and clears it. Runs of tiles in a row become one
    /// rectangle, and identical runs in consecutive rows are merged vertically.
    mutating func take() -> [IntRect] {
        guard !isEmpty else { return [] }
        var finished: [IntRect] = []
        var open: [ClosedRange<Int>: IntRect] = [:]
        for row in 0..<rows {
            var runs: [ClosedRange<Int>] = []
            var column = 0
            while column < columns {
                guard tiles[row * columns + column] else {
                    column += 1
                    continue
                }
                let start = column
                while column < columns, tiles[row * columns + column] {
                    column += 1
                }
                runs.append(start...(column - 1))
            }
            var nextOpen: [ClosedRange<Int>: IntRect] = [:]
            for run in runs {
                let y = row * Self.tileSize
                let rowHeight = min(Self.tileSize, height - y)
                if var rect = open.removeValue(forKey: run) {
                    rect.height += rowHeight
                    nextOpen[run] = rect
                } else {
                    let x = run.lowerBound * Self.tileSize
                    let maxX = min((run.upperBound + 1) * Self.tileSize, width)
                    nextOpen[run] = IntRect(x: x, y: y, width: maxX - x, height: rowHeight)
                }
            }
            finished.append(contentsOf: open.values)
            open = nextOpen
        }
        finished.append(contentsOf: open.values)
        tiles = Array(repeating: false, count: columns * rows)
        isEmpty = true
        return finished
    }
}

/// The pixels shown on screen. The decoder publishes finished updates here, and the renderer
/// reads them under the same lock, so it never sees half-decoded rectangles.
public final class Framebuffer: @unchecked Sendable {
    public struct Contents {
        public let pixels: UnsafePointer<UInt32>
        public let width: Int
        public let height: Int
        public let bytesPerRow: Int
        /// Changes since the previous `read`. After a resize this covers the whole buffer.
        public let dirtyRects: [IntRect]
        /// Increases on every resize.
        public let generation: Int
    }

    // Everything below is guarded by `lock`.
    private let lock = NSLock()
    private var pixels: UnsafeMutablePointer<UInt32>
    private var width = 0
    private var height = 0
    private var generation = 0
    private var dirty = DirtyTiles()
    private var notificationPending = false
    private var observer: (@Sendable () -> Void)?

    public init() {
        pixels = .allocate(capacity: 1)
        pixels.initialize(to: 0xFF00_0000)
    }

    deinit {
        pixels.deallocate()
    }

    public var size: (width: Int, height: Int) {
        lock.withLock { (width, height) }
    }

    /// Called from any thread after new pixels arrive. It fires once until the next `read`.
    public func setObserver(_ observer: (@Sendable () -> Void)?) {
        lock.withLock { self.observer = observer }
    }

    public func read<R>(_ body: (Contents) throws -> R) rethrows -> R {
        try lock.withLock {
            notificationPending = false
            let contents = Contents(
                pixels: UnsafePointer(pixels),
                width: width,
                height: height,
                bytesPerRow: width * 4,
                dirtyRects: dirty.take(),
                generation: generation
            )
            return try body(contents)
        }
    }

    /// A copy of the current screen, scaled down to fit `maxDimension` when given.
    public func makeImage(maxDimension: Int? = nil) -> CGImage? {
        let image: CGImage? = lock.withLock {
            guard width > 0, height > 0,
                  let context = CGContext(
                      data: pixels, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  )
            else { return nil }
            return context.makeImage()
        }
        guard let image, let maxDimension, max(image.width, image.height) > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(max(image.width, image.height))
        let scaledWidth = max(1, Int(Double(image.width) * scale))
        let scaledHeight = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(
            data: nil, width: scaledWidth, height: scaledHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: scaledWidth, height: scaledHeight))
        return context.makeImage()
    }

    func resize(width newWidth: Int, height newHeight: Int) {
        let observer: (@Sendable () -> Void)? = lock.withLock {
            pixels.deallocate()
            let count = max(1, newWidth * newHeight)
            pixels = .allocate(capacity: count)
            pixels.initialize(repeating: 0xFF00_0000, count: count)
            width = newWidth
            height = newHeight
            generation += 1
            dirty.reset(width: newWidth, height: newHeight)
            dirty.markAll()
            return claimNotification()
        }
        observer?()
    }

    func publish(from surface: Surface, rects: [IntRect]) {
        guard !rects.isEmpty else { return }
        let observer: (@Sendable () -> Void)? = lock.withLock {
            guard width == surface.width, height == surface.height else { return nil }
            for rect in rects {
                let clipped = rect.intersection(surface.bounds)
                guard !clipped.isEmpty else { continue }
                for y in clipped.y..<clipped.maxY {
                    let offset = y * width + clipped.x
                    UnsafeMutableRawPointer(pixels + offset)
                        .copyMemory(from: surface.pixels + offset, byteCount: clipped.width * 4)
                }
                dirty.mark(clipped)
            }
            return claimNotification()
        }
        observer?()
    }

    /// Call with `lock` held.
    private func claimNotification() -> (@Sendable () -> Void)? {
        guard !notificationPending, let observer else { return nil }
        notificationPending = true
        return observer
    }
}
