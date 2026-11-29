import Foundation

/// Bounded per-incident recovery. Seeking, intentional pauses and EOF aren't stalls.
struct PlaybackRecovery {
    enum Action: Equatable { case refresh, lowerQuality }
    private(set) var attempts = 0
    private(set) var exhausted = false
    private var stalledSince: Date?
    private var healthySince: Date?
    private var lastAttempt = Date.distantPast
    private var lastPosition: Double?

    mutating func evaluate(now: Date, position: Double, loaded: Bool, buffering: Bool, failed: Bool,
                           paused: Bool, atEnd: Bool, seeking: Bool) -> Action? {
        guard !paused, !atEnd, !seeking else { stalledSince = nil; healthySince = nil; lastPosition = position; return nil }
        let advancing = lastPosition.map { position > $0 + 0.02 } ?? false
        lastPosition = position
        if loaded && advancing && !buffering && !failed {
            stalledSince = nil
            if healthySince == nil { healthySince = now }
            if now.timeIntervalSince(healthySince!) >= 60 { attempts = 0; exhausted = false }
            return nil
        }
        healthySince = nil
        if stalledSince == nil { stalledSince = now }
        let timedOut = now.timeIntervalSince(stalledSince!) >= (loaded ? 12 : 25)
        guard now.timeIntervalSince(lastAttempt) >= 5, failed || timedOut else { return nil }
        guard attempts < 3 else { exhausted = true; return nil }
        let action: Action = failed && attempts == 0 ? .refresh : .lowerQuality
        attempts += 1; lastAttempt = now; stalledSince = nil
        return action
    }
    static func lowerResolution(_ current: Int) -> Int {
        [2160, 1440, 1080, 720, 480, 360].first { $0 < current } ?? 360
    }
}
