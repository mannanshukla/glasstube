import Foundation
import Network
import Observation

@MainActor @Observable final class NetworkState {
    static let shared = NetworkState()
    // Be conservative until the first path update arrives.
    private(set) var policy = FeedLoadingPolicy(expensive: true)
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let policy = FeedLoadingPolicy(expensive: path.isExpensive, constrained: path.isConstrained)
            Task { @MainActor in self.policy = policy }
        }
        monitor.start(queue: DispatchQueue(label: "GlassTube.NetworkPath", qos: .utility))
    }
}
