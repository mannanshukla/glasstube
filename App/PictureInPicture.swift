import AetherEngine
import AVKit
import Observation

/// PiP shares Aether's playing layer, preserving quality, audio, and the clock.
@MainActor @Observable final class PictureInPicture: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private(set) var preparing = false
    private(set) var active = false
    var usesPlayer: Bool { preparing || active }
    var error: String?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private weak var engine: MediaEngine?
    @ObservationIgnored var didStart: (() -> Void)?
    @ObservationIgnored var restoreUI: ((@escaping (Bool) -> Void) -> Void)?
    @ObservationIgnored var didStop: ((Double, Bool, Bool) -> Void)?
    private var restoreRequested = false
    private var generation = UUID()
    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func start(engine: MediaEngine) async throws {
        guard Self.supported, let player = engine.player else { throw GlassTubeError.message("Picture in Picture isn’t supported on this device.") }
        guard !usesPlayer else { return }
        generation = UUID(); let request = generation
        self.engine = engine; preparing = true; error = nil; restoreRequested = false
        let controller: AVPictureInPictureController?
        if let layer = player.nativePlayerLayer { controller = AVPictureInPictureController(playerLayer: layer) }
        else { controller = player.softwarePiPSource?.makePictureInPictureController() }
        guard let controller else { preparing = false; throw GlassTubeError.message("Picture in Picture isn’t available for this video yet.") }
        self.controller = controller; controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        player.pictureInPictureActive = true
        do {
            let deadline = Date().addingTimeInterval(10)
            while !controller.isPictureInPicturePossible {
                guard Date() < deadline, request == generation else { throw GlassTubeError.message("Picture in Picture is unavailable right now. Try again with the video open.") }
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            controller.startPictureInPicture()
            while !active {
                if let error { throw GlassTubeError.message(error) }
                guard Date() < deadline, request == generation else { throw GlassTubeError.message("Picture in Picture didn’t start. Try again.") }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch { if request == generation { shutdown() }; throw error }
    }
    func returnToApp() { restoreRequested = true; controller?.stopPictureInPicture() }
    func shutdown() {
        generation = UUID(); controller?.delegate = nil; controller?.stopPictureInPicture(); controller = nil
        engine?.player?.pictureInPictureActive = false
        preparing = false; active = false; engine = nil
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        preparing = false; active = true; didStart?()
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        self.error = error.localizedDescription; preparing = false; engine?.player?.pictureInPictureActive = false
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        let position = engine?.position ?? 0, paused = engine?.paused ?? true, restore = restoreRequested
        active = false; preparing = false; engine?.player?.pictureInPictureActive = false
        self.controller?.delegate = nil; self.controller = nil
        didStop?(position, paused, restore)
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoreRequested = true
        if let restoreUI { restoreUI(completionHandler) } else { completionHandler(false) }
    }
}
