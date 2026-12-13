import CoreGraphics
import Foundation
import Metal
import MetalPerformanceShaders
import QuartzCore

private struct QuadUniforms {
    var viewport: SIMD2<Float>
    var atlasSize: SIMD2<Float>
}

private struct CompUniforms {
    var viewport: SIMD2<Float>
    var drift: SIMD2<Float>
    var glowNear: Float
    var glowFar: Float
    var flash: Float
    var mono: Float
}

/// Draws a `Canvas` quad list with Metal: quads -> scene texture -> halation -> composite.
final class Renderer {
    let device: MTLDevice
    var theme = Theme.original
    private let queue: MTLCommandQueue
    private let quadPipe: MTLRenderPipelineState
    private let compPipe: MTLRenderPipelineState
    private let downPipe: MTLComputePipelineState
    private let blurNear: MPSImageGaussianBlur
    private let blurFar: MPSImageGaussianBlur

    private var geo: Geometry?
    private var atlasTex: MTLTexture?
    private weak var atlasOwner: Atlas?
    private var sceneTex: MTLTexture?, glowSrc: MTLTexture?, glowNear: MTLTexture?, glowFar: MTLTexture?
    private var buffers: [MTLBuffer] = []
    private var bufIndex = 0
    private let inFlight = DispatchSemaphore(value: 3)

    init?(targetFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            let qd = MTLRenderPipelineDescriptor()
            qd.vertexFunction = lib.makeFunction(name: "quad_vs")
            qd.fragmentFunction = lib.makeFunction(name: "quad_fs")
            let ca = qd.colorAttachments[0]!
            ca.pixelFormat = .rgba8Unorm
            ca.isBlendingEnabled = true
            ca.sourceRGBBlendFactor = .one
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            quadPipe = try device.makeRenderPipelineState(descriptor: qd)

            let cd = MTLRenderPipelineDescriptor()
            cd.vertexFunction = lib.makeFunction(name: "fs_vs")
            cd.fragmentFunction = lib.makeFunction(name: "composite_fs")
            cd.colorAttachments[0].pixelFormat = targetFormat
            compPipe = try device.makeRenderPipelineState(descriptor: cd)

            guard let down = lib.makeFunction(name: "downsample") else { return nil }
            downPipe = try device.makeComputePipelineState(function: down)
        } catch {
            NSLog("TacticalMonitor: Metal setup failed: \(error)")
            return nil
        }
        // the glow textures are half the view's point size, so these are about 6 pt and 22 pt
        blurNear = MPSImageGaussianBlur(device: device, sigma: 3)
        blurNear.edgeMode = .zero
        blurFar = MPSImageGaussianBlur(device: device, sigma: 11)
        blurFar.edgeMode = .zero
    }

    func resize(_ g: Geometry) {
        guard g != geo else { return }
        geo = g
        sceneTex = makeTexture(Int(g.pxW), Int(g.pxH), [.renderTarget, .shaderRead])
        let gw = max(1, Int((g.width / 2).rounded())), gh = max(1, Int((g.height / 2).rounded()))
        glowSrc = makeTexture(gw, gh, [.shaderRead, .shaderWrite])
        glowNear = makeTexture(gw, gh, [.shaderRead, .shaderWrite])
        glowFar = makeTexture(gw, gh, [.shaderRead, .shaderWrite])
    }

    private func makeTexture(_ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Uploads the rows of the atlas that changed since the last frame.
    private func syncAtlas(_ atlas: Atlas) {
        if atlasTex == nil || atlasOwner !== atlas || atlasTex!.height != atlas.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: atlas.width,
                                                             height: atlas.height, mipmapped: false)
            d.usage = .shaderRead
            atlasTex = device.makeTexture(descriptor: d)
            atlasOwner = atlas
            atlas.dirtyMin = 0
            atlas.dirtyMax = atlas.height
        }
        guard let tex = atlasTex, atlas.dirtyMin < atlas.dirtyMax else { return }
        let y0 = atlas.dirtyMin, rows = min(atlas.height, atlas.dirtyMax) - y0
        atlas.pixels.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, y0, atlas.width, rows), mipmapLevel: 0,
                        withBytes: raw.baseAddress! + y0 * atlas.width, bytesPerRow: atlas.width)
        }
        atlas.dirtyMin = Int.max
        atlas.dirtyMax = 0
    }

    private func nextBuffer(_ count: Int) -> MTLBuffer? {
        let need = max(1, count) * MemoryLayout<Quad>.stride
        if buffers.count < 3 {
            buffers = (0..<3).compactMap { _ in device.makeBuffer(length: max(need, 1 << 19), options: .storageModeShared) }
            guard buffers.count == 3 else { buffers = []; return nil }
        }
        bufIndex = (bufIndex + 1) % 3
        if buffers[bufIndex].length < need {
            guard let b = device.makeBuffer(length: need * 2, options: .storageModeShared) else { return nil }
            buffers[bufIndex] = b
        }
        return buffers[bufIndex]
    }

    private func encode(_ cb: MTLCommandBuffer, canvas: Canvas, drift: CGPoint, flash: Double, target: MTLTexture) {
        syncAtlas(canvas.atlas)
        guard let g = geo, let atlasTex, let sceneTex, let glowSrc, let glowNear, let glowFar else { return }
        let count = canvas.quads.count
        guard let buf = nextBuffer(count) else { return }
        canvas.quads.withUnsafeBytes { raw in
            if count > 0 { buf.contents().copyMemory(from: raw.baseAddress!, byteCount: count * MemoryLayout<Quad>.stride) }
        }

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = sceneTex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
            if count > 0 {
                var u = QuadUniforms(viewport: SIMD2(Float(sceneTex.width), Float(sceneTex.height)),
                                     atlasSize: SIMD2(Float(atlasTex.width), Float(atlasTex.height)))
                enc.setRenderPipelineState(quadPipe)
                enc.setVertexBuffer(buf, offset: 0, index: 0)
                enc.setVertexBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
                enc.setFragmentTexture(atlasTex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
            enc.endEncoding()
        }

        if let ce = cb.makeComputeCommandEncoder() {
            ce.setComputePipelineState(downPipe)
            ce.setTexture(sceneTex, index: 0)
            ce.setTexture(glowSrc, index: 1)
            ce.dispatchThreads(MTLSize(width: glowSrc.width, height: glowSrc.height, depth: 1),
                               threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            ce.endEncoding()
        }
        blurNear.encode(commandBuffer: cb, sourceTexture: glowSrc, destinationTexture: glowNear)
        blurFar.encode(commandBuffer: cb, sourceTexture: glowSrc, destinationTexture: glowFar)

        let cp = MTLRenderPassDescriptor()
        cp.colorAttachments[0].texture = target
        cp.colorAttachments[0].loadAction = .dontCare
        cp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: cp) {
            let s = Float(target.width) / Float(max(1, g.width))
            var u = CompUniforms(viewport: SIMD2(Float(target.width), Float(target.height)),
                                 drift: SIMD2(Float(drift.x) * s, Float(drift.y) * s),
                                 glowNear: 0.30, glowFar: 0.13, flash: Float(flash), mono: theme == .mono ? 1 : 0)
            enc.setRenderPipelineState(compPipe)
            enc.setFragmentBytes(&u, length: MemoryLayout<CompUniforms>.stride, index: 0)
            enc.setFragmentTexture(sceneTex, index: 0)
            enc.setFragmentTexture(glowNear, index: 1)
            enc.setFragmentTexture(glowFar, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
    }

    /// Renders one frame into the layer. Skips the frame instead of blocking when the GPU is behind.
    func present(on layer: CAMetalLayer, canvas: Canvas, drift: CGPoint, flash: Double) {
        guard inFlight.wait(timeout: .now()) == .success else { return }
        guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); return }
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }
        if let drawable = layer.nextDrawable() {
            encode(cb, canvas: canvas, drift: drift, flash: flash, target: drawable.texture)
            cb.present(drawable)
        }
        cb.commit()
    }

    /// Offscreen render for the command-line tool.
    func snapshot(canvas: Canvas, flash: Double = 0) -> CGImage? {
        guard let g = geo else { return nil }
        let w = Int(g.pxW), h = Int(g.pxH)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        encode(cb, canvas: canvas, drift: .zero, flash: flash, target: tex)
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
