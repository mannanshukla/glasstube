#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Exercises real catalog requests and engine transitions without touch automation.
@MainActor enum PlaylistDiagnostics {
    static func run(playback: PlaybackController, library: LibraryStore) async {
        var checks: [String: Bool] = [:]
        var stage = "Importing public playlist"
        func report(_ error: String? = nil, complete: Bool = false) {
            let result: [String: Any] = ["stage": stage, "checks": checks, "error": error ?? "", "complete": complete]
            if let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("PlaylistDiagnostics.json"), options: .atomic)
            }
        }
        func ready(_ id: String) async throws {
            let deadline = Date().addingTimeInterval(60)
            while playback.session?.video.id != id || playback.session?.loaded != true || playback.session?.opening == true {
                if let error = playback.session?.message ?? playback.queueError { throw GlassTubeError.message(error) }
                guard Date() < deadline else { throw GlassTubeError.message("Playback transition timed out at \(id)") }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        report()
        do {
            let id = try await library.importPlaylist("PLZHQObOWTQDPD3MizzM2xVFitgF8hE_ab")
            await library.loadPlaylist(id, refresh: true)
            guard let playlist = library.playlist(id) else { throw GlassTubeError.message("Imported playlist missing") }
            checks["realPlaylistTitle"] = playlist.name == "Essence of linear algebra"
            checks["firstVideoOrder"] = playlist.videos.first?.id == "fNk_zzaMoSs"
            checks["verifiedPlaylistMetadata"] = playlist.videos.allSatisfy { $0.channelID != nil && ($0.duration ?? 0) > 0 }
            checks["lazyContinuation"] = playlist.hasMore
            stage = "Checking playlist edits and pagination"; report()
            if let local = library.createPlaylist("Playlist diagnostic", video: playlist.videos.first) {
                for video in playlist.videos.prefix(2) { library.add(video, toPlaylist: local) }
                checks["localAddDeduplicates"] = library.playlist(local)?.videos.count == 2
                library.movePlaylistVideos(local, from: IndexSet(integer: 0), to: 2)
                checks["localReorder"] = library.playlist(local)?.videos.first?.id == playlist.videos.dropFirst().first?.id
                library.renamePlaylist(local, name: "Renamed diagnostic")
                checks["localRename"] = library.playlist(local)?.name == "Renamed diagnostic"
                if let video = playlist.videos.first { library.remove([video.id], fromPlaylist: local) }
                checks["localRemove"] = library.playlist(local)?.videos.count == 1
                library.deletePlaylist(local)
                checks["localDelete"] = library.playlist(local) == nil
            }
            await library.loadPlaylist(id)
            checks["playlistPaginationPreservesOrder"] = library.playlist(id)?.videos.prefix(playlist.videos.count).map(\.id) == playlist.videos.map(\.id)
            checks["playlistPaginationAddsVideos"] = (library.playlist(id)?.videos.count ?? 0) > playlist.videos.count || !playlist.hasMore
            stage = "Loading HackerTube"; report()
            await library.hackerTube.load(library: library)
            guard library.hackerTube.error == nil else { throw GlassTubeError.message(library.hackerTube.error!) }
            checks["hackerTubeVideos"] = !library.hackerTube.videos.isEmpty
            checks["hackerTubeVerifiedMetadata"] = library.hackerTube.videos.allSatisfy { $0.channelID != nil && ($0.duration ?? 0) > 0 }
            checks["hackerTubeHasMore"] = library.hackerTube.hasMore
            stage = "Playing first video"; report()
            let videos = library.visible(playlist.videos)
            guard videos.count >= 2 else { throw GlassTubeError.message("Need two verified videos for queue test") }
            playback.play(Array(videos.prefix(2)), startingAt: videos[0], title: playlist.name, source: .playlist(id), library: library)
            try await ready(videos[0].id)
            let session = playback.session
            try await Task.sleep(for: .seconds(2))
            checks["firstVideoAdvancing"] = (session?.position ?? 0) > 0.5
            playback.minimize()
            stage = "Advancing automatically at end"; report()
            session?.seek(max(0, (session?.duration ?? 0) - 1))
            try await ready(videos[1].id)
            checks["autoAdvanceOrder"] = playback.queue?.current?.id == videos[1].id
            checks["keptPlayerSession"] = playback.session === session
            checks["keptMinimized"] = !playback.isPresented
            try await Task.sleep(for: .seconds(2))
            checks["secondVideoAdvancing"] = (playback.session?.position ?? 0) > 0.5
            stage = "Testing previous and next"; report()
            playback.previous(); try await ready(videos[0].id)
            checks["previousVideo"] = playback.queue?.current?.id == videos[0].id
            playback.next(); try await ready(videos[1].id)
            checks["nextVideo"] = playback.queue?.current?.id == videos[1].id
            if videos.count >= 3 {
                playback.next(); try await ready(videos[2].id)
                checks["queueExtendsFromLoadedSource"] = playback.queue?.current?.id == videos[2].id
            }
            playback.stop()
            checks["queueClearedOnStop"] = playback.queue == nil && playback.session == nil
            checks["historyKeptSeparate"] = Set(library.data.history.map(\.id)).isSuperset(of: Set(videos.prefix(2).map(\.id)))
            library.playlistToOpen = id
            stage = "Complete"
            report(checks.values.allSatisfy { $0 } ? nil : "A check failed", complete: true)
        } catch { playback.stop(); report(error.localizedDescription) }
    }
}
#endif
