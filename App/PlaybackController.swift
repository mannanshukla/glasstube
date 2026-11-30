import SwiftUI
import Observation
import AVFoundation
import MediaPlayer

@MainActor @Observable
final class PlaybackController {
    private(set) var session: PlaybackSession?
    var isPresented = false
    private(set) var queue: PlaybackQueue?
    private(set) var advancing = false
    var queueError: String?
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    private var queueGeneration = UUID()
    private var handledEnd: String?
    var canGoNext: Bool {
        guard let queue, let library else { return false }
        return queue.videos.dropFirst(queue.index + 1).contains(where: library.isVisible) || sourceHasMore
    }
    var canGoPrevious: Bool {
        guard let queue, let library else { return false }
        return queue.videos.prefix(queue.index).contains(where: library.isVisible)
    }
    private var sourceHasMore: Bool {
        if let queue, let library {
            let queued = Set(queue.videos.map(\.id))
            if sourceVideos.contains(where: { !queued.contains($0.id) && library.isVisible($0) }) { return true }
        }
        switch queue?.source {
        case .playlist(let id): return library?.playlist(id)?.hasMore == true
        case .hackerTube(let sort): return library?.hackerTube.sort == sort && library?.hackerTube.hasMore == true
        case nil: return false
        }
    }
    private var sourceVideos: [Video] {
        switch queue?.source {
        case .playlist(let id): return library?.playlist(id)?.videos ?? []
        case .hackerTube(let sort): return library?.hackerTube.sort == sort ? library?.hackerTube.videos ?? [] : []
        case nil: return []
        }
    }
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var pipTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var nowPlayingGate = NowPlayingUpdateGate()
    private var active = true
    private var resumeAfterInterruption = false

    init() {
        let center = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (PlaybackSession, MPRemoteCommandEvent) -> Void) {
            let target = command.addTarget { [weak self] event in
                Task { @MainActor in if let session = self?.session { action(session, event); self?.updateNowPlaying(force: true) } }
                return .success
            }
            remoteTargets.append((command, target))
        }
        bind(center.playCommand) { session, _ in session.setPaused(false) }
        bind(center.pauseCommand) { session, _ in session.setPaused(true) }
        bind(center.togglePlayPauseCommand) { session, _ in session.togglePause() }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.preferredIntervals = [30]
        bind(center.skipBackwardCommand) { session, _ in session.seek(session.position - 10) }
        bind(center.skipForwardCommand) { session, _ in session.seek(session.position + 30) }
        bind(center.changePlaybackPositionCommand) { session, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { session.seek(event.positionTime) }
        }
        bind(center.nextTrackCommand) { [weak self] _, _ in self?.next() }
        bind(center.previousTrackCommand) { [weak self] _, _ in self?.previous() }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began { self.resumeAfterInterruption = self.session?.paused == false; self.session?.setPaused(true) }
                else {
                    let options = AVAudioSession.InterruptionOptions(rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                    if self.resumeAfterInterruption && options.contains(.shouldResume) { try? AVAudioSession.sharedInstance().setActive(true); self.session?.setPaused(false) }
                    self.resumeAfterInterruption = false
                }
                self.updateNowPlaying(force: true)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self?.session?.setPaused(true); self?.updateNowPlaying(force: true)
                }
            }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        openTask?.cancel(); pipTask?.cancel(); advanceTask?.cancel()
    }

    func play(_ video: Video, library: LibraryStore) {
        resetQueue()
        if session?.video.id == video.id { expand(); return }
        start(video, library: library, present: true)
    }
    func play(_ videos: [Video], startingAt video: Video, title: String, source: PlaybackQueueSource? = nil, library: LibraryStore) {
        resetQueue()
        queue = PlaybackQueue(title: title, videos: library.visible(videos), startingAt: video.id, source: source)
        guard let selected = queue?.current else { return }
        start(selected, library: library, present: true)
    }
    private func start(_ video: Video, library: LibraryStore, present: Bool) {
        self.library = library; handledEnd = nil; queueError = nil
        openTask?.cancel(); pipTask?.cancel()
        if let session {
            session.replaceVideo(video)
            if present { isPresented = true }
            openTask = Task { await session.open(library: library) }
            updateNowPlaying(force: true)
            return
        }
        let session = PlaybackSession(video: video)
        self.session = session; isPresented = present
        session.engine.setVideoVisible(present && active)
        session.didUpdate = { [weak self] in
            guard let self, let session = self.session else { return }
            self.updateNowPlaying()
            if session.loaded, !session.opening, session.message == nil, session.engine.ended,
               self.handledEnd != session.video.id, self.canGoNext {
                self.handledEnd = session.video.id; self.next()
            }
        }
        session.pip.didStart = { [weak self] in self?.minimize() }
        session.pip.restoreUI = { [weak self] completion in
            guard let self else { completion(false); return }
            self.isPresented = true
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(400)); completion(true) }
        }
        session.pip.didStop = { [weak self, weak session] time, paused, restore in
            guard let self, let session, self.session === session else { return }
            session.restoreFromPictureInPicture(position: time, paused: paused)
            if restore { self.isPresented = true; self.presentationChanged() } else { self.stop() }
        }
        openTask = Task { await session.open(library: library) }
        updateNowPlaying(force: true)
    }
    private func resetQueue() {
        advanceTask?.cancel(); advanceTask = nil; advancing = false
        queueGeneration = UUID(); queue = nil; queueError = nil; handledEnd = nil
    }
    func next() {
        guard !advancing, queue != nil, let library else { return }
        advancing = true; queueError = nil
        let generation = queueGeneration
        advanceTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == self.queueGeneration { self.advancing = false; self.advanceTask = nil; self.updateNowPlaying(force: true) } }
            // Skip newly hidden rows, but bound network work at the end of a page.
            for page in 0...2 {
                let available = library.visible(self.sourceVideos)
                self.queue?.append(available)
                if let video = self.queue?.next(where: library.isVisible) { self.start(video, library: library, present: false); return }
                guard self.sourceHasMore, page < 2 else { break }
                switch self.queue?.source {
                case .playlist(let id):
                    await library.loadPlaylist(id)
                    guard !Task.isCancelled, generation == self.queueGeneration else { return }
                    self.queue?.append(library.visible(library.playlist(id)?.videos ?? []))
                    self.queueError = library.playlistErrors[id]
                case .hackerTube(let sort):
                    guard library.hackerTube.sort == sort else { return }
                    await library.hackerTube.load(library: library)
                    guard !Task.isCancelled, generation == self.queueGeneration, library.hackerTube.sort == sort else { return }
                    self.queue?.append(library.visible(library.hackerTube.videos))
                    self.queueError = library.hackerTube.error
                case nil: break
                }
                if self.queueError != nil && self.queue?.hasNext != true { return }
            }
            if self.sourceHasMore { self.queueError = "No playable videos on this page. Tap Next to continue." }
        }
    }
    func previous() {
        guard !advancing, let library, let video = queue?.previous(where: library.isVisible) else { return }
        start(video, library: library, present: false)
    }
    func playQueued(_ id: String) {
        guard !advancing, let library, let video = queue?.videos.first(where: { $0.id == id }), library.isVisible(video) else { return }
        queue?.select(id)
        start(video, library: library, present: false)
    }
    func retry(library: LibraryStore) {
        guard let session else { return }
        guard !session.pip.usesPlayer else { return }
        openTask?.cancel()
        session.savePosition()
        openTask = Task { await session.open(library: library, force: true) }
    }
    func startPictureInPicture() {
        guard let session, !session.pip.preparing else { return }
        pipTask = Task { [weak self] in await session.startPictureInPicture(); self?.presentationChanged() }
    }
    func expand() {
        isPresented = true
        if session?.pip.active == true { session?.pip.returnToApp() }
        presentationChanged()
    }
    func minimize() { if session?.pip.preparing == true { pipTask?.cancel() }; isPresented = false; session?.savePosition(); presentationChanged() }
    func presentationChanged() { session?.engine.setVideoVisible(isPresented && active && session?.pip.usesPlayer != true); updateNowPlaying(force: true) }
    func sceneChanged(_ phase: ScenePhase, library: LibraryStore) {
        active = phase == .active
        if phase == .background {
            session?.savePosition()
            if !library.data.backgroundPlayback && session?.pip.active != true { session?.setPaused(true) }
        }
        presentationChanged()
    }
    func stop() {
        resetQueue(); library = nil
        openTask?.cancel(); openTask = nil
        pipTask?.cancel(); pipTask = nil
        session?.close(); session = nil; isPresented = false
        nowPlayingGate = NowPlayingUpdateGate()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.isIdleTimerDisabled = false
        for (command, _) in remoteTargets { command.isEnabled = false }
    }
    private func updateNowPlaying(force: Bool = false) {
        guard let session else { return }
        let keepAwake = active && isPresented && session.loaded && !session.paused
        if UIApplication.shared.isIdleTimerDisabled != keepAwake { UIApplication.shared.isIdleTimerDisabled = keepAwake }
        let rate = session.paused || session.opening || session.buffering ? 0 : session.speed
        let state = NowPlayingUpdateGate.State(id: session.video.id, title: session.video.title,
            artist: session.video.channelName, duration: session.duration, rate: rate,
            defaultRate: session.speed, ready: session.loaded)
        guard nowPlayingGate.shouldPublish(state, position: session.position, force: force) else { return }
        for (command, _) in remoteTargets { command.isEnabled = session.loaded }
        let commands = MPRemoteCommandCenter.shared()
        commands.nextTrackCommand.isEnabled = canGoNext && !advancing
        commands.previousTrackCommand.isEnabled = canGoPrevious && !advancing
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: session.video.title,
            MPMediaItemPropertyArtist: session.video.channelName,
            MPMediaItemPropertyPlaybackDuration: session.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: session.position,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: session.speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
    }
}
