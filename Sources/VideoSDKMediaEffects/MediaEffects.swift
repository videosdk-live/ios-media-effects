import AVFoundation
import CoreVideo
import Foundation

/// Video and audio effects for your camera and mic, one call per effect, from the media-effects
/// package (`VideoSDKMediaEffects`). The package takes frames in and gives frames back: it has no
/// dependency on the VideoSDK SDK. Hand it the camera frames through the SDK's camera processor,
/// and the mic through the SDK's mic processor only while a mix plays, since a mic processor
/// runs the mic without the hardware echo canceller:
///
/// ```swift
/// try await VideoSDK.me.setVideoProcessor(.camera) { MediaEffects.processVideo($0) }
/// // after setAudioMix(mix) succeeds; remove it with setAudioProcessor(.microphone, nil) after setAudioMix(nil)
/// try await VideoSDK.me.setAudioProcessor(.microphone) { frame in MediaEffects.processAudio(frame.buffer); return frame }
/// ```
///
/// Each set call changes only its own effect and works before a join as well as in a room, so the
/// pre-call preview shows it. An effect stays on until you turn it off or call ``reset()``: the
/// package keeps it across camera switches, the camera or mic going off and on, and calls, for as
/// long as the processors stay set.
///
/// The set calls are `async` because they wait for an image or a file; none of them sends anything
/// to a server. ``getEffects()``, ``on(_:_:)``, ``processVideo(_:)`` and ``processAudio(_:)`` are
/// plain calls.
public enum MediaEffects {

    /// Replaces or blurs what is behind you; another background replaces it, and `nil` turns it
    /// off.
    ///
    /// Returns once the background can run: an image is downloaded and decoded. Until the first
    /// person mask is ready, a fully blurred frame is sent, never your real room. A change from one
    /// background to another keeps the segmentation running.
    ///
    /// - Parameter background: A blur, an image or a colour; `nil` turns the background off.
    /// - Throws: ``MediaEffectsError/Code/imageLoadFailed`` when the image cannot be read, and the
    ///   current background stays; ``MediaEffectsError/Code/invalidValue`` for a blur strength
    ///   outside 0 to 1.
    public static func setBackground(_ background: VirtualBackground?) async throws(MediaEffectsError) {
        try await Engine.shared.serial { engine throws(MediaEffectsError) in
            var wanted = engine.state
            wanted.background = background
            if let error = Rules.check(wanted) { throw error }
            if case .image(let url)? = background { try await engine.camera.load(url) }
            try engine.commit(wanted)
        }
    }

    /// Crops and zooms to keep your face in the centre, using the package's own face detector.
    ///
    /// It zooms in up to 2 times, or up to the ``setZoom(_:)`` factor when that is higher. With
    /// no face in view it eases back to the full frame.
    ///
    /// - Parameter enabled: `true` turns it on; `false` returns to the full frame.
    public static func setFollowFace(_ enabled: Bool) async throws(MediaEffectsError) {
        try await Engine.shared.change { $0.followFace = enabled }
    }

    /// Zooms into the centre of the picture by a fixed factor.
    ///
    /// - Parameter factor: From 1 to 4; `1` turns the zoom off.
    /// - Throws: ``MediaEffectsError/Code/invalidValue`` for a factor outside 1 to 4.
    public static func setZoom(_ factor: Float) async throws(MediaEffectsError) {
        try await Engine.shared.change { $0.zoom = factor }
    }

    /// Corrects low light: brightens the dark parts of the picture and leaves the bright parts
    /// alone.
    ///
    /// - Parameters:
    ///   - enabled: `true` turns it on.
    ///   - strength: How much, from 0 to 1; `1`, the default, is full.
    /// - Throws: ``MediaEffectsError/Code/invalidValue`` for a strength outside 0 to 1.
    public static func setLighting(_ enabled: Bool, strength: Float = 1) async throws(MediaEffectsError) {
        try await Engine.shared.change {
            $0.lighting = enabled
            $0.lightingStrength = strength
        }
    }

    /// Grades the colours of the picture; another filter replaces it, and `nil` turns it off.
    ///
    /// - Parameters:
    ///   - filter: The colour look; `nil` turns the filter off.
    ///   - strength: How much of the look, from 0 to 1; `1`, the default, is full.
    /// - Throws: ``MediaEffectsError/Code/invalidValue`` for a strength outside 0 to 1.
    public static func setFilter(_ filter: Filter?, strength: Float = 1) async throws(MediaEffectsError) {
        try await Engine.shared.change {
            $0.filter = filter
            $0.filterStrength = strength
        }
    }

    /// Gives the whole picture a look; another style replaces it, and `nil` turns it off.
    ///
    /// - Parameters:
    ///   - style: The look; `nil` turns the style off.
    ///   - strength: How much of the look, from 0 to 1; `1`, the default, is full.
    ///   - levels: How many steps each colour is cut to, for ``Style/posterize`` only: an odd
    ///     number from 3 to 17; `5`, the default.
    /// - Throws: ``MediaEffectsError/Code/invalidValue`` for a strength or a level count out of
    ///   range.
    public static func setStyle(_ style: Style?, strength: Float = 1, levels: Int = 5) async throws(MediaEffectsError) {
        try await Engine.shared.change {
            $0.style = style
            $0.styleStrength = strength
            $0.styleLevels = levels
        }
    }

    /// Mixes music or a sound into your mic, so others hear both as one stream; another mix
    /// replaces it, and `nil` stops it.
    ///
    /// The package mixes it in ``processAudio(_:)``: a file is decoded with AVAudioFile about a
    /// second ahead, and both a file and pushed PCM are converted to the mic's sample rate and
    /// channels, scaled by `gain` and added with clipping. A file that fails to decode later stops
    /// the mix and arrives as ``EffectsEvent/error`` with ``Effect/audioMix``.
    ///
    /// - Parameters:
    ///   - mix: A file, or PCM you push; `nil` stops the mix.
    ///   - gain: From 0 to 4; `1`, the default, plays the mix as it is.
    /// - Returns: Where to push PCM, for ``AudioMix/pcm(sampleRate:channels:)``; `nil` for a file
    ///   or when stopping.
    /// - Throws: ``MediaEffectsError/Code/audioLoadFailed`` for a file that is not local, cannot be
    ///   opened or has no audio, and the current mix stays; ``MediaEffectsError/Code/invalidValue``
    ///   for a gain outside 0 to 4, or PCM outside 8000 to 192000 Hz or 1 to 8 channels.
    @discardableResult
    public static func setAudioMix(_ mix: AudioMix?, gain: Float = 1) async throws(MediaEffectsError) -> (any PCMInput)? {
        try await Engine.shared.serial { engine throws(MediaEffectsError) in
            var wanted = engine.state
            wanted.audioMix = mix
            wanted.audioMixGain = gain
            return try engine.commitMix(wanted)
        }
    }

    /// Returns every setting as last set, to restore your toggles after a rotation or when a
    /// screen opens again. Local and free to read.
    ///
    /// - Returns: What is on now.
    public static func getEffects() -> EffectsState {
        Engine.shared.state
    }

    /// Listens for one ``EffectsEvent``, such as an effect that stopped after its call returned:
    /// `MediaEffects.on(EffectsEvent.error) { event in }`.
    ///
    /// It stays until you remove it, so remove it when its screen goes.
    ///
    /// - Parameters:
    ///   - key: The event, such as ``EffectsEvent/error``.
    ///   - handler: Called with each event, on the main actor.
    /// - Returns: The registration; its `remove()` stops it.
    @discardableResult
    public static func on<E>(_ key: EffectsEventKey<E>, _ handler: @escaping @MainActor (E) -> Void) -> EffectsListener {
        Engine.shared.addListener(key, handler)
    }

    /// Turns every effect off and stops the mix; the next set call starts from nothing. The SDK's
    /// processors stay set and pass frames through untouched. Never throws.
    public static func reset() async {
        _ = await Engine.shared.enqueue { engine in engine.reset() }.value
    }

    /// Applies the video effects that are on to one camera frame and returns the frame to send;
    /// returns `frame` itself at once when none is on. Call it from the SDK's camera processor, on
    /// the capture queue, one frame at a time.
    ///
    /// - Parameter frame: A camera frame, 32BGRA as the SDK hands it.
    /// - Returns: A new 32BGRA buffer of the same size with the effects drawn, or `frame` itself.
    public static func processVideo(_ frame: CVPixelBuffer) -> CVPixelBuffer {
        Engine.shared.camera.process(frame)
    }

    /// Adds the audio mix to one mic buffer, in place; returns at once with no mix, or when nothing
    /// is queued yet. Call it from the SDK's mic processor, on the audio thread; set that processor
    /// only while a mix plays, as it turns the hardware echo canceller off.
    ///
    /// - Parameter buffer: The mic samples, Int16 or Float32, interleaved or not, at any rate and
    ///   channel count; the mix is converted to match.
    public static func processAudio(_ buffer: AVAudioPCMBuffer) {
        Engine.shared.mixer.mix(into: buffer)
    }
}

