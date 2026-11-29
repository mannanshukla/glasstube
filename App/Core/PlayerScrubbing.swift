import Foundation

struct PlayerScrubbing {
    private(set) var position: Double
    let start: Double
    private let duration: Double
    private let width: Double
    private var lastX = 0.0
    init(position: Double, duration: Double, width: Double) {
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.width = max(1, width.isFinite ? width : 1)
        self.position = min(self.duration, max(0, position.isFinite ? position : 0))
        start = self.position
    }
    mutating func update(x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return }
        // Moving vertically away from the starting point reduces scrub speed.
        // Integrating the horizontal delta prevents jumps when precision changes.
        let precision = abs(y) >= 120 ? 0.25 : abs(y) >= 60 ? 0.5 : 1
        let secondsPerWidth = min(180, max(30, duration / 10))
        position = min(duration, max(0, position + (x - lastX) / width * secondsPerWidth * precision))
        lastX = x
    }
}
