import XCTest
@testable import GlassTubeCore

private actor TransferProbe {
    var active = 0
    var peak = 0
    var starts: [Int] = []
    func start(_ id: Int) { active += 1; peak = max(peak, active); starts.append(id) }
    func finish() { active -= 1 }
}

final class PerformanceTests: XCTestCase {
    func testSlowTransfersOverlapWithinBackgroundBudget() async throws {
        func measure(limit: Int) async throws -> (TimeInterval, Int) {
            let scheduler = RequestScheduler(limit: 3, backgroundLimit: limit, interval: 0.05)
            let probe = TransferProbe(), start = Date()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for id in 0..<8 {
                    group.addTask {
                        try await scheduler.run(priority: .background) {
                            await probe.start(id)
                            try await Task.sleep(for: .milliseconds(200))
                            await probe.finish()
                        }
                    }
                }
                try await group.waitForAll()
            }
            return (Date().timeIntervalSince(start), await probe.peak)
        }
        let serial = try await measure(limit: 1), parallel = try await measure(limit: 2)
        XCTAssertEqual(serial.1, 1); XCTAssertEqual(parallel.1, 2)
        XCTAssertLessThan(parallel.0, serial.0 * 0.8)
        print(String(format: "Slow-response test (8 × 200 ms, 50 ms pacing): serial %.3fs, bounded parallel %.3fs", serial.0, parallel.0))
    }

    func testForegroundKeepsAFreeSlotAndStartsBeforeQueuedRefreshes() async throws {
        let scheduler = RequestScheduler(interval: 0)
        let started = expectation(description: "Two background transfers started"); started.expectedFulfillmentCount = 2
        let probe = TransferProbe()
        let background = (0..<2).map { id in Task {
            try await scheduler.run(priority: .background) {
                await probe.start(id); started.fulfill()
                try await Task.sleep(for: .milliseconds(200))
                await probe.finish()
            }
        } }
        await fulfillment(of: [started], timeout: 2)
        let queued = Task { try await scheduler.run(priority: .background) { await probe.start(2); await probe.finish() } }
        try await scheduler.run(priority: .interactive) { await probe.start(3); await probe.finish() }
        for task in background { try await task.value }
        try await queued.value
        let starts = await probe.starts, peak = await probe.peak
        XCTAssertLessThan(starts.firstIndex(of: 3)!, starts.firstIndex(of: 2)!)
        XCTAssertEqual(peak, 3)
    }

    func testPlaybackHoldAllowsForegroundAndCancellationDoesNotConsumeSlots() async throws {
        let scheduler = RequestScheduler(interval: 0), hold = UUID()
        await scheduler.holdBackground(hold)
        let cancelled = Task { try await scheduler.run(priority: .background) { XCTFail("Cancelled refresh ran") } }
        try await Task.sleep(for: .milliseconds(20)); cancelled.cancel()
        do { try await cancelled.value; XCTFail("Expected cancellation") } catch is CancellationError { }
        let foreground = try await scheduler.run(priority: .interactive) { 42 }
        XCTAssertEqual(foreground, 42)
        await scheduler.resumeBackground(hold)
        let resumed = try await scheduler.run(priority: .background) { 7 }
        XCTAssertEqual(resumed, 7)
    }

    func testGlobalConcurrencyAndStartPacing() async throws {
        let scheduler = RequestScheduler(limit: 3, interval: 0.04), probe = TransferProbe()
        let starts = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in 0..<9 {
                group.addTask {
                    try await scheduler.run(priority: .interactive) {
                        await probe.start(id)
                        try await Task.sleep(for: .milliseconds(150))
                        await probe.finish()
                    }
                }
            }
            try await group.waitForAll()
        }
        let peak = await probe.peak
        XCTAssertEqual(peak, 3)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(starts), 0.04 * 8 + 0.15)
    }

    func testDuplicateDownloadsShareWorkWithoutCancellingOtherConsumers() async throws {
        let shared = SharedWork<Int>(), probe = TransferProbe()
        let started = expectation(description: "Download started")
        let first = Task { try await shared.value(for: "thumbnail") {
            await probe.start(1); started.fulfill()
            try await Task.sleep(for: .milliseconds(150))
            await probe.finish(); return 9
        } }
        await fulfillment(of: [started], timeout: 2)
        let second = Task { try await shared.value(for: "thumbnail") { XCTFail("Duplicate download"); return 0 } }
        try await Task.sleep(for: .milliseconds(20)); first.cancel()
        do { _ = try await first.value; XCTFail("Expected cancellation") } catch is CancellationError { }
        let value = try await second.value, starts = await probe.starts
        XCTAssertEqual(value, 9); XCTAssertEqual(starts, [1])
    }

    func testLastConsumerCancelsTransferAndCanRetrySameKey() async throws {
        let shared = SharedWork<Int>()
        let started = expectation(description: "Started"), cancelled = expectation(description: "Underlying transfer cancelled")
        let consumer = Task { try await shared.value(for: "image") {
            started.fulfill()
            do { try await Task.sleep(for: .seconds(30)); return 1 }
            catch { cancelled.fulfill(); throw error }
        } }
        await fulfillment(of: [started], timeout: 2); consumer.cancel()
        do { _ = try await consumer.value; XCTFail("Expected cancellation") } catch is CancellationError { }
        await fulfillment(of: [cancelled], timeout: 2)
        let retry = try await shared.value(for: "image") { 2 }
        XCTAssertEqual(retry, 2)
    }

    func testCellularPolicyLimitsInitialWorkAndRespectsQualityOptOut() {
        let wifi = FeedLoadingPolicy(), mobile = FeedLoadingPolicy(expensive: true), lowData = FeedLoadingPolicy(constrained: true)
        XCTAssertLessThan(mobile.initialVideos, wifi.initialVideos)
        XCTAssertLessThan(mobile.pageVideos, wifi.pageVideos)
        XCTAssertEqual(mobile.initialResolution(maximum: 1080, adaptive: true), 720)
        XCTAssertEqual(mobile.initialResolution(maximum: 360, adaptive: true), 360)
        XCTAssertEqual(mobile.initialResolution(maximum: 1080, adaptive: false), 1080)
        XCTAssertEqual(lowData.initialResolution(maximum: 1080, adaptive: true), 480)
    }

    func testFeedResumesBeforeTheSmallerCellularBufferFills() {
        let mobile = FeedLoadingPolicy(expensive: true)
        var yielding = false
        let samples = [1.0, 3.0, 5.0, 3.0]
        let decisions = samples.map { seconds -> Bool in
            yielding = mobile.shouldYieldFeed(bufferedSeconds: seconds, wasYielding: yielding)
            return yielding
        }
        XCTAssertEqual(decisions, [true, true, false, false])
        XCTAssertFalse(mobile.shouldYieldFeed(bufferedSeconds: Double(mobile.forwardBufferSegments * 2), wasYielding: true), "Refresh must not remain suspended when a three-segment cellular buffer is full")
    }

    func testLibraryWriterRejectsOldSnapshotsAndPreservesUserData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = DiskLibrary(url: directory.appendingPathComponent("library.json")), writer = LibraryWriter(disk: DiskLibrary(url: directory.appendingPathComponent("library.json")))
        var latest = LibraryData()
        latest.channels = [Channel(id: "UCBJycsmduvYEL83R_U4JriQ", name: "Saved channel")]
        latest.imported = [Video(id: "local", title: "Imported", channelName: "Local", sourceURL: URL(fileURLWithPath: "/tmp/local.mp4"))]
        latest.saved = [.youtube("aqz-KE-bpKQ")]; latest.preferredResolution = 720
        latest.feed = (0..<150).map { Video(id: String(format: "video%06d", $0), title: "Upload", channelName: "Saved channel", channelID: latest.channels[0].id) }
        try await writer.save(latest, revision: 2)
        try await writer.save(LibraryData(), revision: 1)
        let restored = try disk.load()
        XCTAssertEqual(restored.channels, latest.channels); XCTAssertEqual(restored.imported, latest.imported)
        XCTAssertEqual(restored.saved, latest.saved); XCTAssertEqual(restored.preferredResolution, 720)
        XCTAssertEqual(restored.feed.count, 100)
    }
}
