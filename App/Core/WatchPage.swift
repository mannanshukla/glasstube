import Foundation

struct WatchDetails: Codable, Sendable {
    let id: String
    let title: String
    let channelName: String
    let channelID: String?
    let duration: Double?
    let isShort: Bool
    var summary: String?
    var publishedAt: Date?

    func updating(_ video: Video) -> Video {
        var result = video
        result.title = title
        result.channelName = channelName
        result.channelID = channelID
        result.duration = duration
        result.summary = summary
        if result.publishedAt == nil { result.publishedAt = publishedAt }
        return result
    }
}

enum WatchPage {
    /// Balanced JSON extraction handles nested objects and braces inside quoted titles.
    static func object(in html: String, after marker: String) throws -> [String: Any] {
        guard let markerRange = html.range(of: marker), let start = html[markerRange.upperBound...].firstIndex(of: "{") else {
            throw GlassTubeError.message("YouTube didn’t return video details. Try again shortly.")
        }
        var depth = 0, quoted = false, escaped = false
        for index in html[start...].indices {
            let char = html[index]
            if quoted {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == "\"" { quoted = false }
            } else if char == "\"" { quoted = true }
            else if char == "{" { depth += 1 }
            else if char == "}" {
                depth -= 1
                if depth == 0 {
                    guard let data = String(html[start...index]).data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { break }
                    return object
                }
            }
        }
        throw GlassTubeError.message("YouTube returned incomplete video details.")
    }

    static func parse(_ html: String, expectedID: String) throws -> WatchDetails {
        let root = try object(in: html, after: "ytInitialPlayerResponse =")
        guard let details = root["videoDetails"] as? [String: Any], details["videoId"] as? String == expectedID else {
            throw GlassTubeError.message("This video is unavailable without signing in, or is no longer public.")
        }
        let micro = (root["microformat"] as? [String: Any])?["playerMicroformatRenderer"] as? [String: Any]
        // Fail closed: an upload is not shown or played until it has a definite classification.
        guard let isShort = micro?["isShortsEligible"] as? Bool else {
            throw GlassTubeError.message("Couldn’t verify whether this upload is a Short. Try again later.")
        }
        let dateText = micro?["publishDate"] as? String ?? ""
        let formatter = ISO8601DateFormatter()
        let published = formatter.date(from: dateText) ?? formatter.date(from: dateText + "T00:00:00Z")
        return WatchDetails(id: expectedID, title: details["title"] as? String ?? "YouTube video", channelName: details["author"] as? String ?? "", channelID: details["channelId"] as? String, duration: (details["lengthSeconds"] as? String).flatMap(Double.init), isShort: isShort, summary: (details["shortDescription"] as? String).map { String($0.prefix(4000)) }, publishedAt: published)
    }

    static func channelID(in html: String) -> String? {
        let patterns = [#""externalId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#, #"youtube\.com/channel/(UC[A-Za-z0-9_-]{22})"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), let range = Range(match.range(at: 1), in: html) else { continue }
            return String(html[range])
        }
        return nil
    }
}
