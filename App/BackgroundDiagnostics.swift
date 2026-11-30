#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Run only in the disposable demonstration simulator with the local NASA film.
/// Real Home/foreground transitions are supplied through Device Hub.
@MainActor enum BackgroundDiagnostics {
    static func run(playback: PlaybackController, library: LibraryStore) async {
        var checks: [String: Bool] = [:], measurements: [String: Double] = [:]
        var stage = "Starting local playback"
        func report(_ error: String? = nil, complete: Bool = false) {
            let result: [String: Any] = ["stage": stage, "checks": checks, "measurements": measurements, "error": error ?? "", "complete": complete]
            if let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("BackgroundDiagnostics.json"), options: .atomic)
            }
        }
        func wait(seconds: Double = 20, until condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition() {
                guard Date() < deadline else { throw GlassTubeError.message("Timed out: \(stage)") }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        report()
        do {
            guard let video = library.data.imported.first(where: { $0.id == "nasa-earth-demo" }) else {
                throw GlassTubeError.message("This audit requires the isolated NASA demonstration library.")
            }
            playback.play(video, library: library)
            try await wait { playback.session?.loaded == true && playback.session?.opening == false }
            guard let session = playback.session else { return }
            try await Task.sleep(for: .seconds(2))
            checks["visiblePolling"] = session.engine.pollingInterval == 0.25
            checks["surfaceAttached"] = session.engine.surface().superview != nil

            stage = "Checking paused timers"; report()
            session.setPaused(true)
            try await wait { session.engine.pollingInterval == nil }
            let pausedTicks = session.engine.timerFireCount
            try await Task.sleep(for: .seconds(1.5))
            checks["pausedTimerStopped"] = pausedTicks == session.engine.timerFireCount
            let pausedPosition = session.position
            session.setPaused(false)
            try await wait { !session.paused && session.position > pausedPosition + 0.5 }
            checks["resumeRestartsPolling"] = session.engine.pollingInterval == 0.25

            stage = "Checking minimized playback"; report()
            playback.minimize()
            checks["minimizedPolling"] = session.engine.pollingInterval == 1
            let minimizedTicks = session.engine.timerFireCount, minimizedPosition = session.position
            try await Task.sleep(for: .seconds(3.2))
            measurements["minimizedTimerFires"] = Double(session.engine.timerFireCount - minimizedTicks)
            checks["minimizedProgress"] = session.position > minimizedPosition + 2
            checks["minimizedTimerBudget"] = session.engine.timerFireCount - minimizedTicks <= 4
            session.engine.setPreciseTiming(true)
            checks["sponsorTimingPreserved"] = session.engine.pollingInterval == 0.25
            session.engine.setPreciseTiming(false)

            stage = "Waiting for Home"; report()
            try await wait(seconds: 120) { UIApplication.shared.applicationState == .background }
            let backgroundStart = session.position, backgroundTicks = session.engine.timerFireCount
            stage = "Playing in background"; report()
            try await Task.sleep(for: .seconds(10))
            measurements["backgroundAdvance"] = session.position - backgroundStart
            measurements["backgroundTimerFires"] = Double(session.engine.timerFireCount - backgroundTicks)
            checks["backgroundAudioProgress"] = session.position > backgroundStart + 7
            checks["backgroundPolling"] = session.engine.pollingInterval == 1
            checks["backgroundTimerBudget"] = session.engine.timerFireCount - backgroundTicks <= 11
            checks["backgroundNoError"] = session.message == nil && session.engine.error == nil

            stage = "Waiting for foreground"; report()
            try await wait(seconds: 120) { UIApplication.shared.applicationState == .active }
            playback.expand()
            try await Task.sleep(for: .seconds(1))
            checks["foregroundPollingRestored"] = session.engine.pollingInterval == 0.25
            checks["foregroundProgress"] = session.position > backgroundStart + 8
            checks["foregroundSurfaceAttached"] = session.engine.surface().superview != nil

            stage = "Checking end-of-video advancement"; report()
            let next = Video(id: "nasa-background-next", title: video.title, channelName: video.channelName, sourceURL: video.sourceURL)
            playback.play([video, next], startingAt: video, title: "Background audit", library: library)
            try await wait { playback.session?.loaded == true && playback.session?.opening == false }
            playback.minimize()
            session.seek(max(0, session.duration - 0.5))
            try await wait { playback.session?.video.id == next.id && playback.session?.loaded == true && playback.session?.opening == false }
            checks["queueAdvancesWithSlowerPolling"] = playback.queue?.current?.id == next.id
            playback.stop()
            checks["stopRemovesTimer"] = session.engine.pollingInterval == nil
            stage = "Complete"; report(checks.values.allSatisfy { $0 } ? nil : "A runtime check failed", complete: true)
        } catch { playback.stop(); report(error.localizedDescription) }
    }
}
#endif
