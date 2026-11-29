import SwiftUI
import Observation
import AVFoundation
import MediaPlayer

@MainActor @Observable
final class PlaybackController {
    private(set) var session: PlaybackSession?
    var isPresented = false
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var pipTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var lastNowPlaying = Date.distantPast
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
        openTask?.cancel(); pipTask?.cancel()
    }

    func play(_ video: Video, library: LibraryStore) {
        if session?.video.id == video.id { expand(); return }
        stop()
        let session = PlaybackSession(video: video)
        self.session = session; isPresented = true
        session.didUpdate = { [weak self] in self?.updateNowPlaying() }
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
        openTask?.cancel(); openTask = nil
        pipTask?.cancel(); pipTask = nil
        session?.close(); session = nil; isPresented = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.isIdleTimerDisabled = false
        for (command, _) in remoteTargets { command.isEnabled = false }
    }
    private func updateNowPlaying(force: Bool = false) {
        guard let session else { return }
        UIApplication.shared.isIdleTimerDisabled = active && isPresented && session.loaded && !session.paused
        guard force || Date().timeIntervalSince(lastNowPlaying) >= 1 else { return }
        lastNowPlaying = Date()
        for (command, _) in remoteTargets { command.isEnabled = session.loaded }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: session.video.title,
            MPMediaItemPropertyArtist: session.video.channelName,
            MPMediaItemPropertyPlaybackDuration: session.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: session.position,
            MPNowPlayingInfoPropertyPlaybackRate: session.paused || session.opening ? 0 : session.speed,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: session.speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
    }
}
