import AetherEngine
import Foundation
import Observation
import SwiftUI
import AVFoundation
import Combine

/// Aether owns one engine for the app's lifetime. Session wrappers and views are
/// short-lived; an owner token keeps an outgoing session from stopping its successor.
@MainActor private enum PlaybackRuntime {
    static let engine = Result { try AetherEngine() }
    static var owner: UUID?
}

@MainActor @Observable final class MediaEngine {
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var paused = false
    private(set) var buffering = false
    private(set) var loaded = false
    private(set) var ended = false
    private(set) var seeking = false
    private(set) var bufferedSeconds = 0.0
    private(set) var error: String?
    @ObservationIgnored let player: AetherEngine?
    @ObservationIgnored var tick: (() -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stateObserver: AnyCancellable?
    @ObservationIgnored private var videoVisible = true
    @ObservationIgnored private var preciseTiming = false
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var retainedSurface: AetherPlayerView?
    private let id = UUID()
    private var stopped = false
    private var speed = 1.0
    private var lastURL: URL?
    private var lastOptions = LoadOptions()
    #if DEBUG
    private var lastDiagnostic = Date.distantPast
    private(set) var timerFireCount = 0
    var pollingInterval: TimeInterval? { timer?.timeInterval }
    #endif

    init() {
        do { player = try PlaybackRuntime.engine.get() }
        catch { player = nil; self.error = error.localizedDescription }
        stateObserver = player?.$state.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }
    deinit { timer?.invalidate(); seekTask?.cancel() }

    func load(media: ResolvedMedia, start: Double, paused: Bool, policy: FeedLoadingPolicy = FeedLoadingPolicy()) async throws {
        guard !stopped, let player else { throw GlassTubeError.message(error ?? "The video player couldn’t start.") }
        PlaybackRuntime.owner = id
        error = nil; loaded = false; ended = false; buffering = true; position = max(0, start); self.paused = paused
        seekTask?.cancel()
        let url: URL
        if let manifest = media.manifest { url = try await MediaManifestServer.shared.publish(manifest) }
        else { url = media.videoURL }
        try Task.checkCancellation()
        guard !stopped, PlaybackRuntime.owner == id else { throw CancellationError() }
        var options = LoadOptions()
        options.httpHeaders = ["User-Agent": "Mozilla/5.0"]
        options.forwardBufferSegments = policy.forwardBufferSegments
        options.sessionCacheByteBudget = 128 * 1024 * 1024
        options.sessionCacheHardLimitBytes = 192 * 1024 * 1024
        options.sessionCacheFreeReserveBytes = 250 * 1024 * 1024
        options.generatesBackgroundScrubPreviews = false
        options.autoplay = !paused
        lastURL = url; lastOptions = options
        updatePolling()
        try await player.load(url: url, startPosition: max(0, start), options: options)
        try Task.checkCancellation()
        guard !stopped, PlaybackRuntime.owner == id else { throw CancellationError() }
        player.setRate(Float(speed))
        if self.paused { player.pause() }
        poll()
    }
    func setPaused(_ value: Bool) {
        paused = value
        guard !stopped, PlaybackRuntime.owner == id, let player else { return }
        if !value && (ended || player.needsForegroundVideoRestore) { replay(at: ended ? 0 : position); return }
        if value { player.pause() } else { player.play() }
        updatePolling()
    }
    func seek(_ seconds: Double) {
        guard !stopped, seconds.isFinite, let player, PlaybackRuntime.owner == id else { return }
        let target = max(0, min(seconds, duration > 0 ? max(0, duration - 0.05) : seconds))
        if ended { replay(at: target); return }
        position = target; seeking = true; seekTask?.cancel()
        seekTask = Task { [weak self] in
            await player.seek(to: target, exact: true)
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.poll()
        }
    }
    private func replay(at position: Double) {
        guard let player, let url = lastURL else { return }
        ended = false; loaded = false; buffering = true; self.position = position
        var options = lastOptions; options.autoplay = !paused
        seekTask?.cancel()
        seekTask = Task { [weak self] in
            do {
                try await player.load(url: url, startPosition: position, options: options)
                guard !Task.isCancelled, let self, !self.stopped else { return }
                player.setRate(Float(self.speed)); self.poll()
            } catch is CancellationError { }
            catch { self?.error = error.localizedDescription }
        }
    }
    func setSpeed(_ value: Double) {
        guard value.isFinite, (0.25...2).contains(value) else { return }
        speed = value
        if PlaybackRuntime.owner == id { player?.setRate(Float(value)) }
    }
    func setVideoVisible(_ visible: Bool) {
        guard visible != videoVisible else { return }
        videoVisible = visible; poll()
    }
    func setPreciseTiming(_ enabled: Bool) {
        guard enabled != preciseTiming else { return }
        preciseTiming = enabled; updatePolling()
    }
    private func updatePolling() {
        guard !stopped, PlaybackRuntime.owner == id else { return }
        let interval = PlaybackUpdatePolicy.interval(playing: !paused && !ended,
            busy: buffering || seeking || (!loaded && !paused && !ended),
            videoVisible: videoVisible, preciseTiming: preciseTiming)
        guard interval != timer?.timeInterval else { return }
        timer?.invalidate(); timer = nil
        guard let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                #if DEBUG
                self?.timerFireCount += 1
                #endif
                self?.poll()
            }
        }
        timer.tolerance = interval * 0.1
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    func setBackgroundPlayback(_ value: Bool) { player?.backgroundPlaybackEnabled = value }
    func setFill(_ value: Bool) { player?.videoGravity = value ? .resizeAspectFill : .resizeAspect }
    func surface() -> AetherPlayerView {
        if let retainedSurface { return retainedSurface }
        let surface = AetherPlayerView(frame: .zero)
        surface.backgroundColor = .black
        retainedSurface = surface
        return surface
    }
    private func poll() {
        guard !stopped, PlaybackRuntime.owner == id, let player else { return }
        seeking = player.isSeeking
        if player.duration.isFinite, player.duration > 0 { duration = player.duration }
        if player.isSessionReady, player.currentTime.isFinite { position = max(0, player.currentTime) }
        loaded = player.isSessionReady
        ended = player.state == .ended
        if player.state == .paused || ended { paused = true }
        else if player.state == .playing { paused = false }
        buffering = player.isBuffering || player.state == .loading
        bufferedSeconds = max(0, player.bufferedPosition - position)
        if case .error(let message) = player.state { error = message; loaded = false; buffering = false }
        else if player.audioDelivery == .droppedNoPipeline { error = "The audio stream couldn’t be decoded." }
        tick?()
        updatePolling()
        #if DEBUG
        if Date().timeIntervalSince(lastDiagnostic) > 2 {
            lastDiagnostic = Date()
            let report: [String: Any] = ["engine": "AetherEngine 7.77.0", "loaded": loaded, "position": position, "duration": duration, "paused": paused, "buffering": buffering, "seeking": seeking, "videoCodec": player.activeVideoDecoder, "audioCodec": player.activeAudioDecoder, "surfaceWidth": retainedSurface?.bounds.width ?? 0, "surfaceHeight": retainedSurface?.bounds.height ?? 0, "bufferedSeconds": bufferedSeconds, "error": error ?? ""]
            if let bytes = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) { try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("PlaybackDiagnostics.json"), options: .atomic) }
        }
        #endif
    }
    func stop() {
        guard !stopped else { return }
        stopped = true; timer?.invalidate(); timer = nil; stateObserver?.cancel(); stateObserver = nil
        seekTask?.cancel(); seekTask = nil; tick = nil
        if let surface = retainedSurface { player?.unbind(view: surface) }
        retainedSurface = nil
        if PlaybackRuntime.owner == id { player?.stop(); PlaybackRuntime.owner = nil }
        loaded = false; buffering = false
    }
}

struct MediaSurface: UIViewRepresentable {
    let engine: MediaEngine
    func makeUIView(context: Context) -> MediaSurfaceHost {
        let view = MediaSurfaceHost(); view.engine = engine; return view
    }
    func updateUIView(_ view: MediaSurfaceHost, context: Context) { view.engine = engine; view.attach() }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MediaSurfaceHost, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }
}

final class MediaSurfaceHost: UIView {
    weak var engine: MediaEngine?
    override func didMoveToWindow() { super.didMoveToWindow(); attach() }
    override func layoutSubviews() { super.layoutSubviews(); attach() }
    func attach() {
        guard window != nil, bounds.width > 0, bounds.height > 0, let engine else { return }
        let surface = engine.surface()
        let moved = surface.superview !== self
        if moved { addSubview(surface) }
        if surface.frame != bounds { surface.frame = bounds }
        if moved { engine.player?.bind(view: surface) }
    }
}
