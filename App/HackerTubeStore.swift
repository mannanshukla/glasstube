import Foundation
import Observation

struct PlaylistImportRequest: Identifiable {
    let id = UUID()
    var input = ""
}

@MainActor @Observable final class HackerTubeStore {
    private(set) var videos: [Video] = []
    private(set) var sort = HackerTubeSort.recommended
    private(set) var loading = false
    private(set) var error: String?
    private(set) var notice: String?
    private var pending: [Video] = []
    private var nextOffset: Int? = 0
    private var generation = UUID()
    @ObservationIgnored private var task: Task<Void, Never>?
    var hasMore: Bool { !pending.isEmpty || nextOffset != nil }
    var cursorID: String { "\(sort.rawValue):\(nextOffset ?? -1):" + pending.map(\.id).joined(separator: ",") }

    func load(library: LibraryStore, sort: HackerTubeSort? = nil, refresh: Bool = false) async {
        if refresh || (sort != nil && sort != self.sort) {
            task?.cancel(); task = nil; generation = UUID(); loading = false
            self.sort = sort ?? self.sort; pending = []; nextOffset = 0
            // Keep existing rows during pull-to-refresh; a sort change starts a new collection.
            if sort != nil { videos = [] }
        }
        if let task { await task.value; return }
        guard hasMore else { return }
        let generation = generation, initial = nextOffset == 0 && pending.isEmpty
        loading = true; error = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if generation == self.generation { self.loading = false; self.task = nil } }
            do {
                var candidates = self.pending, offset = self.nextOffset, notice = self.notice
                if candidates.isEmpty, let next = offset {
                    let page = try await HackerTubeService.shared.page(offset: next, sort: self.sort, force: refresh)
                    candidates = page.videos; offset = page.nextOffset; notice = page.notice
                }
                let seen = initial ? Set<String>() : Set(self.videos.map(\.id))
                let checked = await library.service.longForm(candidates.filter { !seen.contains($0.id) }, limit: initial ? library.network.policy.initialVideos : library.network.policy.pageVideos)
                try Task.checkCancellation()
                guard generation == self.generation else { return }
                if checked.unverified > 0 || (checked.videos.isEmpty && !checked.remaining.isEmpty) {
                    self.error = "Some videos couldn’t be verified. Try again when YouTube is available."
                }
                self.pending = checked.remaining; self.nextOffset = offset; self.notice = notice
                if !initial || !checked.videos.isEmpty || checked.remaining.isEmpty {
                    self.videos = (initial ? [] : self.videos) + checked.videos
                }
            } catch is CancellationError { }
            catch { if generation == self.generation { self.error = error.localizedDescription } }
        }
        self.task = task
        await task.value
    }
}
