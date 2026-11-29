import Foundation
import Observation

@MainActor @Observable
final class LibraryStore {
    private(set) var data: LibraryData
    private(set) var isRefreshing = false
    private(set) var refreshMessage: String?
    private(set) var refreshProgress = ""
    private(set) var recommendations: [RankedVideo] = []
    private(set) var embeddingAvailable = false
    private(set) var isRanking = false
    private(set) var loadingChannels = Set<String>()
    private(set) var paginationErrors: [String: String] = [:]
    private var continuations: [String: VideoContinuation] = [:]
    private var cursorLoaded = Set<String>()
    private var nextFeedChannel = 0
    private(set) var discovery: DiscoverySnapshot?
    private(set) var discoveryVideos: [Video] = []
    private(set) var discoveryLoading = false
    private(set) var discoveryError: String?
    private var discoveryKey = ""
    private var forceDiscoverySearch = false
    private var discoveryGeneration = UUID()
    private var discoveredPool: [Video] = []
    var storageError: String?
    let service = YouTubeService()
    private let disk: DiskLibrary
    private let recommender = LocalRecommendations()
    @ObservationIgnored private lazy var discoveryLoader = DiscoveryLoader(service: service)
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var impressionSave: Task<Void, Never>?
    @ObservationIgnored private var rankingTask: Task<Void, Never>?
    @ObservationIgnored private var additions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var paginationTasks: [String: Task<Void, Never>] = [:]
    private var canSave = true

    init() {
        let base = URL.applicationSupportDirectory.appendingPathComponent("GlassTube", isDirectory: true)
        disk = DiskLibrary(url: base.appendingPathComponent("library.json"))
        do {
            data = try disk.load()
            // Recover local imports created by the first version, which stored them in history.
            var seen = Set(data.imported.map(\.id))
            data.imported += data.history.map(\.video).filter { $0.sourceURL?.isFileURL == true && seen.insert($0.id).inserted }
        } catch {
            data = LibraryData(); canSave = false
            storageError = "Your saved library couldn’t be read. The original file has been preserved."
        }
    }

    func persist() {
        guard canSave else { return }
        do {
            var snapshot = data
            var counts: [String: Int] = [:]
            snapshot.feed = data.feed.filter { video in
                let key = video.channelID ?? ""; counts[key, default: 0] += 1
                return counts[key, default: 0] <= 100
            }
            try disk.save(snapshot)
        }
        catch { storageError = "Changes couldn’t be saved on this device: \(error.localizedDescription)" }
    }

    func importSubscriptions(at url: URL) throws {
        guard canSave else { throw GlassTubeError.message("The existing library must be recovered before importing subscriptions.") }
        let batch = try JSONDecoder().decode(SubscriptionImport.self, from: Data(contentsOf: url))
        var updated = data
        try batch.apply(to: &updated)
        // Save successfully before publishing the new in-memory library.
        try disk.save(updated)
        data = updated
        updateRecommendations()
    }

    func isVisible(_ video: Video) -> Bool { ContentFilter.hiddenReason(video, library: data) == nil }
    func visible(_ videos: [Video]) -> [Video] { videos.filter(isVisible) }
    func setAdaptiveQuality(_ value: Bool) { data.adaptiveQuality = value; persist() }
    func setHideSynthetic(_ value: Bool) { data.hideSyntheticContent = value; persist(); updateRecommendations() }
    func classify(_ video: Video, as kind: ContentOverrideKind?) {
        data.contentOverrides[video.id] = kind.map { ContentOverride(video: video, kind: $0) }
        persist(); updateRecommendations()
    }
    func block(_ video: Video) {
        guard let id = video.channelID else { return }
        data.blockedChannels[id] = Channel(id: id, name: video.channelName)
        persist(); updateRecommendations()
    }
    func unblock(_ id: String) { data.blockedChannels.removeValue(forKey: id); persist(); updateRecommendations() }
    var filteredVideos: [Video] {
        var seen = Set<String>()
        return (data.contentOverrides.values.filter { $0.kind == .hide }.map(\.video) + data.feed + discoveredPool)
            .filter { seen.insert($0.id).inserted && (data.contentOverrides[$0.id]?.kind == .hide || (data.hideSyntheticContent && data.contentOverrides[$0.id]?.kind != .allow && ContentFilter.disclosure($0) != nil)) }
    }
    func impression(_ video: Video) {
        let old = data.impressions[video.id]
        guard old == nil || Date().timeIntervalSince(old!.lastSeen) >= 6 * 3600 else { return }
        data.impressions[video.id] = VideoImpression(lastSeen: Date(), count: min(20, (old?.count ?? 0) + 1))
        if data.impressions.count > 1000 {
            data.impressions = Dictionary(uniqueKeysWithValues: data.impressions.sorted { $0.value.lastSeen > $1.value.lastSeen }.prefix(1000).map { ($0.key, $0.value) })
        }
        impressionSave?.cancel()
        impressionSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.persist()
        }
    }

    func prepareDiscovery(topicID: String? = nil, force: Bool = false) async {
        guard data.recommendationsEnabled else { return }
        let queries = DiscoveryCatalog.queries(library: data, topicID: topicID)
        let key = queries.joined(separator: "|")
        if key == discoveryKey, discovery != nil, !force { return }
        discoveryTask?.cancel(); discoveryTask = nil
        discoveryGeneration = UUID()
        let generation = discoveryGeneration
        discoveryKey = key; discoveryError = nil; discoveryLoading = false
        forceDiscoverySearch = force
        discovery = DiscoverySnapshot(sources: queries.map { DiscoverySource(query: $0) })
        discoveryVideos = []
        if !force, let cached = await discoveryLoader.cached(key) {
            guard generation == discoveryGeneration else { return }
            discovery = cached.value
            await rankDiscovery(append: false, generation: generation)
            guard generation == discoveryGeneration else { return }
            if cached.isFresh() { return }
            // Keep saved rows visible until a fresh first page succeeds.
            discovery = DiscoverySnapshot(sources: queries.map { DiscoverySource(query: $0) })
        }
        guard generation == discoveryGeneration else { return }
        for _ in 0..<min(3, queries.count) {
            guard generation == discoveryGeneration else { return }
            await loadMoreDiscovery()
            if discoveryError != nil { break }
        }
    }

    func loadMoreDiscovery() async {
        guard data.recommendationsEnabled else { return }
        if let task = discoveryTask { await task.value; return }
        guard let previous = discovery, previous.hasMore else { return }
        let generation = discoveryGeneration, key = discoveryKey
        let force = forceDiscoverySearch
        let previousVisible = Set(discoveryVideos.map(\.id))
        discoveryLoading = true; discoveryError = nil
        let task = Task { [weak self, discoveryLoader] in
            guard let self else { return }
            do {
                let next = try await discoveryLoader.next(previous, key: key, force: force)
                try Task.checkCancellation()
                guard generation == self.discoveryGeneration else { return }
                self.discovery = next
                await self.rankDiscovery(append: !previous.videos.isEmpty, generation: generation)
                if !self.discoveryVideos.contains(where: { !previousVisible.contains($0.id) }), next.hasMore {
                    self.discoveryError = "No new videos on this page. Load more to continue."
                }
            } catch is CancellationError { }
            catch { if generation == self.discoveryGeneration { self.discoveryError = error.localizedDescription } }
            if generation == self.discoveryGeneration { self.discoveryLoading = false }
        }
        discoveryTask = task
        await task.value
        if generation == discoveryGeneration { discoveryTask = nil }
    }

    private func rankDiscovery(append: Bool, generation: UUID) async {
        guard let snapshot = discovery else { return }
        let ranked = await recommender.rank(data, candidates: snapshot.videos, limit: snapshot.videos.count)
        guard generation == discoveryGeneration, !Task.isCancelled else { return }
        if append {
            var seen = Set(discoveryVideos.map(\.id))
            discoveryVideos = visible(discoveryVideos) + ranked.videos.map(\.video).filter { seen.insert($0.id).inserted }
        } else { discoveryVideos = ranked.videos.map(\.video) }
        var seen = Set<String>()
        discoveredPool = Array((snapshot.videos + discoveredPool).filter { seen.insert($0.id).inserted }.prefix(500))
        updateRecommendations()
    }

    func clearDiscoveryCache() async {
        discoveryTask?.cancel(); discoveryTask = nil; discoveryGeneration = UUID()
        discovery = nil; discoveryKey = ""; discoveryVideos = []; discoveredPool = []; discoveryLoading = false; discoveryError = nil
        await discoveryLoader.clear(); updateRecommendations()
    }

    func follow(_ input: String) async throws {
        let feed = try await service.resolveChannel(input)
        try Task.checkCancellation()
        guard !data.channels.contains(where: { $0.id == feed.channel.id }) else { throw GlassTubeError.message("You already follow \(feed.channel.name).") }
        data.channels.append(feed.channel)
        persist()
        // Dismiss the sheet as soon as the subscription is saved. Verification continues in the feed.
        additions[feed.channel.id] = Task { [weak self] in
            guard let self else { return }
            await self.ingest(feed)
            self.additions.removeValue(forKey: feed.channel.id)
            self.persist(); self.updateRecommendations()
        }
    }

    func followChannel(of video: Video) {
        guard let id = video.channelID, VideoLink.isChannelID(id), !data.channels.contains(where: { $0.id == id }) else { return }
        data.channels.append(Channel(id: id, name: video.channelName)); persist(); updateRecommendations()
        additions[id] = Task { [weak self] in
            guard let self else { return }
            do { await self.ingest(try await self.service.feed(channelID: id)) }
            catch { if !Task.isCancelled { self.refreshMessage = error.localizedDescription } }
            self.additions.removeValue(forKey: id)
            self.persist(); self.updateRecommendations()
        }
    }

    var isCheckingUploads: Bool { isRefreshing || !additions.isEmpty }

    func unfollow(_ channel: Channel) {
        additions.removeValue(forKey: channel.id)?.cancel()
        paginationTasks.removeValue(forKey: channel.id)?.cancel()
        data.channels.removeAll { $0.id == channel.id }
        data.feed.removeAll { $0.channelID == channel.id }
        continuations.removeValue(forKey: channel.id); cursorLoaded.remove(channel.id); paginationErrors.removeValue(forKey: channel.id)
        persist(); updateRecommendations()
    }

    @discardableResult private func ingest(_ feed: ParsedFeed, isPage: Bool = false) async -> Int {
        let filtered = await service.longForm(feed.videos, limit: isPage ? 12 : 4)
        guard !Task.isCancelled, data.channels.contains(where: { $0.id == feed.channel.id }) else { return 0 }
        var merged = Dictionary(data.feed.filter { $0.channelID == feed.channel.id && !filtered.shorts.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for video in filtered.videos { merged[video.id] = video }
        data.feed.removeAll { $0.channelID == feed.channel.id }
        let ordered = merged.values.sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        data.feed += isPage ? ordered : Array(ordered.prefix(100))
        data.feed.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        var next = feed.continuation ?? VideoContinuation()
        next.pending = filtered.remaining + next.pending
        continuations[feed.channel.id] = next.hasMore ? next : nil; cursorLoaded.insert(feed.channel.id)
        if let index = data.channels.firstIndex(where: { $0.id == feed.channel.id }) { data.channels[index].name = feed.channel.name }
        if filtered.unverified > 0 { refreshMessage = "Some uploads couldn’t be verified and were left out. Pull to retry." }
        return filtered.unverified
    }

    func hasMoreUploads(_ channelID: String) -> Bool { !cursorLoaded.contains(channelID) || continuations[channelID] != nil }
    var hasMoreFeed: Bool { data.channels.contains { hasMoreUploads($0.id) } }
    var paginationError: String? { paginationErrors.values.first }

    func loadMoreFeed() async {
        guard loadingChannels.isEmpty, !isCheckingUploads, !data.channels.isEmpty else { return }
        let channels = data.channels
        for _ in channels.indices {
            let channel = channels[nextFeedChannel % channels.count]; nextFeedChannel += 1
            guard hasMoreUploads(channel.id) else { continue }
            let count = data.feed.count
            await loadMore(channel)
            if data.feed.count > count || paginationErrors[channel.id] != nil { break }
        }
    }

    func loadMore(_ channel: Channel) async {
        if let existing = paginationTasks[channel.id] { await existing.value; return }
        // Appending rows changes the lazy footer's identity. Finish saving and ranking
        // the fetched page even when SwiftUI cancels the footer's task in that update.
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performLoadMore(channel)
        }
        paginationTasks[channel.id] = task
        await task.value
        paginationTasks.removeValue(forKey: channel.id)
    }

    private func performLoadMore(_ channel: Channel) async {
        guard !loadingChannels.contains(channel.id), !isCheckingUploads, hasMoreUploads(channel.id) else { return }
        loadingChannels.insert(channel.id); paginationErrors.removeValue(forKey: channel.id)
        defer { loadingChannels.remove(channel.id) }
        let before = Set(data.feed.map(\.id))
        do {
            if !cursorLoaded.contains(channel.id) {
                let first = try await service.feed(channelID: channel.id)
                await ingest(first, isPage: true)
            }
            var pages = 0
            while let cursor = continuations[channel.id], pages < 8, data.channels.contains(where: { $0.id == channel.id }) {
                let page = try await service.moreUploads(channel: channel, continuation: cursor)
                try Task.checkCancellation()
                await ingest(page, isPage: true); pages += 1
                if data.feed.contains(where: { !before.contains($0.id) }) { break }
            }
            try Task.checkCancellation()
            persist()
            let added = data.feed.filter { !before.contains($0.id) }
            if data.recommendationsEnabled && !added.isEmpty {
                await rankingTask?.value
                let ranked = await recommender.rank(data, candidates: added, limit: added.count)
                guard !Task.isCancelled, data.recommendationsEnabled else { return }
                var seen = Set(recommendations.map(\.id)); let available = Set(data.feed.map(\.id))
                recommendations += ranked.videos.filter { available.contains($0.id) && seen.insert($0.id).inserted && data.feedback[$0.id]?.kind != .notInterested }
            }
        } catch is CancellationError { }
        catch { paginationErrors[channel.id] = error.localizedDescription }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        if let until = await service.cooldownUntil, until > Date() {
            refreshMessage = "YouTube is limiting requests. Refresh after \(until.formatted(date: .omitted, time: .shortened))."
            return
        }
        isRefreshing = true; refreshMessage = nil
        paginationErrors = [:]
        defer { isRefreshing = false; refreshProgress = "" }
        for task in paginationTasks.values { await task.value }
        var failures: [String] = [], unverified = 0
        let channels = data.channels
        for (index, channel) in channels.enumerated() {
            if Task.isCancelled { break }
            if let addition = additions[channel.id] { await addition.value; continue }
            refreshProgress = "\(index + 1) of \(channels.count)"
            do {
                let feed = try await service.feed(channelID: channel.id)
                unverified += await ingest(feed)
                persist()
                if let until = await service.cooldownUntil, until > Date() {
                    failures.append("YouTube is limiting requests. Refresh after \(until.formatted(date: .omitted, time: .shortened)).")
                    break
                }
                if index % 8 == 7 { updateRecommendations() }
            } catch is CancellationError { break }
            catch {
                failures.append("\(channel.name): \(error.localizedDescription)")
                if let until = await service.cooldownUntil, until > Date() { break }
            }
        }
        if failures.isEmpty && !Task.isCancelled { data.lastRefresh = Date() }
        var messages = failures
        if !failures.isEmpty && !data.feed.isEmpty { messages.append("Saved uploads are still available.") }
        if unverified > 0 { messages.append("\(unverified) uploads couldn’t be verified and were left out.") }
        refreshMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
        persist(); updateRecommendations()
    }

    func updateRecommendations() {
        rankingTask?.cancel()
        guard data.recommendationsEnabled else { recommendations = []; isRanking = false; return }
        let snapshot = data
        discoveryVideos = visible(discoveryVideos)
        var visibleIDs = Set(discoveryVideos.map(\.id))
        let completed = Set(data.history.filter(\.isComplete).map(\.id))
        discoveryVideos += visible(discovery?.videos ?? []).filter { !completed.contains($0.id) && visibleIDs.insert($0.id).inserted }
        let available = Set((data.feed + data.saved + discoveredPool).map(\.id))
        let candidates = Array(data.feed.prefix(300)) + discoveredPool + data.saved.filter(\.isYouTube) + recommendations.map(\.video).filter { available.contains($0.id) }
        let limit = max(100, recommendations.count)
        isRanking = true
        rankingTask = Task { [weak self, recommender] in
            let ranked = await recommender.rank(snapshot, candidates: candidates, limit: limit)
            guard !Task.isCancelled, let self else { return }
            self.recommendations = ranked.videos; self.embeddingAvailable = ranked.modelAvailable; self.isRanking = false
        }
    }

    func toggleSaved(_ video: Video) {
        if data.saved.contains(where: { $0.id == video.id }) { data.saved.removeAll { $0.id == video.id } }
        else { data.saved.insert(video, at: 0) }
        persist(); updateRecommendations()
    }
    func feedback(_ kind: FeedbackKind?, for video: Video) {
        data.feedback[video.id] = kind.map { VideoFeedback(video: video, kind: $0) }
        persist(); updateRecommendations()
    }
    func resetRecommendations() {
        data.feedback = [:]; data.recommendationResetAt = Date()
        persist(); updateRecommendations()
    }
    func setRecommendations(_ enabled: Bool) {
        data.recommendationsEnabled = enabled
        if !enabled {
            discoveryTask?.cancel(); discoveryTask = nil; discoveryGeneration = UUID()
            discoveryLoading = false; discoveryKey = ""
        }
        persist(); updateRecommendations()
    }
    func setInterests(_ text: String) {
        data.interests = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        persist(); updateRecommendations()
    }

    func record(_ video: Video, position: Double, duration: Double, watchedSeconds: Double = 0) {
        guard position.isFinite, duration.isFinite, position >= 0, duration > 0 else { return }
        let previous = data.history.first { $0.id == video.id }
        let watched = (previous?.watchedSeconds ?? min(previous?.position ?? 0, 60)) + max(0, watchedSeconds.isFinite ? watchedSeconds : 0)
        data.history.removeAll { $0.id == video.id }
        data.history.insert(WatchRecord(video: video, watchedAt: Date(), position: position, duration: duration, watchedSeconds: min(duration, watched)), at: 0)
        data.history = Array(data.history.prefix(150))
        persist()
    }
    func removeHistory(_ id: String) { data.history.removeAll { $0.id == id }; persist(); updateRecommendations() }
    func clearHistory() { data.history = []; persist(); updateRecommendations() }
    func addImport(_ video: Video) { data.imported.insert(video, at: 0); persist() }
    func removeImport(_ video: Video) {
        guard let url = video.resolvedSourceURL(), url.isFileURL else { return }
        let directory = URL.applicationSupportDirectory.appendingPathComponent("GlassTube/Media", isDirectory: true).standardizedFileURL
        guard url.standardizedFileURL.deletingLastPathComponent() == directory else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            data.imported.removeAll { $0.id == video.id }; data.saved.removeAll { $0.id == video.id }; data.history.removeAll { $0.id == video.id }
            persist(); updateRecommendations()
        } catch { storageError = error.localizedDescription }
    }
    func setSponsorBlock(_ enabled: Bool) { data.sponsorBlockEnabled = enabled; persist() }
    func setBackgroundPlayback(_ enabled: Bool) { data.backgroundPlayback = enabled; persist() }
    func setResolution(_ value: Int) { data.preferredResolution = value; persist() }
    func setSpeed(_ value: Double) { data.playbackSpeed = value; persist() }
    func resumePosition(for video: Video) -> Double {
        guard let record = data.history.first(where: { $0.id == video.id }), record.position > 5, record.position < record.duration - 10 else { return 0 }
        return record.position
    }
}
