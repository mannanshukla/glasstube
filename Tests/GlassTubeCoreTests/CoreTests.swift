import XCTest
@testable import GlassTubeCore

final class CoreTests: XCTestCase {
    let channelID = "UCBJycsmduvYEL83R_U4JriQ"
    func testLiveFeedFixturePreservesMetadataAndOrder() throws {
        let url = Bundle.module.url(forResource: "feed", withExtension: "xml", subdirectory: "Fixtures")!
        let feed = try FeedParser.parse(Data(contentsOf: url), channelID: channelID)
        XCTAssertEqual(feed.channel.id, channelID) // YouTube root sometimes omits the UC prefix.
        XCTAssertEqual(feed.channel.name, "Marques Brownlee")
        XCTAssertEqual(feed.videos.count, 15)
        XCTAssertTrue(feed.videos.allSatisfy { VideoLink.isVideoID($0.id) && $0.channelID == channelID && $0.thumbnailURL != nil && $0.publishedAt != nil })
        XCTAssertEqual(feed.videos.first?.id, "-Cd_JmKG1SM")
    }
    func testFeedRejectsInvalidDocument() {
        XCTAssertThrowsError(try FeedParser.parse(Data("<html>error</html>".utf8), channelID: channelID))
    }
    func testVideoLinksValidateHostAndID() throws {
        XCTAssertEqual(try VideoLink.parse("https://youtu.be/aqz-KE-bpKQ?t=30"), .youtube("aqz-KE-bpKQ"))
        XCTAssertEqual(try VideoLink.parse("https://www.youtube.com/watch?v=aqz-KE-bpKQ&list=x"), .youtube("aqz-KE-bpKQ"))
        for url in ["https://youtube.com.evil.example/watch?v=aqz-KE-bpKQ", "http://youtube.com/watch?v=aqz-KE-bpKQ", "https://youtube.com/watch?v=bad", "https://attacker@youtube.com/watch?v=aqz-KE-bpKQ"] { XCTAssertThrowsError(try VideoLink.parse(url)) }
    }
    func testExplicitShortsLinksNeverPlay() {
        XCTAssertThrowsError(try VideoLink.parse("https://www.youtube.com/shorts/aqz-KE-bpKQ"))
    }
    func testDirectMediaURLs() throws {
        let url = URL(string: "https://example.org/movie.m3u8?token=abc")!
        XCTAssertEqual(try VideoLink.parse(url.absoluteString), .direct(url))
    }
    private func watch(short: String, id: String = "aqz-KE-bpKQ") -> String {
        #"<script>var ytInitialPlayerResponse = {"videoDetails":{"videoId":"\#(id)","title":"A } and \"quote\"","author":"Creator","lengthSeconds":"45"},"microformat":{"playerMicroformatRenderer":{\#(short)}}};</script>"#
    }
    func testShortClassificationUsesMetadataNotDuration() throws {
        let long = try WatchPage.parse(watch(short: #""isShortsEligible":false"#), expectedID: "aqz-KE-bpKQ")
        XCTAssertFalse(long.isShort) // A 45-second regular video is still permitted.
        XCTAssertEqual(long.title, "A } and \"quote\"")
        XCTAssertTrue(try WatchPage.parse(watch(short: #""isShortsEligible":true"#), expectedID: "aqz-KE-bpKQ").isShort)
    }
    func testUnknownClassificationAndWrongIdentityFailClosed() {
        XCTAssertThrowsError(try WatchPage.parse(watch(short: ""), expectedID: "aqz-KE-bpKQ"))
        XCTAssertThrowsError(try WatchPage.parse(watch(short: #""isShortsEligible":false"#), expectedID: "different00"))
    }
    func testChannelResolutionOnlyUsesChannelIDs() {
        XCTAssertEqual(WatchPage.channelID(in: #"{"externalId":"UCBJycsmduvYEL83R_U4JriQ"}"#), channelID)
        XCTAssertNil(WatchPage.channelID(in: #"{"externalId":"bad"}"#))
    }
    func testSponsorResponseFiltersOtherVideosCategoriesAndInvalidIntervals() throws {
        let data = Data(#"[{"videoID":"aqz-KE-bpKQ","segments":[{"UUID":"a","category":"sponsor","segment":[5,10]},{"UUID":"b","category":"intro","segment":[0,5]},{"UUID":"c","category":"sponsor","segment":[12,7]}]},{"videoID":"another0000","segments":[{"UUID":"d","category":"sponsor","segment":[20,40]}]}]"#.utf8)
        XCTAssertEqual(try SponsorBlock.parse(data, videoID: "aqz-KE-bpKQ"), [SponsorSegment(id: "a", start: 5, end: 10)])
        XCTAssertEqual(SponsorBlock.prefix(for: "abc"), "ba78")
    }
    func testSponsorBoundariesOverlapAndUndo() {
        let segments = [SponsorSegment(id: "a", start: 10, end: 20), SponsorSegment(id: "b", start: 18, end: 25)]
        XCTAssertNil(SponsorSegment.skip(at: 9.9, duration: 100, segments: segments, ignored: []))
        XCTAssertEqual(SponsorSegment.skip(at: 10, duration: 100, segments: segments, ignored: [])?.end, 25)
        XCTAssertNil(SponsorSegment.skip(at: 25, duration: 100, segments: segments, ignored: []))
        XCTAssertNil(SponsorSegment.skip(at: 11, duration: 100, segments: segments, ignored: ["a", "b"]))
        XCTAssertNil(SponsorSegment.valid(id: "bad", start: .nan, end: 30))
    }
    func testLibraryRoundTripDoesNotRequireNetworkOrAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = DiskLibrary(url: directory.appendingPathComponent("library.json"))
        XCTAssertTrue(try disk.load().channels.isEmpty)
        var library = LibraryData()
        library.channels = [Channel(id: channelID, name: "My Channel")]
        library.saved = [.youtube("aqz-KE-bpKQ")]
        library.sponsorBlockEnabled = true
        try disk.save(library)
        let loaded = try disk.load()
        XCTAssertEqual(loaded.channels, library.channels)
        XCTAssertEqual(loaded.saved, library.saved)
        XCTAssertTrue(loaded.sponsorBlockEnabled)
    }
}
