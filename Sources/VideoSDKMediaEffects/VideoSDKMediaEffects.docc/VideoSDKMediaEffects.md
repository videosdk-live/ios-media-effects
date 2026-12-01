# ``VideoSDKMediaEffects``

Video and audio effects for your camera and mic, one call per effect. The package takes frames in and gives frames back, with no dependency on the VideoSDK SDK.

## Overview

Connect the camera to the package once with the SDK's camera processor, then call ``MediaEffects`` before or after the join:

```swift
try await VideoSDK.me.setVideoProcessor(.camera) { MediaEffects.processVideo($0) }
```

Set the SDK's mic processor only after ``MediaEffects/setAudioMix(_:gain:)`` with a mix succeeds, and remove it when the mix goes to `nil`. While a mic processor is set the mic runs without the hardware echo canceller, so a video effect should never cost it:

```swift
try await MediaEffects.setAudioMix(.file(songURL, loop: true), gain: 0.4)
try await VideoSDK.me.setAudioProcessor(.microphone) { frame in MediaEffects.processAudio(frame.buffer); return frame }
// later
try await MediaEffects.setAudioMix(nil)
try await VideoSDK.me.setAudioProcessor(.microphone, nil)
```

``MediaEffects/processVideo(_:)`` applies the video effects that are on to each camera frame, and ``MediaEffects/processAudio(_:)`` adds the ``AudioMix`` to each mic buffer. Each set call changes only its own effect, and every effect stays on across a camera switch, off and on, and the next room, until ``MediaEffects/reset()``.

## Topics

### Essentials

- ``MediaEffects``
- ``Effect``

### Video

- ``VirtualBackground``
- ``Filter``
- ``Style``

### Audio

- ``AudioMix``
- ``PCMInput``

### State, events and errors

- ``EffectsState``
- ``EffectsEvent``
- ``EffectsEventKey``
- ``EffectsListener``
- ``MediaEffectsError``
