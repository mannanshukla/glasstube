import Foundation

/// Encoding and atomic disk writes stay off the UI actor. A superseded task can
/// never overwrite a newer snapshot, even if task scheduling reorders saves.
actor LibraryWriter {
    private let disk: DiskLibrary
    private var savedRevision = -1
    init(disk: DiskLibrary) { self.disk = disk }

    func save(_ library: LibraryData, revision: Int) throws {
        try Task.checkCancellation()
        guard revision > savedRevision else { return }
        var snapshot = library
        var counts: [String: Int] = [:]
        snapshot.feed = library.feed.filter {
            let key = $0.channelID ?? ""
            counts[key, default: 0] += 1
            return counts[key, default: 0] <= 100
        }
        try disk.save(snapshot)
        savedRevision = revision
    }
}
