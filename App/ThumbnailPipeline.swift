import Foundation
import ImageIO
import UIKit

actor ThumbnailPipeline {
    static let shared = ThumbnailPipeline()
    private let images = NSCache<NSString, UIImage>()
    private let requests = SharedWork<Data>()
    private let transfers = RequestScheduler(limit: 4, backgroundLimit: 4, interval: 0)
    private let session: URLSession
    private let visibilityHold = UUID()

    init() {
        images.totalCostLimit = 24 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024,
                                          directory: URL.cachesDirectory.appendingPathComponent("GlassTube/Thumbnails"))
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    func cachedImage(at original: URL, pixels: Int) -> UIImage? {
        let url = Self.sizedURL(original, pixels: pixels)
        return images.object(forKey: "\(url.absoluteString):\(pixels)" as NSString)
    }

    func image(at original: URL, pixels: Int) async throws -> UIImage {
        let url = Self.sizedURL(original, pixels: pixels)
        let key = "\(url.absoluteString):\(pixels)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        let session = session, transfers = transfers
        let bytes = try await requests.value(for: url.absoluteString) {
            try await transfers.run(priority: .background) {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 4 * 1024 * 1024 else { throw URLError(.badServerResponse) }
                return data
            }
        }
        try Task.checkCancellation()
        if let cached = images.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
        let image = UIImage(cgImage: cg)
        images.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    private static func sizedURL(_ url: URL, pixels: Int) -> URL {
        let parts = url.pathComponents
        guard pixels <= 480, url.host == "i.ytimg.com", parts.count >= 4, ["vi", "vi_webp"].contains(parts[1]), VideoLink.isVideoID(parts[2]) else { return url }
        return URL(string: "https://i.ytimg.com/vi/\(parts[2])/\(pixels <= 320 ? "mqdefault.jpg" : "hqdefault.jpg")")!
    }

    func setForeground(_ foreground: Bool) async {
        if foreground { await transfers.resumeBackground(visibilityHold) }
        else { await transfers.holdBackground(visibilityHold); releaseMemory() }
    }
    func releaseMemory() { images.removeAllObjects() }
    func clear() { releaseMemory(); session.configuration.urlCache?.removeAllCachedResponses() }
}
