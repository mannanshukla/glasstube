import SwiftUI

struct ChannelsView: View {
    @Environment(LibraryStore.self) private var library
    let add: () -> Void
    let play: (Video) -> Void
    var body: some View {
        let counts = library.data.feed.reduce(into: [String: Int]()) { counts, video in
            if let id = video.channelID { counts[id, default: 0] += 1 }
        }
        List {
            if let message = library.refreshMessage { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if library.data.channels.isEmpty {
                ContentUnavailableView {
                    Label("No Channels", systemImage: "dot.radiowaves.left.and.right")
                } actions: {
                    Button("Follow a channel", action: add).buttonStyle(.glassProminent)
                }.listRowBackground(Color.clear)
            }
            ForEach(library.data.channels.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { channel in
                NavigationLink {
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            if library.isCheckingUploads { ProgressView() }
                            ForEach(library.visible(library.data.feed.filter { $0.channelID == channel.id })) { video in VideoCard(video: video, play: { play(video) }) }
                            if !library.isCheckingUploads { UploadPaginationFooter(channel: channel) }
                        }.padding(20)
                    }.refreshable { await library.refresh() }.navigationTitle(channel.name).navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack(spacing: 14) {
                        ChannelAvatar(channel: channel)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(channel.name).font(.headline)
                            Text("\(counts[channel.id, default: 0]) videos").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5)
                    }
                }
                .swipeActions { Button("Unfollow", role: .destructive) { library.unfollow(channel) } }
            }
        }
        .refreshable { await library.refresh() }
    }
}

struct ChannelAvatar: View {
    @Environment(LibraryStore.self) private var library
    let channel: Channel
    @State private var bitmap: UIImage?
    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let bitmap { Image(uiImage: bitmap).resizable().scaledToFill() }
            else { Text(String(channel.name.prefix(1))).font(.title2.weight(.medium)).foregroundStyle(.secondary) }
        }.frame(width: 48, height: 48).clipShape(.circle).accessibilityHidden(true)
            .task(id: channel.id) { await library.loadAvatar(channel.id) }
            .task(id: channel.avatarURL) {
                bitmap = nil
                guard let url = channel.avatarURL else { return }
                do {
                    if let cached = await ThumbnailPipeline.shared.cachedImage(at: url, pixels: 160) {
                        try Task.checkCancellation(); bitmap = cached; return
                    }
                    try await Task.sleep(for: .milliseconds(120))
                    let image = try await ThumbnailPipeline.shared.image(at: url, pixels: 160)
                    try Task.checkCancellation(); bitmap = image
                } catch { }
            }
            .onDisappear { bitmap = nil }
    }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackController.self) private var playback
    let play: (Video) -> Void
    let importFile: () -> Void
    var body: some View {
        List {
            Section {
                Button("Open a file", systemImage: "folder", action: importFile)
                NavigationLink { PlaylistsView() } label: { Label("Playlists", systemImage: "music.note.list") }
                NavigationLink { HackerTubeView() } label: { Label("HackerTube", systemImage: "play.rectangle.on.rectangle") }
            }
            Section("Watch Later") {
                if library.data.saved.isEmpty { Text("No Saved Videos").foregroundStyle(.secondary) }
                ForEach(library.data.saved) { video in
                    VideoListRow(video: video, subtitle: video.channelName, play: { play(video) })
                        .swipeActions { Button("Remove", role: .destructive) { library.toggleSaved(video) } }
                }
            }
            Section("Recently Watched") {
                if library.data.history.isEmpty { Text("No History").foregroundStyle(.secondary) }
                ForEach(library.data.history) { record in
                    VideoListRow(video: record.video, subtitle: "\(record.position.playbackTime) of \(record.duration.playbackTime)", play: { play(record.video) })
                        .swipeActions { Button("Remove", role: .destructive) { library.removeHistory(record.id) } }
                }
            }
            if !library.data.imported.isEmpty {
                Section("Files") {
                    ForEach(library.data.imported) { video in
                        VideoListRow(video: video, subtitle: "On this iPhone", play: { play(video) })
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    if playback.session?.video.id == video.id { playback.stop() }
                                    library.removeImport(video)
                                }
                            }
                    }
                }
            }
        }
    }
}

struct VideoListRow: View {
    let video: Video
    let subtitle: String
    let play: () -> Void
    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                Thumbnail(url: video.thumbnailURL, pixels: 300).frame(width: 100, height: 60).clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 5) {
                    Text(video.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.padding(.vertical, 3)
        }.buttonStyle(.plain).contextMenu { VideoActions(video: video) }
    }
}

struct FollowChannelSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var working = false
    @State private var error: String?
    @State private var followTask: Task<Void, Never>?
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("@handle or channel link", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).focused($focused).submitLabel(.go).onSubmit { follow() }.disabled(working)
                } header: { Text("YouTube Channel") }
                if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
                if working { Section { HStack(spacing: 12) { ProgressView(); Text("Adding channel…").foregroundStyle(.secondary) } } }
            }
            .navigationTitle("Follow a channel").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { followTask?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Follow", action: follow).disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working) }
            }
        }.presentationDetents([.medium, .large]).interactiveDismissDisabled(working)
            .onDisappear { followTask?.cancel() }
    }
    private func follow() {
        guard !working else { return }
        focused = false; working = true; error = nil
        followTask = Task {
            do { try await library.follow(input); dismiss() }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

struct OpenVideoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let play: (Video) -> Void
    let importFile: () -> Void
    let playlist: (String) -> Void
    @State private var input = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go).onSubmit(open)
                } header: { Text("Video or playlist link") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section { Button("Choose a file", systemImage: "folder", action: importFile) }
            }
            .navigationTitle("Open a video").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Open", action: open).disabled(input.isEmpty) }
            }
        }.presentationDetents([.medium, .large])
    }
    private func open() {
        do {
            switch try VideoLink.parse(input) {
            case .youtube(let id): play(.youtube(id))
            case .playlist(let id): playlist(id)
            case .direct(let url): play(Video(id: url.absoluteString, title: url.deletingPathExtension().lastPathComponent, channelName: url.host ?? "Video", sourceURL: url))
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var clearHistory = false
    @State private var resetRecommendations = false
    @State private var clearingCache = false
    @State private var cacheCleared = false
    @State private var editingInterests = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Skip sponsor segments", isOn: Binding(get: { library.data.sponsorBlockEnabled }, set: { library.setSponsorBlock($0) }))
                    Link("About SponsorBlock", destination: URL(string: "https://sponsor.ajay.app")!)
                } header: { Text("SponsorBlock") } footer: { Text("Skips community-reported sponsor segments. Each skip can be undone.") }
                Section("Playback") {
                    LabeledContent("Shorts", value: "Hidden")
                    Toggle("Background Audio", isOn: Binding(get: { library.data.backgroundPlayback }, set: library.setBackgroundPlayback))
                    Toggle("Adapt Quality to Connection", isOn: Binding(get: { library.data.adaptiveQuality }, set: library.setAdaptiveQuality))
                    Picker("Maximum Quality", selection: Binding(get: { library.data.preferredResolution }, set: library.setResolution)) {
                        ForEach([360, 720, 1080, 1440, 2160], id: \.self) { Text(verbatim: "\($0)p").tag($0) }
                    }
                }
                Section {
                    Toggle("Recommendations & Discover", isOn: Binding(get: { library.data.recommendationsEnabled }, set: library.setRecommendations))
                    if library.data.recommendationsEnabled {
                        Button { editingInterests = true } label: {
                            HStack { Text("Interests").foregroundStyle(.primary); Spacer(); Text(library.data.interests.isEmpty ? "Add" : "Edit").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                        }
                        LabeledContent("Ranking", value: library.embeddingAvailable ? "On-Device Model" : "Watch History and Topics")
                        NavigationLink("Not Interested") { HiddenVideosView() }
                        Button("Reset Recommendations", role: .destructive) { resetRecommendations = true }
                    }
                } header: { Text("Recommendations") } footer: {
                    if library.data.recommendationsEnabled { Text("Ranks videos using your interests, watches, saves, and feedback on this device. Discover sends topic searches to YouTube; your written interests and watch history stay here.") }
                }
                Section {
                    Toggle("Hide AI-generated Videos", isOn: Binding(get: { library.data.hideSyntheticContent }, set: library.setHideSynthetic))
                    NavigationLink("Filtered Videos") { FilteredVideosView() }
                    NavigationLink("Blocked Channels") { BlockedChannelsView() }
                } header: { Text("Content") } footer: { Text("Hides explicit disclosures of synthetic visuals or narration. Undisclosed AI may remain. You can mark or restore videos from their menu.") }
                Section("On this device") {
                    Button("Clear watch history", role: .destructive) { clearHistory = true }.disabled(library.data.history.isEmpty)
                    Button(cacheCleared ? "Cache Cleared" : "Clear Cache") {
                        clearingCache = true
                        Task {
                            await library.service.clearCache(); await StreamResolver.shared.clearCache()
                            await HackerTubeService.shared.clearCache()
                            await ThumbnailPipeline.shared.clear()
                            await library.clearDiscoveryCache()
                            clearingCache = false; cacheCleared = true
                        }
                    }.disabled(clearingCache)
                }
                Section("GlassTube 0.5.2") {
                    NavigationLink("Open-source credits") { CreditsView() }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $editingInterests) { InterestsView(text: library.data.interests) }
            .confirmationDialog("Clear your watch history?", isPresented: $clearHistory, titleVisibility: .visible) { Button("Clear History", role: .destructive) { library.clearHistory() } }
            .confirmationDialog("Reset recommendations?", isPresented: $resetRecommendations, titleVisibility: .visible) { Button("Reset Recommendations", role: .destructive) { library.resetRecommendations() } } message: { Text("Clears feedback and starts learning from future watches. Your interests, watch history, and saved videos are kept.") }
        }
    }
}

struct FilteredVideosView: View {
    @Environment(LibraryStore.self) private var library
    var body: some View {
        List {
            if library.filteredVideos.isEmpty { ContentUnavailableView("No Filtered Videos", systemImage: "eye.slash").listRowBackground(Color.clear) }
            ForEach(library.filteredVideos) { video in
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(video.title).font(.subheadline).lineLimit(2)
                        Text(library.data.contentOverrides[video.id]?.kind == .hide ? "Marked by you" : "Synthetic production disclosed").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show") { library.classify(video, as: .allow) }.buttonStyle(.borderless)
                }
            }
        }.navigationTitle("Filtered Videos").navigationBarTitleDisplayMode(.inline)
    }
}

struct BlockedChannelsView: View {
    @Environment(LibraryStore.self) private var library
    var body: some View {
        List {
            if library.data.blockedChannels.isEmpty { ContentUnavailableView("No Blocked Channels", systemImage: "person.crop.circle").listRowBackground(Color.clear) }
            ForEach(library.data.blockedChannels.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { channel in
                HStack { Text(channel.name); Spacer(); Button("Unblock") { library.unblock(channel.id) }.buttonStyle(.borderless) }
            }
        }.navigationTitle("Blocked Channels").navigationBarTitleDisplayMode(.inline)
    }
}

struct InterestsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Describe what you want to watch", text: $text, axis: .vertical)
                        .lineLimit(6...12).accessibilityLabel("Interests")
                        .onChange(of: text) { _, value in if value.count > 1000 { text = String(value.prefix(1000)) } }
                } footer: { Text("A few sentences about the topics you enjoy. Stored on this device.") }
                if !text.isEmpty { Button("Clear Interests", role: .destructive) { text = "" } }
            }
            .navigationTitle("Interests").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { library.setInterests(text); dismiss() } }
            }
        }
    }
}

struct HiddenVideosView: View {
    @Environment(LibraryStore.self) private var library
    private var hidden: [VideoFeedback] { library.data.feedback.values.filter { $0.kind == .notInterested }.sorted { $0.date > $1.date } }
    var body: some View {
        List {
            if hidden.isEmpty { ContentUnavailableView("No Hidden Videos", systemImage: "hand.thumbsdown").listRowBackground(Color.clear) }
            ForEach(hidden, id: \.video.id) { item in
                HStack {
                    Text(item.video.title).font(.subheadline).lineLimit(2)
                    Spacer()
                    Button("Restore") { library.feedback(nil, for: item.video) }.buttonStyle(.borderless)
                }
            }
        }.navigationTitle("Not Interested").navigationBarTitleDisplayMode(.inline)
    }
}

struct CreditsView: View {
    var body: some View {
        List {
            Section("Playback") {
                Link("AetherEngine · LGPL 3 with App Store exception", destination: URL(string: "https://github.com/superuser404notfound/AetherEngine")!)
                Link("FFmpeg and bundled media libraries", destination: URL(string: "https://github.com/superuser404notfound/FFmpegBuild")!)
            }
            Section("On-device extraction") {
                Link("YouTubeKit · MIT · Alexander Eichhorn", destination: URL(string: "https://github.com/alexeichhorn/YouTubeKit")!)
                Link("yt-dlp EJS · Unlicense", destination: URL(string: "https://github.com/yt-dlp/ejs")!)
                Text("Includes Meriyah (ISC) and Astring (MIT). Extraction runs locally with JavaScriptCore.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Community segments") { Link("SponsorBlock · Ajay Ramachandran and contributors", destination: URL(string: "https://sponsor.ajay.app")!) }
            Section("Video catalog") { NavigationLink("HackerTube · Sources and License", destination: HackerTubeCreditsView()) }
        }.navigationTitle("Credits").navigationBarTitleDisplayMode(.inline)
    }
}
