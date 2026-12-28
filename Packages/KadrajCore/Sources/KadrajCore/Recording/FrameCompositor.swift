import AppKit
import CoreVideo
import VideoToolbox
import Metal

/// `CVPixelBuffer` is reference counted and only read after it is handed over.
public struct PixelBuffer: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    public var width: Int { CVPixelBufferGetWidth(buffer) }
    public var height: Int { CVPixelBufferGetHeight(buffer) }
}

/// Draws one output frame: `output = f(source, webcam, scene, style)`.
///
/// It knows nothing about capture, clocks or windows. Live recording and offline rendering call the same method.
/// Colours pass through untouched: the source is copied 1:1 and overlays are drawn in the same sRGB space.
public final class FrameCompositor: @unchecked Sendable {
    private struct Quad {
        var rect: SIMD4<Float>
        var uv: SIMD4<Float> = [0, 0, 1, 1]
        var color: SIMD4<Float> = [1, 1, 1, 1]
        var canvas: SIMD2<Float>
        var radius: Float = 0
        var opacity: Float = 1
        /// Ring thickness; 0 fills the shape.
        var ring: Float = 0
        /// Edge softness; larger values make shadows.
        var blur: Float = 1
        /// 0 shape, 1 texture, 2 texture without filtering, 3 texture resampled in high quality.
        var kind: Int32 = 0
        /// Quarter turns clockwise that bring the texture upright.
        var turns: Int32 = 0
    }

    public let geometry: RecordingGeometry
    public let style: RecordingStyle
    private let gpu: GPU
    private var device: any MTLDevice { gpu.device }
    /// Quarter turns clockwise that bring the source upright; phones store portrait video lying on its side.
    private let sourceTurns: Int
    private let cache: CVMetalTextureCache
    private let backdrop: (any MTLTexture)?
    private var cursors: [Int: (texture: any MTLTexture, info: CursorInfo)] = [:]
    private var labels: [(text: String, texture: any MTLTexture)] = []
    private let pool: CVPixelBufferPool
    private let lock = NSLock()

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 rect; float4 uv; float4 color; float2 canvas; float radius; float opacity; float ring; float blur; int kind; int turns; };
    struct Varying { float4 position [[position]]; float2 local; float2 uv; };
    vertex Varying quadVertex(uint id [[vertex_id]], constant Quad &q [[buffer(0)]]) {
        float2 unit = float2(id & 1, id >> 1);
        float grow = q.kind == 0 ? q.blur : 0.0;
        float2 size = q.rect.zw + 2.0 * grow;
        float2 p = q.rect.xy - grow + unit * size;
        Varying out;
        out.position = float4(p.x / q.canvas.x * 2.0 - 1.0, 1.0 - p.y / q.canvas.y * 2.0, 0.0, 1.0);
        out.local = p - q.rect.xy - q.rect.zw * 0.5;
        float2 uv = q.uv.xy + unit * q.uv.zw;
        out.uv = q.turns == 1 ? float2(uv.y, 1.0 - uv.x) : q.turns == 2 ? 1.0 - uv : q.turns == 3 ? float2(1.0 - uv.y, uv.x) : uv;
        return out;
    }
    // Catmull-Rom from nine bilinear taps: enlarged text stays crisp.
    static float4 enlarge(texture2d<float> image, sampler smooth, float2 uv, float2 size) {
        float2 p = uv * size, base = floor(p - 0.5) + 0.5, f = p - base;
        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f), w12 = w1 + w2;
        float2 a = (base - 1.0) / size, b = (base + w2 / w12) / size, c = (base + 2.0) / size;
        float4 sum = image.sample(smooth, float2(a.x, a.y)) * w0.x * w0.y + image.sample(smooth, float2(b.x, a.y)) * w12.x * w0.y + image.sample(smooth, float2(c.x, a.y)) * w3.x * w0.y
                   + image.sample(smooth, float2(a.x, b.y)) * w0.x * w12.y + image.sample(smooth, float2(b.x, b.y)) * w12.x * w12.y + image.sample(smooth, float2(c.x, b.y)) * w3.x * w12.y
                   + image.sample(smooth, float2(a.x, c.y)) * w0.x * w3.y + image.sample(smooth, float2(b.x, c.y)) * w12.x * w3.y + image.sample(smooth, float2(c.x, c.y)) * w3.x * w3.y;
        return float4(saturate(sum.rgb), 1.0);
    }
    // Averages everything an output pixel covers: small text does not shimmer when the picture shrinks.
    static float4 shrink(texture2d<float> image, sampler smooth, float2 uv, float2 dx, float2 dy, float footprint) {
        int n = clamp(int(ceil(footprint)), 2, 6);
        float4 sum = 0.0;
        for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) sum += image.sample(smooth, uv + dx * ((x + 0.5) / n - 0.5) + dy * ((y + 0.5) / n - 0.5), level(0));
        return sum / float(n * n);
    }
    fragment float4 quadFragment(Varying in [[stage_in]], constant Quad &q [[buffer(0)]], texture2d<float> image [[texture(0)]],
                                 sampler smooth [[sampler(0)]], sampler exact [[sampler(1)]]) {
        float coverage = 1.0;
        if (q.kind == 0 || q.radius > 0.0) {
            float2 d = abs(in.local) - q.rect.zw * 0.5 + q.radius;
            float sd = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - q.radius;
            if (q.ring > 0.0) sd = abs(sd + q.ring * 0.5) - q.ring * 0.5;
            float soft = max(q.blur, 1.0) * 0.5;
            coverage = 1.0 - smoothstep(-soft, soft, sd);
        }
        float2 size = float2(image.get_width(), image.get_height()), dx = dfdx(in.uv), dy = dfdy(in.uv);
        float footprint = max(length(dx * size), length(dy * size));
        float4 color;
        if (q.kind == 0) color = float4(q.color.rgb * q.color.a, q.color.a);
        else if (q.kind == 1) color = image.sample(smooth, in.uv);
        else if (q.kind == 2) color = image.sample(exact, in.uv);
        else color = footprint > 1.001 ? shrink(image, smooth, in.uv, dx, dy, footprint) : enlarge(image, smooth, in.uv, size);
        return color * coverage * q.opacity;
    }
    """

    /// Device, shader and samplers are the same for every compositor, and compiling the shader takes a while.
    private final class GPU: @unchecked Sendable {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let pipeline: any MTLRenderPipelineState
        let linear: any MTLSamplerState
        let nearest: any MTLSamplerState

        static let shared = Result { try GPU() }

        private init() throws {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw KadrajError.recordingFailed("metal") }
            self.device = device
            self.queue = queue
            let library = try device.makeLibrary(source: FrameCompositor.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "quadVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "quadFragment")
            let attachment = descriptor.colorAttachments[0]
            attachment?.pixelFormat = .bgra8Unorm
            attachment?.isBlendingEnabled = true
            attachment?.sourceRGBBlendFactor = .one
            attachment?.sourceAlphaBlendFactor = .one
            attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            func sampler(_ filter: MTLSamplerMinMagFilter) throws -> any MTLSamplerState {
                let options = MTLSamplerDescriptor()
                options.minFilter = filter
                options.magFilter = filter
                options.mipFilter = filter == .linear ? .linear : .notMipmapped
                guard let state = device.makeSamplerState(descriptor: options) else { throw KadrajError.recordingFailed("sampler") }
                return state
            }
            linear = try sampler(.linear)
            nearest = try sampler(.nearest)
        }
    }

    /// `images` resolves a custom framing image.
    public init(geometry: RecordingGeometry, style: RecordingStyle, sourceTurns: Int = 0, images: (UUID) -> CGImage? = { _ in nil }) throws {
        gpu = try GPU.shared.get()
        self.geometry = geometry
        self.style = style
        self.sourceTurns = sourceTurns
        let device = gpu.device
        var created: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &created)
        guard let created else { throw KadrajError.recordingFailed("texture cache") }
        cache = created
        pool = try Self.makePool(size: geometry.outputPixels)
        if let framing = style.framing {
            backdrop = try Self.texture(Self.backdrop(framing, geometry: geometry, images: images), device: device, mipmapped: false)
        } else {
            backdrop = nil
        }
    }

    // MARK: Resources

    static func makePool(size: CGSize) throws -> CVPixelBufferPool {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary, attributes as CFDictionary, &pool)
        guard let pool else { throw KadrajError.recordingFailed("buffer pool") }
        return pool
    }

    /// The gradient and the content's shadow never change, so they are drawn once.
    private static func backdrop(_ framing: BackgroundStyle, geometry: RecordingGeometry, images: (UUID) -> CGImage?) throws -> CGImage {
        let size = geometry.outputPixels
        let bitmap = try Bitmap(width: Int(size.width), height: Int(size.height), colorSpace: Bitmap.sRGB)
        let context = bitmap.context
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        if let image = try BackgroundRenderer.image(framing.fill, size: size, images: images) { context.draw(image, in: CGRect(origin: .zero, size: size)) }
        let shadow = BackgroundRenderer.shadow(strength: framing.shadow, scale: geometry.scale)
        if shadow.opacity > 0 {
            let c = geometry.contentRect
            let rect = CGRect(x: c.minX, y: size.height - c.maxY, width: c.width, height: c.height)
            let radius = cornerRadius(framing, geometry: geometry)
            context.setShadow(offset: CGSize(width: 0, height: -shadow.offset), blur: shadow.blur, color: CGColor(gray: 0, alpha: shadow.opacity))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        return try bitmap.makeImage()
    }

    private static func cornerRadius(_ framing: BackgroundStyle, geometry: RecordingGeometry) -> CGFloat {
        min(framing.cornerRadius * geometry.scale, min(geometry.contentRect.width, geometry.contentRect.height) / 2)
    }

    private static func texture(_ image: CGImage, device: any MTLDevice, mipmapped: Bool) throws -> any MTLTexture {
        let bitmap = try Bitmap(image: image, colorSpace: Bitmap.sRGB)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: bitmap.width, height: bitmap.height, mipmapped: mipmapped)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw KadrajError.recordingFailed("texture") }
        var level = 0, current = bitmap
        while level < texture.mipmapLevelCount {
            texture.replace(region: MTLRegionMake2D(0, 0, current.width, current.height), mipmapLevel: level, withBytes: current.row(0), bytesPerRow: current.bytesPerRow)
            level += 1
            guard level < texture.mipmapLevelCount else { break }
            let next = try Bitmap(width: max(1, current.width / 2), height: max(1, current.height / 2), colorSpace: Bitmap.sRGB)
            next.context.interpolationQuality = .high
            next.context.draw(try current.makeImage(), in: CGRect(x: 0, y: 0, width: next.width, height: next.height))
            current = next
        }
        return texture
    }

    /// Makes a cursor image available under `index`.
    public func setCursor(_ index: Int, image: CGImage, info: CursorInfo) {
        guard let texture = try? Self.texture(image, device: device, mipmapped: true) else { return }
        lock.withLock { cursors[index] = (texture, info) }
    }

    private func texture(_ buffer: CVPixelBuffer) -> (any MTLTexture)? {
        var reference: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &reference)
        return reference.flatMap(CVMetalTextureGetTexture)
    }

    // MARK: Rendering

    /// True when the output would be a plain copy, so the source can be encoded directly.
    public func isPassthrough(_ source: PixelBuffer, scene: SceneState) -> Bool {
        style.framing == nil && style.webcam == nil && sourceTurns == 0 && geometry.crop == CGRect(x: 0, y: 0, width: 1, height: 1) && scene.keystroke == nil && scene.ripples.isEmpty && scene.viewport == .identity
            && (scene.pointer?.opacity ?? 0) == 0 && source.width == Int(geometry.outputPixels.width) && source.height == Int(geometry.outputPixels.height)
    }

    public func render(source: PixelBuffer, webcam: PixelBuffer?, scene: SceneState) throws -> PixelBuffer {
        let interval = Signposts.recording.beginInterval("composite")
        defer { Signposts.recording.endInterval("composite", interval) }
        lock.lock()
        defer { lock.unlock() }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
        guard let target, let output = texture(target), let input = texture(source.buffer), let commands = gpu.queue.makeCommandBuffer() else {
            throw KadrajError.recordingFailed("frame")
        }
        Self.tag(target)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        // A tile-based GPU does not need the old contents: every pixel is drawn below.
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw KadrajError.recordingFailed("encoder") }
        encoder.setRenderPipelineState(gpu.pipeline)
        encoder.setFragmentSamplerState(gpu.linear, index: 0)
        encoder.setFragmentSamplerState(gpu.nearest, index: 1)

        let size = geometry.outputPixels, content = geometry.contentRect
        if let backdrop { draw(quad(CGRect(origin: .zero, size: size), kind: 2), backdrop, encoder) }

        // The viewport moves inside the crop, and the crop is part of the source.
        let crop = geometry.crop, zoom = scene.viewport.visible
        let visible = CGRect(x: crop.minX + zoom.minX * crop.width, y: crop.minY + zoom.minY * crop.height, width: zoom.width * crop.width, height: zoom.height * crop.height)
        let upright = sourceTurns % 2 == 0 ? CGSize(width: input.width, height: input.height) : CGSize(width: input.height, height: input.width)
        var picture = quad(content, kind: Self.copiesExactly(visible, of: upright, to: content.size) ? 2 : 3)
        picture.uv = [Float(visible.minX), Float(visible.minY), Float(visible.width), Float(visible.height)]
        picture.turns = Int32(sourceTurns)
        if let framing = style.framing { picture.radius = Float(Self.cornerRadius(framing, geometry: geometry)) }
        draw(picture, input, encoder)

        encoder.setScissorRect(MTLScissorRect(x: Int(content.minX), y: Int(content.minY), width: Int(content.width), height: Int(content.height)))
        drawPointer(scene, visible: visible, magnification: 1 / zoom.width, input: input, encoder: encoder)
        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height)))
        var retained: (any MTLTexture)?
        if let layout = style.webcam, let webcam, let texture = texture(webcam.buffer) {
            retained = texture
            drawWebcam(layout, webcam, texture, input: input, encoder: encoder)
        }
        if let key = scene.keystroke { drawKeystroke(key, input: input, encoder: encoder) }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        withExtendedLifetime(retained) {}
        guard commands.status == .completed else { throw KadrajError.recordingFailed("gpu") }
        return PixelBuffer(target)
    }

    /// Whether every output pixel is one source pixel, so nothing has to be resampled.
    private static func copiesExactly(_ visible: CGRect, of source: CGSize, to content: CGSize) -> Bool {
        func whole(_ value: CGFloat) -> Bool { abs(value - value.rounded()) < 0.01 }
        return abs(visible.width * source.width - content.width) < 0.01 && abs(visible.height * source.height - content.height) < 0.01
            && whole(visible.minX * source.width) && whole(visible.minY * source.height)
    }

    private func quad(_ rect: CGRect, kind: Int32) -> Quad {
        Quad(rect: [Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)],
             canvas: [Float(geometry.outputPixels.width), Float(geometry.outputPixels.height)], kind: kind)
    }

    private func draw(_ quad: Quad, _ texture: any MTLTexture, _ encoder: any MTLRenderCommandEncoder) {
        var quad = quad
        encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
        encoder.setFragmentBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func circle(_ center: CGPoint, radius: CGFloat, color: RGBAColor, opacity: Double, ring: CGFloat = 0, blur: CGFloat = 1.5) -> Quad {
        var shape = quad(CGRect(center: center, size: CGSize(width: radius * 2, height: radius * 2)), kind: 0)
        shape.color = [Float(color.red), Float(color.green), Float(color.blue), Float(color.alpha)]
        shape.radius = Float(radius)
        shape.opacity = Float(opacity)
        shape.ring = Float(ring)
        shape.blur = Float(blur)
        return shape
    }

    private func drawPointer(_ scene: SceneState, visible: CGRect, magnification: CGFloat, input: any MTLTexture, encoder: any MTLRenderCommandEncoder) {
        let content = geometry.contentRect
        // A zoomed viewport also enlarges what belongs to the content.
        let unit = geometry.scale * magnification
        func place(_ p: CGPoint) -> CGPoint {
            CGPoint(x: content.minX + (p.x / geometry.sourceSize.width - visible.minX) / visible.width * content.width,
                    y: content.minY + (p.y / geometry.sourceSize.height - visible.minY) / visible.height * content.height)
        }
        for ripple in scene.ripples {
            let eased = 1 - pow(1 - ripple.progress, 3), fade = pow(1 - ripple.progress, 1.5)
            let radius = (5 + 23 * eased) * unit * style.pointerSize
            let center = place(ripple.position)
            draw(circle(center, radius: radius, color: style.clickColor, opacity: 0.22 * fade), input, encoder)
            draw(circle(center, radius: radius, color: style.clickColor, opacity: 0.95 * fade, ring: max(1.5, (3.2 - 1.8 * eased) * unit)), input, encoder)
            if ripple.isSecondary {
                draw(circle(center, radius: radius * 0.62, color: style.clickColor, opacity: 0.8 * fade, ring: max(1.5, 1.4 * unit)), input, encoder)
            }
        }
        guard let pointer = scene.pointer, pointer.opacity > 0 else { return }
        let center = place(pointer.position), scale = unit * style.pointerSize * pointer.pressScale
        if style.pointer == .dot {
            draw(circle(CGPoint(x: center.x, y: center.y + 1 * unit), radius: 11 * scale, color: .black, opacity: 0.28 * pointer.opacity, blur: 9 * unit), input, encoder)
            draw(circle(center, radius: 11 * scale, color: .white, opacity: pointer.opacity), input, encoder)
            draw(circle(center, radius: 8.5 * scale, color: style.clickColor, opacity: pointer.opacity), input, encoder)
            return
        }
        guard let cursor = cursors[pointer.cursor] ?? cursors[0] else { return }
        let rect = CGRect(x: center.x - cursor.info.hotX * scale, y: center.y - cursor.info.hotY * scale, width: cursor.info.width * scale, height: cursor.info.height * scale)
        var shape = quad(rect, kind: 1)
        shape.opacity = Float(pointer.opacity)
        draw(shape, cursor.texture, encoder)
    }

    private func drawWebcam(_ layout: WebcamLayout, _ frame: PixelBuffer, _ texture: any MTLTexture, input: any MTLTexture, encoder: any MTLRenderCommandEncoder) {
        let rect = layout.rect(in: geometry.outputPixels), radius = layout.cornerRadius(for: rect), side = min(rect.width, rect.height)
        var shadow = quad(rect.offsetBy(dx: 0, dy: side * 0.03), kind: 0)
        shadow.color = [0, 0, 0, 1]
        shadow.radius = Float(radius)
        shadow.blur = Float(side * 0.16)
        shadow.opacity = 0.35
        draw(shadow, input, encoder)
        var picture = quad(rect, kind: 1)
        picture.radius = Float(radius)
        picture.blur = 1.5
        // Fill the shape and crop the longer side evenly.
        let target = rect.width / rect.height, actual = CGFloat(frame.width) / CGFloat(frame.height)
        let w = min(1, target / actual), h = min(1, actual / target)
        picture.uv = layout.mirrored ? [Float((1 + w) / 2), Float((1 - h) / 2), Float(-w), Float(h)] : [Float((1 - w) / 2), Float((1 - h) / 2), Float(w), Float(h)]
        draw(picture, texture, encoder)
        var border = quad(rect, kind: 0)
        border.color = [1, 1, 1, 1]
        border.radius = Float(radius)
        border.ring = Float(max(2, side * 0.012))
        border.blur = 1.5
        border.opacity = 0.9
        draw(border, input, encoder)
    }

    private func drawKeystroke(_ key: SceneState.Keystroke, input: any MTLTexture, encoder: any MTLRenderCommandEncoder) {
        guard let texture = label(key.label) else { return }
        let size = CGSize(width: texture.width, height: texture.height), canvas = geometry.outputPixels
        let margin = min(canvas.width, canvas.height) * 0.02
        let rect = CGRect(center: CGPoint(x: canvas.width * style.keystrokeX, y: canvas.height * style.keystrokeY), size: size)
            .pushed(inside: CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin))
        // Whole pixels keep the text sharp.
        var shape = quad(CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: size.width, height: size.height), kind: 2)
        shape.opacity = Float(key.opacity)
        draw(shape, texture, encoder)
    }

    /// Finished badges, most recent last.
    private func label(_ text: String) -> (any MTLTexture)? {
        if let hit = labels.last(where: { $0.text == text }) { return hit.texture }
        guard let image = Self.keystrokeBadge(text, height: Self.badgeHeight(canvas: geometry.outputPixels), maxWidth: geometry.outputPixels.width * 0.9),
              let texture = try? Self.texture(image, device: device, mipmapped: false) else { return nil }
        labels.append((text, texture))
        if labels.count > 8 { labels.removeFirst() }
        return texture
    }

    public static func badgeHeight(canvas: CGSize) -> CGFloat { (min(canvas.width, canvas.height) * 0.058).clamped(to: 26...150).rounded() }

    /// Dark rounded plate with light text; also used by the placement preview.
    public static func keystrokeBadge(_ text: String, height: CGFloat, maxWidth: CGFloat) -> CGImage? {
        let font = NSFont.systemFont(ofSize: height * 0.5, weight: .semibold)
        let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: font.pointSize) } ?? font
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        let string = NSAttributedString(string: text, attributes: [.font: rounded, .foregroundColor: NSColor.white, .kern: height * 0.012, .paragraphStyle: style])
        let textSize = string.size()
        let width = min(maxWidth, max(height, ceil(textSize.width) + height * 0.8)).rounded()
        guard let bitmap = try? Bitmap(width: Int(width), height: Int(height), colorSpace: Bitmap.sRGB) else { return nil }
        let context = bitmap.context
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        let plate = CGRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1), radius = height * 0.3
        context.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(RGBAColor(hex: 0x16181D, alpha: 0.88).cgColor)
        context.fillPath()
        context.addPath(CGPath(roundedRect: plate.insetBy(dx: height * 0.012, dy: height * 0.012), cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
        context.setLineWidth(max(1, height * 0.02))
        context.strokePath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let line = min(textSize.width, width - height * 0.6)
        string.draw(with: CGRect(x: (width - line) / 2, y: (height - textSize.height) / 2, width: line + 1, height: textSize.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
        return try? bitmap.makeImage()
    }

    /// Marks a buffer as sRGB with Rec. 709 primaries so the encoder does not convert colours.
    public static func tag(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }
}

public extension PixelBuffer {
    /// Wraps the pixels without copying; the image keeps the buffer alive.
    func makeImage() -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        return image
    }
}
