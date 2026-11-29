import Foundation
import YouTubeKit

struct ResolvedMedia: Sendable {
    let videoURL: URL
    let audioURL: URL?
    let quality: String
    var pipURL: URL?
    var pipQuality: String?
    var manifest: Data?
}

actor StreamResolver {
    static let shared = StreamResolver()
    private var cache: [String: (media: ResolvedMedia, expires: Date)] = [:]
    private var pending: [String: Task<ResolvedMedia, Error>] = [:]

    func resolve(_ id: String, resolution: Int = 1080, force: Bool = false) async throws -> ResolvedMedia {
        let key = "\(id):\(resolution)"
        if force { cache.removeValue(forKey: key) }
        if let cached = cache[key], cached.expires > Date() { return cached.media }
        if let existing = pending[key] { return try await existing.value }
        let task = Task { try await Self.extract(id, resolution: resolution) }
        pending[key] = task
        defer { pending.removeValue(forKey: key) }
        let media = try await task.value
        cache = cache.filter { $0.value.expires > Date() }
        if cache.count >= 12, let key = cache.min(by: { $0.value.expires < $1.value.expires })?.key { cache.removeValue(forKey: key) }
        cache[key] = (media, StreamExpiry.date(for: [media.videoURL] + [media.audioURL, media.pipURL].compactMap { $0 }))
        return media
    }

    private static func extract(_ id: String, resolution: Int) async throws -> ResolvedMedia {
        let youtube = YouTube(videoID: id, methods: [.local])
        let streams = try await youtube.streams
        try Task.checkCancellation()
        let video = streams.filterVideoOnly().filter { ($0.videoResolution ?? 0) <= resolution && $0.fileExtension == .mp4 && $0.initializationRange != nil && $0.segmentIndexRange != nil }.sorted {
            if $0.videoResolution != $1.videoResolution { return ($0.videoResolution ?? 0) > ($1.videoResolution ?? 0) }
            let a = $0.codecString.hasPrefix("avc1"), b = $1.codecString.hasPrefix("avc1")
            if a != b { return a }
            return ($0.bitrate ?? .max) < ($1.bitrate ?? .max)
        }.first
        let audio = streams.filterAudioOnly().filter { $0.fileExtension == .m4a && $0.initializationRange != nil && $0.segmentIndexRange != nil }.highestAudioBitrateStream()
        let combined = streams.filterVideoAndAudio().filter { $0.fileExtension == .mp4 && ($0.videoResolution ?? 0) <= resolution }.highestResolutionStream() ?? streams.filterVideoAndAudio().filter { $0.fileExtension == .mp4 }.lowestResolutionStream()
        if let video, let audio {
            try await video.waitUntilAvailable(); try await audio.waitUntilAvailable()
            func track(_ stream: YouTubeKit.Stream, mime: String) -> DASHTrack {
                DASHTrack(url: stream.url, mimeType: mime, codecs: stream.codecString, bandwidth: stream.bitrate ?? 1, initialization: stream.initializationRange!, index: stream.segmentIndexRange!)
            }
            let manifest = try DASHManifest.make(video: track(video, mime: "video/mp4"), audio: track(audio, mime: "audio/mp4"), duration: video.approximateDuration ?? audio.approximateDuration ?? 0)
            return ResolvedMedia(videoURL: video.url, audioURL: audio.url, quality: "\(video.videoResolution ?? 0)p", manifest: manifest)
        }
        if let combined {
            try await combined.waitUntilAvailable()
            return ResolvedMedia(videoURL: combined.url, audioURL: nil, quality: "\(combined.videoResolution ?? 0)p", pipURL: combined.url, pipQuality: "\(combined.videoResolution ?? 0)p")
        }
        if let live = try await youtube.livestreams.first(where: { $0.streamType == .hls }) { return ResolvedMedia(videoURL: live.url, audioURL: nil, quality: "Live", pipURL: live.url, pipQuality: "Live") }
        throw GlassTubeError.message("No playable stream was available for this video.")
    }

    func clearCache() async { cache.removeAll(); await YouTube.clearPlayerScriptCache() }
}
