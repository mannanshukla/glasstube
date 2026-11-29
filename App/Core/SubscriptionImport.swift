import Foundation

struct SubscriptionImport: Codable, Sendable {
    struct Entry: Codable, Sendable { let id: String; let name: String }
    let id: String
    let channels: [Entry]

    /// Validate the entire batch before changing the library. An imported batch never
    /// re-follows channels the user subsequently removes.
    @discardableResult func apply(to library: inout LibraryData) throws -> Int {
        guard !id.isEmpty, id.count <= 200, channels.count <= 1000,
              channels.allSatisfy({ VideoLink.isChannelID($0.id) && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw GlassTubeError.message("The subscription import contains an invalid channel.")
        }
        guard !library.importedSubscriptionBatches.contains(id) else { return 0 }
        var seen = Set(library.channels.map(\.id))
        let added = channels.filter { seen.insert($0.id).inserted }.map { Channel(id: $0.id, name: $0.name) }
        library.channels += added
        library.importedSubscriptionBatches.append(id)
        library.lastRefresh = nil
        return added.count
    }
}
