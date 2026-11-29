import Foundation

struct DASHTrack: Sendable {
    let url: URL
    let mimeType: String
    let codecs: String
    let bandwidth: Int
    let initialization: ClosedRange<Int>
    let index: ClosedRange<Int>
}

enum DASHManifest {
    static func make(video: DASHTrack, audio: DASHTrack, duration: Double) throws -> Data {
        guard duration.isFinite, duration > 0 else { throw GlassTubeError.message("This video has no usable stream duration.") }
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
        }
        func representation(_ track: DASHTrack, id: String, kind: String) throws -> String {
            guard track.url.scheme == "https", track.url.host != nil, track.url.user == nil, track.url.password == nil,
                  track.initialization.lowerBound == 0, track.initialization.upperBound < track.index.lowerBound,
                  track.index.upperBound < 64 * 1024 * 1024, !track.codecs.isEmpty else {
                throw GlassTubeError.message("This stream has an invalid segment index.")
            }
            return """
            <AdaptationSet contentType="\(kind)" mimeType="\(escape(track.mimeType))"><Representation id="\(id)" bandwidth="\(max(1, track.bandwidth))" codecs="\(escape(track.codecs))"><BaseURL>\(escape(track.url.absoluteString))</BaseURL><SegmentBase indexRange="\(track.index.lowerBound)-\(track.index.upperBound)"><Initialization range="\(track.initialization.lowerBound)-\(track.initialization.upperBound)"/></SegmentBase></Representation></AdaptationSet>
            """
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" mediaPresentationDuration="PT\(duration)S" minBufferTime="PT2S"><Period>\(try representation(video, id: "video", kind: "video"))\(try representation(audio, id: "audio", kind: "audio"))</Period></MPD>
        """
        return Data(xml.utf8)
    }
}
