import Foundation
import Observation

@MainActor @Observable
final class PlaybackSession {
    var video: Video
    let engine = MediaEngine()
    let pip = PictureInPicture()
    private var media: ResolvedMedia?
    var opening = true
    private(set) var reconnecting = false
    var message: String?
    var quality = ""
    var sponsorStatus = ""
    var skipped: SponsorSegment?
    var speed = 1.0
    @ObservationIgnored var didUpdate: (() -> Void)?
    private var segments: [SponsorSegment] = []
    private var ignored = Set<String>()
    private var lastSave = Date.distantPast
    private var progress = WatchProgress()
    @ObservationIgnored private var sponsorTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    private var recovery = PlaybackRecovery()
    private var requestID = UUID()
    private var userPaused = false
    private var currentResolution = 1080
    @ObservationIgnored private var library: LibraryStore?
    private var closed = false
    private let bandwidthID = UUID()
    private var bandwidthHeld = false
    @ObservationIgnored private var bandwidthTask: Task<Void, Never>?
    #if DEBUG
    private var lastDiagnostic = Date.distantPast
    #endif

    var position: Double { media == nil ? 0 : engine.position }
    var duration: Double { media == nil ? (video.duration ?? 0) : engine.duration }
    var paused: Bool { engine.paused }
    var buffering: Bool { engine.buffering }
    var loaded: Bool { media != nil && engine.loaded }
    var displayQuality: String { quality }
    func setPaused(_ value: Bool) { userPaused = value; engine.setPaused(value); didUpdate?() }
    func togglePause() { setPaused(!paused) }
    func seek(_ seconds: Double) { progress.resetSample(); engine.seek(seconds); didUpdate?() }

    init(video: Video) { self.video = video }

    func replaceVideo(_ video: Video) {
        savePosition()
        requestID = UUID(); recoveryTask?.cancel(); recoveryTask = nil
        sponsorTask?.cancel(); segments = []; ignored = []; skipped = nil; sponsorStatus = ""
        engine.setPreciseTiming(false)
        reserveBandwidth(false)
        engine.setPaused(true)
        self.video = video; media = nil; opening = true; reconnecting = false
        message = nil; quality = ""; progress = WatchProgress(); lastSave = .distantPast
        userPaused = false
    }

    func open(library: LibraryStore, force: Bool = false) async {
        recoveryTask?.cancel(); recoveryTask = nil; recovery = PlaybackRecovery()
        currentResolution = library.network.policy.initialResolution(maximum: library.data.preferredResolution, adaptive: library.data.adaptiveQuality)
        if media == nil { userPaused = false }
        await openMedia(library: library, force: force, recovering: false)
    }

    private func openMedia(library: LibraryStore, force: Bool, recovering: Bool) async {
        guard !closed else { return }
        self.library = library
        requestID = UUID(); let request = requestID
        opening = true; reconnecting = recovering; message = nil
        let position = media != nil ? engine.position : library.resumePosition(for: video)
        engine.setPaused(true)
        progress.resetSample()
        engine.tick = { [weak self] in self?.tick() }
        let startupID = UUID(), service = library.service
        await service.holdBackground(startupID)
        defer { Task { await service.resumeBackground(startupID) } }
        do {
            let media: ResolvedMedia
            if video.isYouTube {
                async let resolved = StreamResolver.shared.resolve(video.id, resolution: currentResolution, force: force)
                let details = try await library.service.details(for: video.id)
                try Task.checkCancellation()
                guard !details.isShort else { throw GlassTubeError.message("Shorts are hidden in GlassTube.") }
                video = details.updating(video)
                media = try await resolved
            } else { media = ResolvedMedia(videoURL: video.url, audioURL: nil, quality: "Original") }
            try Task.checkCancellation()
            guard !closed, request == requestID else { return }
            self.media = media
            quality = media.quality; speed = library.data.playbackSpeed
            if let resolution = Int(media.quality.dropLast()), resolution > 0 { currentResolution = min(currentResolution, resolution) }
            engine.setSpeed(speed)
            engine.setBackgroundPlayback(library.data.backgroundPlayback)
            try await engine.load(media: media, start: position, paused: userPaused, policy: library.network.policy)
            guard !closed, request == requestID else { return }
            opening = false; reconnecting = false
            configureSponsorBlock(library.data.sponsorBlockEnabled)
            didUpdate?()
        } catch is CancellationError { return }
        catch { guard !closed, request == requestID else { return }; opening = false; reconnecting = false; message = error.localizedDescription; didUpdate?() }
    }

    func setSpeed(_ value: Double) { speed = value; engine.setSpeed(value); library?.setSpeed(value); progress.resetSample(); didUpdate?() }

    func startPictureInPicture() async {
        guard loaded, !opening, !pip.usesPlayer else { return }
        do { try await pip.start(engine: engine) }
        catch {
            guard !closed else { return }
            if !(error is CancellationError) { pip.error = error.localizedDescription }
        }
        didUpdate?()
    }
    func restoreFromPictureInPicture(position: Double, paused: Bool) {
        guard !closed else { return }
        userPaused = paused; progress.resetSample()
        savePosition(); didUpdate?()
    }

    func configureSponsorBlock(_ enabled: Bool) {
        sponsorTask?.cancel(); segments = []; ignored = []; skipped = nil
        engine.setPreciseTiming(false)
        guard enabled, video.isYouTube else { sponsorStatus = ""; return }
        sponsorStatus = "Checking sponsor segments…"
        sponsorTask = Task { [weak self, id = video.id] in
            do {
                let segments = try await SponsorBlock.segments(for: id)
                try Task.checkCancellation()
                guard let self, !self.closed else { return }
                self.segments = segments
                self.engine.setPreciseTiming(!segments.isEmpty)
                self.sponsorStatus = segments.isEmpty ? "No sponsor segments reported" : "Sponsor skipping on"
            } catch is CancellationError { }
            catch { self?.sponsorStatus = "SponsorBlock unavailable" }
        }
    }

    private func tick() {
        let needsBandwidth = library?.network.policy.conservesData == true && !userPaused && !engine.ended && message == nil
            && (opening || buffering || library?.network.policy.shouldYieldFeed(bufferedSeconds: engine.bufferedSeconds, wasYielding: bandwidthHeld) == true)
        reserveBandwidth(needsBandwidth)
        progress.sample(position: position, playing: loaded && !opening && !paused && !buffering, speed: speed)
        if library?.data.sponsorBlockEnabled == true, !paused, let segment = SponsorSegment.skip(at: position, duration: duration, segments: segments, ignored: ignored) {
            for item in segments where item.start >= segment.start && item.start < segment.end { ignored.insert(item.id) }
            ignored.insert(segment.id); skipped = segment
            seek(segment.end)
        }
        if let skipped, position > skipped.end + 8 { self.skipped = nil }
        if loaded, progress.seconds > 0, paused || Date().timeIntervalSince(lastSave) > 15 { savePosition() }
        if pip.active && !opening { userPaused = engine.paused }
        if !closed, !opening, !pip.preparing, message == nil, recoveryTask == nil, let library {
            let action = recovery.evaluate(now: Date(), position: position, loaded: loaded, buffering: buffering,
                                           failed: engine.error != nil, paused: userPaused || engine.paused, atEnd: engine.ended, seeking: engine.seeking)
            if let action {
                savePosition()
                if action == .lowerQuality, library.data.adaptiveQuality { currentResolution = PlaybackRecovery.lowerResolution(currentResolution) }
                opening = true; reconnecting = true
                recoveryTask = Task { [weak self] in
                    guard let self else { return }
                    await self.openMedia(library: library, force: true, recovering: true)
                    self.recoveryTask = nil
                }
            } else if recovery.exhausted {
                message = "Playback is still stalling. Check your connection and try again."
                engine.setPaused(true)
            }
        }
        didUpdate?()
        #if DEBUG
        if Date().timeIntervalSince(lastDiagnostic) > 2 {
            lastDiagnostic = Date()
            let report: [String: Any] = ["position": position, "duration": duration, "paused": paused, "loaded": loaded, "pipActive": pip.active, "pipPreparing": pip.preparing, "quality": displayQuality, "recoveryAttempts": recovery.attempts, "reconnecting": reconnecting, "bufferedSeconds": engine.bufferedSeconds, "error": pip.error ?? message ?? engine.error ?? ""]
            if let bytes = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) { try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("SessionDiagnostics.json"), options: .atomic) }
        }
        #endif
    }
    func undoSkip() {
        guard let skipped else { return }
        seek(skipped.start); self.skipped = nil
    }
    func savePosition() {
        guard loaded, !opening else { return }
        library?.record(video, position: position, duration: duration, watchedSeconds: progress.takeSeconds())
        lastSave = Date()
    }
    private func reserveBandwidth(_ needed: Bool) {
        guard needed != bandwidthHeld, let service = library?.service else { return }
        bandwidthHeld = needed
        let previous = bandwidthTask, id = bandwidthID
        bandwidthTask = Task {
            await previous?.value
            if needed { await service.holdBackground(id) }
            else { await service.resumeBackground(id) }
        }
    }
    func close() {
        guard !closed else { return }
        closed = true; requestID = UUID(); sponsorTask?.cancel(); recoveryTask?.cancel(); recoveryTask = nil
        reserveBandwidth(false)
        savePosition(); library?.updateRecommendations()
        pip.shutdown(); engine.stop(); didUpdate = nil
    }
}
