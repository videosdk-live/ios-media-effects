import AVFoundation
import Foundation

/// The audio mix: a file decoded ahead of time, or PCM the app pushes, kept as Float32 interleaved samples in a ring, then
/// converted to each mic buffer's rate and channels and summed into it with the gain, clipped.
final class AudioMixer: @unchecked Sendable {
    private let lock = NSLock()
    private var source: MixSource?
    private var gain: Float = 1
    private var converter: AVAudioConverter?
    private var converterTarget: AVAudioFormat?
    private var pulled: AVAudioPCMBuffer?
    private var converted: AVAudioPCMBuffer?

    /// Plays `source` from the next mic buffer on at `gain`; `nil` stops the mix. The old source stops decoding.
    func play(_ source: MixSource?, gain: Float) {
        let old = lock.withLock { () -> MixSource? in
            defer {
                self.source = source
                self.gain = gain
                converter = nil
                converterTarget = nil
            }
            return self.source
        }
        if old !== source { old?.stop() }
    }

    /// Stops `source` when it is still the one playing, after it failed mid-stream; `true` when it was.
    func stop(ifPlaying source: MixSource) -> Bool {
        let playing = lock.withLock { () -> Bool in
            guard self.source === source else { return false }
            self.source = nil
            return true
        }
        source.stop()
        return playing
    }

    /// Adds the mix to `buffer` in place; returns at once with no mix or nothing queued.
    func mix(into buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let source, buffer.frameLength > 0 else { return }
        let target = buffer.format
        let frames = buffer.frameLength
        let mixFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target.sampleRate,
                                      channels: target.channelCount, interleaved: true)
        guard let mixFormat, let out = scratch(&converted, mixFormat, frames, exact: true) else { return }
        out.frameLength = 0
        if source.format.sampleRate == mixFormat.sampleRate && source.format.channelCount == mixFormat.channelCount {
            out.frameLength = source.ring.read(into: out.floatChannelData![0], frames: Int(frames))
        } else {
            convert(from: source, into: out, frames: frames)
        }
        source.decodeAheadIfLow()
        guard out.frameLength > 0 else { return }
        Self.sum(out, into: buffer, gain: gain)
    }

    /// Fills `out` with up to `frames` of `source` resampled and remixed to `out`'s format through a converter kept per format.
    private func convert(from source: MixSource, into out: AVAudioPCMBuffer, frames: AVAudioFrameCount) {
        if converter == nil || converterTarget != out.format {
            converter = AVAudioConverter(from: source.format, to: out.format)
            converter?.downmix = true
            converterTarget = out.format
        }
        guard let converter else { return }
        let ratio = source.format.sampleRate / out.format.sampleRate
        let wanted = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 16
        guard let input = scratch(&pulled, source.format, wanted) else { return }
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { count, status in
            input.frameLength = source.ring.read(into: input.floatChannelData![0], frames: Int(min(count, input.frameCapacity)))
            status.pointee = input.frameLength > 0 ? .haveData : .noDataNow
            return input
        }
    }

    /// A reused buffer of `format` holding at least `frames`, or exactly `frames` when `exact`: a converter fills its
    /// output to capacity, so the mix output must not take more than the mic buffer uses. Rebuilt when either changes.
    private func scratch(_ slot: inout AVAudioPCMBuffer?, _ format: AVAudioFormat, _ frames: AVAudioFrameCount,
                         exact: Bool = false) -> AVAudioPCMBuffer? {
        if let buffer = slot, buffer.format == format, exact ? buffer.frameCapacity == frames : buffer.frameCapacity >= frames {
            return buffer
        }
        slot = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        return slot
    }

    /// Adds `mix`, Float32 interleaved in `buffer`'s rate and channels, to `buffer` at `gain`, clipped to full scale.
    static func sum(_ mix: AVAudioPCMBuffer, into buffer: AVAudioPCMBuffer, gain: Float) {
        let frames = Int(min(mix.frameLength, buffer.frameLength))
        let channels = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        let source = mix.floatChannelData![0]
        if let data = buffer.int16ChannelData {
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let added = source[frame * channels + channel] * gain * 32767
                    let slot = interleaved ? data[0] + frame * channels + channel : data[channel] + frame
                    slot.pointee = Int16(max(-32768, min(32767, Float(slot.pointee) + added)))
                }
            }
        } else if let data = buffer.floatChannelData {
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let slot = interleaved ? data[0] + frame * channels + channel : data[channel] + frame
                    slot.pointee = max(-1, min(1, slot.pointee + source[frame * channels + channel] * gain))
                }
            }
        }
    }
}

/// What a mix plays: Float32 interleaved samples in `format`, queued in `ring` by a file decoder or by the app's pushes.
class MixSource: @unchecked Sendable {
    let format: AVAudioFormat
    let ring: SampleRing

    /// A source of `channels` at `sampleRate`, holding up to two seconds.
    init(sampleRate: Double, channels: Int) {
        format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: true)!
        ring = SampleRing(channels: channels, capacity: Int(sampleRate) * 2)
    }

    /// Called after each mic buffer took its samples; a file refills here, pushed PCM does nothing.
    func decodeAheadIfLow() {}

    /// Ends the source; a file stops decoding.
    func stop() {}
}

/// An ``AudioMix/pcm(sampleRate:channels:)`` mix: the app's pushes, converted to Float32 interleaved, go to the ring.
final class PushedMix: MixSource, PCMInput, @unchecked Sendable {

    /// Converts `buffer` to Float32 interleaved in this mix's channel count and queues it; a missing channel is silent.
    func push(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        let have = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        guard frames > 0, have > 0 else { return }
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            for channel in 0..<min(channels, have) {
                let value: Float
                if let data = buffer.floatChannelData {
                    value = interleaved ? data[0][frame * have + channel] : data[channel][frame]
                } else if let data = buffer.int16ChannelData {
                    value = Float(interleaved ? data[0][frame * have + channel] : data[channel][frame]) / 32768
                } else {
                    value = 0
                }
                samples[frame * channels + channel] = value
            }
        }
        samples.withUnsafeBufferPointer { ring.write($0.baseAddress!, frames: frames) }
    }

    /// Nothing waits for a flush: what is queued plays out, then the mix is silent until the next push.
    func flush() {}
}

/// An ``AudioMix/file(_:loop:)`` mix: AVAudioFile decodes on its own queue, about a second ahead, into the ring.
final class FileMix: MixSource, @unchecked Sendable {
    private let file: AVAudioFile
    private let loop: Bool
    private let queue = DispatchQueue(label: "live.videosdk.effects.mix-decoder", qos: .userInitiated)
    private let stateLock = NSLock()
    private var decoding = false
    private var ended = false
    private let chunk: AVAudioPCMBuffer
    private var interleaved: [Float]
    /// Called once, on the decoder queue, with the error that stopped the decoding mid-stream.
    var onFailure: (@Sendable (MediaEffectsError) -> Void)?

    /// Opens `url` and decodes its first second; AUDIO_LOAD_FAILED for a URL that is not a local file or holds no audio.
    init(url: URL, loop: Bool) throws(MediaEffectsError) {
        guard url.isFileURL else { throw Rules.audioLoadFailed("\(url.absoluteString) is not a local file") }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw Rules.audioLoadFailed("\(url.lastPathComponent) could not be opened: \(error.localizedDescription)")
        }
        let format = file.processingFormat
        guard file.length > 0, format.channelCount > 0,
              let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 10)) else {
            throw Rules.audioLoadFailed("\(url.lastPathComponent) holds no audio")
        }
        self.file = file
        self.loop = loop
        self.chunk = chunk
        interleaved = [Float](repeating: 0, count: Int(chunk.frameCapacity) * Int(format.channelCount))
        super.init(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        do { try decode(until: Int(format.sampleRate)) } catch { throw Rules.audioLoadFailed("\(url.lastPathComponent) could not be decoded: \(error.localizedDescription)") }
    }

    /// Queues one decode on the decoder queue while less than half a second is buffered and none runs.
    override func decodeAheadIfLow() {
        guard ring.count < Int(format.sampleRate) / 2 else { return }
        let start = stateLock.withLock { () -> Bool in
            guard !decoding, !ended else { return false }
            decoding = true
            return true
        }
        guard start else { return }
        queue.async { [self] in
            do { try decode(until: Int(format.sampleRate)) } catch {
                stateLock.withLock { ended = true }
                onFailure?(Rules.audioLoadFailed("the mix file stopped decoding: \(error.localizedDescription)"))
            }
            stateLock.withLock { decoding = false }
        }
    }

    /// Stops decoding; what is queued is dropped with the source.
    override func stop() {
        stateLock.withLock { ended = true }
    }

    /// Reads chunks into the ring until it holds `frames`, starting over at the end when looping and stopping there otherwise.
    private func decode(until frames: Int) throws {
        let channels = Int(format.channelCount)
        while ring.count < frames {
            if stateLock.withLock({ ended }) { return }
            if file.framePosition >= file.length {
                guard loop else { stateLock.withLock { ended = true }; return }
                file.framePosition = 0
            }
            try file.read(into: chunk)
            let count = Int(chunk.frameLength)
            guard count > 0, let planes = chunk.floatChannelData else { return }
            for frame in 0..<count {
                for channel in 0..<channels {
                    interleaved[frame * channels + channel] = chunk.format.isInterleaved ? planes[0][frame * channels + channel] : planes[channel][frame]
                }
            }
            interleaved.withUnsafeBufferPointer { ring.write($0.baseAddress!, frames: count) }
        }
    }
}

/// A ring of Float32 interleaved frames, one writer and one reader; a write past the capacity drops the oldest frames.
final class SampleRing: @unchecked Sendable {
    private let lock = NSLock()
    private let channels: Int
    private let capacity: Int
    private var storage: [Float]
    private var start = 0
    private var stored = 0

    /// A ring of up to `capacity` frames of `channels`.
    init(channels: Int, capacity: Int) {
        self.channels = max(channels, 1)
        self.capacity = max(capacity, 1)
        storage = [Float](repeating: 0, count: self.capacity * self.channels)
    }

    /// The frames queued now.
    var count: Int { lock.withLock { stored } }

    /// Appends `frames` from `samples`, dropping the oldest frames that no longer fit.
    func write(_ samples: UnsafePointer<Float>, frames: Int) {
        lock.withLock {
            let kept = min(frames, capacity)
            let skip = frames - kept
            let overflow = max(0, stored + kept - capacity)
            start = (start + overflow) % capacity
            stored -= overflow
            for frame in 0..<kept {
                let slot = (start + stored + frame) % capacity
                for channel in 0..<channels {
                    storage[slot * channels + channel] = samples[(skip + frame) * channels + channel]
                }
            }
            stored += kept
        }
    }

    /// Moves up to `frames` of the oldest frames into `out`; returns how many it moved.
    func read(into out: UnsafeMutablePointer<Float>, frames: Int) -> AVAudioFrameCount {
        lock.withLock {
            let taken = min(frames, stored)
            for frame in 0..<taken {
                let slot = (start + frame) % capacity
                for channel in 0..<channels {
                    out[frame * channels + channel] = storage[slot * channels + channel]
                }
            }
            start = (start + taken) % capacity
            stored -= taken
            return AVAudioFrameCount(taken)
        }
    }
}
