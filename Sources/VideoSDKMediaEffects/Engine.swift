import Foundation

/// Where the effects change: the set calls run here one at a time in call order, and the state they leave is what
/// `getEffects` reads. The frames read the settings from `camera` and `mixer` without waiting on a call.
final class Engine: @unchecked Sendable {
    static let shared = Engine()

    let camera = CameraEffects()
    let mixer = AudioMixer()
    private let lock = NSLock()
    private var tail: Task<Void, Never>?
    private var stored = EffectsState()
    private var listeners: [UUID: (name: String, call: @MainActor (Any) -> Void)] = [:]

    /// Every setting as the last call left it.
    var state: EffectsState { lock.withLock { stored } }

    /// Queues `body` behind every call queued before it and returns the task that runs it.
    @discardableResult
    func enqueue<T: Sendable>(_ body: @escaping @Sendable (Engine) async throws(MediaEffectsError) -> T) -> Task<Result<T, MediaEffectsError>, Never> {
        lock.withLock {
            let previous = tail
            let task = Task { () -> Result<T, MediaEffectsError> in
                await previous?.value
                do throws(MediaEffectsError) { return .success(try await body(self)) } catch { return .failure(error) }
            }
            tail = Task { _ = await task.value }
            return task
        }
    }

    /// Runs `body` in call order and hands back what it returned or threw.
    func serial<T: Sendable>(_ body: @escaping @Sendable (Engine) async throws(MediaEffectsError) -> T) async throws(MediaEffectsError) -> T {
        try await enqueue(body).value.get()
    }

    /// One video set call: `edit` the state as it is when the call's turn comes, then commit it.
    func change(_ edit: @escaping @Sendable (inout EffectsState) -> Void) async throws(MediaEffectsError) {
        try await serial { engine throws(MediaEffectsError) in
            var wanted = engine.state
            edit(&wanted)
            try engine.commit(wanted)
        }
    }

    /// Checks `wanted`, hands its video settings to the frames and stores it; nothing changes when it throws.
    func commit(_ wanted: EffectsState) throws(MediaEffectsError) {
        if let error = Rules.check(wanted) { throw error }
        camera.update(wanted)
        store(wanted)
    }

    /// Checks `wanted`, opens its mix and plays it from the next mic buffer, then stores it; returns the input for pushed PCM.
    func commitMix(_ wanted: EffectsState) throws(MediaEffectsError) -> (any PCMInput)? {
        if let error = Rules.check(wanted) { throw error }
        let source: MixSource?
        switch wanted.audioMix {
        case nil:
            source = nil
        case .pcm(let rate, let channels)?:
            source = PushedMix(sampleRate: rate, channels: channels)
        case .file(let url, let loop)?:
            let file = try FileMix(url: url, loop: loop)
            file.onFailure = { [weak self, weak file] error in
                guard let self, let file else { return }
                self.enqueue { engine in engine.mixFailed(file, error) }
            }
            source = file
        }
        mixer.play(source, gain: wanted.audioMixGain)
        store(wanted)
        return source as? PushedMix
    }

    /// A file mix that stopped decoding mid-stream: when it is still the one playing, the mix goes off and the error is reported.
    private func mixFailed(_ source: MixSource, _ error: MediaEffectsError) {
        guard mixer.stop(ifPlaying: source) else { return }
        var off = state
        off.audioMix = nil
        store(off)
        emit([EffectsEvent.Error(effect: .audioMix, error: error)])
    }

    /// Stores `s` for `getEffects`.
    func store(_ s: EffectsState) {
        lock.withLock { stored = s }
    }

    /// Turns every effect off and stops the mix; never fails.
    func reset() {
        let off = EffectsState()
        camera.update(off)
        mixer.play(nil, gain: 1)
        store(off)
    }

    /// Registers `handler` for the events `key` names and returns its handle.
    func addListener<E>(_ key: EffectsEventKey<E>, _ handler: @escaping @MainActor (E) -> Void) -> EffectsListener {
        let id = UUID()
        let call: @MainActor (Any) -> Void = { handler($0 as! E) }
        lock.withLock { listeners[id] = (key.name, call) }
        return EffectsListener(id: id)
    }

    /// Drops the handler registered under `id`, if it is still there.
    func removeListener(_ id: UUID) {
        _ = lock.withLock { listeners.removeValue(forKey: id) }
    }

    /// Hands each stopped effect to every error handler, on the main actor.
    private func emit(_ stopped: [EffectsEvent.Error]) {
        guard !stopped.isEmpty else { return }
        let calls = lock.withLock { listeners.values.filter { $0.name == EffectsEvent.error.name }.map(\.call) }
        Task { @MainActor in
            for event in stopped { calls.forEach { $0(event) } }
        }
    }
}
