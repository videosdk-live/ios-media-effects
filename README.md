# VideoSDKMediaEffects

Video and audio effects for your camera and mic: a virtual background, follow face, zoom, low-light correction, colour filters and styles, and music mixed into the mic. One call per effect, before or after the join.

The package takes frames in and gives frames back. It imports only Apple frameworks (Core Image, Vision, Metal, AVFoundation) and has no dependency on the VideoSDK SDK; you connect the two with the SDK's processors.

## Requirements

- VideoSDK iOS SDK (`VideoSDKRTC`) **5.0.0-beta.1 or later**. Earlier versions don't have the SDK calls this package uses.
- iOS 15 or later.

## Install

Swift Package Manager. In Xcode: **File > Add Package Dependencies…**, enter `https://github.com/videosdk-live/ios-media-effects.git` and pick the exact version `1.0.0-beta.3`. It does not bring in `VideoSDKRTC`; add the SDK as you already do.

In a `Package.swift`:

```swift
.package(url: "https://github.com/videosdk-live/ios-media-effects.git", exact: "1.0.0-beta.3")
// target dependency:
.product(name: "VideoSDKMediaEffects", package: "ios-media-effects")
```

## Connect it to the SDK

A React Native or Flutter app needs none of this: the VideoSDK SDK there wires the package itself.

One processor object hands the camera's frames and the mic's 10 ms buffers to the package:

```swift
import VideoSDKRTC
import VideoSDKMediaEffects

final class Effects: VideoFrameProcessor, AudioFrameProcessor {
    func process(_ frame: any VideoFrame) -> (any VideoFrame)? { MediaEffects.processVideo(frame.pixelBuffer); return frame }
    func process(_ frame: AudioFrame) -> AudioFrame { MediaEffects.processAudio(frame.buffer); return frame }
}
let effects = Effects()
```

Set the camera processor once, before or after the join:

```swift
try await VideoSDK.me.setVideoProcessor(effects)
```

The mic processor lets the package add the mix to each 10 ms of the mic. Set it only once `setAudioMix` with a mix has succeeded, and remove it when the mix goes to `nil`: while a mic processor is set, the mic runs without the hardware echo canceller, so keep it for as long as a mix plays and no longer.

```swift
try await MediaEffects.setAudioMix(.file(songURL, loop: true), gain: 0.4)
try await VideoSDK.me.setAudioProcessor(effects)

try await MediaEffects.setAudioMix(nil)
try await VideoSDK.me.setAudioProcessor(nil)
```

Both processors stay set across camera switches, the camera or mic going off and on, and calls. The others in the call see the effects; on `VideoSDKRTC` 5.0.0-beta.1 your own self-view still shows the raw camera. With no effect on, `processVideo` leaves the frame untouched and `processAudio` returns at once.

## Use

```swift
try await MediaEffects.setBackground(.blur(strength: 0.6))
try await MediaEffects.setBackground(.image(URL(string: "https://example.com/beach.jpg")!))
try await MediaEffects.setFollowFace(true)
try await MediaEffects.setZoom(2)
try await MediaEffects.setLighting(true)
try await MediaEffects.setFilter(.warm, strength: 0.8)
try await MediaEffects.setStyle(.posterize, levels: 5)
// Or push your own PCM into the mix, with the mic processor set as above:
let input = try await MediaEffects.setAudioMix(.pcm(sampleRate: 48_000, channels: 1))
input?.push(pcmBuffer)

let errorsSubscription = MediaEffects.errors.sink { event in   // keep it; releasing it stops listening
    print("\(event.effect) stopped: \(event.error.code.rawValue)")
}

let state = MediaEffects.effects                  // restore your toggles from this
await MediaEffects.reset()                        // everything off
```

`nil` turns an effect off. A failed set call throws `MediaEffectsError` with a code: `UNSUPPORTED`, `INVALID_VALUE`, `IMAGE_LOAD_FAILED` or `AUDIO_LOAD_FAILED`. An effect that stops after its call returned, such as a mix file that can no longer be decoded, reads as off in `MediaEffects.effects` and arrives on `MediaEffects.errors`; `MediaEffects.effectsPublisher` follows every change.

The mix is decoded and resampled by the package: a file with AVAudioFile, about a second ahead, and both a file and pushed PCM converted to the mic's sample rate and channels, scaled by the gain and added with clipping.

Both the SDK and this package declare a `PCMInput` protocol. Where your code names the type, write `VideoSDKMediaEffects.PCMInput` or `VideoSDKRTC.PCMInput`.
