import AVFoundation
import AppKit
import CoreImage
import QuartzCore

// MARK: - The photos

/// The living room as real photos instead of a 3D model, so it looks like film and not like a game.
/// The room view and the TV view are one photo (the TV view zooms into it); the speaker view is a
/// close-up of an old radio's knobs, and the knobs in it turn.
///
/// Both photos are free to use under the Pexels license:
/// - room-keelung.jpg: "Vintage Living Room with Retro TV in Keelung" by Ryan Lee, https://www.pexels.com/photo/31386380/
/// - room-knobs.jpg: "Close up of Vintage Radio" by Jonathan Cooper, https://www.pexels.com/photo/16183458/
struct RoomPhotos {
    /// Where things are in the photos. Points and rects are fractions of each photo, from its top left.
    struct Layout {
        var roomFile: String
        /// The part of the room photo the room view shows (it leaves out the figure standing on the right).
        var roomShows: CGRect
        /// The TV screen's corners: top left, top right, bottom right, bottom left.
        var screen: [CGPoint]
        /// How round the screen's corners are, as a fraction of its width.
        var screenCorner: CGFloat
        /// How much of the view's height the screen fills in the TV view.
        var screenFill: CGFloat
        /// The TV cabinet's speaker and radio panel: clicking it goes to the knobs.
        var speaker: CGRect
        /// Lamps that glow brighter when someone sings.
        var lights: [CGPoint]
        var knobsFile: String
        var knobsShows: CGRect
        /// The tops of the music, mic, echo and reverb knobs. The radius is a fraction of the photo's width.
        var knobs: [(center: CGPoint, radius: CGFloat)]
        /// Handwritten tape labels stuck over the radio's printed ones, one per knob.
        var tapes: [CGPoint]
        /// The tape's size, as fractions of the photo's width.
        var tapeSize: CGSize
    }

    static let keelung = Layout(
        roomFile: "room-keelung.jpg",
        roomShows: CGRect(x: 0.005, y: 0.005, width: 0.92, height: 0.99),
        screen: [CGPoint(x: 0.5174, y: 0.3168), CGPoint(x: 0.6583, y: 0.3159),
                 CGPoint(x: 0.6576, y: 0.5048), CGPoint(x: 0.5181, y: 0.5039)],
        screenCorner: 0.036,
        screenFill: 0.86,
        speaker: CGRect(x: 0.434, y: 0.55, width: 0.311, height: 0.306),
        lights: [CGPoint(x: 0.333, y: 0.572), CGPoint(x: 0.675, y: 0.12)],
        knobsFile: "room-knobs.jpg",
        knobsShows: CGRect(x: 0.05, y: 0.2, width: 0.9, height: 0.65),
        knobs: [(CGPoint(x: 0.3390, y: 0.4490), 0.0227), (CGPoint(x: 0.4433, y: 0.4525), 0.0227),
                (CGPoint(x: 0.5483, y: 0.4525), 0.0227), (CGPoint(x: 0.6567, y: 0.4525), 0.0227)],
        tapes: [CGPoint(x: 0.2985, y: 0.4725), CGPoint(x: 0.4040, y: 0.4760),
                CGPoint(x: 0.5090, y: 0.4760), CGPoint(x: 0.6170, y: 0.4760)],
        tapeSize: CGSize(width: 0.019, height: 0.06))

    let layout: Layout
    let room: CGImage
    let knobs: CGImage

    /// Loads the photos from the app, or from `folder` when one is given, and gives them the film look.
    static func load(from folder: URL? = nil) -> RoomPhotos? {
        let layout = keelung
        func image(_ name: String) -> CGImage? {
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            guard let url = folder?.appendingPathComponent(name) ?? Bundle.main.url(forResource: base, withExtension: ext),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return FilmLook.apply(image) ?? image
        }
        guard let room = image(layout.roomFile), let knobs = image(layout.knobsFile) else { return nil }
        return RoomPhotos(layout: layout, room: room, knobs: knobs)
    }
}

// MARK: - Film

/// Makes a photo look like a film scan: a little soft, bright spots bleeding red (halation),
/// lifted blacks, softer whites and a little less color.
enum FilmLook {
    static func apply(_ image: CGImage) -> CGImage? {
        let source = CIImage(cgImage: image)
        let extent = source.extent
        let soft = source.clampedToExtent().applyingGaussianBlur(sigma: extent.width / 3600).cropped(to: extent)
        let third: CGFloat = 1.0 / 3
        let halation = soft
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputGVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputBVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputBiasVector": CIVector(x: -0.7, y: -0.7, z: -0.7, w: 0)])
            .applyingFilter("CIColorClamp")
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2.4, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0.75, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0.3, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .clampedToExtent()
            .applyingGaussianBlur(sigma: extent.width / 110)
            .cropped(to: extent)
        let graded = halation
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: soft])
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0.05), "inputPoint1": CIVector(x: 0.25, y: 0.23),
                "inputPoint2": CIVector(x: 0.5, y: 0.49), "inputPoint3": CIVector(x: 0.75, y: 0.74),
                "inputPoint4": CIVector(x: 1, y: 0.94)])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86])
        let context = CIContext(options: [.cacheIntermediates: false])
        return context.createCGImage(graded, from: extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

/// Moving film grain: a few frames of soft gray noise, shown one after another.
enum FilmGrain {
    static func frames(_ count: Int, width: Int = 960, height: Int = 600) -> [CGImage] {
        (0..<count).compactMap { _ in
            var noise = [UInt8](repeating: 0, count: width * height * 3)
            arc4random_buf(&noise, noise.count)
            var pixels = [UInt8](repeating: 128, count: width * height)
            for index in pixels.indices {
                // Three random numbers added make a rough bell curve around middle gray.
                let sum = Int(noise[index * 3]) + Int(noise[index * 3 + 1]) + Int(noise[index * 3 + 2])
                pixels[index] = UInt8(clamping: 128 + (sum - 382) / 3)
            }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}

/// A strip of masking tape with a word written on it in marker, top to bottom, the way a shop owner labels knobs.
enum MaskingTape {
    static func label(_ text: String, width: Int = 120, height: Int = 380, seed: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        // Torn ends: a little zigzag at the top and bottom.
        let path = CGMutablePath()
        let teeth = 7
        path.move(to: CGPoint(x: 0, y: 6))
        for step in 0...teeth {
            let x = w * CGFloat(step) / CGFloat(teeth)
            path.addLine(to: CGPoint(x: x, y: step % 2 == 0 ? 4 : 11 + CGFloat((seed + step) % 3)))
        }
        path.addLine(to: CGPoint(x: w, y: h - 6))
        for step in (0...teeth).reversed() {
            let x = w * CGFloat(step) / CGFloat(teeth)
            path.addLine(to: CGPoint(x: x, y: h - (step % 2 == 0 ? 4 : 10 + CGFloat((seed * 3 + step) % 4))))
        }
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(CGColor(srgbRed: 0.84, green: 0.78, blue: 0.6, alpha: 0.95))
        context.fillPath()
        // A slightly darker, uneven edge, like old tape.
        context.addPath(path)
        context.setStrokeColor(CGColor(srgbRed: 0.6, green: 0.52, blue: 0.36, alpha: 0.5))
        context.setLineWidth(3)
        context.strokePath()

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let characters = text.map(String.init)
        let size = min(w * 0.74, (h - 40) / CGFloat(characters.count))
        let font = ["HannotateTC-W7", "HanziPenTC-W5", "BiauKaiTC", "PingFangTC-Semibold"]
            .lazy.compactMap { NSFont(name: $0, size: size) }.first ?? NSFont.boldSystemFont(ofSize: size)
        let ink = NSColor(red: 0.1, green: 0.09, blue: 0.16, alpha: 0.88)
        let top = (h + size * CGFloat(characters.count)) / 2
        for (index, character) in characters.enumerated() {
            let string = NSAttributedString(string: character, attributes: [.font: font, .foregroundColor: ink])
            let bounds = string.size()
            // Drawn upward from the bottom, so the first character sits at the top.
            let wobble = CGFloat((seed * 7 + index * 5) % 5) - 2
            string.draw(at: CGPoint(x: (w - bounds.width) / 2 + wobble,
                                    y: top - size * CGFloat(index + 1) - (bounds.height - size) / 2))
        }
        NSGraphicsContext.current = previous
        return context.makeImage()
    }
}

// MARK: - The view

/// Shows the room photos and makes them come alive: the song plays on the photo's TV, the lamps glow,
/// colored light sweeps the room when someone sings, the camera drifts like it is held by hand, and the
/// knobs turn. Clicks pick where to look; dragging or scrolling over a knob turns it.
final class PhotoRoomCanvas: NSView {
    var spot: RoomSpot = .room { didSet { if spot != oldValue { pose(animated: true) } } }
    var tv: LivingRoomTV = .off { didSet { if tv != oldValue { showScreen() } } }
    var player: AVPlayer? { didSet { if player !== oldValue { video.player = player; showScreen() } } }
    var playing = false
    var pulse = 0.0
    var levels: [SpeakerKnob: Double] = [:] { didSet { if levels != oldValue { turnKnobs() } } }
    /// Where the TV's screen is in the view once the camera has stopped, or nil while it moves or can't see it.
    var onScreenRect: ((CGRect?) -> Void)?
    var onKnob: ((SpeakerKnob, Double) -> Void)?
    var onTap: ((RoomSpot?) -> Void)?
    var onEscape: (() -> Void)?
    var onTurning: ((SpeakerKnob?) -> Void)?

    private let photos: RoomPhotos
    private var spots: RoomPhotos.Layout { photos.layout }
    private let roomSize: CGSize
    private let knobsSize: CGSize
    private let quad: [CGPoint]
    private let root = CALayer()
    private let drift = CALayer()
    private let roomPlate = CALayer()
    private let knobsPlate = CALayer()
    private let screen = CALayer()
    private let offGlass = CAGradientLayer()
    private let video = AVPlayerLayer()
    private let card = CALayer()
    private let glow = CAGradientLayer()
    private let spill = CAGradientLayer()
    private var bulbs: [CAGradientLayer] = []
    private var knobLayers: [CALayer] = []
    private let dim = CALayer()
    private let pink = CAGradientLayer()
    private let teal = CAGradientLayer()
    private let vignette = CAGradientLayer()
    private let grain = CALayer()
    private let grainFrames = FilmGrain.frames(6)
    private var timer: Timer?
    private let start = CACurrentMediaTime()
    private var party = 0.0
    private var tick = 0
    private var weave = CGPoint.zero
    private var moving = false
    private var poseID = 0
    private var laidOut = CGSize.zero
    private var drag: (knob: SpeakerKnob, start: Double, y: CGFloat)?

    init(photos: RoomPhotos) {
        self.photos = photos
        roomSize = CGSize(width: photos.room.width, height: photos.room.height)
        knobsSize = CGSize(width: photos.knobs.width, height: photos.knobs.height)
        quad = photos.layout.screen.map { CGPoint(x: $0.x * CGFloat(photos.room.width), y: $0.y * CGFloat(photos.room.height)) }
        super.init(frame: .zero)
        root.isGeometryFlipped = true
        root.backgroundColor = NSColor.black.cgColor
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
        build()
        showScreen()
        turnKnobs()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Building

    private func build() {
        let screenBlend = CIFilter(name: "CIScreenBlendMode")
        drift.anchorPoint = .zero
        root.addSublayer(drift)

        roomPlate.contents = photos.room
        roomPlate.anchorPoint = .zero
        roomPlate.position = .zero
        roomPlate.bounds = CGRect(origin: .zero, size: roomSize)
        roomPlate.contentsGravity = .resize
        drift.addSublayer(roomPlate)

        // The light from the TV falls on the room around it.
        let screenBox = box(quad)
        spill.type = .radial
        spill.colors = [NSColor(red: 0.55, green: 0.68, blue: 1, alpha: 0.75).cgColor,
                        NSColor(red: 0.3, green: 0.4, blue: 0.9, alpha: 0).cgColor]
        spill.startPoint = CGPoint(x: 0.5, y: 0.5)
        spill.endPoint = CGPoint(x: 1, y: 1)
        spill.bounds = CGRect(x: 0, y: 0, width: screenBox.width * 3.4, height: screenBox.width * 2.8)
        spill.position = CGPoint(x: screenBox.midX, y: screenBox.midY)
        spill.compositingFilter = screenBlend
        spill.opacity = 0
        roomPlate.addSublayer(spill)

        // The screen: everything on it is drawn flat, then bent onto the photo's TV.
        let width = (distance(quad[0], quad[1]) + distance(quad[3], quad[2])) / 2
        let height = (distance(quad[0], quad[3]) + distance(quad[1], quad[2])) / 2
        let flat = CGRect(x: 0, y: 0, width: width, height: height)
        screen.anchorPoint = .zero
        screen.position = .zero
        screen.bounds = flat
        screen.transform = Self.warp(flat.size, onto: quad)
        screen.cornerRadius = spots.screenCorner * width
        screen.masksToBounds = true
        screen.backgroundColor = NSColor.black.cgColor
        roomPlate.addSublayer(screen)

        offGlass.type = .radial
        offGlass.colors = [NSColor(red: 0.17, green: 0.19, blue: 0.18, alpha: 1).cgColor,
                           NSColor(red: 0.045, green: 0.05, blue: 0.05, alpha: 1).cgColor]
        offGlass.startPoint = CGPoint(x: 0.42, y: 0.38)
        offGlass.endPoint = CGPoint(x: 1.1, y: 1.15)
        video.videoGravity = .resizeAspect
        video.backgroundColor = NSColor.black.cgColor
        card.contentsGravity = .resizeAspectFill
        glow.colors = [NSColor(red: 0.62, green: 0.72, blue: 0.92, alpha: 1).cgColor,
                       NSColor(red: 0.3, green: 0.38, blue: 0.58, alpha: 1).cgColor]
        for part in [offGlass, video, card, glow] as [CALayer] {
            part.frame = flat
            screen.addSublayer(part)
        }
        // A soft shine across the glass.
        let shine = CAGradientLayer()
        shine.frame = flat
        shine.colors = [NSColor(white: 1, alpha: 0.1).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        shine.startPoint = CGPoint(x: 0.1, y: 0)
        shine.endPoint = CGPoint(x: 0.45, y: 0.5)
        shine.compositingFilter = screenBlend
        screen.addSublayer(shine)

        for point in spots.lights {
            let bulb = CAGradientLayer()
            bulb.type = .radial
            bulb.colors = [NSColor(red: 1, green: 0.7, blue: 0.38, alpha: 0.85).cgColor,
                           NSColor(red: 1, green: 0.45, blue: 0.15, alpha: 0).cgColor]
            bulb.startPoint = CGPoint(x: 0.5, y: 0.5)
            bulb.endPoint = CGPoint(x: 1, y: 1)
            let size = roomSize.width * 0.16
            bulb.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            bulb.position = CGPoint(x: point.x * roomSize.width, y: point.y * roomSize.height)
            bulb.compositingFilter = screenBlend
            bulb.opacity = 0
            roomPlate.addSublayer(bulb)
            bulbs.append(bulb)
        }

        knobsPlate.contents = photos.knobs
        knobsPlate.anchorPoint = .zero
        knobsPlate.position = .zero
        knobsPlate.bounds = CGRect(origin: .zero, size: knobsSize)
        knobsPlate.contentsGravity = .resize
        knobsPlate.opacity = 0
        drift.addSublayer(knobsPlate)
        let names = ["音樂", "麥克風", "迴音", "殘響"]
        let tilts: [CGFloat] = [-0.05, 0.03, -0.02, 0.06]
        for (index, knob) in spots.knobs.enumerated() {
            let radius = knob.radius * knobsSize.width
            let center = CGPoint(x: knob.center.x * knobsSize.width, y: knob.center.y * knobsSize.height)
            let cap = CALayer()
            cap.contents = photos.knobs
            cap.contentsGravity = .resize
            cap.contentsRect = CGRect(x: (center.x - radius) / knobsSize.width,
                                      y: (center.y - radius) / knobsSize.height,
                                      width: 2 * radius / knobsSize.width, height: 2 * radius / knobsSize.height)
            cap.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
            cap.position = center
            cap.cornerRadius = radius
            cap.masksToBounds = true
            knobsPlate.addSublayer(cap)
            knobLayers.append(cap)

            guard index < spots.tapes.count, index < names.count else { continue }
            let tape = CALayer()
            tape.contents = MaskingTape.label(names[index], seed: index + 1)
            tape.contentsGravity = .resize
            tape.bounds = CGRect(x: 0, y: 0, width: spots.tapeSize.width * knobsSize.width,
                                 height: spots.tapeSize.height * knobsSize.width)
            tape.position = CGPoint(x: spots.tapes[index].x * knobsSize.width, y: spots.tapes[index].y * knobsSize.height)
            tape.transform = CATransform3DMakeRotation(tilts[index % tilts.count], 0, 0, 1)
            tape.shadowColor = NSColor.black.cgColor
            tape.shadowOpacity = 0.35
            tape.shadowRadius = 2
            tape.shadowOffset = CGSize(width: 0, height: 2)
            knobsPlate.addSublayer(tape)
        }

        // The room is dim and quiet until someone sings.
        dim.backgroundColor = NSColor(red: 0.02, green: 0.015, blue: 0.03, alpha: 1).cgColor
        root.addSublayer(dim)
        for (wash, color) in [(pink, NSColor(red: 1, green: 0.22, blue: 0.55, alpha: 1)),
                              (teal, NSColor(red: 0.1, green: 0.85, blue: 0.8, alpha: 1))] {
            wash.type = .radial
            wash.colors = [color.withAlphaComponent(0.8).cgColor, color.withAlphaComponent(0).cgColor]
            wash.startPoint = CGPoint(x: 0.5, y: 0.5)
            wash.endPoint = CGPoint(x: 1, y: 1)
            wash.compositingFilter = screenBlend
            wash.opacity = 0
            root.addSublayer(wash)
        }
        vignette.type = .radial
        vignette.colors = [NSColor(white: 0, alpha: 0).cgColor, NSColor(white: 0, alpha: 0).cgColor,
                           NSColor(white: 0, alpha: 0.55).cgColor]
        vignette.locations = [0, 0.55, 1]
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.2, y: 1.2)
        root.addSublayer(vignette)
        grain.contentsGravity = .resize
        grain.compositingFilter = CIFilter(name: "CIOverlayBlendMode")
        grain.opacity = 0.55
        root.addSublayer(grain)
    }

    // MARK: Camera

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOut, bounds.width > 0, bounds.height > 0 else { return }
        laidOut = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drift.frame = bounds
        for cover in [dim, vignette, grain] { cover.frame = bounds }
        let wash = max(bounds.width, bounds.height) * 0.85
        for light in [pink, teal] { light.bounds = CGRect(x: 0, y: 0, width: wash, height: wash) }
        CATransaction.commit()
        pose(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for gradient in [offGlass, glow, spill, pink, teal, vignette] + bulbs { gradient.contentsScale = scale }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Moves the camera to the current spot: a push into the photo, and a dissolve to the knobs.
    private func pose(animated: Bool) {
        guard bounds.width > 0 else { return }
        let animated = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        poseID += 1
        let id = poseID
        moving = animated
        if animated { onScreenRect?(nil) }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.62 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setDisableActions(!animated)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, id == poseID else { return }
            settle()
        }
        roomPlate.transform = fit(roomRegion(for: spot))
        let knobs = scaled(spots.knobsShows, knobsSize)
        knobsPlate.transform = fit(spot == .speaker ? knobs : knobs.insetBy(dx: -knobs.width * 0.2, dy: -knobs.height * 0.2))
        knobsPlate.opacity = spot == .speaker ? 1 : 0
        CATransaction.commit()
    }

    private func settle() {
        moving = false
        guard spot != .speaker else {
            onScreenRect?(nil)
            return
        }
        let m = roomPlate.transform
        onScreenRect?(box(quad.map { CGPoint(x: $0.x * m.m11 + m.m41, y: $0.y * m.m22 + m.m42) }))
    }

    /// The part of the room photo to show for a spot.
    private func roomRegion(for spot: RoomSpot) -> CGRect {
        let aspect = bounds.width / max(bounds.height, 1)
        func around(_ target: CGRect, fill: CGFloat) -> CGRect {
            var height = target.height / fill
            var width = height * aspect
            if target.width / width > 0.92 {
                width = target.width / 0.92
                height = width / aspect
            }
            return CGRect(x: target.midX - width / 2, y: target.midY - height / 2, width: width, height: height)
        }
        switch spot {
        case .room: return scaled(spots.roomShows, roomSize)
        case .tv: return around(box(quad), fill: spots.screenFill)
        case .speaker: return around(scaled(spots.speaker, roomSize), fill: 1.1)
        }
    }

    /// Scales and moves a photo so `region` of it fills the view.
    private func fit(_ region: CGRect) -> CATransform3D {
        let scale = max(bounds.width / region.width, bounds.height / region.height)
        var transform = CATransform3DMakeScale(scale, scale, 1)
        transform.m41 = bounds.midX - region.midX * scale
        transform.m42 = bounds.midY - region.midY * scale
        return transform
    }

    // MARK: Every frame

    func step() {
        let t = CACurrentMediaTime() - start
        tick += 1
        party += ((playing ? 1 : 0) - party) * 0.035
        let lift = min(1, party + pulse * 0.5)
        let flicker = 0.9 + 0.1 * sin(t * 13.1) * sin(t * 7.7)
        // A YouTube player sits flat on top of the TV, so hold the camera steadier while it shows.
        let steady = (tv.isYouTube && !moving && spot != .speaker) ? 0.15 : 1.0
        if tick % 2 == 0 {
            weave = CGPoint(x: .random(in: -0.5...0.5), y: .random(in: -0.5...0.5))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drift.transform = CATransform3DMakeTranslation(
            CGFloat((sin(t * 0.23) * 1.5 + sin(t * 0.61) * 0.5) * steady) + weave.x * steady,
            CGFloat((cos(t * 0.19) * 1.1 + sin(t * 0.47) * 0.4) * steady) + weave.y * steady, 0)
        grain.contents = grainFrames.isEmpty ? nil : grainFrames[tick % grainFrames.count]

        let on = tv != .off
        spill.opacity = Float(on ? (0.2 + 0.12 * lift) * flicker : 0)
        glow.opacity = Float(flicker)
        for (index, bulb) in bulbs.enumerated() {
            let twinkle = 0.88 + 0.12 * sin(t * (1.7 + Double(index) * 0.9))
            bulb.opacity = Float((0.1 + 0.55 * lift) * twinkle)
        }
        dim.opacity = Float((1 - lift) * (spot == .tv ? 0.1 : 0.3))
        pink.opacity = Float(lift * (spot == .tv ? 0.08 : 0.2))
        teal.opacity = Float(lift * (spot == .tv ? 0.07 : 0.17))
        pink.position = CGPoint(x: bounds.width * (0.3 + 0.28 * sin(t * 0.37)), y: bounds.height * (0.32 + 0.1 * sin(t * 0.23)))
        teal.position = CGPoint(x: bounds.width * (0.7 + 0.28 * sin(t * 0.29 + 2)), y: bounds.height * (0.62 + 0.1 * cos(t * 0.31)))
        CATransaction.commit()
    }

    private func showScreen() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var showing: CALayer = offGlass
        switch tv {
        case .off: showing = offGlass
        case .youtube: showing = glow
        case .saved(let title, let url):
            if url != nil, player != nil {
                showing = video
            } else {
                card.contents = RoomTextures.titleCard(title)
                showing = card
            }
        }
        for part in [offGlass, video, card, glow] as [CALayer] { part.isHidden = part !== showing }
        CATransaction.commit()
    }

    private func turnKnobs() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, cap) in knobLayers.enumerated() {
            guard let knob = SpeakerKnob(rawValue: index) else { continue }
            let level = levels[knob] ?? 0.5
            cap.transform = CATransform3DMakeRotation(CGFloat((level - 0.5) * 1.5 * Double.pi), 0, 0, 1)
        }
        CATransaction.commit()
    }

    // MARK: Mouse and keys

    private func photoPoint(_ point: CGPoint, on plate: CALayer) -> CGPoint {
        let m = plate.transform
        return CGPoint(x: (point.x - m.m41) / m.m11, y: (point.y - m.m42) / m.m22)
    }

    private func knob(at point: CGPoint) -> SpeakerKnob? {
        guard spot == .speaker, !moving else { return nil }
        let p = photoPoint(point, on: knobsPlate)
        for (index, cap) in knobLayers.enumerated()
        where hypot(p.x - cap.position.x, p.y - cap.position.y) < cap.bounds.width * 0.7 {
            return SpeakerKnob(rawValue: index)
        }
        return nil
    }

    private func target(at point: CGPoint) -> RoomSpot? {
        guard spot != .speaker else { return nil }
        let p = photoPoint(point, on: roomPlate)
        if box(quad).insetBy(dx: -roomSize.width * 0.01, dy: -roomSize.height * 0.01).contains(p) { return .tv }
        if scaled(spots.speaker, roomSize).contains(p) { return .speaker }
        return nil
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
        } else if target(at: point) != nil {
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
        drag = (knob, levels[knob] ?? 0.5, point.y)
        NSCursor.closedHand.set()
        onTurning?(knob)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        // Up turns it up. This view counts y from the top, so up is smaller y.
        onKnob?(drag.knob, min(1, max(0, drag.start + Double(drag.y - point.y) / 160)))
    }

    override func mouseUp(with event: NSEvent) {
        if drag != nil {
            drag = nil
            NSCursor.openHand.set()
            onTurning?(nil)
            return
        }
        onTap?(target(at: convert(event.locationInWindow, from: nil)))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let knob = knob(at: convert(event.locationInWindow, from: nil)) else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? 0.004 : 0.03
        onKnob?(knob, min(1, max(0, (levels[knob] ?? 0.5) + Double(event.scrollingDeltaY) * step)))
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

    // MARK: Geometry

    private func scaled(_ rect: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
    }

    private func box(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0),
                      height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// Bends a flat rectangle of `size` onto four corners (top left, top right, bottom right, bottom left).
    static func warp(_ size: CGSize, onto q: [CGPoint]) -> CATransform3D {
        let dx1 = q[1].x - q[2].x, dx2 = q[3].x - q[2].x, dx3 = q[0].x - q[1].x + q[2].x - q[3].x
        let dy1 = q[1].y - q[2].y, dy2 = q[3].y - q[2].y, dy3 = q[0].y - q[1].y + q[2].y - q[3].y
        let det = dx1 * dy2 - dx2 * dy1
        let g = det == 0 ? 0 : (dx3 * dy2 - dx2 * dy3) / det
        let h = det == 0 ? 0 : (dx1 * dy3 - dx3 * dy1) / det
        let a = q[1].x - q[0].x + g * q[1].x, b = q[3].x - q[0].x + h * q[3].x
        let d = q[1].y - q[0].y + g * q[1].y, e = q[3].y - q[0].y + h * q[3].y
        var m = CATransform3DIdentity
        m.m11 = a / size.width; m.m12 = d / size.width; m.m14 = g / size.width
        m.m21 = b / size.height; m.m22 = e / size.height; m.m24 = h / size.height
        m.m41 = q[0].x; m.m42 = q[0].y; m.m44 = 1
        return m
    }
}

private extension LivingRoomTV {
    var isYouTube: Bool {
        if case .youtube = self { return true }
        return false
    }
}
