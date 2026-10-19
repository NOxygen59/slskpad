// The player: AVAudioEngine (player → time-pitch → 10-band EQ → output), the queue, gapless
// playback between tracks of the same format, the lock screen and Control Center, interruptions,
// the sleep timer, and resuming where it stopped.

import AVFoundation
import MediaPlayer
import SwiftUI

struct EQPreset: Identifiable, Hashable {
    let name: String
    let gains: [Float]
    var id: String { name }

    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    static let all: [EQPreset] = [
        EQPreset(name: "Plat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Basses +", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Aigus +", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Voix", gains: [-2, -1, 0, 2, 4, 4, 3, 1, 0, -1]),
        EQPreset(name: "Rock", gains: [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]),
        EQPreset(name: "Électro", gains: [5, 4, 1, 0, -2, 1, 0, 2, 4, 5]),
        EQPreset(name: "Hip-hop", gains: [5, 5, 3, 1, -1, -1, 1, 0, 2, 3]),
        EQPreset(name: "Jazz", gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        EQPreset(name: "Classique", gains: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        EQPreset(name: "Acoustique", gains: [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]),
        EQPreset(name: "Loudness", gains: [5, 3, 0, 0, -1, 0, 0, 1, 3, 5]),
        EQPreset(name: "Nuit", gains: [-3, -2, 0, 1, 2, 2, 1, 0, -2, -4]),
    ]

    static func label(_ hz: Float) -> String { hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))" }
}

/// What survives a relaunch.
private struct PlayerState: Codable {
    var queue: PlayQueue
    var position: Double
    var speed: Float
    var eqEnabled: Bool
    var eqGains: [Float]
    var preamp: Float
}

@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue = PlayQueue()
    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var speed: Float = 1 { didSet { pitch.rate = speed; updateNowPlaying(); saveSoon() } }
    @Published var eqEnabled = false { didSet { applyEQ(); saveSoon() } }
    @Published var eqGains: [Float] = Array(repeating: 0, count: 10) { didSet { applyEQ(); saveSoon() } }
    @Published var preamp: Float = 0 { didSet { applyEQ(); saveSoon() } }
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAtTrackEnd = false
    @Published var message: String?

    private let library: MusicLibrary
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private var connectedFormat: AVAudioFormat?
    private var file: AVAudioFile?
    /// The next track, already scheduled after this one (gapless), when its format is the same.
    private var nextUp: (id: String, file: AVAudioFile)?
    /// Where in `file` the playing segment started, and the node's sample time then.
    private var startFrame: AVAudioFramePosition = 0
    private var baseSample: AVAudioFramePosition = 0
    /// Completions of segments scheduled before the last stop/seek are ignored.
    private var generation = 0
    private var ticker: Timer?
    private var sleepTimer: Timer?
    private var saveTask: Task<Void, Never>?
    private var failures = 0

    private static let stateKey = "player.v1"

    init(library: MusicLibrary) {
        self.library = library
        engine.attach(node)
        engine.attach(pitch)
        engine.attach(eq)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = i == 0 ? .lowShelf : (i == eq.bands.count - 1 ? .highShelf : .parametric)
            band.frequency = EQPreset.frequencies[i]
            band.bandwidth = 1
            band.bypass = false
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        observeSession()
        setUpRemoteCommands()
        restore()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    // MARK: Playing

    /// Plays `ids` from `index` (shuffled when asked).
    func play(_ ids: [String], at index: Int = 0, shuffle: Bool = false) {
        guard !ids.isEmpty else { return }
        queue.start(ids, at: index, shuffle: shuffle)
        failures = 0
        startCurrent(at: 0, autoplay: true)
    }

    func play(_ tracks: [Track], startingWith track: Track? = nil, shuffle: Bool = false) {
        let ids = tracks.map(\.id)
        play(ids, at: track.flatMap { ids.firstIndex(of: $0.id) } ?? 0, shuffle: shuffle)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        guard isPlaying else { return }
        node.pause()
        isPlaying = false
        tick()
        updateNowPlaying()
        saveSoon()
    }

    func resume() {
        guard current != nil else {
            if !queue.isEmpty { startCurrent(at: 0, autoplay: true) }
            return
        }
        do {
            try startEngine()
            node.play()
            isPlaying = true
            updateNowPlaying()
        } catch {
            message = "Lecture impossible : \(error.localizedDescription)"
        }
    }

    func next() {
        if let id = current?.id, duration > 0, position < duration * 0.5 { library.recordSkip(id) }
        if queue.next(automatic: false) != nil {
            startCurrent(at: 0, autoplay: true)
        } else {
            stopAtEnd()
        }
    }

    /// Back to the start of the track, or (in its first seconds) the previous one.
    func previous() {
        if position > 3 || queue.index == 0 && queue.repeatMode != .all {
            seek(to: 0)
        } else {
            queue.previous()
            startCurrent(at: 0, autoplay: isPlaying || current == nil)
        }
    }

    func seek(to seconds: Double) {
        guard let f = file else { return }
        let rate = f.processingFormat.sampleRate
        let wasPlaying = isPlaying
        generation += 1
        node.stop()
        nextUp = nil
        startFrame = min(max(0, AVAudioFramePosition(seconds * rate)), max(0, f.length - 1))
        baseSample = 0
        schedule(f, from: startFrame, generation: generation)
        scheduleNext(generation: generation)
        position = Double(startFrame) / rate
        if wasPlaying {
            try? startEngine()
            node.play()
        }
        updateNowPlaying()
    }

    func jump(toQueueIndex i: Int) {
        queue.jump(to: i)
        startCurrent(at: 0, autoplay: true)
    }

    func playNext(_ ids: [String]) {
        if queue.isEmpty { return play(ids) }
        queue.playNext(ids)
        rescheduleNext()
    }

    func addToQueue(_ ids: [String]) {
        if queue.isEmpty { return play(ids) }
        queue.append(ids)
        rescheduleNext()
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        queue.move(fromOffsets: source, toOffset: destination)
        rescheduleNext()
    }

    func removeFromQueue(at offsets: IndexSet) {
        let wasCurrent = queue.index.map { offsets.contains($0) } ?? false
        queue.remove(atOffsets: offsets)
        if wasCurrent {
            queue.isEmpty ? stopAtEnd() : startCurrent(at: 0, autoplay: isPlaying)
        } else {
            rescheduleNext()
        }
    }

    func clearUpcoming() {
        queue.clearUpcoming()
        rescheduleNext()
    }

    var shuffled: Bool { queue.shuffled }

    func toggleShuffle() {
        queue.setShuffle(!queue.shuffled)
        rescheduleNext()
        updateNowPlaying()
        saveSoon()
    }

    var repeatMode: RepeatMode { queue.repeatMode }

    func cycleRepeat() {
        switch queue.repeatMode {
        case .off: queue.repeatMode = .all
        case .all: queue.repeatMode = .one
        case .one: queue.repeatMode = .off
        }
        rescheduleNext()
        saveSoon()
    }

    // MARK: Sleep timer

    func sleep(after minutes: Int?) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepAtTrackEnd = false
        guard let minutes else {
            sleepAt = nil
            return
        }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepAt = end
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.pause()
                self?.sleepAt = nil
            }
        }
    }

    func sleepAtEndOfTrack() {
        sleep(after: nil)
        sleepAtTrackEnd = true
    }

    // MARK: Engine

    private func startEngine() throws {
        try AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { try engine.start() }
    }

    /// The chain carries the file's own format (the mixer converts for the output): reconnected
    /// only when it changes.
    private func connect(_ format: AVAudioFormat) {
        if let c = connectedFormat, c.sampleRate == format.sampleRate, c.channelCount == format.channelCount { return }
        let running = engine.isRunning
        if running { engine.stop() }
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(pitch)
        engine.disconnectNodeOutput(eq)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        connectedFormat = format
        applyEQ()
        pitch.rate = speed
        if running { try? engine.start() }
    }

    private func startCurrent(at seconds: Double, autoplay: Bool) {
        generation += 1
        node.stop()
        nextUp = nil
        guard let id = queue.current, let track = library.track(id) else {
            stopAtEnd()
            return
        }
        do {
            let f = try AVAudioFile(forReading: library.url(for: track))
            connect(f.processingFormat)
            file = f
            current = track
            let rate = f.processingFormat.sampleRate
            duration = Double(f.length) / rate
            startFrame = min(max(0, AVAudioFramePosition(seconds * rate)), max(0, f.length - 1))
            baseSample = 0
            position = Double(startFrame) / rate
            schedule(f, from: startFrame, generation: generation)
            scheduleNext(generation: generation)
            if autoplay {
                try startEngine()
                node.play()
                isPlaying = true
            } else {
                isPlaying = false
            }
            failures = 0
            updateNowPlaying()
            saveSoon()
        } catch {
            // An unreadable file (deleted, unsupported): skip it, but don't loop over a queue of them.
            failures += 1
            message = "Impossible de lire « \(track.title) »"
            if failures < 5, queue.next(automatic: false) != nil {
                startCurrent(at: 0, autoplay: autoplay)
            } else {
                stopAtEnd()
            }
        }
    }

    private func schedule(_ f: AVAudioFile, from frame: AVAudioFramePosition, generation g: Int) {
        let frames = AVAudioFrameCount(clamping: max(0, f.length - frame))
        guard frames > 0 else { return }
        node.scheduleSegment(f, startingFrame: frame, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.segmentEnded(generation: g, frames: AVAudioFramePosition(frames)) }
        }
    }

    /// Schedules what the queue plays next right after the current track, when it has the same
    /// format (no reconnection needed): no gap between the two.
    private func scheduleNext(generation g: Int) {
        var peek = queue
        guard let id = peek.next(automatic: true), let track = library.track(id),
              let f = try? AVAudioFile(forReading: library.url(for: track)),
              let c = connectedFormat, f.processingFormat.sampleRate == c.sampleRate, f.processingFormat.channelCount == c.channelCount else {
            nextUp = nil
            return
        }
        nextUp = (id, f)
        schedule(f, from: 0, generation: g)
    }

    /// The queue changed after the current track: what follows it must be scheduled again.
    private func rescheduleNext() {
        guard current != nil, file != nil else { return }
        var peek = queue
        let nextID = peek.next(automatic: true)
        if nextUp?.id == nextID { return }
        // Already-scheduled audio can't be unscheduled: restart from here.
        seek(to: position)
    }

    private func segmentEnded(generation g: Int, frames: AVAudioFramePosition) {
        guard g == generation else { return }
        if let id = current?.id { library.recordPlay(id) }
        if sleepAtTrackEnd {
            sleepAtTrackEnd = false
            generation += 1
            node.stop()
            nextUp = nil
            isPlaying = false
            seek(to: 0)
            updateNowPlaying()
            return
        }
        if let upcoming = nextUp {
            // Already playing: just follow it.
            queue.next(automatic: true)
            nextUp = nil
            baseSample += frames
            startFrame = 0
            file = upcoming.file
            current = library.track(upcoming.id)
            let rate = upcoming.file.processingFormat.sampleRate
            duration = Double(upcoming.file.length) / rate
            position = 0
            scheduleNext(generation: g)
            updateNowPlaying()
            saveSoon()
        } else if queue.next(automatic: true) != nil {
            startCurrent(at: 0, autoplay: true)
        } else {
            stopAtEnd()
        }
    }

    private func stopAtEnd() {
        generation += 1
        node.stop()
        nextUp = nil
        isPlaying = false
        position = 0
        updateNowPlaying()
        saveSoon()
    }

    private func tick() {
        guard isPlaying, let f = file, let nodeTime = node.lastRenderTime, let t = node.playerTime(forNodeTime: nodeTime) else { return }
        let rate = f.processingFormat.sampleRate
        position = min(duration, max(0, Double(startFrame + t.sampleTime - baseSample) / rate))
    }

    private func applyEQ() {
        eq.bypass = !eqEnabled
        eq.globalGain = eqEnabled ? preamp : 0
        for (band, gain) in zip(eq.bands, eqGains) { band.gain = gain }
    }

    func applyPreset(_ p: EQPreset) {
        eqGains = p.gains
        eqEnabled = true
    }

    // MARK: System

    private func observeSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    self.isPlaying = false
                    self.updateNowPlaying()
                } else if type == .ended, options.contains(.shouldResume) {
                    self.resume()
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones unplugged: pause, as every player does.
            if reason == .oldDeviceUnavailable {
                Task { @MainActor in self?.pause() }
            }
        }
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.current != nil else { return }
                self.connectedFormat = nil
                if let f = self.file { self.connect(f.processingFormat) }
                self.seek(to: self.position)
            }
        }
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
        c.changeShuffleModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggleShuffle() }
            return .success
        }
        c.changeRepeatModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.cycleRepeat() }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let t = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.trackArtist,
            MPMediaItemPropertyAlbumTitle: t.displayAlbum,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let image = library.image(t.artworkKey) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: State

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        let state = PlayerState(queue: queue, position: position, speed: speed, eqEnabled: eqEnabled, eqGains: eqGains, preamp: preamp)
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.stateKey) }
    }

    /// The last session's queue, at its position, paused.
    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.stateKey), let s = try? JSONDecoder().decode(PlayerState.self, from: data) else { return }
        speed = s.speed
        eqGains = s.eqGains.count == 10 ? s.eqGains : eqGains
        preamp = s.preamp
        eqEnabled = s.eqEnabled
        queue = s.queue
        if queue.current != nil {
            startCurrent(at: s.position, autoplay: false)
        }
    }
}
