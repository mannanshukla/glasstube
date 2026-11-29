#if DEBUG
import Foundation

/// Opt-in, read-only device smoke check. No changes to subscriptions or history.
enum DiscoveryDiagnostics {
    static func run(channel: String, service: YouTubeService) async {
        var report: [String: Any] = ["startedAt": Date().description]
        do {
            let feed = try await service.resolveChannel(channel)
            let checked = await service.longForm(feed.videos)
            report["channel"] = feed.channel.name; report["uploads"] = feed.videos.count
            report["verified"] = checked.videos.count; report["unverified"] = checked.unverified; report["shorts"] = checked.shorts.count
            var library = LibraryData(); library.channels = [feed.channel]; library.feed = checked.videos
            let ranked = await LocalRecommendations().rank(library)
            report["onDeviceModelAvailable"] = ranked.modelAvailable; report["recommendations"] = ranked.videos.count
            let search = try await service.search(feed.channel.name)
            report["searchResults"] = search.videos.count
            let cached = try await service.search(feed.channel.name)
            report["searchCacheHit"] = cached.fromCache
            if let video = checked.videos.first {
                let comments = try await service.comments(for: video.id)
                report["comments"] = comments.comments.count; report["hasMoreComments"] = comments.continuation != nil
            }
        } catch { report["error"] = error.localizedDescription }
        report["finishedAt"] = Date().description
        let url = URL.documentsDirectory.appendingPathComponent("DiscoveryDiagnostics.json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url, options: .atomic) }
    }
}
#endif
