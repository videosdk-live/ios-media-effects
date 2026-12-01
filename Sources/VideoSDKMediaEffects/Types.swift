import AVFoundation
import Foundation
import UIKit

/// One effect, as ``EffectsEvent/Error`` names the one that stopped.
public enum Effect: String, Hashable, Sendable, CaseIterable {

    /// The virtual background, from ``MediaEffects/setBackground(_:)``.
    case background

    /// Keeping your face in the centre, from ``MediaEffects/setFollowFace(_:)``.
    case followFace

    /// The fixed zoom, from ``MediaEffects/setZoom(_:)``.
    case zoom

    /// Low-light correction, from ``MediaEffects/setLighting(_:strength:)``.
    case lighting

    /// The colour grade, from ``MediaEffects/setFilter(_:strength:)``.
    case filter

    /// The look for the whole picture, from ``MediaEffects/setStyle(_:strength:levels:)``.
    case style

    /// Mixing music or a sound into the mic, from ``MediaEffects/setAudioMix(_:gain:)``.
    case audioMix
}

/// What ``MediaEffects/setBackground(_:)`` puts behind you.
public enum VirtualBackground: Hashable, Sendable {

    /// Your own background, blurred with a Gaussian blur. `strength` runs from 0 to 1: `1` is a
    /// sigma of 1/30 of the frame's height, 24 pixels at 720p, so the same value looks the same at
    /// every resolution; `0.6`, the default.
    case blur(strength: Float = 0.6)

    /// An image, scaled to fill the frame and centred: an `https` URL, downloaded once and
    /// cached, or a file URL.
    case image(URL)

    /// One solid colour.
    case color(UIColor)
}

/// The colour grade ``MediaEffects/setFilter(_:strength:)`` applies.
public enum Filter: String, Hashable, Sendable, CaseIterable {

    /// A warm colour look.
    case warm

    /// A cool colour look.
    case cool

    /// A monochrome look.
    case mono
}

/// The look ``MediaEffects/setStyle(_:strength:levels:)`` gives the whole picture.
public enum Style: String, Hashable, Sendable, CaseIterable {

    /// A vivid look, with stronger colours.
    case vivid

    /// A poster look: each colour is cut to the `levels` steps passed to
    /// ``MediaEffects/setStyle(_:strength:levels:)``.
    case posterize
}

/// What ``MediaEffects/setAudioMix(_:gain:)`` mixes into your mic.
public enum AudioMix: Hashable, Sendable {

    /// A local audio file, decoded on the device; `loop` starts it over at the end, `false` by
    /// default.
    case file(URL, loop: Bool = false)

    /// PCM the app pushes through the ``PCMInput`` that ``MediaEffects/setAudioMix(_:gain:)``
    /// returns: `sampleRate` from 8000 to 192000 Hz, `48000` by default, and `channels` from 1 to
    /// 8, `1`, mono, by default.
    case pcm(sampleRate: Double = 48_000, channels: Int = 1)
}

/// Every setting as last set, from ``MediaEffects/getEffects()``.
public struct EffectsState: Hashable, Sendable {

    /// The background; `nil` when off.
    public internal(set) var background: VirtualBackground?

    /// Whether follow face is on.
    public internal(set) var followFace: Bool = false

    /// The fixed zoom factor; `1` when off.
    public internal(set) var zoom: Float = 1

    /// Whether low-light correction is on.
    public internal(set) var lighting: Bool = false

    /// How much low-light correction, from 0 to 1.
    public internal(set) var lightingStrength: Float = 1

    /// The colour grade; `nil` when off.
    public internal(set) var filter: Filter?

    /// How much of the colour grade, from 0 to 1.
    public internal(set) var filterStrength: Float = 1

    /// The look; `nil` when off.
    public internal(set) var style: Style?

    /// How much of the look, from 0 to 1.
    public internal(set) var styleStrength: Float = 1

    /// The steps each colour is cut to for ``Style/posterize``.
    public internal(set) var styleLevels: Int = 5

    /// What is mixed into the mic; `nil` when nothing is.
    public internal(set) var audioMix: AudioMix?

    /// The gain of ``audioMix``, from 0 to 4.
    public internal(set) var audioMixGain: Float = 1
}

/// Names one ``EffectsEvent`` for ``MediaEffects/on(_:_:)``, such as ``EffectsEvent/error``.
public struct EffectsEventKey<Event>: Hashable, Sendable {
    let name: String
    init(_ name: String) { self.name = name }
}

/// The events ``MediaEffects/on(_:_:)`` hands its handler, and the keys that name them.
public enum EffectsEvent {

    /// An effect stopped after its set call returned, such as the audio mix when its file can no
    /// longer be decoded; the rest keep running.
    public struct Error: Sendable {

        /// The effect that stopped.
        public let effect: Effect

        /// Why, with a code to switch on.
        public let error: MediaEffectsError
    }

    /// Names ``EffectsEvent/Error``: `MediaEffects.on(EffectsEvent.error) { event in }`.
    public static let error = EffectsEventKey<Error>("error")
}

/// A media-effects call that failed, with the same shape as the SDK's errors: a code to switch
/// on, a message for logs, and whether a retry can succeed.
public struct MediaEffectsError: Error, Hashable, Sendable {

    /// What to switch on. New codes can be added, so keep a `default`.
    public let code: Code

    /// For logs and support; the wording changes between releases.
    public let message: String

    /// The same call may succeed later.
    public let isRetriable: Bool

    /// Creates an error; each argument sets the property of the same name, and `isRetriable`
    /// defaults to `false`. The package throws and reports these, so an app seldom makes one.
    public init(code: Code, message: String, isRetriable: Bool = false) {
        self.code = code
        self.message = message
        self.isRetriable = isRetriable
    }

    /// The codes ``MediaEffectsError/code`` takes.
    public struct Code: RawRepresentable, Hashable, Sendable {

        /// The wire name, such as `"UNSUPPORTED"`, the same on Android.
        public let rawValue: String

        /// Wraps a wire name; the package's own codes are the constants below.
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The effect cannot run on this device: a model it needs did not load.
        public static let unsupported = Code(rawValue: "UNSUPPORTED")

        /// The background image could not be downloaded or decoded; the current background stays.
        public static let imageLoadFailed = Code(rawValue: "IMAGE_LOAD_FAILED")

        /// The audio file for ``MediaEffects/setAudioMix(_:gain:)`` could not be read, at the call
        /// or later while it plays.
        public static let audioLoadFailed = Code(rawValue: "AUDIO_LOAD_FAILED")

        /// A value is out of its range, such as a zoom above 4; nothing changed.
        public static let invalidValue = Code(rawValue: "INVALID_VALUE")
    }
}

/// One handler added with ``MediaEffects/on(_:_:)``. Dropping it does not stop the handler;
/// ``remove()`` does.
public final class EffectsListener: Sendable {
    let id: UUID

    /// A handle on the handler registered under `id`.
    init(id: UUID) { self.id = id }

    /// Stops this listener. Idempotent.
    public func remove() {
        Engine.shared.removeListener(id)
    }
}

/// Where the app pushes PCM for an ``AudioMix/pcm(sampleRate:channels:)`` mix, returned by
/// ``MediaEffects/setAudioMix(_:gain:)``. The package buffers up to two seconds and mixes it into
/// the mic as ``MediaEffects/processAudio(_:)`` asks for it; older audio is dropped first.
public protocol PCMInput: AnyObject, Sendable {
    /// Queues `buffer` for the mix: Int16 or Float32, interleaved or not, at the sample rate and
    /// channel count the mix was set with.
    func push(_ buffer: AVAudioPCMBuffer)

    /// Marks the end of a feed: what is queued still plays, then the mix is silent until the next push.
    func flush()
}
