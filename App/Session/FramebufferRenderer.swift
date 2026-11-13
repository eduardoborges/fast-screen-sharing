import MetalKit
import RFBKit

/// Draws the remote screen and cursor with Metal. Each frame copies only the changed areas of
/// the framebuffer into the texture.
final class FramebufferRenderer: NSObject, MTKViewDelegate {
    /// Where the whole remote screen lands in the view, in points.
    var screenRect: CGRect = .zero
    /// Where the cursor image lands in the view, in points.
    var cursorRect: CGRect?
    /// On-screen pixels per remote pixel.
    var pixelScale: CGFloat = 1

    var framebuffer: Framebuffer? {
        didSet {
            if framebuffer !== oldValue { generation = -1 }
        }
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let screenPipeline: MTLRenderPipelineState
    private let cursorPipeline: MTLRenderPipelineState
    private let smoothSampler: MTLSamplerState
    private let mipmapSampler: MTLSamplerState
    private let crispSampler: MTLSamplerState
    private let inFlight = DispatchSemaphore(value: 1)
    private var texture: MTLTexture?
    private var cursorTexture: MTLTexture?
    private var generation = -1
    private var mipmapsAreStale = true

    init?(view: MTKView) {
        // Compiled at runtime so the project builds without Xcode's optional Metal toolchain.
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil)
        else { return nil }
        self.device = device
        self.commandQueue = commandQueue

        func pipeline(fragment: String, blended: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "quadVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = view.colorPixelFormat
            if blended {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        func sampler(magnify: MTLSamplerMinMagFilter, mipmaps: Bool) -> MTLSamplerState? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = magnify
            descriptor.mipFilter = mipmaps ? .linear : .notMipmapped
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge
            return device.makeSamplerState(descriptor: descriptor)
        }

        guard let screenPipeline = try? pipeline(fragment: "screenFragment", blended: false),
              let cursorPipeline = try? pipeline(fragment: "cursorFragment", blended: true),
              let smooth = sampler(magnify: .linear, mipmaps: false),
              let mipmapped = sampler(magnify: .linear, mipmaps: true),
              let crisp = sampler(magnify: .nearest, mipmaps: false)
        else { return nil }
        self.screenPipeline = screenPipeline
        self.cursorPipeline = cursorPipeline
        smoothSampler = smooth
        mipmapSampler = mipmapped
        crispSampler = crisp
        super.init()

        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.delegate = self
    }

    func setCursor(_ cursor: CursorImage?) {
        guard let cursor, cursor.width > 0, cursor.height > 0 else {
            cursorTexture = nil
            return
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: cursor.width, height: cursor.height, mipmapped: false
        )
        guard let texture = device.makeTexture(descriptor: descriptor) else { return }
        cursor.pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, cursor.width, cursor.height),
                mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: cursor.width * 4
            )
        }
        cursorTexture = texture
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Wait for the previous frame so the texture is never rewritten while the GPU reads it.
        inFlight.wait()
        uploadChanges()
        guard let texture,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            inFlight.signal()
            return
        }
        commandBuffer.addCompletedHandler { [inFlight] _ in inFlight.signal() }

        let minifying = pixelScale < 0.9
        if minifying, mipmapsAreStale, texture.mipmapLevelCount > 1,
           let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            mipmapsAreStale = false
        }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            commandBuffer.commit()
            return
        }
        let viewSize = view.bounds.size
        let sampler = minifying ? mipmapSampler : (pixelScale >= 2 ? crispSampler : smoothSampler)

        encoder.setRenderPipelineState(screenPipeline)
        var rect = Self.clipSpace(screenRect, in: viewSize)
        encoder.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        if let cursorTexture, let cursorRect {
            encoder.setRenderPipelineState(cursorPipeline)
            var cursorClip = Self.clipSpace(cursorRect, in: viewSize)
            encoder.setVertexBytes(&cursorClip, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            encoder.setFragmentTexture(cursorTexture, index: 0)
            encoder.setFragmentSamplerState(pixelScale >= 2 ? crispSampler : smoothSampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func uploadChanges() {
        guard let framebuffer else { return }
        framebuffer.read { contents in
            guard contents.width > 0, contents.height > 0 else { return }
            var rects = contents.dirtyRects
            if contents.generation != generation || texture == nil {
                guard let texture = makeTexture(width: contents.width, height: contents.height) else { return }
                self.texture = texture
                generation = contents.generation
                rects = [IntRect(x: 0, y: 0, width: contents.width, height: contents.height)]
            }
            guard let texture, !rects.isEmpty else { return }
            for rect in rects {
                texture.replace(
                    region: MTLRegionMake2D(rect.x, rect.y, rect.width, rect.height),
                    mipmapLevel: 0,
                    withBytes: contents.pixels + rect.y * contents.width + rect.x,
                    bytesPerRow: contents.bytesPerRow
                )
            }
            mipmapsAreStale = true
        }
    }

    private func makeTexture(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: true
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    private static func clipSpace(_ rect: CGRect, in size: CGSize) -> SIMD4<Float> {
        guard size.width > 0, size.height > 0 else { return .zero }
        return SIMD4<Float>(
            Float(rect.minX / size.width * 2 - 1),
            Float(1 - rect.minY / size.height * 2),
            Float(rect.maxX / size.width * 2 - 1),
            Float(1 - rect.maxY / size.height * 2)
        )
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct QuadOut {
        float4 position [[position]];
        float2 uv;
    };

    /// Draws a textured quad covering `rect` (left, top, right, bottom in clip space) as a
    /// four-vertex triangle strip.
    vertex QuadOut quadVertex(uint vertexID [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
        float2 uv = float2(vertexID & 1, vertexID >> 1);
        QuadOut out;
        out.position = float4(mix(rect.x, rect.z, uv.x), mix(rect.y, rect.w, uv.y), 0, 1);
        out.uv = uv;
        return out;
    }

    fragment float4 screenFragment(QuadOut in [[stage_in]],
                                   texture2d<float> screen [[texture(0)]],
                                   sampler textureSampler [[sampler(0)]]) {
        // The fourth byte of a VNC pixel is padding, not alpha.
        return float4(screen.sample(textureSampler, in.uv).rgb, 1.0);
    }

    fragment float4 cursorFragment(QuadOut in [[stage_in]],
                                   texture2d<float> cursor [[texture(0)]],
                                   sampler textureSampler [[sampler(0)]]) {
        return cursor.sample(textureSampler, in.uv);
    }
    """
}
