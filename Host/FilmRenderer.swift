import AppKit
import Metal
import QuartzCore
import SceneKit

/// How the film on top of the 3D room looks. All amounts go from 0 (none) up.
struct FilmLookSettings {
    /// The room is drawn at this many pixels per point, then blown up: lower is softer.
    var renderScale: CGFloat = 0.85
    /// Film grain, and how big a grain is in points.
    var grain: Float = 0.085
    var grainSize: Float = 1.15
    /// A red-orange glow that bleeds out around bright lights, like on film.
    var halation: Float = 0.55
    /// Extra blur on top of the low resolution.
    var softness: Float = 0.45
    var vignette: Float = 0.42
    /// Colors split a little at the edges, like a cheap lens.
    var fringe: Float = 0.9
    var saturation: Float = 0.82
    /// The film's frame wobbles a little from frame to frame, in points.
    var weave: Float = 0.35
    /// The whole picture breathes a little brighter and darker.
    var flicker: Float = 0.018
}

/// Draws a SceneKit scene small, then blows it up onto the screen through a film look:
/// soft focus, halation, grain, faded blacks and a vignette. Works for the window and for still pictures.
final class FilmRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let renderer: SCNRenderer
    var look = FilmLookSettings()
    /// The size the scene was last drawn at, in pixels.
    private(set) var renderSize = CGSize(width: 1, height: 1)

    private let pipeline: MTLRenderPipelineState
    private var color: MTLTexture?
    private var depth: MTLTexture?
    private var frame: UInt32 = 0

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), output: MTLPixelFormat = .bgra8Unorm_srgb) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        renderer = SCNRenderer(device: device, options: nil)
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let describe = MTLRenderPipelineDescriptor()
            describe.vertexFunction = library.makeFunction(name: "filmVertex")
            describe.fragmentFunction = library.makeFunction(name: "filmFragment")
            describe.colorAttachments[0].pixelFormat = output
            pipeline = try device.makeRenderPipelineState(descriptor: describe)
        } catch {
            NSLog("Roomtone: film shader failed: \(error)")
            return nil
        }
    }

    /// Draws the scene seen from `pointOfView` at `time` into `target` (sized `points` × the target's scale).
    func draw(scene: SCNScene, pointOfView: SCNNode, time: TimeInterval, points: CGSize,
              into target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        let width = max(16, Int((points.width * look.renderScale).rounded()))
        let height = max(16, Int((points.height * look.renderScale).rounded()))
        prepare(width: width, height: height)
        guard let color, let depth else { return }

        renderer.scene = scene
        renderer.pointOfView = pointOfView
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        if depth.pixelFormat == .depth32Float_stencil8 {
            pass.stencilAttachment.texture = depth
            pass.stencilAttachment.loadAction = .clear
            pass.stencilAttachment.storeAction = .dontCare
        }
        renderer.render(atTime: time, viewport: CGRect(x: 0, y: 0, width: width, height: height),
                        commandBuffer: commandBuffer, passDescriptor: pass)

        // Blurred copies of the picture, for the soft focus and the halation.
        if let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: color)
            blit.endEncoding()
        }

        frame &+= 1
        var params = Params()
        params.outSize = SIMD2(Float(target.width), Float(target.height))
        params.srcSize = SIMD2(Float(width), Float(height))
        params.frame = Float(frame % 4096)
        let pointsPerPixel = Float(points.width) / Float(target.width)
        params.grain = look.grain
        params.grainSize = look.grainSize / max(pointsPerPixel, 0.01)
        params.halation = look.halation
        params.softness = look.softness
        params.vignette = look.vignette
        params.fringe = look.fringe * 0.004
        params.saturation = look.saturation
        let wobble = look.weave / Float(max(points.width, 1))
        params.weave = SIMD2(wobble * jitter(frame, 1), wobble * 0.6 * jitter(frame, 2))
        params.flicker = 1 + look.flicker * jitter(frame / 2, 3)

        let pass2 = MTLRenderPassDescriptor()
        pass2.colorAttachments[0].texture = target
        pass2.colorAttachments[0].loadAction = .dontCare
        pass2.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass2) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(color, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// The scene point in view points (from the bottom left, like SceneKit) → the drawn picture's pixels.
    func renderPoint(_ point: CGPoint, points: CGSize) -> CGPoint {
        CGPoint(x: point.x / max(points.width, 1) * renderSize.width,
                y: point.y / max(points.height, 1) * renderSize.height)
    }

    /// What the last drawn picture shows at a point in view points, from the bottom left.
    func hitTest(_ point: CGPoint, points: CGSize) -> [SCNHitTestResult] {
        renderer.hitTest(renderPoint(point, points: points),
                         options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .ignoreHiddenNodes: true])
    }

    private func prepare(width: Int, height: Int) {
        renderSize = CGSize(width: width, height: height)
        if let color, color.width == width, color.height == height { return }
        let levels = Int(log2(Double(max(width, height)))) + 1
        // An SCNRenderer made without a view has no formats of its own; it draws into what it's given.
        let colorFormat = renderer.colorPixelFormat == .invalid ? MTLPixelFormat.bgra8Unorm_srgb : renderer.colorPixelFormat
        let colorInfo = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorFormat,
                                                                 width: width, height: height, mipmapped: true)
        colorInfo.mipmapLevelCount = levels
        colorInfo.usage = [.renderTarget, .shaderRead]
        colorInfo.storageMode = .private
        color = device.makeTexture(descriptor: colorInfo)
        let depthFormat = renderer.depthPixelFormat == .invalid ? MTLPixelFormat.depth32Float : renderer.depthPixelFormat
        let depthInfo = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthFormat,
                                                                 width: width, height: height, mipmapped: false)
        depthInfo.usage = [.renderTarget]
        depthInfo.storageMode = .private
        depth = device.makeTexture(descriptor: depthInfo)
    }

    /// A steady random number from −1 to 1 for a frame.
    private func jitter(_ frame: UInt32, _ salt: UInt32) -> Float {
        var x = frame &* 747_796_405 &+ salt &* 2_891_336_453
        x = ((x >> ((x >> 28) &+ 4)) ^ x) &* 277_803_737
        x = (x >> 22) ^ x
        return Float(x % 20_001) / 10_000 - 1
    }

    private struct Params {
        var outSize = SIMD2<Float>(1, 1)
        var srcSize = SIMD2<Float>(1, 1)
        var weave = SIMD2<Float>(0, 0)
        var frame: Float = 0
        var grain: Float = 0
        var grainSize: Float = 1
        var halation: Float = 0
        var softness: Float = 0
        var vignette: Float = 0
        var fringe: Float = 0
        var saturation: Float = 1
        var flicker: Float = 1
        var pad: Float = 0
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 position [[position]]; float2 uv; };

    struct Params {
        float2 outSize; float2 srcSize; float2 weave;
        float frame; float grain; float grainSize; float halation; float softness;
        float vignette; float fringe; float saturation; float flicker; float pad;
    };

    vertex VOut filmVertex(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        VOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }

    static float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }

    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), u.x),
                   mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
    }

    static float3 toDisplay(float3 c) { return pow(max(c, 0.0), 1.0 / 2.2); }
    static float3 toLinear(float3 c) { return pow(max(c, 0.0), 2.2); }

    fragment float4 filmFragment(VOut in [[stage_in]],
                                 texture2d<float> src [[texture(0)]],
                                 constant Params& P [[buffer(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 uv = in.uv + P.weave;
        float2 d = uv - 0.5;
        float2 split = d * P.fringe * (0.4 + 2.0 * dot(d, d));

        // A cheap lens: the picture is soft, and red and blue land a little apart at the edges.
        float3 sharp = float3(src.sample(s, uv + split).r, src.sample(s, uv).g, src.sample(s, uv - split).b);
        float3 soft = src.sample(s, uv, level(1.4)).rgb;
        float3 c = mix(sharp, soft, P.softness);

        // Halation: bright lights bleed a warm glow into the film around them.
        float3 wide = src.sample(s, uv, level(3.5)).rgb * 0.45 + src.sample(s, uv, level(5.0)).rgb * 0.55;
        float glowLuma = dot(wide, float3(0.3, 0.55, 0.15));
        float3 bleed = max(wide - 0.18, 0.0) * smoothstep(0.12, 0.6, glowLuma);
        c += bleed * float3(1.0, 0.32, 0.12) * P.halation;
        c *= P.flicker;

        // Film tone, worked in display space: faded warm blacks, soft highlights, amber shadows and lights.
        float3 g = toDisplay(c);
        float luma = dot(g, float3(0.299, 0.587, 0.114));
        g = mix(float3(luma), g, P.saturation);
        g = g / (1.0 + 0.28 * g);
        g *= 1.22;
        float shadow = 1.0 - smoothstep(0.0, 0.45, luma);
        float light = smoothstep(0.45, 1.0, luma);
        g += shadow * float3(0.014, 0.004, -0.010) + light * float3(0.032, 0.012, -0.028);
        g = float3(0.058, 0.040, 0.026) + g * (1.0 - 0.06);

        // Vignette.
        float2 e = d * float2(1.0, 0.82);
        g *= 1.0 - P.vignette * smoothstep(0.18, 0.75, length(e) * 1.25);

        // Grain: round, soft, changes every frame, strongest in the middle tones.
        float2 cell = in.position.xy / max(P.grainSize, 0.5);
        float2 offset = float2(P.frame * 17.13, P.frame * 41.7);
        float n = noise(cell + offset) * 0.62 + noise(cell * 2.1 + offset.yx) * 0.38;
        float amount = P.grain * (0.55 + 1.6 * luma * (1.0 - luma));
        float3 tint = float3(noise(cell * 1.3 + offset + 9.0), 0.5, noise(cell * 1.3 + offset + 21.0)) - 0.5;
        g += (n - 0.5) * amount + tint * amount * 0.25;

        return float4(toLinear(clamp(g, 0.0, 1.0)), 1.0);
    }
    """
}

/// The 3D room in the window, drawn through the film at 24 frames a second.
/// Clicks pick what to look at or open the song book; dragging or scrolling over a knob turns it.
final class FilmRoomView: NSView {
    let room: LivingRoomScene
    var level: ((SpeakerKnob) -> Double)?
    var onKnob: ((SpeakerKnob, Double) -> Void)?
    var onTap: ((RoomSpot?) -> Void)?
    var onSongBook: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTurning: ((SpeakerKnob?) -> Void)?

    private let film: FilmRenderer?
    private var link: CADisplayLink?
    private var drag: (knob: SpeakerKnob, start: Double, y: CGFloat)?

    init(room: LivingRoomScene) {
        self.room = room
        film = FilmRenderer()
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = film?.device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.isOpaque = true
        return layer
    }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        } else if link == nil {
            // So the app hears the mouse move anywhere, to show its menus.
            window?.acceptsMouseMovedEvents = true
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 24)
            link.add(to: .main, forMode: .common)
            self.link = link
            resize()
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    override func layout() {
        super.layout()
        resize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }

    private func resize() {
        guard let metalLayer, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        room.viewSize = bounds.size
    }

    @objc private func tick() {
        guard let film, let metalLayer, bounds.width > 0,
              let drawable = metalLayer.nextDrawable(),
              let commands = film.queue.makeCommandBuffer() else { return }
        let time = CACurrentMediaTime()
        room.update(at: time)
        film.draw(scene: room.scene, pointOfView: room.cameraNode, time: time, points: bounds.size,
                  into: drawable.texture, commandBuffer: commands)
        commands.present(drawable)
        commands.commit()
        room.publishScreenRect(film.renderer, renderSize: film.renderSize)
    }

    // MARK: Mouse

    private func knob(at point: CGPoint) -> SpeakerKnob? {
        film.flatMap { room.knob(in: $0.hitTest(point, points: bounds.size)) }
    }

    private func spot(at point: CGPoint) -> RoomSpot? {
        film.flatMap { room.spot(in: $0.hitTest(point, points: bounds.size)) }
    }

    private func songBook(at point: CGPoint) -> Bool {
        film.map { room.isSongBook($0.hitTest(point, points: bounds.size)) } ?? false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if knob(at: point) != nil {
            NSCursor.openHand.set()
        } else if spot(at: point) != nil || songBook(at: point) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let knob = knob(at: point) else {
            drag = nil
            return
        }
        drag = (knob, level?(knob) ?? 0, point.y)
        NSCursor.closedHand.set()
        onTurning?(knob)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        onKnob?(drag.knob, min(1, max(0, drag.start + Double(point.y - drag.y) / 160)))
    }

    override func mouseUp(with event: NSEvent) {
        if drag != nil {
            drag = nil
            NSCursor.openHand.set()
            onTurning?(nil)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if songBook(at: point) {
            onSongBook?()
        } else {
            onTap?(spot(at: point))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let knob = knob(at: point) else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? 0.004 : 0.03
        onKnob?(knob, min(1, max(0, (level?(knob) ?? 0) + Double(event.scrollingDeltaY) * step)))
        onTurning?(knob)
        onTurning?(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}
