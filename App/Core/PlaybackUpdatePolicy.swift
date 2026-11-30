import Foundation

enum PlaybackUpdatePolicy {
    static func interval(playing: Bool, busy: Bool, videoVisible: Bool, preciseTiming: Bool) -> TimeInterval? {
        if busy { return 0.25 }
        guard playing else { return nil }
        return videoVisible || preciseTiming ? 0.25 : 1
    }
}

/// iOS advances the lock-screen clock itself. Publish transitions and seeks
/// immediately, with an occasional correction during uninterrupted playback.
struct NowPlayingUpdateGate {
    struct State: Equatable {
        var id: String
        var title: String
        var artist: String
        var duration: Double
        var rate: Double
        var defaultRate: Double
        var ready: Bool
    }
    private var previous: (state: State, position: Double, date: Date)?

    mutating func shouldPublish(_ state: State, position: Double, now: Date = Date(), force: Bool = false) -> Bool {
        if !force, let previous, previous.state == state {
            let elapsed = max(0, now.timeIntervalSince(previous.date))
            let expected = min(state.duration, previous.position + elapsed * state.rate)
            if elapsed < 15, abs(position - expected) < 1 { return false }
        }
        previous = (state, position, now)
        return true
    }
}
