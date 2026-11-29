#if DEBUG && targetEnvironment(simulator)
import Foundation
import Darwin
import AetherEngine

/// Developer-only resource-lifetime check. Exercises the same player presentation
/// and teardown as normal playback and writes measurements without media URLs.
@MainActor enum PlaybackMemoryAudit {
    @MainActor private final class Resources {
        weak var session: PlaybackSession?
        weak var engine: MediaEngine?
        weak var pip: PictureInPicture?
        weak var surface: AetherPlayerView?
        init(_ current: PlaybackSession?) {
            session = current; engine = current?.engine
            pip = current?.pip; surface = current?.engine.surface()
        }
    }
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
    static func run(playback: PlaybackController, library: LibraryStore, videoID: String) async {
        var rows: [[String: Any]] = []
        do {
            let initial: [String: Any] = ["cycles": rows, "error": "", "complete": false]
            try JSONSerialization.data(withJSONObject: initial).write(to: URL.documentsDirectory.appendingPathComponent("PlaybackMemoryAudit.json"), options: .atomic)
            for cycle in 1...6 {
                playback.play(.youtube(videoID), library: library)
                let deadline = Date().addingTimeInterval(45)
                while playback.session?.loaded != true || playback.session?.engine.surface().bounds.isEmpty != false {
                    if let message = playback.session?.message ?? playback.session?.engine.error { throw GlassTubeError.message(message) }
                    guard Date() < deadline else { throw GlassTubeError.message("Player readiness timed out") }
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await Task.sleep(for: .seconds(2))
                let playing = footprint()
                let resources = Resources(playback.session)
                let surfaceSize = playback.session?.engine.surface().bounds.size ?? .zero
                playback.stop()
                try await Task.sleep(for: .seconds(2))
                rows.append(["cycle": cycle, "playingBytes": playing, "stoppedBytes": footprint(), "surfaceWidth": surfaceSize.width, "surfaceHeight": surfaceSize.height, "sessionReleased": resources.session == nil, "engineReleased": resources.engine == nil, "pipReleased": resources.pip == nil, "surfaceReleased": resources.surface == nil])
                let report: [String: Any] = ["cycles": rows, "error": "", "complete": cycle == 6]
                try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]).write(to: URL.documentsDirectory.appendingPathComponent("PlaybackMemoryAudit.json"), options: .atomic)
            }
        } catch {
            playback.stop()
            let report: [String: Any] = ["cycles": rows, "error": error.localizedDescription, "complete": false]
            if let bytes = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]) { try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("PlaybackMemoryAudit.json"), options: .atomic) }
        }
    }
}
#endif
