import Foundation
import NaturalLanguage

struct RankedVideo: Identifiable, Sendable {
    let video: Video
    let score: Double
    let reason: String
    var id: String { video.id }
}

struct TextVector: Sendable {
    let language: String
    let values: [Double]
}

/// Pure ranking policy, separate from model inference so its behavior is testable.
enum RecommendationRanker {
    static func interestSentences(_ text: String) -> [String] {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence); tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }
    }
    static func interestKey(_ index: Int) -> String { "interest:\(index)" }
    static func text(_ video: Video) -> String { String((video.title + ". " + (video.summary ?? "")).prefix(600)) }
    static func similarity(_ lhs: String, _ rhs: String, _ a: TextVector?, _ b: TextVector?) -> Double {
        let left = tokens(lhs), right = tokens(rhs)
        let lexical = Double(left.intersection(right).count) / Double(max(1, left.union(right).count))
        guard let a, let b, a.language == b.language else { return lexical }
        return max(lexical, max(0, (cosine(a.values, b.values) - 0.3) / 0.7))
    }
    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, aa = 0.0, bb = 0.0
        for (x, y) in zip(a, b) { dot += x * y; aa += x * x; bb += y * y }
        guard aa > 0, bb > 0, dot.isFinite, aa.isFinite, bb.isFinite else { return 0 }
        return max(-1, min(1, dot / sqrt(aa * bb)))
    }
    static func tokens(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 && !["the", "and", "for", "with", "this", "that", "you", "your", "from", "how"].contains($0) })
    }
    static func rank(candidates: [Video], library: LibraryData, vectors: [String: TextVector] = [:], now: Date = Date(), limit: Int = 100) -> [RankedVideo] {
        var signals: [(Video, Double, String)] = []
        var watchedPerChannel: [String: Int] = [:]
        for record in library.history.sorted(by: { $0.watchedAt > $1.watchedAt }) where record.watchedAt > (library.recommendationResetAt ?? .distantPast) && (record.watchedSeconds ?? min(record.position, 60)) >= 30 {
            guard ContentFilter.hiddenReason(record.video, library: library) == nil else { continue }
            let channel = record.video.channelID ?? record.id
            guard watchedPerChannel[channel, default: 0] < 3 else { continue }
            watchedPerChannel[channel, default: 0] += 1
            let decay = exp(-max(0, now.timeIntervalSince(record.watchedAt)) / (86400 * 45))
            // A meaningful stretch of a long lecture matters even before completion.
            let minutes = (record.watchedSeconds ?? min(record.position, 60)) / 60
            let engagement = 0.65 * min(1, minutes / 5) + 0.85 * record.engagement
            signals.append((record.video, min(1.5, engagement) * decay, "Similar to videos you watched"))
        }
        if library.recommendationResetAt == nil { signals += library.saved.filter { ContentFilter.hiddenReason($0, library: library) == nil }.map { ($0, 1.5, "Similar to saved videos") } }
        for feedback in library.feedback.values {
            signals.append((feedback.video, feedback.kind == .moreLikeThis ? 2.5 : -1.0, "Based on your feedback"))
        }
        let completed = Set(library.history.filter(\.isComplete).map(\.id))
        let followed = Set(library.channels.map(\.id))
        let interests = interestSentences(library.interests)
        var seen = Set<String>()
        var scored: [RankedVideo] = candidates.filter { ContentFilter.hiddenReason($0, library: library) == nil && !completed.contains($0.id) && seen.insert($0.id).inserted }.map { video in
            let days = max(0, now.timeIntervalSince(video.publishedAt ?? now) / 86400)
            var score = 0.2 * exp(-days / 14)
            var strongest = 0.0
            var reason = "Recent upload"
            // Explicit interests are independent of history volume and work on a new library.
            let interestMatch = interests.enumerated().map { index, sentence in
                similarity(text(video), sentence, vectors[video.id], vectors[interestKey(index)])
            }.max() ?? 0
            if interestMatch > 0 {
                let contribution = interestMatch * 3
                score += contribution; strongest = contribution; reason = "Matches your interests"
            }
            var contributions: [(Double, String)] = []
            for (source, weight, label) in signals where source.id != video.id {
                let similarity = similarity(text(video), text(source), vectors[video.id], vectors[source.id])
                let channel = video.channelID != nil && video.channelID == source.channelID ? 0.12 : 0
                let contribution = (similarity + channel) * weight
                contributions.append((contribution, label))
            }
            // Bounded nearest interests prevent a prolific channel or large watch
            // history from overwhelming explicit interests and minority topics.
            for (index, item) in contributions.filter({ $0.0 > 0 }).sorted(by: { $0.0 > $1.0 }).prefix(3).enumerated() {
                let contribution = item.0 / Double(index + 1)
                score += contribution
                if contribution > strongest { strongest = contribution; reason = item.1 }
            }
            score += contributions.filter { $0.0 < 0 }.sorted { $0.0 < $1.0 }.prefix(2).map(\.0).reduce(0, +)
            if followed.contains(video.channelID ?? "") { score += 0.08 }
            if library.saved.contains(where: { $0.id == video.id }) { score += 0.2; reason = "In Watch Later" }
            if library.feedback[video.id]?.kind == .moreLikeThis { score += 0.5; reason = "Based on your feedback" }
            if let impression = library.impressions[video.id] {
                let age = max(0, now.timeIntervalSince(impression.lastSeen))
                score -= min(0.5, Double(impression.count) * 0.08) * exp(-age / (86400 * 7))
            }
            return RankedVideo(video: video, score: score, reason: reason)
        }
        var result: [RankedVideo] = [], channelCounts: [String: Int] = [:]
        // Diversify channels and near-duplicate titles without forcing unrelated results.
        while !scored.isEmpty && result.count < limit {
            func adjusted(_ item: RankedVideo) -> Double {
                let repeats = Double(channelCounts[item.video.channelID ?? item.id, default: 0])
                let duplicate = result.suffix(8).map { similarity(item.video.title, $0.video.title, nil, nil) }.max() ?? 0
                let novelty = result.count % 5 == 4 && !followed.contains(item.video.channelID ?? "") && item.score >= 0.4 ? 0.18 : 0
                return item.score - repeats * 0.35 - max(0, duplicate - 0.5) * 0.8 + novelty
            }
            let index = scored.indices.max { a, b in
                let aa = adjusted(scored[a]), bb = adjusted(scored[b])
                return aa == bb ? scored[a].id > scored[b].id : aa < bb
            }!
            let next = scored.remove(at: index)
            result.append(next)
            channelCounts[next.video.channelID ?? next.id, default: 0] += 1
        }
        return result
    }
}

/// NLEmbedding is not thread safe. This actor owns every model and serializes inference.
actor LocalRecommendations {
    private var models: [String: NLEmbedding] = [:]
    private var cache: [String: TextVector] = [:]
    func rank(_ library: LibraryData, candidates override: [Video]? = nil, limit: Int = 100) -> (videos: [RankedVideo], modelAvailable: Bool) {
        let candidates = override ?? (Array(library.feed.prefix(300)) + library.saved.filter(\.isYouTube))
        let all = candidates + library.saved + library.history.map(\.video) + library.feedback.values.map(\.video)
        let texts = all.map { ($0.id, RecommendationRanker.text($0)) } + RecommendationRanker.interestSentences(library.interests).enumerated().map { (RecommendationRanker.interestKey($0.offset), $0.element) }
        var vectors: [String: TextVector] = [:]
        for (id, text) in texts {
            if Task.isCancelled { return ([], false) }
            if let cached = cache[text] { vectors[id] = cached; continue }
            let language = NLLanguageRecognizer.dominantLanguage(for: text) ?? .english
            let key = language.rawValue
            if models[key] == nil { models[key] = NLEmbedding.sentenceEmbedding(for: language) }
            if let values = models[key]?.vector(for: text) {
                let vector = TextVector(language: key, values: values)
                vectors[id] = vector; cache[text] = vector
            }
        }
        if cache.count > 1500 { cache.removeAll(keepingCapacity: true) }
        return (RecommendationRanker.rank(candidates: candidates, library: library, vectors: vectors, limit: limit), !vectors.isEmpty)
    }
    func reset() { cache.removeAll() }
}
