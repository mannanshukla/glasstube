import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback = PlaybackController()
    @State private var sheet: Sheet?
    @State private var importFile = false
    @State private var importError: String?
    @State private var tab = 0
    @State private var searchInput = ""
    @State private var searchSubmission = 0
    enum Sheet: String, Identifiable {
        case channel, video, settings
        #if DEBUG
        case hackerTube
        #endif
        var id: String { rawValue }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Subscriptions", systemImage: "play.rectangle", value: 0) {
                NavigationStack {
                    FeedView(play: play, addChannel: { sheet = .channel }, openVideo: { sheet = .video })
                        .navigationTitle("Subscriptions").toolbar { primaryToolbar }
                }.transformEnvironment(\.paginationEnabled) { $0 = $0 && tab == 0 }
            }
            Tab("Channels", systemImage: "dot.radiowaves.left.and.right", value: 1) {
                NavigationStack {
                    ChannelsView(add: { sheet = .channel }, play: play)
                        .navigationTitle("Channels")
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Follow channel", systemImage: "plus") { sheet = .channel } } }
                }.transformEnvironment(\.paginationEnabled) { $0 = $0 && tab == 1 }
            }
            if library.data.recommendationsEnabled {
                Tab("Discover", systemImage: "safari", value: 4) {
                    NavigationStack { DiscoverView(play: play).navigationTitle("Discover") }
                        .transformEnvironment(\.paginationEnabled) { $0 = $0 && tab == 4 }
                }
            }
            Tab("Library", systemImage: "bookmark", value: 2) {
                NavigationStack {
                    LibraryView(play: play, importFile: { importFile = true })
                        .navigationTitle("Library")
                        .navigationDestination(item: Binding(get: { library.playlistToOpen }, set: { library.playlistToOpen = $0 })) { PlaylistDetailView(id: $0) }
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { sheet = .settings } } }
                }.transformEnvironment(\.paginationEnabled) { $0 = $0 && tab == 2 }
            }
            Tab("Search", systemImage: "magnifyingglass", value: 3, role: .search) {
                NavigationStack { SearchView(input: $searchInput, submission: searchSubmission, play: play).navigationTitle("Search") }
                    .transformEnvironment(\.paginationEnabled) { $0 = $0 && tab == 3 }
            }
        }
    }

    var body: some View {
        tabs.searchable(text: $searchInput, prompt: "Search YouTube")
        .tabViewSearchActivation(.searchTabSelection)
        .onSubmit(of: .search) { tab = 3; searchSubmission += 1 }
        .tabViewBottomAccessory(isEnabled: playback.session != nil && !playback.isPresented) {
            if let session = playback.session { MiniPlayer(session: session) }
        }
        .environment(\.paginationEnabled, !playback.isPresented && sheet == nil && !importFile && library.playlistVideoToAdd == nil && library.playlistLink == nil)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .channel: FollowChannelSheet()
            case .video: OpenVideoSheet(play: { video in self.sheet = nil; Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); play(video) } }, importFile: { self.sheet = nil; importFile = true }, playlist: { id in self.sheet = nil; Task { @MainActor in try? await Task.sleep(for: .milliseconds(350)); library.playlistLink = PlaylistImportRequest(input: id) } })
            case .settings: SettingsView()
            #if DEBUG
            case .hackerTube: NavigationStack { HackerTubeView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil } } } }
                    .environment(\.paginationEnabled, !playback.isPresented)
            #endif
            }
        }
        .sheet(item: Binding(get: { library.playlistVideoToAdd }, set: { library.playlistVideoToAdd = $0 })) { AddToPlaylistSheet(video: $0) }
        .sheet(item: Binding(get: { library.playlistLink }, set: { library.playlistLink = $0 })) { ImportPlaylistSheet(input: $0.input) }
        .fullScreenCover(isPresented: $playback.isPresented) {
            if let session = playback.session { PlayerView(session: session) }
        }
        .environment(playback)
        .onChange(of: playback.isPresented) { _, _ in playback.presentationChanged() }
        .onChange(of: library.playlistToOpen) { _, id in if id != nil { tab = 2 } }
        .onChange(of: scenePhase, initial: true) { _, phase in
            library.setForeground(phase != .background)
            playback.sceneChanged(phase, library: library)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await ThumbnailPipeline.shared.releaseMemory() }
        }
        .fileImporter(isPresented: $importFile, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: false) { result in
            Task {
                do {
                    guard let source = try result.get().first else { return }
                    let video = try await Task.detached(priority: .userInitiated) {
                        let access = source.startAccessingSecurityScopedResource()
                        defer { if access { source.stopAccessingSecurityScopedResource() } }
                        let directory = URL.applicationSupportDirectory.appendingPathComponent("GlassTube/Media", isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
                        try FileManager.default.copyItem(at: source, to: destination)
                        return Video(id: UUID().uuidString, title: source.deletingPathExtension().lastPathComponent, channelName: "On this iPhone", sourceURL: destination)
                    }.value
                    library.addImport(video); play(video)
                } catch { importError = error.localizedDescription }
            }
        }
        .alert("Couldn’t open file", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) { Button("OK") { importError = nil } } message: { Text(importError ?? "") }
        .alert("Library storage", isPresented: Binding(get: { library.storageError != nil }, set: { if !$0 { library.storageError = nil } })) { Button("OK") { library.storageError = nil } } message: { Text(library.storageError ?? "") }
        .task {
            library.updateRecommendations()
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--show-hackertube") { tab = 2; sheet = .hackerTube }
            if args.contains("--import-subscriptions") {
                do { try await library.importSubscriptions(at: URL.documentsDirectory.appendingPathComponent("SubscriptionImport.json")) }
                catch { library.storageError = error.localizedDescription }
            }
            if let index = args.firstIndex(of: "--open-video"), args.indices.contains(index + 1), let link = try? VideoLink.parse(args[index + 1]) { open(link) }
            if let index = args.firstIndex(of: "--check-channel"), args.indices.contains(index + 1) { await DiscoveryDiagnostics.run(channel: args[index + 1], service: library.service) }
            #if targetEnvironment(simulator)
            if args.contains("--audit-background") { await BackgroundDiagnostics.run(playback: playback, library: library) }
            if args.contains("--audit-playlists") { tab = 2; await PlaylistDiagnostics.run(playback: playback, library: library) }
            if let index = args.firstIndex(of: "--audit-playback"), args.indices.contains(index + 1) { await PlaybackMemoryAudit.run(playback: playback, library: library, videoID: args[index + 1]) }
            #endif
            #endif
            #if DEBUG
            if args.contains("--skip-refresh") { return }
            #endif
            if library.data.lastRefresh.map({ Date().timeIntervalSince($0) > 900 }) ?? true { await library.refresh(force: false) }
        }
        .task(id: library.data.recommendationsEnabled) {
            if library.data.recommendationsEnabled { await library.prepareDiscovery() }
        }
    }
    @ToolbarContentBuilder private var primaryToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Settings", systemImage: "gearshape") { sheet = .settings } }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Open video", systemImage: "link") { sheet = .video }
            Button("Follow channel", systemImage: "plus") { sheet = .channel }
        }
    }
    private func play(_ video: Video) { playback.play(video, library: library) }
    private func open(_ link: VideoLink) {
        switch link {
        case .youtube(let id): play(.youtube(id))
        case .playlist(let id): library.playlistLink = PlaylistImportRequest(input: id)
        case .direct(let url): play(Video(id: url.absoluteString, title: url.deletingPathExtension().lastPathComponent, channelName: url.host ?? "Video", sourceURL: url))
        }
    }
}

struct FeedView: View {
    @Environment(LibraryStore.self) private var library
    let play: (Video) -> Void
    let addChannel: () -> Void
    let openVideo: () -> Void
    @State private var mode = 1
    private var videos: [Video] { library.visible(mode == 0 && library.data.recommendationsEnabled ? library.recommendations.map(\.video) : library.data.feed) }
    private var continuing: [WatchRecord] { Array(library.data.history.filter { $0.position > 5 && $0.position < $0.duration - 10 && !$0.isComplete && library.isVisible($0.video) }.prefix(8)) }
    var body: some View {
        let videos = self.videos, continuing = self.continuing
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if library.data.recommendationsEnabled {
                    Picker("Feed", selection: $mode) { Text("For You").tag(0); Text("Latest").tag(1) }.pickerStyle(.segmented)
                }
                if library.isCheckingUploads {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Updating\(library.refreshProgress.isEmpty ? "" : " · " + library.refreshProgress)").font(.footnote).foregroundStyle(.secondary) }
                }
                if let message = library.refreshMessage { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if !continuing.isEmpty {
                    Text("Continue Watching").font(.title3.bold())
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(continuing) { record in
                                VStack(alignment: .leading, spacing: 8) {
                                    VideoCard(video: record.video, play: { play(record.video) }, compact: true)
                                    ProgressView(value: min(record.position, record.duration), total: max(1, record.duration)).tint(.secondary)
                                }.frame(width: 260)
                            }
                        }
                    }.scrollIndicators(.hidden)
                    Divider()
                }
                if videos.isEmpty {
                    if library.data.channels.isEmpty {
                        ContentUnavailableView {
                            Label("No Channels", systemImage: "play.rectangle")
                        } actions: {
                            Button("Follow Channel", action: addChannel).buttonStyle(.glassProminent)
                            Button("Open Video", action: openVideo).buttonStyle(.glass)
                        }
                    } else if library.isCheckingUploads || library.isRanking { ProgressView().frame(maxWidth: .infinity).padding(40) }
                    else {
                        ContentUnavailableView {
                            Label(mode == 0 && library.data.recommendationsEnabled ? "No Recommendations" : "No Videos", systemImage: "play.rectangle")
                        } actions: {
                            if mode == 0 && library.data.recommendationsEnabled { Button("Show Latest") { mode = 1 }.buttonStyle(.glass) }
                            Button("Refresh") { Task { await library.refresh() } }.buttonStyle(.glass)
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], alignment: .leading, spacing: 26) {
                        ForEach(videos) { video in VideoCard(video: video, play: { play(video) }).onAppear { if mode == 0 { library.impression(video) } } }
                    }
                }
                if !library.isCheckingUploads { UploadPaginationFooter() }
            }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }.refreshable { await library.refresh() }
    }
}

struct UploadPaginationFooter: View {
    @Environment(LibraryStore.self) private var library
    var channel: Channel?
    private var hasMore: Bool { channel.map { library.hasMoreUploads($0.id) } ?? library.hasMoreFeed }
    private var error: String? { channel.flatMap { library.paginationErrors[$0.id] } ?? (channel == nil ? library.paginationError : nil) }
    private var count: Int { channel.map { channel in library.data.feed.filter { $0.channelID == channel.id }.count } ?? library.data.feed.count }
    var body: some View {
        if hasMore {
            VStack(spacing: 12) {
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await load() } }.buttonStyle(.glass)
                } else {
                    PaginationFooter(cursor: count) { await load() }
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }
    private func load() async {
        if let channel { await library.loadMore(channel) } else { await library.loadMoreFeed() }
    }
}

struct VideoCard: View {
    @Environment(LibraryStore.self) private var library
    let video: Video
    let play: () -> Void
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: play) {
                ZStack(alignment: .bottomTrailing) {
                    Thumbnail(url: video.thumbnailURL, pixels: library.network.policy.conservesData ? 480 : 720).aspectRatio(16 / 9, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                    if let duration = video.duration, duration > 0 {
                        Text(duration.playbackTime).font(.caption.monospacedDigit().weight(.medium)).padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.75), in: .rect(cornerRadius: 5)).foregroundStyle(.white).padding(8)
                    }
                }
            }.buttonStyle(.plain).accessibilityLabel("Play \(video.title)")
            HStack(alignment: .top, spacing: 6) {
                Button(action: play) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(video.title).font(compact ? .subheadline.weight(.medium) : .headline).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing: 5) {
                            Text(video.channelName)
                            if let date = video.publishedAt, !compact { Text("·"); Text(date, style: .relative) }
                        }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                Menu { VideoActions(video: video) } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32).contentShape(.rect) }.tint(.secondary).accessibilityLabel("Options for \(video.title)")
            }
        }.contextMenu { VideoActions(video: video) }
    }
}

struct VideoActions: View {
    @Environment(LibraryStore.self) private var library
    let video: Video
    var body: some View {
        Button(library.data.saved.contains(where: { $0.id == video.id }) ? "Remove from Watch Later" : "Watch Later", systemImage: "bookmark") { library.toggleSaved(video) }
        Button("Add to Playlist", systemImage: "text.badge.plus") { library.playlistVideoToAdd = video }
        if video.isYouTube {
            Button("More Like This", systemImage: "hand.thumbsup") { library.feedback(.moreLikeThis, for: video) }
            if let id = video.channelID, !library.data.channels.contains(where: { $0.id == id }) {
                Button("Follow Channel", systemImage: "plus") { library.followChannel(of: video) }
            }
            Button("Not Interested", systemImage: "hand.thumbsdown") { library.feedback(.notInterested, for: video) }
            Button("Hide as AI-generated", systemImage: "eye.slash") { library.classify(video, as: .hide) }
            if video.channelID != nil { Button("Block Channel", systemImage: "person.crop.circle.badge.xmark") { library.block(video) } }
            if library.data.contentOverrides[video.id] != nil { Button("Clear AI Classification", systemImage: "arrow.uturn.backward") { library.classify(video, as: nil) } }
            if library.data.feedback[video.id] != nil { Button("Clear Feedback", systemImage: "arrow.uturn.backward") { library.feedback(nil, for: video) } }
            if let reason = library.recommendations.first(where: { $0.id == video.id })?.reason { Text(reason) }
        }
        ShareLink(item: video.url)
    }
}

struct Thumbnail: View {
    let url: URL?
    var pixels = 640
    @State private var bitmap: UIImage?
    var body: some View {
        Color.secondary.opacity(0.10).overlay {
            if let bitmap { Image(uiImage: bitmap).resizable().scaledToFill() }
            else { Image(systemName: "play.rectangle").font(.title2).foregroundStyle(.tertiary) }
        }.clipped()
        .task(id: "\(url?.absoluteString ?? ""):\(pixels)") {
            bitmap = nil
            guard let url else { return }
            do {
                if let cached = await ThumbnailPipeline.shared.cachedImage(at: url, pixels: pixels) {
                    try Task.checkCancellation(); bitmap = cached; return
                }
                // Don't fetch rows that merely pass through the prefetch region.
                try await Task.sleep(for: .milliseconds(120))
                let image = try await ThumbnailPipeline.shared.image(at: url, pixels: pixels)
                try Task.checkCancellation()
                bitmap = image
            } catch { }
        }
        .onDisappear { bitmap = nil }
    }
}

struct MiniPlayer: View {
    @Environment(PlaybackController.self) private var playback
    let session: PlaybackSession
    var body: some View {
        HStack(spacing: 10) {
            Button { playback.expand() } label: {
                HStack(spacing: 10) {
                    Thumbnail(url: session.video.thumbnailURL, pixels: 144).frame(width: 48, height: 36).clipShape(.rect(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.video.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(session.opening ? "Opening…" : session.video.channelName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("Expand player, \(session.video.title)")
            Button { session.togglePause() } label: { Image(systemName: session.paused ? "play.fill" : "pause.fill").frame(width: 40, height: 44) }.disabled(!session.loaded).accessibilityLabel(session.paused ? "Play" : "Pause")
            Button { playback.stop() } label: { Image(systemName: "xmark").frame(width: 36, height: 44) }.accessibilityLabel("Stop playback")
        }.padding(.horizontal, 12).tint(.primary)
    }
}
