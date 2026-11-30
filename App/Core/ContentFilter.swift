import Foundation

enum ContentOverrideKind: String, Codable, Sendable { case hide, allow }
struct ContentOverride: Codable, Sendable {
    var video: Video
    var kind: ContentOverrideKind
    var date = Date()
}
struct VideoImpression: Codable, Sendable {
    var lastSeen: Date
    var count: Int
}

/// Conservative metadata rules, not a trained audiovisual authenticity detector.
/// Only explicit production disclosures trigger automatic exclusion.
enum ContentFilter {
    private static let patterns = [
            #"\b(?:this|the entire|all of the) (?:video|film|footage|animation|visuals)(?: (?:was|is|were|are))? (?:entirely |fully |100% )?(?:ai[- ]generated|generated (?:with|using|by) (?:ai|artificial intelligence|sora|veo|runway))\b"#,
            #"\b(?:narration|voiceover|voice-over|voice over)(?: (?:was|is))? (?:entirely |fully )?(?:ai[- ]generated|generated (?:with|using|by) (?:ai|artificial intelligence|elevenlabs))\b"#,
            #"\b(?:ai[- ]generated (?:visuals|footage|narration|voiceover)) (?:are |were )?used (?:in|throughout) this video\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    private static let negation = try! NSRegularExpression(pattern: #"\b(?:not|never|no|without|isn't|wasn't|aren't)\b"#, options: .caseInsensitive)

    static func disclosure(_ video: Video) -> String? {
        guard video.isYouTube, let summary = video.summary,
              summary.range(of: "generated", options: .caseInsensitive) != nil else { return nil }
        let text = summary.replacingOccurrences(of: "‑", with: "-").replacingOccurrences(of: "–", with: "-")
        // Evaluate sentences independently so a nearby negation does not become a positive label.
        for sentence in text.components(separatedBy: CharacterSet(charactersIn: ".!?\n")) {
            let range = NSRange(sentence.startIndex..., in: sentence)
            if negation.firstMatch(in: sentence, range: range) != nil { continue }
            if patterns.contains(where: { $0.firstMatch(in: sentence, range: range) != nil }) {
                return "Synthetic visuals or narration disclosed"
            }
        }
        return nil
    }
    static func hiddenReason(_ video: Video, library: LibraryData) -> String? {
        guard video.isYouTube else { return nil }
        if let id = video.channelID, library.blockedChannels[id] != nil { return "Blocked channel" }
        if library.feedback[video.id]?.kind == .notInterested { return "Not interested" }
        if let override = library.contentOverrides[video.id] { return override.kind == .hide ? "Marked as AI-generated" : nil }
        return library.hideSyntheticContent ? disclosure(video) : nil
    }
}
