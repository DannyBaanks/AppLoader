import Foundation
import AVFoundation
import MediaPlayer
import iLoaderIOSCore
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class AudioEngine: ObservableObject {
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var currentIndex: Int = 0
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentTime: Double = 0
    @Published public private(set) var duration: Double = 0
    @Published public private(set) var transitionMeasurements: [GapTransitionMeasurement] = []
    @Published public private(set) var activeRouteName: String = "Dispositivo"

    public var currentTrack: Track? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    private let library: LibraryStore
    private let engine = AVAudioEngine()
    private let deckA = AVAudioPlayerNode()
    private let deckB = AVAudioPlayerNode()
    private var useDeckA = true

    private var activeFile: AVAudioFile?
    private var preloadedNextFile: AVAudioFile?
    private var preloadedNextIndex: Int?
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var totalFrames: AVAudioFramePosition = 0
    private var playbackGeneration: UInt64 = 0
    private var progressTimer: Timer?
    private var lastTrackEndWallTime: CFAbsoluteTime?
    private var lastFinishedTrack: Track?
    private var crossfadeTriggeredForGeneration: UInt64 = 0

    public init(library: LibraryStore) {
        self.library = library
        setupEngineGraph()
        configureAudioSession()
        configureRemoteCommands()
        observeSessionNotifications()
        restorePersistedQueue()
    }

    private func setupEngineGraph() {
        engine.attach(deckA)
        engine.attach(deckB)
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.connect(deckA, to: engine.mainMixerNode, format: nil)
        engine.connect(deckB, to: engine.mainMixerNode, format: nil)
        _ = format
    }

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowBluetoothA2DP, .allowAirPlay])
            updateRouteName()
        } catch {
            // Audio session setup error will surface when playback starts
        }
        #endif
    }

    private func observeSessionNotifications() {
        #if os(iOS)
        let nc = NotificationCenter.default
        nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleInterruption(note)
            }
        }
        nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleRouteChange(note)
            }
        }
        #endif
    }

    #if os(iOS)
    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        if type == .began {
            pause()
        } else if type == .ended {
            let optsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
            if opts.contains(.shouldResume) {
                resume()
            }
        }
    }

    private func handleRouteChange(_ note: Notification) {
        updateRouteName()
        guard let info = note.userInfo,
              let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }

        if reason == .oldDeviceUnavailable {
            pause()
        }
    }

    private func updateRouteName() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        activeRouteName = outputs.first?.portName ?? "Altavoz"
    }
    #endif

    private func configureRemoteCommands() {
        #if os(iOS)
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.resume() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.nextTrack() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previousTrack() }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor [weak self] in self?.seek(to: posEvent.positionTime) }
            return .success
        }
        #endif
    }

    private var activeDeck: AVAudioPlayerNode { useDeckA ? deckA : deckB }
    private var standbyDeck: AVAudioPlayerNode { useDeckA ? deckB : deckA }

    public func play(tracks: [Track], startAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        var ordered = tracks
        var startIdx = max(0, min(index, tracks.count - 1))

        if library.state.shuffleEnabled && tracks.count > 1 {
            let chosen = ordered.remove(at: startIdx)
            ordered.shuffle()
            ordered.insert(chosen, at: 0)
            startIdx = 0
        }

        self.queue = ordered
        self.currentIndex = startIdx
        persistQueueState()
        startCurrentTrack(atSeconds: 0, recordGap: false)
    }

    public func enqueueNext(_ track: Track) {
        if queue.isEmpty {
            play(tracks: [track], startAt: 0)
            return
        }
        let insertAt = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertAt)
        preloadNextTrack()
        persistQueueState()
    }

    public func appendToQueue(_ track: Track) {
        if queue.isEmpty {
            play(tracks: [track], startAt: 0)
            return
        }
        queue.append(track)
        preloadNextTrack()
        persistQueueState()
    }

    public func moveQueueItem(from source: IndexSet, to destination: Int) {
        let currentId = currentTrack?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let cid = currentId, let newIdx = queue.firstIndex(where: { $0.id == cid }) {
            currentIndex = newIdx
        }
        preloadNextTrack()
        persistQueueState()
    }

    public func removeQueueItem(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(currentIndex)
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            stop()
            currentIndex = 0
        } else if removingCurrent {
            currentIndex = min(currentIndex, queue.count - 1)
            startCurrentTrack(atSeconds: 0, recordGap: false)
        } else {
            let beforeCount = offsets.filter { $0 < currentIndex }.count
            currentIndex = max(0, currentIndex - beforeCount)
            preloadNextTrack()
        }
        persistQueueState()
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func pause() {
        activeDeck.pause()
        standbyDeck.pause()
        isPlaying = false
        stopProgressTimer()
        if engine.isRunning {
            engine.pause()
        }
        persistQueueState()
        updateNowPlayingInfo()
    }

    public func resume() {
        guard currentTrack != nil else { return }
        if activeFile == nil {
            startCurrentTrack(atSeconds: currentTime, recordGap: false)
            return
        }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            if !engine.isRunning {
                try engine.start()
            }
            activeDeck.play()
            isPlaying = true
            startProgressTimer()
            updateNowPlayingInfo()
        } catch {
            isPlaying = false
        }
    }

    public func stop() {
        playbackGeneration &+= 1
        deckA.stop()
        deckB.stop()
        activeFile = nil
        preloadedNextFile = nil
        preloadedNextIndex = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        stopProgressTimer()
        if engine.isRunning {
            engine.stop()
        }
        updateNowPlayingInfo()
    }

    public func nextTrack() {
        guard !queue.isEmpty else { return }
        if let next = computeNextIndex(manual: true) {
            currentIndex = next
            persistQueueState()
            startCurrentTrack(atSeconds: 0, recordGap: false)
        } else {
            stop()
        }
    }

    public func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if library.state.repeatMode == .all {
            currentIndex = queue.count - 1
        }
        persistQueueState()
        startCurrentTrack(atSeconds: 0, recordGap: false)
    }

    public func seek(to seconds: Double) {
        guard currentTrack != nil else { return }
        let clamped = max(0, min(seconds, max(0, duration - 0.05)))
        startCurrentTrack(atSeconds: clamped, recordGap: false)
    }

    public func toggleShuffle() {
        library.state.shuffleEnabled.toggle()
        library.savePersistedState()
    }

    public func cycleRepeatMode() {
        library.state.repeatMode = library.state.repeatMode.next
        library.savePersistedState()
        preloadNextTrack()
    }

    private func computeNextIndex(manual: Bool) -> Int? {
        guard !queue.isEmpty else { return nil }
        if !manual && library.state.repeatMode == .one {
            return currentIndex
        }
        if currentIndex + 1 < queue.count {
            return currentIndex + 1
        }
        if library.state.repeatMode == .all {
            return 0
        }
        return nil
    }

    private func preloadNextTrack() {
        preloadedNextFile = nil
        preloadedNextIndex = nil
        guard let nextIdx = computeNextIndex(manual: false),
              nextIdx >= 0 && nextIdx < queue.count else { return }
        let nextURL = library.fileURL(for: queue[nextIdx])
        if let file = try? AVAudioFile(forReading: nextURL) {
            preloadedNextFile = file
            preloadedNextIndex = nextIdx
        }
    }

    private func startCurrentTrack(atSeconds: Double, recordGap: Bool) {
        guard let track = currentTrack else { return }
        playbackGeneration &+= 1
        let gen = playbackGeneration

        let audioFile: AVAudioFile
        if preloadedNextIndex == currentIndex, let preloaded = preloadedNextFile, atSeconds == 0 {
            audioFile = preloaded
            preloadedNextFile = nil
            preloadedNextIndex = nil
        } else {
            let url = library.fileURL(for: track)
            guard let opened = try? AVAudioFile(forReading: url) else {
                isPlaying = false
                return
            }
            audioFile = opened
        }

        let sampleRate = audioFile.processingFormat.sampleRate
        let total = audioFile.length
        let startFrame = AVAudioFramePosition(max(0, atSeconds) * sampleRate)
        let clampedStart = min(startFrame, max(0, total - 1))
        let remaining = AVAudioFrameCount(max(0, total - clampedStart))
        guard remaining > 0 else { return }

        let targetDeck = activeDeck
        targetDeck.stop()
        targetDeck.volume = 1.0
        standbyDeck.stop()
        standbyDeck.volume = 0.0

        engine.disconnectNodeOutput(targetDeck)
        engine.connect(targetDeck, to: engine.mainMixerNode, format: audioFile.processingFormat)

        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            if !engine.isRunning {
                try engine.start()
            }
        } catch {
            isPlaying = false
            return
        }

        activeFile = audioFile
        seekFrameOffset = clampedStart
        totalFrames = total
        duration = Double(total) / sampleRate
        currentTime = Double(clampedStart) / sampleRate

        targetDeck.scheduleSegment(
            audioFile,
            startingFrame: clampedStart,
            frameCount: remaining,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            let endWall = CFAbsoluteTimeGetCurrent()
            Task { @MainActor [weak self] in
                self?.handleTrackCompleted(generation: gen, endWallTime: endWall)
            }
        }

        targetDeck.play()
        let startWall = CFAbsoluteTimeGetCurrent()

        if recordGap, let prevEnd = lastTrackEndWallTime, let prevTrack = lastFinishedTrack {
            let gapMs = max(0, (startWall - prevEnd) * 1000.0)
            let measurement = GapTransitionMeasurement(
                fromTrackId: prevTrack.id,
                toTrackId: track.id,
                fromTitle: prevTrack.title,
                toTitle: track.title,
                measuredGapMs: gapMs,
                mode: library.state.crossfadeEnabled ? "crossfade" : "gapless"
            )
            transitionMeasurements.insert(measurement, at: 0)
            if transitionMeasurements.count > 50 {
                transitionMeasurements = Array(transitionMeasurements.prefix(50))
            }
        }

        isPlaying = true
        library.recordPlay(track.id)
        preloadNextTrack()
        startProgressTimer()
        updateNowPlayingInfo()
    }

    private func handleTrackCompleted(generation: UInt64, endWallTime: CFAbsoluteTime) {
        guard generation == playbackGeneration else { return }
        lastTrackEndWallTime = endWallTime
        lastFinishedTrack = currentTrack

        if let nextIdx = computeNextIndex(manual: false) {
            currentIndex = nextIdx
            persistQueueState()
            startCurrentTrack(atSeconds: 0, recordGap: true)
        } else {
            isPlaying = false
            currentTime = duration
            stopProgressTimer()
            if engine.isRunning {
                engine.pause()
            }
            updateNowPlayingInfo()
        }
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updatePlaybackProgress()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func updatePlaybackProgress() {
        guard isPlaying,
              let file = activeFile,
              let nodeTime = activeDeck.lastRenderTime,
              let playerTime = activeDeck.playerTime(forNodeTime: nodeTime) else { return }

        let sr = file.processingFormat.sampleRate
        guard sr > 0 else { return }
        let posFrames = seekFrameOffset + playerTime.sampleTime
        currentTime = min(duration, max(0, Double(posFrames) / sr))

        // Optional crossfade trigger near end of track (disabled by default)
        if library.state.crossfadeEnabled,
           crossfadeTriggeredForGeneration != playbackGeneration,
           duration > library.state.crossfadeSeconds + 1.0,
           (duration - currentTime) <= library.state.crossfadeSeconds,
           let nextIdx = computeNextIndex(manual: false) {
            crossfadeTriggeredForGeneration = playbackGeneration
            performCrossfade(to: nextIdx, seconds: library.state.crossfadeSeconds)
        }
    }

    private func performCrossfade(to nextIdx: Int, seconds: Double) {
        guard nextIdx >= 0 && nextIdx < queue.count else { return }
        let nextTrack = queue[nextIdx]
        let nextFile: AVAudioFile
        if preloadedNextIndex == nextIdx, let preloaded = preloadedNextFile {
            nextFile = preloaded
            preloadedNextFile = nil
            preloadedNextIndex = nil
        } else if let opened = try? AVAudioFile(forReading: library.fileURL(for: nextTrack)) {
            nextFile = opened
        } else {
            return
        }

        let outgoing = activeDeck
        useDeckA.toggle()
        let incoming = activeDeck

        playbackGeneration &+= 1
        let gen = playbackGeneration
        currentIndex = nextIdx
        persistQueueState()

        incoming.stop()
        incoming.volume = 0.0
        engine.disconnectNodeOutput(incoming)
        engine.connect(incoming, to: engine.mainMixerNode, format: nextFile.processingFormat)

        let sr = nextFile.processingFormat.sampleRate
        activeFile = nextFile
        seekFrameOffset = 0
        totalFrames = nextFile.length
        duration = Double(nextFile.length) / sr
        currentTime = 0

        incoming.scheduleFile(nextFile, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            let endWall = CFAbsoluteTimeGetCurrent()
            Task { @MainActor [weak self] in
                self?.handleTrackCompleted(generation: gen, endWallTime: endWall)
            }
        }
        incoming.play()
        library.recordPlay(nextTrack.id)
        preloadNextTrack()
        updateNowPlayingInfo()

        let steps = 20
        let stepInterval = max(0.05, seconds / Double(steps))
        for step in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + stepInterval * Double(step)) { [weak outgoing, weak incoming] in
                let ratio = Float(step) / Float(steps)
                outgoing?.volume = max(0.0, 1.0 - ratio)
                incoming?.volume = min(1.0, ratio)
                if step == steps {
                    outgoing?.stop()
                    outgoing?.volume = 1.0
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPMediaItemPropertyAlbumTitle: track.displayAlbum,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let image = ArtworkCache.shared.image(
            forArtworkURL: library.artworkURL(for: track),
            audioURL: library.fileURL(for: track)
        ) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }

    private func persistQueueState() {
        library.state.queueTrackIds = queue.map { $0.id }
        library.state.currentTrackIndex = currentIndex
        library.state.currentTimeSeconds = currentTime
        library.savePersistedState()
    }

    private func restorePersistedQueue() {
        let trackMap = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })
        let restored = library.state.queueTrackIds.compactMap { trackMap[$0] }
        if !restored.isEmpty {
            self.queue = restored
            self.currentIndex = max(0, min(library.state.currentTrackIndex, restored.count - 1))
            self.currentTime = library.state.currentTimeSeconds
            self.duration = currentTrack?.durationSeconds ?? 0
        }
    }
}
