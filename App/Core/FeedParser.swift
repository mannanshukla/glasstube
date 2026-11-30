import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct ParsedFeed: Codable, Sendable {
    let channel: Channel
    let videos: [Video]
    var continuation: VideoContinuation?
    var browseContext: ChannelBrowseContext?
}

final class FeedParser: NSObject, XMLParserDelegate {
    private var text = ""
    private var entry: Video?
    private var videos: [Video] = []
    private var title = ""
    private var channelID = ""
    private var fallbackID = ""

    static func parse(_ data: Data, channelID: String) throws -> ParsedFeed {
        let delegate = FeedParser()
        delegate.fallbackID = channelID
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.title.isEmpty else { throw GlassTubeError.message("The channel feed couldn’t be read. Try again shortly.") }
        let id = VideoLink.isChannelID(delegate.channelID) ? delegate.channelID : channelID
        guard VideoLink.isChannelID(id) else { throw GlassTubeError.message("This isn’t a YouTube channel feed.") }
        let channel = Channel(id: id, name: delegate.title)
        var seen = Set<String>()
        let videos = delegate.videos.filter { VideoLink.isVideoID($0.id) && seen.insert($0.id).inserted }.map { video in
            var video = video
            video.channelID = id
            if video.channelName.isEmpty { video.channelName = channel.name }
            return video
        }
        return ParsedFeed(channel: channel, videos: videos)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        text = ""
        if elementName == "entry" { entry = .youtube("") }
        if elementName == "media:thumbnail", let url = attributes["url"].flatMap(URL.init(string:)), url.scheme == "https" { entry?.thumbnailURL = url }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if var video = entry {
            switch elementName {
            case "yt:videoId": video = Video(id: value, title: video.title, channelName: video.channelName, channelID: video.channelID, publishedAt: video.publishedAt, thumbnailURL: video.thumbnailURL)
            case "title": video.title = value
            case "name": video.channelName = value
            case "yt:channelId": video.channelID = value
            case "published": video.publishedAt = ISO8601DateFormatter().date(from: value)
            case "entry": videos.append(video); entry = nil; return
            default: break
            }
            entry = video
        } else {
            if elementName == "title", title.isEmpty { title = value }
            if elementName == "yt:channelId" { channelID = value }
        }
    }
}
