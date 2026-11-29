import Foundation

/// Count media time that actually advances during playback. Seeks and stalls do not train ranking.
struct WatchProgress {
    private var previous: (position: Double, date: Date)?
    private(set) var seconds = 0.0
    mutating func sample(position: Double, playing: Bool, speed: Double, now: Date = Date()) {
        defer { previous = (position, now) }
        guard playing, position.isFinite, speed.isFinite, let previous else { return }
        let elapsed = now.timeIntervalSince(previous.date), advance = position - previous.position
        guard elapsed > 0, elapsed < 5, advance > 0, advance <= elapsed * speed + 0.6 else { return }
        seconds += min(advance, elapsed * speed)
    }
    mutating func takeSeconds() -> Double { let value = seconds; seconds = 0; return value }
    mutating func resetSample() { previous = nil }
}
