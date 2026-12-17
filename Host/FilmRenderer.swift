import AppKit
import Metal
import QuartzCore
import SceneKit

/// How the film on top of the 3D room looks. All amounts go from 0 (none) up.
struct FilmLookSettings {
    /// Extra samples for cabinet edges and circular trim, capped on large displays.
    var renderScale: CGFloat = 1.5
    /// Film grain, and how big a grain is in points.
    var grain: Float = 0.028
    var grainSize: Float = 1.15
    /// A red-orange glow that bleeds out around bright lights, like on film.
    var halation: Float = 0.27
    /// Extra blur on top of the low resolution.
    var softness: Float = 0.075
    var vignette: Float = 0.22
    /// Colors split a little at the edges, like a cheap lens.
    var fringe: Float = 0.16
    var saturation: Float = 0.94
    /// The film's frame wobbles a little from frame to frame, in points.
    var weave: Float = 0.065
    /// The whole picture breathes a little brighter and darker.
    var flicker: Float = 0.009
}

/// Draws a SceneKit scene and applies a film look:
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
    private var firstFrame: TimeInterval?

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
    func draw(scene: SCNScene, pointOfView: SCNNode, time: TimeInterval, points: CGSize, haze: Float,
              into target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        let scale = min(look.renderScale, sqrt(3_600_000 / max(1, points.width * points.height)))
        let width = max(16, Int((points.width * scale).rounded()))
        let height = max(16, Int((points.height * scale).rounded()))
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
        if firstFrame == nil { firstFrame = time }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        params.seconds = reduceMotion ? 0 : Float(time - (firstFrame ?? time))
        // Fade the smoke as the camera passes the table and approaches the gear.
        params.smoke = haze * min(1, max(0, (pointOfView.simdWorldPosition.z + 0.7) / 2.3))
        let pointsPerPixel = Float(points.width) / Float(target.width)
        params.grain = look.grain
        params.grainSize = look.grainSize / max(pointsPerPixel, 0.01)
        params.halation = look.halation
        params.softness = look.softness
        params.vignette = look.vignette
        params.fringe = look.fringe * 0.004
        params.saturation = look.saturation
        let wobble = reduceMotion ? 0 : look.weave / Float(max(points.width, 1))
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
        var seconds: Float = 0
        var smoke: Float = 0
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 position [[position]]; float2 uv; };

    struct Params {
        float2 outSize; float2 srcSize; float2 weave;
        float frame; float grain; float grainSize; float halation; float softness;
        float vignette; float fringe; float saturation; float flicker; float seconds; float smoke;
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

    // Trace contrast along a silhouette, smoothing stair steps without blurring the whole picture.
    static float3 antialias(texture2d<float> src, sampler s, float2 uv, float2 pixel, float3 center) {
        const float3 weights = float3(0.299, 0.587, 0.114);
        float nw = dot(src.sample(s, uv - pixel, level(0)).rgb, weights);
        float ne = dot(src.sample(s, uv + pixel * float2(1,-1), level(0)).rgb, weights);
        float sw = dot(src.sample(s, uv + pixel * float2(-1,1), level(0)).rgb, weights);
        float se = dot(src.sample(s, uv + pixel, level(0)).rgb, weights);
        float low = min(min(nw,ne), min(sw,se)), high = max(max(nw,ne), max(sw,se));
        if (high - low < max(0.002, high * 0.12)) return center;
        float2 tangent = float2(sw + se - nw - ne, nw + sw - ne - se);
        float scale = min(abs(tangent.x), abs(tangent.y)) + 0.04 * (nw + ne + sw + se) + 0.0005;
        float2 step = pixel * clamp(tangent / scale, -6.0, 6.0);
        float3 inner = 0.5 * (src.sample(s, uv - step / 6, level(0)).rgb + src.sample(s, uv + step / 6, level(0)).rgb);
        float3 outer = 0.5 * inner + 0.25 * (src.sample(s, uv - step / 2, level(0)).rgb + src.sample(s, uv + step / 2, level(0)).rgb);
        float luma = dot(outer, weights);
        return mix(center, luma < low || luma > high ? inner : outer, 0.78);
    }

    fragment float4 filmFragment(VOut in [[stage_in]],
                                 texture2d<float> src [[texture(0)]],
                                 constant Params& P [[buffer(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 uv = in.uv + P.weave;
        float2 d = uv - 0.5;
        float2 split = d * P.fringe * (0.4 + 2.0 * dot(d, d));

        // A cheap lens: the picture is soft, and red and blue land a little apart at the edges.
        float3 sharp = float3(src.sample(s, uv + split).r, src.sample(s, uv).g, src.sample(s, uv - split).b);
        sharp = antialias(src, s, uv, 1.0 / P.srcSize, sharp);
        float3 soft = src.sample(s, uv, level(1.4)).rgb;
        float3 c = mix(sharp, soft, P.softness);

        // Halation: bright lights bleed a warm glow into the film around them.
        float3 wide = src.sample(s, uv, level(3.5)).rgb * 0.45 + src.sample(s, uv, level(5.0)).rgb * 0.55;
        float glowLuma = dot(wide, float3(0.3, 0.55, 0.15));
        float3 bleed = max(wide - 0.18, 0.0) * smoothstep(0.12, 0.6, glowLuma);
        c += bleed * float3(1.0, 0.32, 0.12) * P.halation;
        c *= P.flicker;

        // Film tone, worked in display space: faded warm blacks, soft highlights, jade shadows and apricot highlights.
        float3 g = toDisplay(c);
        float luma = dot(g, float3(0.299, 0.587, 0.114));
        g = mix(float3(luma), g, P.saturation);
        g = g / (1.0 + 0.28 * g);
        g *= 1.22;
        float shadow = 1.0 - smoothstep(0.0, 0.45, luma);
        float light = smoothstep(0.45, 1.0, luma);
        g += shadow * float3(-0.005, 0.024, 0.023) + light * float3(0.071, 0.019, -0.048);
        g = float3(0.022, 0.016, 0.012) + g * (1.0 - 0.025);

        // Fine smoke drifting up through the apricot and jade light at the sides of the room.
        float veil = P.smoke * smoothstep(0.09, 0.32, abs(d.x)) * (1.0 - smoothstep(0.28, 0.74, uv.y));
        if (veil > 0.0) {
            float2 flow = float2(d.x * P.srcSize.x / P.srcSize.y, d.y) * float2(3.2, 6.5);
            flow += float2(-0.035, 0.084) * P.seconds;
            flow.y += 0.87 * noise(flow * 0.83 + P.seconds * 0.024) + 0.19 * noise(flow * 2.5);
            float density = noise(flow) * 0.64 + noise(flow * 2.8) * 0.25 + noise(flow * 6.2) * 0.11;
            float3 tint = mix(float3(1.0, 0.77, 0.62), float3(0.63, 0.93, 0.92), uv.x);
            g += tint * veil * smoothstep(0.45, 0.84, density) * 0.085;
        }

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
    var onManual: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTurning: ((SpeakerKnob?) -> Void)?

    private let film: FilmRenderer?
    private var link: CADisplayLink?
    /// Skip the hidden 3D pass during a movie, except to lay out a resized stage.
    var coveredByVideo = false
    private var needsFrame = true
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
        needsFrame = true
    }

    @objc private func tick() {
        let time = CACurrentMediaTime()
        room.update(at: time)
        guard !coveredByVideo || needsFrame, let film, let metalLayer, bounds.width > 0,
              let drawable = metalLayer.nextDrawable(),
              let commands = film.queue.makeCommandBuffer() else { return }
        film.draw(scene: room.scene, pointOfView: room.cameraNode, time: time, points: bounds.size, haze: room.airHaze,
                  into: drawable.texture, commandBuffer: commands)
        needsFrame = false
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

    private func manual(at point: CGPoint) -> Bool {
        film.map { room.isManual($0.hitTest(point, points: bounds.size)) } ?? false
    }

    private func beer(at point: CGPoint) -> Bool {
        film.map { room.isBeer($0.hitTest(point, points: bounds.size)) } ?? false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if room.spot == .speaker, knob(at: point) != nil {
            NSCursor.openHand.set()
        } else if spot(at: point) != nil || songBook(at: point) || manual(at: point) || beer(at: point) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard room.spot == .speaker, let knob = knob(at: point) else {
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
        } else if manual(at: point) {
            onManual?()
        } else if beer(at: point) {
            CheersCenter.shared.cheer()
        } else {
            onTap?(spot(at: point))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard room.spot == .speaker, let knob = knob(at: point) else {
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
