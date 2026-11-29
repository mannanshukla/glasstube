import Foundation
import CryptoKit

struct SponsorSegment: Identifiable, Equatable, Sendable {
    let id: String
    let start: Double
    let end: Double

    static func valid(id: String, start: Double, end: Double) -> SponsorSegment? {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return SponsorSegment(id: id, start: start, end: end)
    }

    static func skip(at time: Double, duration: Double, segments: [SponsorSegment], ignored: Set<String>) -> SponsorSegment? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        let active = segments.filter { !ignored.contains($0.id) && time >= $0.start && time < $0.end && $0.end <= duration + 1 }
        guard let first = active.min(by: { $0.start < $1.start }) else { return nil }
        var end = first.end
        // Overlaps and adjacent annotations should produce one seek, not a cascade.
        for segment in segments.sorted(by: { $0.start < $1.start }) where segment.start <= end && segment.end > end && segment.end <= duration + 1 && !ignored.contains(segment.id) { end = segment.end }
        return SponsorSegment(id: first.id, start: first.start, end: min(end, duration))
    }
}

enum SponsorBlock {
    private struct Response: Decodable {
        let videoID: String
        let segments: [Segment]
        struct Segment: Decodable {
            let UUID: String
            let category: String
            let segment: [Double]
        }
    }

    static func prefix(for id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(2).map { String(format: "%02x", $0) }.joined()
    }

    static func parse(_ data: Data, videoID: String) throws -> [SponsorSegment] {
        try JSONDecoder().decode([Response].self, from: data).filter { $0.videoID == videoID }.flatMap { response in
            response.segments.compactMap { segment in
                guard segment.category == "sponsor", segment.segment.count == 2 else { return nil }
                return SponsorSegment.valid(id: segment.UUID, start: segment.segment[0], end: segment.segment[1])
            }
        }.sorted { $0.start < $1.start }
    }

    static func segments(for id: String) async throws -> [SponsorSegment] {
        var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix(for: id))")!
        components.queryItems = [URLQueryItem(name: "categories", value: "[\"sponsor\"]")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return [] }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GlassTubeError.message("SponsorBlock is unavailable for now.") }
        return try parse(data, videoID: id)
    }
}
