import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal
import UIKit
import Vision

/// The video effects: follow face or zoom, lighting, the background, the filter and the style, run with Core Image and Vision
/// on each camera frame, with each frame reading the settings fresh. The capture queue is its only caller.
final class CameraEffects: @unchecked Sendable {
    private static let context: CIContext = {
        guard let device = MTLCreateSystemDefaultDevice() else { return CIContext() }
        return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }()
    private let lock = NSLock()
    private var settings = EffectsState()
    private var images: [URL: CIImage] = [:]
    private var face: (box: CGRect, at: TimeInterval)?
    private var detecting = false
    private var framer = Framer()
    private var lastDetect: TimeInterval = 0
    private var mask: CIImage?
    private var segmentation: VNGeneratePersonSegmentationRequest?
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let detector = DispatchQueue(label: "live.videosdk.effects.face", qos: .utility)
    private let output = BufferPool()
    private let small = BufferPool()

    /// Gives the frames the settings to use from the next frame on.
    func update(_ s: EffectsState) {
        lock.withLock { settings = s }
    }

    /// Downloads and decodes `url` upright once, for an image background; IMAGE_LOAD_FAILED when it cannot.
    func load(_ url: URL) async throws(MediaEffectsError) {
        if lock.withLock({ images[url] }) != nil { return }
        let data: Data? = await withCheckedContinuation { done in
            URLSession.shared.dataTask(with: url) { data, _, _ in done.resume(returning: data) }.resume()
        }
        guard let decoded = data.flatMap({ CIImage(data: $0, options: [.applyOrientationProperty: true]) }),
              let image = Self.context.createCGImage(decoded, from: decoded.extent) else {
            throw MediaEffectsError(code: .imageLoadFailed, message: "\(url.lastPathComponent) could not be downloaded or decoded")
        }
        lock.withLock { images[url] = CIImage(cgImage: image) }
    }

    /// Runs the effects that are on over `frame`; `frame` itself when none is, or when it cannot render.
    func process(_ frame: CVPixelBuffer) -> CVPixelBuffer {
        let s = lock.withLock { settings }
        if !s.followFace { framer = Framer() }
        if Rules.videoOn(s).isEmpty { return frame }
        return effects(s, frame) ?? frame
    }

    /// `frame` with the effects in `s` rendered into a pooled buffer, in the package's order.
    private func effects(_ s: EffectsState, _ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let full = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        let crop = s.followFace ? follow(frame, full, maxZoom: max(2, s.zoom)) : Rules.centreCrop(zoom: s.zoom, width: full.width, height: full.height)
        let zoomed = { (image: CIImage) in crop.map { Self.zoom(image, to: $0, full) } ?? image }
        var image = zoomed(CIImage(cvPixelBuffer: frame))
        if s.lighting {
            let light = CIFilter.highlightShadowAdjust()
            light.inputImage = image
            light.shadowAmount = s.lightingStrength
            image = light.outputImage ?? image
        }
        if let background = s.background {
            let mask = personMask(frame).map { zoomed($0.transformed(by: CGAffineTransform(scaleX: full.width / $0.extent.width, y: full.height / $0.extent.height))) }
            image = place(image, full, on: background, mask: mask)
        }
        if let filter = s.filter { image = Self.mix(image, Self.grade(image, filter), s.filterStrength) }
        if let style = s.style { image = Self.mix(image, Self.look(image, style, s.styleLevels), s.styleStrength) }
        guard let buffer = output.buffer(full.size) else { return nil }
        Self.context.render(image.cropped(to: full), to: buffer)
        return buffer
    }

    /// Queues a face detection at most every 100 ms while none runs, and returns the eased crop toward the face last seen.
    private func follow(_ frame: CVPixelBuffer, _ full: CGRect, maxZoom: Float) -> CGRect? {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDetect >= 0.1, lock.withLock({ defer { detecting = true }; return !detecting }) {
            lastDetect = now
            let scale = min(1, 320 / full.width)
            if let copy = small.buffer(CGSize(width: (full.width * scale).rounded(), height: (full.height * scale).rounded())) {
                Self.context.render(CIImage(cvPixelBuffer: frame).transformed(by: CGAffineTransform(scaleX: scale, y: scale)), to: copy)
                detector.async { [self] in detect(copy) }
            } else {
                lock.withLock { detecting = false }
            }
        }
        let seen = lock.withLock { face.flatMap { now - $0.at <= 1.5 ? $0.box : nil } }
        return framer.next(seen, width: Int(full.width), height: Int(full.height), maxZoom: CGFloat(maxZoom), now: now)
    }

    /// One detection on the detector queue: keeps the largest face, in Vision's bottom-left fractions as Core Image draws.
    private func detect(_ copy: CVPixelBuffer) {
        try? VNImageRequestHandler(cvPixelBuffer: copy, orientation: .up).perform([faceRequest])
        let box = faceRequest.results?.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
        lock.withLock {
            if let box { face = (box, ProcessInfo.processInfo.systemUptime) }
            detecting = false
        }
    }

    /// The person mask of `frame`, or the last one when this frame's fails; one request reused, as Vision smooths the mask over a stream.
    private func personMask(_ frame: CVPixelBuffer) -> CIImage? {
        let request = segmentation ?? {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            segmentation = request
            return request
        }()
        if (try? VNImageRequestHandler(cvPixelBuffer: frame, options: [:]).perform([request])) != nil,
           let result = request.results?.first, CVPixelBufferGetWidth(result.pixelBuffer) > 0 {
            mask = CIImage(cvPixelBuffer: result.pixelBuffer)
        }
        return mask
    }

    /// The person in `image` over `background`; all of `image` blurred until the first mask is ready, so the room never shows.
    private func place(_ image: CIImage, _ full: CGRect, on background: VirtualBackground, mask: CIImage?) -> CIImage {
        let sigma = full.height / 30
        guard let mask else { return Self.blur(image, sigma, full) }
        let backdrop: CIImage
        switch background {
        case .blur(let strength): backdrop = Self.blur(image, sigma * CGFloat(strength), full)
        case .image(let url): backdrop = lock.withLock { images[url] }.map { Self.fill($0, full) } ?? Self.blur(image, sigma, full)
        case .color(let color): backdrop = CIImage(color: CIColor(color: color)).cropped(to: full)
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = backdrop
        blend.maskImage = mask
        return blend.outputImage ?? image
    }

    /// `image` blurred by `sigma`, clamped first so the blur samples no black past the edge.
    private static func blur(_ image: CIImage, _ sigma: CGFloat, _ full: CGRect) -> CIImage {
        image.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: full)
    }

    /// `image` scaled to fill `full` and centred.
    private static func fill(_ image: CIImage, _ full: CGRect) -> CIImage {
        let scale = max(full.width / image.extent.width, full.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return scaled.transformed(by: CGAffineTransform(translationX: full.midX - scaled.extent.midX, y: full.midY - scaled.extent.midY)).cropped(to: full)
    }

    /// `image` cropped to `crop` and scaled back up to `full`.
    private static func zoom(_ image: CIImage, to crop: CGRect, _ full: CGRect) -> CIImage {
        image.cropped(to: crop).clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: full.width / crop.width, y: full.height / crop.height))
            .cropped(to: full)
    }

    /// `image` in the colours of `filter`: a monochrome look, or a warm or cool white balance with a little contrast.
    private static func grade(_ image: CIImage, _ filter: Filter) -> CIImage {
        switch filter {
        case .mono:
            let mono = CIFilter.photoEffectMono()
            mono.inputImage = image
            return mono.outputImage ?? image
        case .warm, .cool:
            let temperature = CIFilter.temperatureAndTint()
            temperature.inputImage = image
            temperature.neutral = CIVector(x: 6500, y: 0)
            temperature.targetNeutral = CIVector(x: filter == .warm ? 5000 : 8500, y: 0)
            let contrast = CIFilter.colorControls()
            contrast.inputImage = temperature.outputImage
            contrast.contrast = 1.08
            return contrast.outputImage ?? image
        }
    }

    /// `image` with the look of `style`: posterize cuts each colour to `levels` steps, vivid strengthens the colours.
    private static func look(_ image: CIImage, _ style: Style, _ levels: Int) -> CIImage {
        switch style {
        case .posterize:
            let poster = CIFilter.colorPosterize()
            poster.inputImage = image
            poster.levels = Float(levels)
            return poster.outputImage ?? image
        case .vivid:
            let vivid = CIFilter.colorControls()
            vivid.inputImage = image
            vivid.saturation = 1.5
            vivid.contrast = 1.1
            return vivid.outputImage ?? image
        }
    }

    /// `look` over `image` at `strength`, from 0, none of it, to 1, all of it.
    private static func mix(_ image: CIImage, _ look: CIImage, _ strength: Float) -> CIImage {
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = image
        mix.targetImage = look
        mix.time = strength
        return mix.outputImage ?? look
    }
}

/// A pool of 32BGRA buffers of one size, rebuilt when the size changes: a fresh buffer per frame costs more than the effects.
final class BufferPool {
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    /// A buffer of `size` from the pool, or nil when none can be made.
    func buffer(_ size: CGSize) -> CVPixelBuffer? {
        if pool == nil || self.size != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created) == kCVReturnSuccess else { return nil }
            pool = created
            self.size = size
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }
}
