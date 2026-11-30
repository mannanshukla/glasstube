import SwiftUI

struct PlaylistsView: View {
    @Environment(LibraryStore.self) private var library
    @State private var creating = false
    @State private var importing = false
    @State private var name = ""
    @State private var selected: String?
    var body: some View {
        List {
            if library.data.playlists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "music.note.list")
                } actions: {
                    Button("New Playlist") { creating = true }.buttonStyle(.glassProminent)
                    Button("Import from YouTube") { importing = true }.buttonStyle(.glass)
                }.listRowBackground(Color.clear)
            }
            ForEach(library.data.playlists) { playlist in
                NavigationLink { PlaylistDetailView(id: playlist.id) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: playlist.isLocal ? "music.note.list" : "play.rectangle.on.rectangle")
                            .font(.title2).foregroundStyle(.tint).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name).font(.headline)
                            Text(playlist.hasMore ? "\(playlist.videos.count) loaded · YouTube" : "\(playlist.videos.count) videos")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }
                .swipeActions { Button("Delete", role: .destructive) { library.deletePlaylist(playlist.id) } }
            }
        }
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Add Playlist", systemImage: "plus") {
                    Button("New Playlist", systemImage: "plus") { name = ""; creating = true }
                    Button("Import from YouTube", systemImage: "link") { importing = true }
                }
            }
        }
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $name)
            Button("Create") { selected = library.createPlaylist(name) }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $importing) { ImportPlaylistSheet() }
        .navigationDestination(item: $selected) { PlaylistDetailView(id: $0) }
    }
}

struct PlaylistDetailView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackController.self) private var playback
    let id: String
    @State private var renaming = false
    @State private var name = ""
    private var playlist: SavedPlaylist? { library.playlist(id) }
    private var videos: [Video] { library.visible(playlist?.videos ?? []) }
    var body: some View {
        List {
            if let playlist {
                if !videos.isEmpty {
                    Section { Button("Play", systemImage: "play.fill") { play(videos[0]) } }
                }
                if playlist.isLocal && videos.isEmpty {
                    ContentUnavailableView("No Videos", systemImage: "play.rectangle", description: Text("Choose Add to Playlist from a video’s menu."))
                        .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(videos) { video in
                        VideoListRow(video: video, subtitle: video.channelName, play: { play(video) })
                            .deleteDisabled(!playlist.isLocal).moveDisabled(!playlist.isLocal)
                    }
                    .onDelete { offsets in library.remove(Set(offsets.map { videos[$0].id }), fromPlaylist: id) }
                    .onMove { offsets, destination in
                        let selected = Set(offsets.map { videos[$0].id })
                        let fullOffsets = IndexSet(playlist.videos.indices.filter { selected.contains(playlist.videos[$0].id) })
                        let fullDestination = destination < videos.count ? playlist.videos.firstIndex(where: { $0.id == videos[destination].id }) ?? playlist.videos.count : playlist.videos.count
                        library.movePlaylistVideos(id, from: fullOffsets, to: fullDestination)
                    }
                }
                if !playlist.isLocal {
                    if let error = library.playlistErrors[id] {
                        CollectionErrorRow(message: error, retry: { Task { await library.loadPlaylist(id) } })
                    } else if library.loadingPlaylists.contains(id) || playlist.hasMore {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .task(id: playlist.continuation?.identity) { await library.loadPlaylist(id) }
                    } else if videos.isEmpty {
                        ContentUnavailableView("No Playable Videos", systemImage: "play.slash").listRowBackground(Color.clear)
                    }
                }
            } else { ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list") }
        }
        .navigationTitle(playlist?.name ?? "Playlist").navigationBarTitleDisplayMode(.inline)
        .refreshable { await library.loadPlaylist(id, refresh: true) }
        .toolbar {
            if let playlist {
                if playlist.isLocal {
                    ToolbarItem(placement: .topBarTrailing) { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Playlist Options", systemImage: "ellipsis") {
                        if playlist.isLocal {
                            Button("Rename", systemImage: "pencil") { name = playlist.name; renaming = true }
                        } else {
                            Button("Refresh", systemImage: "arrow.clockwise") { Task { await library.loadPlaylist(id, refresh: true) } }
                            if let url = playlist.url { ShareLink(item: url) }
                        }
                    }
                }
            }
        }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Save") { library.renamePlaylist(id, name: name) }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { }
        }
    }
    private func play(_ video: Video) {
        playback.play(videos, startingAt: video, title: playlist?.name ?? "Playlist", source: .playlist(id), library: library)
    }
}

struct ImportPlaylistSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var input = ""
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Form {
                TextField("YouTube playlist link", text: $input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .submitLabel(.go).onSubmit(importPlaylist).disabled(working)
                if working { HStack(spacing: 12) { ProgressView(); Text("Importing…") } }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Import Playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Import", action: importPlaylist).disabled(working || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
        .onDisappear { task?.cancel() }
    }
    private func importPlaylist() {
        guard !working else { return }
        working = true; error = nil
        task = Task {
            defer { working = false }
            do { let id = try await library.importPlaylist(input); try Task.checkCancellation(); library.playlistToOpen = id; dismiss() }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct AddToPlaylistSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let video: Video
    @State private var creating = false
    @State private var name = ""
    var body: some View {
        NavigationStack {
            List {
                Button("New Playlist", systemImage: "plus") { creating = true }
                ForEach(library.data.playlists.filter(\.isLocal)) { playlist in
                    Button {
                        library.add(video, toPlaylist: playlist.id); dismiss()
                    } label: {
                        HStack {
                            Label(playlist.name, systemImage: "music.note.list").foregroundStyle(.primary)
                            Spacer()
                            if playlist.videos.contains(where: { $0.id == video.id }) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }
            .navigationTitle("Add to Playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New Playlist", isPresented: $creating) {
                TextField("Name", text: $name)
                Button("Create") { if library.createPlaylist(name, video: video) != nil { dismiss() } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) { }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct HackerTubeView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackController.self) private var playback
    private var catalog: HackerTubeStore { library.hackerTube }
    private var videos: [Video] { library.visible(catalog.videos) }
    var body: some View {
        List {
            if let notice = catalog.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            ForEach(videos) { video in
                VideoListRow(video: video, subtitle: video.channelName) {
                    playback.play(videos, startingAt: video, title: "HackerTube", source: .hackerTube(catalog.sort), library: library)
                }
            }
            if let error = catalog.error {
                CollectionErrorRow(message: error, retry: { Task { await catalog.load(library: library) } })
            } else if catalog.loading || catalog.hasMore {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .task(id: catalog.cursorID) { await catalog.load(library: library) }
            } else if videos.isEmpty {
                ContentUnavailableView("No Playable Videos", systemImage: "play.slash").listRowBackground(Color.clear)
            }
        }
        .navigationTitle("HackerTube").navigationBarTitleDisplayMode(.inline)
        .refreshable { await catalog.load(library: library, refresh: true) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("HackerTube Options", systemImage: "line.3.horizontal.decrease") {
                    Picker("Sort", selection: Binding(get: { catalog.sort }, set: { sort in Task { await catalog.load(library: library, sort: sort) } })) {
                        ForEach(HackerTubeSort.allCases) { Text($0.title).tag($0) }
                    }
                    NavigationLink("Sources and License", destination: HackerTubeCreditsView())
                }
            }
        }
    }
}

struct HackerTubeCreditsView: View {
    var body: some View {
        List {
            Link("HackerTube", destination: URL(string: "https://hackertube.org")!)
            Link("Hacker News dataset · open-index", destination: URL(string: "https://huggingface.co/datasets/open-index/hacker-news")!)
            Link("Open Data Commons Attribution License 1.0", destination: URL(string: "https://opendatacommons.org/licenses/by/1-0/")!)
            Text("Hacker News data is provided by Y Combinator. Video titles and channel names belong to their creators.").font(.footnote).foregroundStyle(.secondary)
        }.navigationTitle("HackerTube Sources").navigationBarTitleDisplayMode(.inline)
    }
}

struct CollectionErrorRow: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button("Try Again", action: retry)
        }.padding(.vertical, 8)
    }
}

struct PlaybackQueueView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackController.self) private var playback
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if let error = playback.queueError { CollectionErrorRow(message: error, retry: playback.next) }
                if let queue = playback.queue {
                    Section(queue.title) {
                        ForEach(library.visible(queue.videos)) { video in
                            Button { playback.playQueued(video.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: queue.current?.id == video.id ? "speaker.wave.2.fill" : "play.fill")
                                        .frame(width: 22).foregroundStyle(queue.current?.id == video.id ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                        Text(video.channelName).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.foregroundStyle(.primary).padding(.vertical, 4)
                            }.disabled(playback.advancing)
                        }
                    }
                }
            }
            .navigationTitle("Play Queue").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Previous", systemImage: "backward.end.fill", action: playback.previous).disabled(!playback.canGoPrevious || playback.advancing)
                    Spacer()
                    if playback.advancing { ProgressView() }
                    Spacer()
                    Button("Next", systemImage: "forward.end.fill", action: playback.next).disabled(!playback.canGoNext || playback.advancing)
                }
            }
        }
    }
}
