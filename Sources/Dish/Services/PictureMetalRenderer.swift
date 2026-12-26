// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy Metal renderer for protocol-6 NV12 (`IOSurface`-backed
// `CVPixelBuffer`) frames: `CAMetalLayer`, `CVMetalTextureCache`, BT.709
// limited-range YCbCr -> RGB MSL shader, aspect-fit over pure `#000000`
// (`pictureGround`), EDR-ready `wantsExtendedDynamicRangeContent`, and
// ProMotion 120 Hz pacing via `CAMetalDisplayLink` + `NSScreen.maximumFramesPerSecond`.

import AppKit
import CoreVideo
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Uniforms passed to the aspect-fit vertex shader (`scaleX`, `scaleY`).
private struct PictureQuadUniforms {
    var scaleX: Float
    var scaleY: Float
}

private struct BoundNV12Textures {
    let luma: MTLTexture
    let chroma: MTLTexture
    let lumaRef: CVMetalTexture
    let chromaRef: CVMetalTexture
}

/// Zero-copy NV12 -> BGRA8 Metal renderer bound to one `CAMetalLayer`.
/// Owned by `@MainActor PictureMetalHostView` and driven on the `.main` RunLoop.
final class PictureMetalRenderer: NSObject, CAMetalDisplayLinkDelegate {

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float scaleX;
        float scaleY;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut pictureVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        const float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vid].x * u.scaleX, positions[vid].y * u.scaleY, 0.0, 1.0);
        out.texCoord = uvs[vid];
        return out;
    }

    // ITU-R BT.709 limited-range NV12 (Y in [16..235], Cb/Cr in [16..240] centered at 128).
    fragment float4 pictureFragment(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float y = (lumaTex.sample(s, in.texCoord).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 cbcr = chromaTex.sample(s, in.texCoord).rg - float2(128.0 / 255.0);
        float r = y + 1.79274107 * cbcr.y;
        float g = y - 0.21324861 * cbcr.x - 0.53290933 * cbcr.y;
        float b = y + 2.11240179 * cbcr.x;
        return float4(saturate(float3(r, g, b)), 1.0);
    }
    """

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private let mailbox: ScreenFrameMailbox
    private weak var metalLayer: CAMetalLayer?
    private var displayLink: CAMetalDisplayLink?
    private var currentFrame: ScreenDecodedFrame?
    private var lastDrawnDrawableSize: CGSize = .zero
    private var needsRedraw = true
    private var framesSinceCacheFlush = 0

    private static let cacheFlushIntervalFrames = 60

    init?(mailbox: ScreenFrameMailbox) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertexFn = library.makeFunction(name: "pictureVertex"),
              let fragmentFn = library.makeFunction(name: "pictureFragment") else
        {
            return nil
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFn
        desc.fragmentFunction = fragmentFn
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else
        {
            return nil
        }

        self.device = device
        commandQueue = queue
        self.pipeline = pipeline
        textureCache = cache
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        renderPassDescriptor = pass
        self.mailbox = mailbox
        super.init()
    }

    func attach(to layer: CAMetalLayer, maxFramesPerSecond: Int) {
        detach()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.wantsExtendedDynamicRangeContent = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
        layer.displaySyncEnabled = true
        layer.backgroundColor = NSColor(DishTheme.pictureGround).cgColor
        metalLayer = layer

        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        updateFrameRate(maxFramesPerSecond: maxFramesPerSecond, link: link)
        link.add(to: .main, forMode: .common)
        displayLink = link
        needsRedraw = true
    }

    func updateFrameRate(maxFramesPerSecond: Int) {
        if let link = displayLink {
            updateFrameRate(maxFramesPerSecond: maxFramesPerSecond, link: link)
        }
    }

    func markNeedsRedraw() {
        needsRedraw = true
    }

    func detach() {
        displayLink?.invalidate()
        displayLink = nil
        metalLayer = nil
        currentFrame = nil
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    func metalDisplayLink(_: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        if let fresh = mailbox.takeLatest() {
            currentFrame = fresh
            needsRedraw = true
        }
        if let layerSize = metalLayer?.drawableSize,
           layerSize.width > 0,
           layerSize.height > 0,
           layerSize != lastDrawnDrawableSize
        {
            needsRedraw = true
        }
        guard needsRedraw else { return }
        render(drawable: update.drawable)
    }

    private func updateFrameRate(maxFramesPerSecond: Int, link: CAMetalDisplayLink) {
        let ceiling = Float(max(60, min(240, maxFramesPerSecond)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: ceiling, preferred: ceiling)
    }

    private func render(drawable: CAMetalDrawable) {
        autoreleasepool {
            let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
            guard drawableSize.width > 0, drawableSize.height > 0 else { return }
            lastDrawnDrawableSize = drawableSize
            needsRedraw = false

            guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
            renderPassDescriptor.colorAttachments[0].texture = drawable.texture

            var boundFrame: (frame: ScreenDecodedFrame, bound: BoundNV12Textures)?
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
                if let frame = currentFrame,
                   let bound = makeTextures(from: frame.pixelBuffer)
                {
                    boundFrame = (frame, bound)
                    var uniforms = aspectFitUniforms(
                        videoWidth: frame.width,
                        videoHeight: frame.height,
                        drawableWidth: Int(drawableSize.width),
                        drawableHeight: Int(drawableSize.height)
                    )
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<PictureQuadUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(bound.luma, index: 0)
                    encoder.setFragmentTexture(bound.chroma, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
                encoder.endEncoding()
            }
            renderPassDescriptor.colorAttachments[0].texture = nil
            if let boundFrame {
                retainTexturesUntilCompletion(commandBuffer: commandBuffer, frame: boundFrame.frame, bound: boundFrame.bound)
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            framesSinceCacheFlush += 1
            if framesSinceCacheFlush >= Self.cacheFlushIntervalFrames {
                framesSinceCacheFlush = 0
                CVMetalTextureCacheFlush(textureCache, 0)
            }
        }
    }

    private func retainTexturesUntilCompletion(
        commandBuffer: MTLCommandBuffer,
        frame: ScreenDecodedFrame,
        bound: BoundNV12Textures
    ) {
        let lumaBits = Int(bitPattern: Unmanaged<AnyObject>.passRetained(bound.lumaRef).toOpaque())
        let chromaBits = Int(bitPattern: Unmanaged<AnyObject>.passRetained(bound.chromaRef).toOpaque())
        commandBuffer.addCompletedHandler { _ in
            _ = frame
            if let ptr = UnsafeRawPointer(bitPattern: lumaBits) {
                Unmanaged<AnyObject>.fromOpaque(ptr).release()
            }
            if let ptr = UnsafeRawPointer(bitPattern: chromaBits) {
                Unmanaged<AnyObject>.fromOpaque(ptr).release()
            }
        }
    }

    private func makeTextures(from pixelBuffer: CVPixelBuffer) -> BoundNV12Textures? {
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard width > 0, height > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }

        var lumaRef: CVMetalTexture?
        let yStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .r8Unorm,
            width,
            height,
            0,
            &lumaRef
        )
        var chromaRef: CVMetalTexture?
        let uvStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .rg8Unorm,
            chromaWidth,
            chromaHeight,
            1,
            &chromaRef
        )
        guard yStatus == kCVReturnSuccess,
              uvStatus == kCVReturnSuccess,
              let lumaRef,
              let chromaRef,
              let lumaTex = CVMetalTextureGetTexture(lumaRef),
              let chromaTex = CVMetalTextureGetTexture(chromaRef) else
        {
            return nil
        }
        return BoundNV12Textures(luma: lumaTex, chroma: chromaTex, lumaRef: lumaRef, chromaRef: chromaRef)
    }

    private func aspectFitUniforms(
        videoWidth: Int,
        videoHeight: Int,
        drawableWidth: Int,
        drawableHeight: Int
    ) -> PictureQuadUniforms {
        guard videoWidth > 0, videoHeight > 0, drawableWidth > 0, drawableHeight > 0 else {
            return PictureQuadUniforms(scaleX: 1, scaleY: 1)
        }
        let videoAspect = Float(videoWidth) / Float(videoHeight)
        let viewAspect = Float(drawableWidth) / Float(drawableHeight)
        if videoAspect > viewAspect {
            return PictureQuadUniforms(scaleX: 1, scaleY: viewAspect / videoAspect)
        }
        return PictureQuadUniforms(scaleX: videoAspect / viewAspect, scaleY: 1)
    }
}

/// AppKit `NSView` hosting a `CAMetalLayer` driven by `PictureMetalRenderer`.
@MainActor
final class PictureMetalHostView: NSView {

    private let renderer: PictureMetalRenderer?
    private let onSingleClick: () -> Void
    private let onDoubleClick: () -> Void
    private var screenObserver: NSObjectProtocol?
    private var pendingSingleClick: DispatchWorkItem?

    init(
        mailbox: ScreenFrameMailbox,
        onSingleClick: @escaping () -> Void = {},
        onDoubleClick: @escaping () -> Void
    ) {
        renderer = PictureMetalRenderer(mailbox: mailbox)
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeScreenObserver()
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        guard let window, let metalLayer = layer as? CAMetalLayer else {
            renderer?.detach()
            return
        }
        syncLayerMetrics(metalLayer: metalLayer, screen: window.screen)
        renderer?.attach(to: metalLayer, maxFramesPerSecond: window.screen?.maximumFramesPerSecond ?? 60)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let win = self.window, let ml = layer as? CAMetalLayer else { return }
                syncLayerMetrics(metalLayer: ml, screen: win.screen)
                renderer?.updateFrameRate(maxFramesPerSecond: win.screen?.maximumFramesPerSecond ?? 60)
            }
        }
    }

    override func layout() {
        super.layout()
        if let metalLayer = layer as? CAMetalLayer {
            syncLayerMetrics(metalLayer: metalLayer, screen: window?.screen)
            renderer?.markNeedsRedraw()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let metalLayer = layer as? CAMetalLayer {
            syncLayerMetrics(metalLayer: metalLayer, screen: window?.screen)
            renderer?.markNeedsRedraw()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onDoubleClick()
        } else if event.clickCount == 1 {
            pendingSingleClick?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.pendingSingleClick = nil
                self?.onSingleClick()
            }
            pendingSingleClick = item
            let delay = min(max(NSEvent.doubleClickInterval, 0.15), 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func syncLayerMetrics(metalLayer: CAMetalLayer, screen: NSScreen?) {
        let scale = screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let pixelSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != pixelSize {
            metalLayer.drawableSize = pixelSize
        }
    }

    private func removeScreenObserver() {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }
}
