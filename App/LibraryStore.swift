import Foundation
import Observation
import UIKit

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
    var playlistVideoToAdd: Video?
    var playlistLink: PlaylistImportRequest?
    var playlistToOpen: String?
    private(set) var loadingPlaylists = Set<String>()
    private(set) var playlistErrors: [String: String] = [:]
    @ObservationIgnored private var playlistTasks: [String: Task<Void, Never>] = [:]
    let hackerTube = HackerTubeStore()
    let service = YouTubeService()
    let network = NetworkState.shared
    private let disk: DiskLibrary
    private let writer: LibraryWriter
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saveRevision = 0
    private let recommender = LocalRecommendations()
    @ObservationIgnored private lazy var discoveryLoader = DiscoveryLoader(service: service)
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var impressionSave: Task<Void, Never>?
    @ObservationIgnored private var rankingTask: Task<Void, Never>?
    @ObservationIgnored private var additions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var paginationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var avatarAttempts: [String: Date] = [:]
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private let visibilityHold = UUID()
    @ObservationIgnored private var visibilityTask: Task<Void, Never>?
    @ObservationIgnored private var deferredRanking = false
    @ObservationIgnored private var deferredDiscovery = false
    private var canSave = true

    init() {
        let base = URL.applicationSupportDirectory.appendingPathComponent("GlassTube", isDirectory: true)
        disk = DiskLibrary(url: base.appendingPathComponent("library.json"))
        writer = LibraryWriter(disk: disk)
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
        saveTask?.cancel(); saveRevision += 1
        let snapshot = data, revision = saveRevision, writer = writer
        let background = UIApplication.shared.beginBackgroundTask(withName: "Save Library")
        saveTask = Task { [weak self] in
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            do {
                // Coalesce bursts of refresh results and settings changes.
                try await Task.sleep(for: .milliseconds(150))
                try await writer.save(snapshot, revision: revision)
            }
            catch is CancellationError { }
            catch { self?.storageError = "Changes couldn’t be saved on this device: \(error.localizedDescription)" }
        }
    }

    func setForeground(_ value: Bool) {
        guard foreground != value else { return }
        foreground = value
        if !value {
            deferredRanking = deferredRanking || isRanking
            rankingTask?.cancel(); isRanking = false
            deferredDiscovery = deferredDiscovery || discoveryLoading || (data.recommendationsEnabled && discovery?.videos.isEmpty == true)
            discoveryTask?.cancel(); discoveryTask = nil; discoveryGeneration = UUID(); discoveryLoading = false
        }
        let previous = visibilityTask, service = service, id = visibilityHold
        visibilityTask = Task { [weak self] in
            // Serialize rapid lock/unlock changes so a stale hold cannot win.
            await previous?.value
            if value { await service.resumeBackground(id) }
            else { await service.holdBackground(id) }
            await ThumbnailPipeline.shared.setForeground(value)
            guard let self, value, self.foreground else { return }
            if self.deferredRanking { self.updateRecommendations() }
            if self.data.recommendationsEnabled && self.discovery == nil {
                Task { await self.prepareDiscovery() }
            } else if self.deferredDiscovery {
                self.deferredDiscovery = false
                // Keep the visibility task short; discovery owns its cancellation.
                Task { await self.loadMoreDiscovery() }
            }
        }
    }

    func importSubscriptions(at url: URL) async throws {
        guard canSave else { throw GlassTubeError.message("The existing library must be recovered before importing subscriptions.") }
        let batch = try JSONDecoder().decode(SubscriptionImport.self, from: Data(contentsOf: url))
        var updated = data
        try batch.apply(to: &updated)
        // Save successfully before publishing the new in-memory library.
        saveTask?.cancel(); saveRevision += 1
        let revision = saveRevision
        try await writer.save(updated, revision: revision)
        if saveRevision == revision { data = updated }
        else { try batch.apply(to: &data); persist() }
        updateRecommendations()
    }

    func isVisible(_ video: Video) -> Bool { ContentFilter.hiddenReason(video, library: data) == nil }
    func visible(_ videos: [Video]) -> [Video] { videos.filter(isVisible) }

    func loadAvatar(_ id: String) async {
        guard let channel = data.channels.first(where: { $0.id == id }), channel.avatarURL == nil,
              avatarAttempts[id].map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        do {
            // Cancel rows scrolled past before they start a metadata request.
            try await Task.sleep(for: .milliseconds(200))
            let profile = try await service.channelProfile(id)
            try Task.checkCancellation()
            avatarAttempts[id] = Date()
            guard let index = data.channels.firstIndex(where: { $0.id == id }) else { return }
            data.channels[index].updateProfile(from: profile); persist()
        } catch is CancellationError { }
        catch { avatarAttempts[id] = Date() }
    }

    func playlist(_ id: String) -> SavedPlaylist? { data.playlists.first { $0.id == id } }
    @discardableResult func createPlaylist(_ name: String, video: Video? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var playlist = SavedPlaylist(name: String(name.prefix(120)))
        if let video { playlist.append([video]) }
        data.playlists.insert(playlist, at: 0); persist()
        return playlist.id
    }
    func renamePlaylist(_ id: String, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = data.playlists.firstIndex(where: { $0.id == id && $0.isLocal }) else { return }
        data.playlists[index].name = String(name.prefix(120)); persist()
    }
    func deletePlaylist(_ id: String) {
        playlistTasks[id]?.cancel()
        data.playlists.removeAll { $0.id == id }; playlistErrors[id] = nil; persist()
    }
    func add(_ video: Video, toPlaylist id: String) {
        guard let index = data.playlists.firstIndex(where: { $0.id == id && $0.isLocal }) else { return }
        data.playlists[index].append([video]); persist()
    }
    func remove(_ ids: Set<String>, fromPlaylist id: String) {
        guard let index = data.playlists.firstIndex(where: { $0.id == id && $0.isLocal }) else { return }
        data.playlists[index].videos.removeAll { ids.contains($0.id) }; persist()
    }
    func movePlaylistVideos(_ id: String, from: IndexSet, to: Int) {
        guard let index = data.playlists.firstIndex(where: { $0.id == id && $0.isLocal }) else { return }
        data.playlists[index].move(from: from, to: to); persist()
    }
    func importPlaylist(_ input: String) async throws -> String {
        let remoteID = try PlaylistLink.parse(input)
        if let existing = data.playlists.first(where: { $0.youtubeID == remoteID }) { return existing.id }
        let page = try await service.playlist(remoteID)
        try Task.checkCancellation()
        if let existing = data.playlists.first(where: { $0.youtubeID == remoteID }) { return existing.id }
        var playlist = SavedPlaylist(name: page.title, youtubeID: remoteID)
        playlist.rememberOrder(page.videos)
        var cursor = page.continuation ?? VideoContinuation()
        cursor.pending = page.videos + cursor.pending
        playlist.continuation = cursor.hasMore ? cursor : nil; playlist.refreshedAt = Date()
        data.playlists.insert(playlist, at: 0); persist()
        await loadPlaylist(playlist.id)
        return playlist.id
    }
    func loadPlaylist(_ id: String, refresh: Bool = false) async {
        if let task = playlistTasks[id] { await task.value; if !refresh { return } }
        guard let playlist = playlist(id), let remoteID = playlist.youtubeID, refresh || playlist.hasMore || playlist.refreshedAt == nil else { return }
        loadingPlaylists.insert(id); playlistErrors[id] = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.loadingPlaylists.remove(id); self.playlistTasks[id] = nil }
            do {
                var updated = playlist
                let page: VideoPage
                if refresh || playlist.refreshedAt == nil {
                    let fresh = try await self.service.playlist(remoteID, force: refresh)
                    updated.name = fresh.title; updated.videos = []; updated.order = []
                    page = VideoPage(videos: fresh.videos, continuation: fresh.continuation)
                } else if let cursor = playlist.continuation {
                    page = try await self.service.morePlaylist(cursor)
                } else { return }
                updated.rememberOrder(page.videos + (page.continuation?.pending ?? []))
                let limit = updated.videos.isEmpty ? self.network.policy.initialVideos : self.network.policy.pageVideos
                let seen = Set(updated.videos.map(\.id))
                let candidates = page.videos.filter { !seen.contains($0.id) }
                let batchSize = max(6, limit * 2)
                let checked = await self.service.longForm(Array(candidates.prefix(batchSize)), limit: limit)
                try Task.checkCancellation()
                var cursor = page.continuation ?? VideoContinuation()
                cursor.pending = checked.remaining + Array(candidates.dropFirst(batchSize)) + cursor.pending
                updated.continuation = cursor.hasMore ? cursor : nil
                updated.append(checked.videos); updated.refreshedAt = Date()
                guard let index = self.data.playlists.firstIndex(where: { $0.id == id }) else { return }
                if checked.unverified > 0 || (checked.videos.isEmpty && !checked.remaining.isEmpty) {
                    self.playlistErrors[id] = "Some videos couldn’t be verified. Try again, or refresh the playlist."
                    // A failed refresh keeps the last playable page available.
                    if refresh && updated.videos.isEmpty { return }
                }
                self.data.playlists[index] = updated; self.persist()
            } catch is CancellationError { }
            catch { self.playlistErrors[id] = error.localizedDescription }
        }
        playlistTasks[id] = task
        await task.value
    }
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
        guard foreground, data.recommendationsEnabled else { return }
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
            guard foreground, generation == discoveryGeneration else { return }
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
        guard foreground, data.recommendationsEnabled else { return }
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
                guard generation == self.discoveryGeneration, !Task.isCancelled else { return }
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
        guard foreground, let snapshot = discovery else { return }
        let ranked = await recommender.rank(data, candidates: snapshot.videos, limit: snapshot.videos.count)
        guard foreground, generation == discoveryGeneration, !Task.isCancelled else { return }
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
        let known = Dictionary(data.feed.filter { $0.channelID == feed.channel.id }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let result = await service.verify(feed, limit: isPage ? network.policy.pageVideos : network.policy.initialVideos, known: known)
        guard !Task.isCancelled, data.channels.contains(where: { $0.id == feed.channel.id }) else { return 0 }
        merge(result, isPage: isPage)
        if result.unverified > 0 { refreshMessage = "Some uploads couldn’t be verified and were left out. Pull to retry." }
        return result.unverified
    }

    private func merge(_ result: VerifiedFeed, isPage: Bool = false) {
        let feed = result.feed
        guard data.channels.contains(where: { $0.id == feed.channel.id }) else { return }
        var merged = Dictionary(data.feed.filter { $0.channelID == feed.channel.id && !result.shorts.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for video in feed.videos { merged[video.id] = video }
        data.feed.removeAll { $0.channelID == feed.channel.id }
        let ordered = merged.values.sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        data.feed += isPage ? ordered : Array(ordered.prefix(100))
        data.feed.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        continuations[feed.channel.id] = feed.continuation; cursorLoaded.insert(feed.channel.id)
        if let index = data.channels.firstIndex(where: { $0.id == feed.channel.id }) { data.channels[index].updateProfile(from: feed.channel) }
    }

    func hasMoreUploads(_ channelID: String) -> Bool { !cursorLoaded.contains(channelID) || continuations[channelID] != nil }
    var hasMoreFeed: Bool { data.channels.contains { hasMoreUploads($0.id) } }
    var paginationError: String? { paginationErrors.values.first }

    func loadMoreFeed() async {
        guard !Task.isCancelled, loadingChannels.isEmpty, !isCheckingUploads, !data.channels.isEmpty else { return }
        let channels = data.channels
        for _ in channels.indices {
            guard !Task.isCancelled else { return }
            let channel = channels[nextFeedChannel % channels.count]; nextFeedChannel += 1
            guard hasMoreUploads(channel.id) else { continue }
            let count = data.feed.count
            await loadMore(channel)
            if data.feed.count > count || paginationErrors[channel.id] != nil { break }
        }
    }

    func loadMore(_ channel: Channel) async {
        guard !Task.isCancelled else { return }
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
            while !data.feed.contains(where: { !before.contains($0.id) }),
                  let cursor = continuations[channel.id], pages < 2, data.channels.contains(where: { $0.id == channel.id }) {
                let page = try await service.moreUploads(channel: channel, continuation: cursor)
                try Task.checkCancellation()
                await ingest(page, isPage: true); pages += 1
                if data.feed.contains(where: { !before.contains($0.id) }) { break }
                if continuations[channel.id]?.identity == cursor.identity { break }
            }
            try Task.checkCancellation()
            persist()
            let added = data.feed.filter { !before.contains($0.id) }
            if added.isEmpty, hasMoreUploads(channel.id) {
                paginationErrors[channel.id] = "No new uploads on this page. Try again to continue."
            }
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

    func refresh(force: Bool = true) async {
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
        // Start with missing channels, then the most recent uploads. Only a small
        // rolling window is in flight, rather than creating a task per subscription.
        let grouped = Dictionary(grouping: data.feed, by: { $0.channelID ?? "" })
        let channels = data.channels.filter { additions[$0.id] == nil }.sorted {
            let a = grouped[$0.id]?.first?.publishedAt ?? .distantFuture
            let b = grouped[$1.id]?.first?.publishedAt ?? .distantFuture
            return a == b ? $0.id < $1.id : a > b
        }
        let known = Dictionary(data.feed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let policy = network.policy, service = service
        var completed = 0, failedVerifications = 0
        await withTaskGroup(of: (Channel, Result<VerifiedFeed, Error>).self) { group in
            var iterator = channels.makeIterator()
            func enqueue(_ channel: Channel) {
                group.addTask {
                    do { return (channel, .success(try await service.refreshedFeed(channelID: channel.id, force: force, limit: policy.initialVideos, known: known))) }
                    catch { return (channel, .failure(error)) }
                }
            }
            for _ in 0..<policy.channelConcurrency { if let channel = iterator.next() { enqueue(channel) } }
            for await (channel, outcome) in group {
                if Task.isCancelled { group.cancelAll(); break }
                completed += 1; refreshProgress = "\(completed) of \(channels.count)"
                var connectionFailed = false
                switch outcome {
                case .success(let result):
                    merge(result); unverified += result.unverified
                    failedVerifications = result.feed.videos.isEmpty && result.unverified > 0 ? failedVerifications + 1 : 0
                case .failure(let error):
                    if !(error is CancellationError) { failures.append("\(channel.name): \(error.localizedDescription)") }
                    connectionFailed = error is YouTubeConnectionError
                }
                if connectionFailed || failedVerifications >= 2 { group.cancelAll(); break }
                if let until = await service.cooldownUntil, until > Date() {
                    failures.append("YouTube is limiting requests. Refresh after \(until.formatted(date: .omitted, time: .shortened)).")
                    group.cancelAll(); break
                }
                if completed % 8 == 0 { persist(); updateRecommendations() }
                if let channel = iterator.next() { enqueue(channel) }
            }
        }
        if failures.isEmpty && unverified == 0 && !Task.isCancelled { data.lastRefresh = Date() }
        var messages = failures
        if !failures.isEmpty && !data.feed.isEmpty { messages.append("Saved uploads are still available.") }
        if unverified > 0 { messages.append("\(unverified) uploads couldn’t be verified and were left out.") }
        refreshMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
        persist(); updateRecommendations()
    }

    func updateRecommendations() {
        rankingTask?.cancel()
        guard data.recommendationsEnabled else { recommendations = []; isRanking = false; deferredRanking = false; return }
        guard foreground else { deferredRanking = true; isRanking = false; return }
        deferredRanking = false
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
            for index in data.playlists.indices { data.playlists[index].videos.removeAll { $0.id == video.id } }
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
