import SwiftUI

struct SearchView: View {
    @Environment(LibraryStore.self) private var library
    @Binding var input: String
    let submission: Int
    let play: (Video) -> Void
    @State private var result: SearchResults?
    @State private var error: String?
    @State private var working = false
    @State private var searchTask: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var loadingMore: UUID?
    @State private var moreError: String?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if working { ProgressView("Searching…").frame(maxWidth: .infinity).padding(24) }
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t Search", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: { Button("Try Again") { submit(force: true) }.buttonStyle(.glass) }
                }
                if let result {
                    if result.fromCache {
                        HStack { Text("Saved \(result.fetchedAt, style: .relative) ago").font(.caption).foregroundStyle(.secondary); Spacer(); Button("Refresh") { submit(force: true) }.font(.caption) }
                    }
                    if let notice = result.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    if library.visible(result.videos).isEmpty && !working { ContentUnavailableView.search(text: result.query) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 26) {
                        ForEach(library.visible(result.videos)) { video in VideoCard(video: video, play: { play(video) }) }
                    }
                    if result.continuation != nil && !working {
                        VStack(spacing: 12) {
                            if let moreError {
                                Text(moreError).font(.footnote).foregroundStyle(.secondary)
                                HStack {
                                    Button("Try Again") { Task { await loadMore() } }
                                    Button("Refresh Search") { submit(force: true) }
                                }.buttonStyle(.glass)
                            } else { ProgressView().padding(12).task(id: result.continuation?.identity) { await loadMore() } }
                        }.frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                } else if !working && error == nil {
                    ContentUnavailableView("Search Videos", systemImage: "magnifyingglass", description: Text("Title, topic, or video link"))
                }
            }.padding(20)
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: submission, initial: true) { _, value in if value > 0 { submit() } }
        .onDisappear { searchTask?.cancel(); working = false }
        .toolbar {
            if working { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { searchTask?.cancel(); requestID = UUID(); working = false } } }
        }
    }
    private func submit(force: Bool = false) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        searchTask?.cancel(); requestID = UUID(); moreError = nil; loadingMore = nil
        let request = requestID
        error = nil
        if query.lowercased().hasPrefix("https://") {
            do {
                switch try VideoLink.parse(query) {
                case .youtube(let id): play(.youtube(id))
                case .playlist(let id): library.playlistLink = PlaylistImportRequest(input: id)
                case .direct(let url): play(Video(id: url.absoluteString, title: url.deletingPathExtension().lastPathComponent, channelName: url.host ?? "Video", sourceURL: url))
                }
            } catch { self.error = error.localizedDescription }
            return
        }
        working = true
        if result?.query.lowercased() != YouTubeService.normalizedQuery(query).lowercased() { result = nil }
        searchTask = Task {
            do {
                let value = try await library.service.search(query, force: force)
                guard !Task.isCancelled, requestID == request else { return }
                result = value
            } catch is CancellationError { return }
            catch { if requestID == request { self.error = error.localizedDescription } }
            if requestID == request { working = false }
        }
    }
    private func loadMore() async {
        guard loadingMore == nil, !working, let previous = result, previous.continuation != nil else { return }
        let request = requestID
        loadingMore = request; moreError = nil
        defer { if loadingMore == request { loadingMore = nil } }
        do {
            var next = try await library.service.moreSearch(previous)
            try Task.checkCancellation()
            guard requestID == request else { return }
            var seen = Set(previous.videos.map(\.id))
            let videos = previous.videos + next.videos.filter { seen.insert($0.id).inserted }
            next = SearchResults(query: previous.query, videos: videos, fetchedAt: next.fetchedAt, notice: next.notice, continuation: next.continuation)
            result = next
        } catch is CancellationError { }
        catch { if requestID == request { moreError = error.localizedDescription } }
    }
}

struct CommentsView: View {
    @Environment(LibraryStore.self) private var library
    let video: Video
    @State private var page: CommentPage?
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    var body: some View {
        List {
            if let notice = page?.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if let page, page.fromCache { Text("Saved \(page.fetchedAt, style: .relative) ago").font(.caption).foregroundStyle(.secondary) }
            if let error {
                VStack(alignment: .leading, spacing: 10) { Text(error).font(.subheadline).foregroundStyle(.secondary); Button("Try Again") { load(more: page != nil, force: true) } }
            }
            ForEach(page?.comments ?? []) { comment in CommentRow(comment: comment) }
            if working { HStack { Spacer(); ProgressView(); Spacer() }.listRowSeparator(.hidden) }
            else if page?.continuation != nil { Button("Load More") { load(more: true) }.frame(maxWidth: .infinity) }
            else if page?.comments.isEmpty == true && page?.notice == nil { ContentUnavailableView("No Comments", systemImage: "text.bubble").listRowSeparator(.hidden) }
        }
        .listStyle(.plain).navigationTitle("Comments").navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { load() } }
        .onDisappear { task?.cancel() }
        .refreshable { task?.cancel(); await fetch(force: true) }
    }
    private func load(more: Bool = false, force: Bool = false) {
        task?.cancel()
        task = Task { await fetch(more: more, force: force) }
    }
    private func fetch(more: Bool = false, force: Bool = false) async {
        working = true; error = nil
        defer { working = false }
        do {
            var value = try await library.service.comments(for: video.id, continuation: more ? page?.continuation : nil, version: more ? page?.clientVersion : nil, force: force)
            try Task.checkCancellation()
            if more, let previous = page {
                var seen = Set(previous.comments.map(\.id))
                value.comments = previous.comments + value.comments.filter { seen.insert($0.id).inserted }
            }
            page = value
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
}

private struct CommentRow: View {
    let comment: VideoComment
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text(comment.author).font(.subheadline.weight(.semibold)).lineLimit(1)
                if comment.isCreator { Image(systemName: "checkmark.seal.fill").font(.caption).accessibilityLabel("Channel creator") }
                Spacer(minLength: 4)
                Text(comment.published).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(comment.text).font(.subheadline).lineLimit(expanded ? nil : 6).textSelection(.enabled)
            if comment.text.count > 250 { Button(expanded ? "Less" : "More") { expanded.toggle() }.font(.caption).buttonStyle(.borderless) }
            if !comment.likes.isEmpty { Label(comment.likes, systemImage: "hand.thumbsup").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 8)
    }
}
