import CoreGraphics
import Foundation

/// The package's decisions as pure functions, so tests can reach them with `@testable import`.
enum Rules {

    /// The error a set call throws before anything changes when `s` holds a value out of range; nil when it is fine.
    static func check(_ s: EffectsState) -> MediaEffectsError? {
        if case .blur(let strength)? = s.background, !(0...1).contains(strength) { return invalid("blur strength \(strength) is outside 0 to 1") }
        if !(1...4).contains(s.zoom) { return invalid("zoom \(s.zoom) is outside 1 to 4") }
        for (name, strength) in [("lighting", s.lightingStrength), ("filter", s.filterStrength), ("style", s.styleStrength)]
        where !(0...1).contains(strength) {
            return invalid("\(name) strength \(strength) is outside 0 to 1")
        }
        if !(3...17).contains(s.styleLevels) || s.styleLevels % 2 == 0 { return invalid("levels \(s.styleLevels) is not an odd number from 3 to 17") }
        if !(0...4).contains(s.audioMixGain) { return invalid("gain \(s.audioMixGain) is outside 0 to 4") }
        if case .pcm(let rate, let channels)? = s.audioMix, !(8000...192_000).contains(rate) || !(1...8).contains(channels) {
            return invalid("PCM at \(rate) Hz in \(channels) channels is outside 8000 to 192000 Hz or 1 to 8 channels")
        }
        return nil
    }

    /// The video effects on in `s`, in ``Effect`` order.
    static func videoOn(_ s: EffectsState) -> [Effect] {
        [(Effect.background, s.background != nil), (.followFace, s.followFace), (.zoom, s.zoom > 1),
         (.lighting, s.lighting), (.filter, s.filter != nil), (.style, s.style != nil)].filter(\.1).map(\.0)
    }

    /// The centre `1/zoom` of a `width` x `height` frame in pixels; nil at zoom 1.
    static func centreCrop(zoom: Float, width: CGFloat, height: CGFloat) -> CGRect? {
        guard zoom > 1 else { return nil }
        let w = width / CGFloat(zoom), h = height / CGFloat(zoom)
        return CGRect(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h)
    }

    /// An INVALID_VALUE error.
    static func invalid(_ message: String) -> MediaEffectsError { MediaEffectsError(code: .invalidValue, message: message) }

    /// An AUDIO_LOAD_FAILED error.
    static func audioLoadFailed(_ message: String) -> MediaEffectsError { MediaEffectsError(code: .audioLoadFailed, message: message) }
}

/// The eased follow-face crop: it moves at most 1.5% of the frame a frame toward the face, zooms in at most `maxZoom` times,
/// holds 1.5 s after the face is lost, then eases back to the full frame.
struct Framer {
    private var cx: CGFloat = 0.5, cy: CGFloat = 0.5, s: CGFloat = 1
    private var lastFaceAt: TimeInterval = -.infinity

    /// The next crop in pixels toward `face` (fractions of the frame, in the frame's own orientation), or nil when it is the whole frame.
    mutating func next(_ face: CGRect?, width w: Int, height h: Int, maxZoom: CGFloat, now: TimeInterval) -> CGRect? {
        var (tcx, tcy, ts, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0.5, 0.5, 1, 0.25)
        if let face {
            lastFaceAt = now
            tcx = abs(face.midX - cx) < 0.04 ? cx : face.midX
            tcy = abs(face.midY - cy) < 0.04 ? cy : face.midY
            ts = min(max(3.2 * max(face.width, face.height), 1 / maxZoom), 1)
            alpha = 0.12
        } else if now - lastFaceAt < 1.5 {
            (tcx, tcy, ts) = (cx, cy, s)
        }
        let step = { (d: CGFloat) in min(max(alpha * d, -0.015), 0.015) }
        cx += step(tcx - cx)
        cy += step(tcy - cy)
        s += step(ts - s)
        if abs(1 - s) < 1e-3 && ts >= 1 {
            (cx, cy, s) = (0.5, 0.5, 1)
            return nil
        }
        let half = s / 2
        cx = min(max(cx, half), 1 - half)
        cy = min(max(cy, half), 1 - half)
        let cw = max(Int(s * CGFloat(w)) & ~1, 2), ch = max(Int(s * CGFloat(h)) & ~1, 2)
        if cw >= w - 4 && ch >= h - 4 { return nil }
        let left = min(max(Int((cx - half) * CGFloat(w)) & ~1, 0), w - cw)
        let top = min(max(Int((cy - half) * CGFloat(h)) & ~1, 0), h - ch)
        return CGRect(x: left, y: top, width: cw, height: ch)
    }
}
