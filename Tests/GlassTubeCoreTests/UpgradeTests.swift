import XCTest
@testable import GlassTubeCore

final class UpgradeTests: XCTestCase {
    func testImportedFilesSurviveContainerChangesWithoutRewritingExternalURLs() {
        let current = URL(fileURLWithPath: "/new/container/Library/Application Support", isDirectory: true)
        var media = Video(id: "local", title: "Audio", channelName: "", sourceURL: URL(fileURLWithPath: "/old/container/Library/Application Support/GlassTube/Media/a.m4a"))
        XCTAssertEqual(media.resolvedSourceURL(applicationSupport: current)?.path, "/new/container/Library/Application Support/GlassTube/Media/a.m4a")
        media.sourceURL = URL(fileURLWithPath: "/external/Media/a.m4a")
        XCTAssertEqual(media.resolvedSourceURL(applicationSupport: current), media.sourceURL)
        media.sourceURL = URL(string: "https://example.com/Library/Application%20Support/GlassTube/Media/a.m4a")
        XCTAssertEqual(media.resolvedSourceURL(applicationSupport: current), media.sourceURL)
    }
    func testSubscriptionsFirstMigrationHonorsLaterExplicitOptIn() throws {
        var migrated = try JSONDecoder().decode(LibraryData.self, from: Data(#"{"recommendationsEnabled":true,"interests":"keep these"}"#.utf8))
        XCTAssertFalse(migrated.recommendationsEnabled)
        XCTAssertTrue(migrated.subscriptionFeedDefaultApplied)
        XCTAssertEqual(migrated.interests, "keep these")
        migrated.recommendationsEnabled = true
        let restored = try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(migrated))
        XCTAssertTrue(restored.recommendationsEnabled)
    }
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private func video(_ id: String, _ title: String = "Test", channel: String = "creator", summary: String? = nil) -> Video {
        Video(id: id, title: title, channelName: channel, channelID: channel, publishedAt: now, duration: 600, summary: summary)
    }
    func testImportPreservesLibraryAndDoesNotReFollowRemovedChannels() throws {
        var library = LibraryData(); library.saved = [video("saved")]; library.interests = "Japanese cars"
        let entry = SubscriptionImport.Entry(id: "UCVs5nj1ugalT4Le7f7--ABw", name: "Kennan Rolsen")
        let batch = SubscriptionImport(id: "test-batch", channels: [entry, entry])
        XCTAssertEqual(try batch.apply(to: &library), 1)
        XCTAssertEqual(library.saved.map(\.id), ["saved"]); XCTAssertEqual(library.interests, "Japanese cars")
        library.channels = []
        XCTAssertEqual(try batch.apply(to: &library), 0); XCTAssertTrue(library.channels.isEmpty)
    }
    func testInvalidImportIsAtomicAndNewSettingsMigrate() throws {
        var library = try JSONDecoder().decode(LibraryData.self, from: Data("{}".utf8))
        XCTAssertTrue(library.adaptiveQuality); XCTAssertTrue(library.hideSyntheticContent)
        let batch = SubscriptionImport(id: "invalid", channels: [.init(id: "UCVs5nj1ugalT4Le7f7--ABw", name: "Kennan"), .init(id: "bad", name: "Invalid")])
        XCTAssertThrowsError(try batch.apply(to: &library))
        XCTAssertTrue(library.channels.isEmpty); XCTAssertTrue(library.importedSubscriptionBatches.isEmpty)
    }
    func testExplicitSyntheticDisclosureAndReversibleOverride() {
        let generated = video("generated", summary: "This video was entirely AI-generated. Thanks for watching.")
        var library = LibraryData()
        XCTAssertNotNil(ContentFilter.hiddenReason(generated, library: library))
        library.contentOverrides[generated.id] = ContentOverride(video: generated, kind: .allow)
        XCTAssertNil(ContentFilter.hiddenReason(generated, library: library))
        library.blockedChannels["creator"] = Channel(id: "creator", name: "Creator")
        XCTAssertEqual(ContentFilter.hiddenReason(generated, library: library), "Blocked channel")
        library.blockedChannels = [:]; library.hideSyntheticContent = false
        library.contentOverrides[generated.id] = ContentOverride(video: generated, kind: .hide)
        XCTAssertNotNil(ContentFilter.hiddenReason(generated, library: library))
    }
    func testFilterDoesNotHideAIResearchNegationsOrLocalFiles() {
        for summary in ["A tutorial about AI-generated videos and Sora.", "This video is not AI-generated.", "The narration was never generated using AI.", "Research into AI voiceover detection."] {
            XCTAssertNil(ContentFilter.disclosure(video("tutorial", "AI research", summary: summary)), summary)
        }
        var local = video("local", summary: "This video is AI-generated.")
        local.sourceURL = URL(fileURLWithPath: "/tmp/video.mp4")
        XCTAssertNil(ContentFilter.disclosure(local))
        XCTAssertNotNil(ContentFilter.disclosure(video("voice", summary: "The narration is generated using ElevenLabs.")))
    }
    func testDiscoveryUsesPublicTopicSeedsAndRotatesBeyondSubscriptions() {
        var library = LibraryData(); library.interests = "I want programming and linux. My private note is secret123."
        library.channels = [Channel(id: "example", name: "Jacob Sorber")]
        let queries = DiscoveryCatalog.queries(library: library, topicID: nil, day: 10)
        XCTAssertTrue(queries.first?.contains("computer") == true)
        XCTAssertFalse(queries.joined().contains("secret123"))
        XCTAssertEqual(Set(queries).count, queries.count)
        XCTAssertGreaterThan(queries.count, 2)
        XCTAssertEqual(DiscoveryCatalog.queries(library: library, topicID: "cars", day: 10), DiscoveryCatalog.topics.first { $0.id == "cars" }!.queries)
    }
    func testDiscoveryMergePreservesOrderDeduplicatesAndRestoresCursor() throws {
        var snapshot = DiscoverySnapshot(sources: [.init(query: "cars"), .init(query: "computing")])
        snapshot.merge(SearchResults(query: "cars", videos: [video("a"), video("b")], fetchedAt: now, continuation: VideoContinuation(token: "next", clientVersion: "test")), at: 0)
        snapshot.merge(SearchResults(query: "computing", videos: [video("b"), video("c")], fetchedAt: now), at: 1)
        let restored = try JSONDecoder().decode(DiscoverySnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(restored.videos.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(restored.nextSource, 0); XCTAssertTrue(restored.hasMore)
        XCTAssertEqual(restored.sources[0].continuation?.token, "next")
    }
    func testMeaningfulPartialWatchOnLongVideoInfluencesRanking() {
        var library = LibraryData()
        library.history = [WatchRecord(video: video("history", "Linux kernel scheduling"), watchedAt: now, position: 300, duration: 7200, watchedSeconds: 300)]
        let result = RecommendationRanker.rank(candidates: [video("bread", "Sourdough baking", channel: "food"), video("linux", "Linux kernel scheduling explained", channel: "new")], library: library, now: now)
        XCTAssertEqual(result.first?.id, "linux"); XCTAssertGreaterThan(result[0].score - result[1].score, 0.25)
    }
    func testBingeHistoryIsBoundedAndExplicitInterestsRemainEffective() {
        var library = LibraryData(); library.interests = "Sourdough baking bread"
        library.history = (0..<100).map { WatchRecord(video: video("history\($0)", "Ferrari engine car review", channel: "cars"), watchedAt: now, position: 300, duration: 600, watchedSeconds: 300) }
        let candidates = [video("bread", "Sourdough baking bread", channel: "food"), video("cars", "Ferrari engine car review", channel: "cars")]
        let many = RecommendationRanker.rank(candidates: candidates, library: library, now: now)
        library.history = Array(library.history.prefix(3))
        let few = RecommendationRanker.rank(candidates: candidates, library: library, now: now)
        XCTAssertEqual(many.first?.id, "bread")
        XCTAssertEqual(many.first { $0.id == "cars" }!.score, few.first { $0.id == "cars" }!.score, accuracy: 0.0001)
    }
    func testRepeatedImpressionsLosePriorityAndHiddenContentNeverRanks() {
        var library = LibraryData()
        let old = video("a"), fresh = video("b", channel: "new"), synthetic = video("c", summary: "This video was generated using AI.")
        library.impressions[old.id] = VideoImpression(lastSeen: now, count: 5)
        let result = RecommendationRanker.rank(candidates: [old, synthetic, fresh], library: library, now: now)
        XCTAssertEqual(result.map(\.id), ["b", "a"])
    }
    func testRecoveryWaitsForRealStallsAndHonorsPauseSeekAndEOF() {
        for mode in 0..<3 {
            var policy = PlaybackRecovery()
            for time in [0.0, 20, 50] {
                XCTAssertNil(policy.evaluate(now: now.addingTimeInterval(time), position: 20, loaded: true, buffering: true, failed: true, paused: mode == 0, atEnd: mode == 1, seeking: mode == 2))
            }
            XCTAssertEqual(policy.attempts, 0)
        }
        var policy = PlaybackRecovery()
        XCTAssertNil(policy.evaluate(now: now, position: 20, loaded: true, buffering: true, failed: false, paused: false, atEnd: false, seeking: false))
        XCTAssertNil(policy.evaluate(now: now.addingTimeInterval(11), position: 20, loaded: true, buffering: true, failed: false, paused: false, atEnd: false, seeking: false))
        XCTAssertEqual(policy.evaluate(now: now.addingTimeInterval(12), position: 20, loaded: true, buffering: true, failed: false, paused: false, atEnd: false, seeking: false), .lowerQuality)
    }
    func testRecoveryIsBoundedThenResetsAfterSustainedPlayback() {
        var policy = PlaybackRecovery()
        for (index, time) in [0.0, 5, 10, 15].enumerated() {
            let result = policy.evaluate(now: now.addingTimeInterval(time), position: 20, loaded: false, buffering: false, failed: true, paused: false, atEnd: false, seeking: false)
            XCTAssertEqual(result, index == 0 ? .refresh : index < 3 ? .lowerQuality : nil)
        }
        XCTAssertEqual(policy.attempts, 3); XCTAssertTrue(policy.exhausted)
        for time in 20...81 { _ = policy.evaluate(now: now.addingTimeInterval(Double(time)), position: Double(time + 10), loaded: true, buffering: false, failed: false, paused: false, atEnd: false, seeking: false) }
        XCTAssertEqual(policy.attempts, 0); XCTAssertFalse(policy.exhausted)
        XCTAssertEqual(PlaybackRecovery.lowerResolution(1080), 720); XCTAssertEqual(PlaybackRecovery.lowerResolution(360), 360)
    }
    func testSwipeScrubbingClampsAndChangesPrecisionWithoutJumping() {
        var scrub = PlayerScrubbing(position: 100, duration: 1000, width: 400)
        scrub.update(x: 200, y: 0); XCTAssertEqual(scrub.position, 150)
        scrub.update(x: 200, y: 150); XCTAssertEqual(scrub.position, 150)
        scrub.update(x: 400, y: 150); XCTAssertEqual(scrub.position, 162.5)
        scrub.update(x: -.infinity, y: 0); XCTAssertEqual(scrub.position, 162.5)
        scrub.update(x: -100000, y: 0); XCTAssertEqual(scrub.position, 0)
        scrub.update(x: 100000, y: 0); XCTAssertEqual(scrub.position, 1000)
    }
    func testDASHManifestEscapesSignedURLsAndRejectsBadRanges() throws {
        let url = URL(string: "https://example.test/video?a=1&b=2")!
        let video = DASHTrack(url: url, mimeType: "video/mp4", codecs: "avc1.640028", bandwidth: 2_000_000, initialization: 0...700, index: 701...999)
        let audio = DASHTrack(url: url, mimeType: "audio/mp4", codecs: "mp4a.40.2", bandwidth: 128_000, initialization: 0...500, index: 501...799)
        let data = try DASHManifest.make(video: video, audio: audio, duration: 600)
        let xml = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(xml.contains("a=1&amp;b=2")); XCTAssertTrue(xml.contains("indexRange=\"701-999\""))
        XCTAssertTrue(XMLParser(data: data).parse())
        let bad = DASHTrack(url: url, mimeType: "video/mp4", codecs: "avc1", bandwidth: 1, initialization: 0...900, index: 700...999)
        XCTAssertThrowsError(try DASHManifest.make(video: bad, audio: audio, duration: 600))
        XCTAssertThrowsError(try DASHManifest.make(video: video, audio: audio, duration: .nan))
    }
}
