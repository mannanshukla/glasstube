import XCTest
@testable import GlassTubeCore

final class RecommendationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1000000)
    private func video(_ id: String, _ title: String, _ channel: String = "channel") -> Video { Video(id: id, title: title, channelName: channel, channelID: channel, publishedAt: now, duration: 100) }
    func testOldLibraryMigratesWithoutLosingSubscriptionsOrSettings() throws {
        let bytes = Data(#"{"channels":[{"id":"UCBJycsmduvYEL83R_U4JriQ","name":"Marques","addedAt":0}],"feed":[],"saved":[],"history":[],"sponsorBlockEnabled":true}"#.utf8)
        let library = try JSONDecoder().decode(LibraryData.self, from: bytes)
        XCTAssertEqual(library.channels.count, 1); XCTAssertTrue(library.sponsorBlockEnabled)
        XCTAssertFalse(library.recommendationsEnabled); XCTAssertTrue(library.backgroundPlayback); XCTAssertEqual(library.preferredResolution, 1080)
        XCTAssertTrue(library.feedback.isEmpty)
        XCTAssertEqual(library.interests, "")
    }
    func testWrittenInterestsSteerColdStartAndCanBeCleared() throws {
        let related = video("cars", "Ferrari engine rebuild", "cars")
        let other = video("baking", "Baking sourdough bread", "cooking")
        var library = LibraryData(); library.interests = "I enjoy Ferrari engine rebuild videos."
        let restored = try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(restored.interests, library.interests)
        let ranked = RecommendationRanker.rank(candidates: [other, related], library: restored, now: now)
        XCTAssertEqual(ranked.first?.id, "cars"); XCTAssertEqual(ranked.first?.reason, "Matches your interests")
        library.interests = ""
        let cleared = RecommendationRanker.rank(candidates: [other, related], library: library, now: now)
        XCTAssertEqual(cleared[0].score, cleared[1].score, accuracy: 0.0001)
    }
    func testInterestEmbeddingsMatchSynonymsAndRespectHiddenVideos() {
        let related = video("cars", "Repairing a vehicle", "cars")
        let other = video("music", "Piano performance", "music")
        var library = LibraryData(); library.interests = "Automobile maintenance."
        let vectors = [RecommendationRanker.interestKey(0): TextVector(language: "en", values: [1, 0]), related.id: TextVector(language: "en", values: [0.99, 0.01]), other.id: TextVector(language: "en", values: [0, 1])]
        XCTAssertEqual(RecommendationRanker.rank(candidates: [other, related], library: library, vectors: vectors, now: now).first?.id, related.id)
        library.feedback[related.id] = VideoFeedback(video: related, kind: .notInterested, date: now)
        XCTAssertEqual(RecommendationRanker.rank(candidates: [related, other], library: library, vectors: vectors, now: now).map(\.id), [other.id])
    }
    func testMultipleInterestSentencesAndDescriptions() {
        var library = LibraryData(); library.interests = "I enjoy Ferrari engines. I also enjoy sourdough bread."
        XCTAssertEqual(RecommendationRanker.interestSentences(library.interests).count, 2)
        var described = video("a", "My weekend project", "cooking"); described.summary = "Making sourdough bread"
        let unrelated = video("b", "Piano performance", "music")
        XCTAssertEqual(RecommendationRanker.rank(candidates: [unrelated, described], library: library, now: now).first?.id, described.id)
        XCTAssertTrue(RecommendationRanker.interestSentences(" \n ").isEmpty)
    }
    func testFeedbackPromotesSimilarTopicsAndExcludesHiddenAndCompleted() {
        let liked = video("liked", "Ferrari engine review")
        let related = video("related", "Ferrari engine rebuild", "cars")
        let hidden = video("hidden", "Ferrari engine repair", "cars")
        let complete = video("complete", "Ferrari engine tour", "cars")
        let unrelated = video("other", "Baking sourdough bread", "cooking")
        var library = LibraryData()
        library.feedback[liked.id] = VideoFeedback(video: liked, kind: .moreLikeThis, date: now)
        library.feedback[hidden.id] = VideoFeedback(video: hidden, kind: .notInterested, date: now)
        library.history = [WatchRecord(video: complete, watchedAt: now, position: 98, duration: 100, watchedSeconds: 95)]
        let result = RecommendationRanker.rank(candidates: [unrelated, hidden, complete, related], library: library, now: now)
        XCTAssertEqual(result.map(\.id), [related.id, unrelated.id])
    }
    func testSemanticVectorsCanMatchDifferentWords() {
        let source = video("source", "Automobile maintenance", "source-channel")
        let related = video("related", "Repairing a vehicle", "new-channel")
        let unrelated = video("other", "Piano performance", "music")
        var library = LibraryData(); library.saved = [source]
        let vectors = [source.id: TextVector(language: "en", values: [1, 0]), related.id: TextVector(language: "en", values: [0.99, 0.01]), unrelated.id: TextVector(language: "en", values: [0, 1])]
        let result = RecommendationRanker.rank(candidates: [unrelated, related], library: library, vectors: vectors, now: now)
        XCTAssertEqual(result.first?.id, related.id)
        XCTAssertGreaterThan(result[0].score, result[1].score)
    }
    func testColdStartDiversifiesChannelsAndDeduplicates() {
        let videos = [video("a", "First", "A"), video("b", "Second", "A"), video("c", "Third", "B")]
        let result = RecommendationRanker.rank(candidates: videos + [videos[0]], library: LibraryData(), now: now)
        XCTAssertEqual(result.count, 3)
        XCTAssertNotEqual(result[0].video.channelID, result[1].video.channelID)
    }
    func testRecommendationResetIgnoresOldWatchesAndSaves() {
        let source = video("source", "Ferrari engine")
        var library = LibraryData(); library.saved = [source]
        library.history = [WatchRecord(video: source, watchedAt: now.addingTimeInterval(-100), position: 75, duration: 100, watchedSeconds: 75)]
        library.recommendationResetAt = now
        let result = RecommendationRanker.rank(candidates: [video("a", "Ferrari engine", "different"), video("b", "Baking bread", "other")], library: library, now: now)
        XCTAssertEqual(result[0].score, result[1].score, accuracy: 0.0001)
    }
    func testCosineRejectsInvalidVectors() {
        XCTAssertEqual(RecommendationRanker.cosine([0, 0], [1, 0]), 0)
        XCTAssertEqual(RecommendationRanker.cosine([.nan, 1], [1, 0]), 0)
        XCTAssertEqual(RecommendationRanker.cosine([1], [1, 0]), 0)
        XCTAssertEqual(RecommendationRanker.cosine([1, 0], [1, 0]), 1)
    }
    func testSeekingAndPausingDoNotCountAsWatchedTime() {
        var progress = WatchProgress()
        progress.sample(position: 0, playing: true, speed: 1, now: now)
        progress.sample(position: 1, playing: true, speed: 1, now: now.addingTimeInterval(1))
        progress.sample(position: 99, playing: true, speed: 1, now: now.addingTimeInterval(2))
        progress.sample(position: 99, playing: false, speed: 1, now: now.addingTimeInterval(3))
        XCTAssertEqual(progress.takeSeconds(), 1, accuracy: 0.001)
        XCTAssertEqual(progress.seconds, 0)
        let record = WatchRecord(video: video("a", "Video"), watchedAt: now, position: 99, duration: 100, watchedSeconds: 1)
        XCTAssertFalse(record.isComplete)
        XCTAssertEqual(record.engagement, 0.01, accuracy: 0.001)
    }
}
