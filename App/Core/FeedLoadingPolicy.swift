import Foundation

struct FeedLoadingPolicy: Sendable {
    var expensive = false
    var constrained = false
    var conservesData: Bool { expensive || constrained }
    var channelConcurrency: Int { conservesData ? 2 : 3 }
    var initialVideos: Int { conservesData ? 2 : 4 }
    var pageVideos: Int { conservesData ? 6 : 12 }
    var forwardBufferSegments: Int { conservesData ? 3 : 8 }
    func shouldYieldFeed(bufferedSeconds: Double, wasYielding: Bool) -> Bool {
        // Resume below even a three-segment buffer of two-second segments.
        conservesData && bufferedSeconds < (wasYielding ? 4 : 2)
    }
    func initialResolution(maximum: Int, adaptive: Bool) -> Int {
        guard adaptive else { return maximum }
        return min(maximum, constrained ? 480 : expensive ? 720 : maximum)
    }
}

struct VerifiedFeed: Sendable {
    var feed: ParsedFeed
    var unverified: Int
    var shorts: Set<String>
}
