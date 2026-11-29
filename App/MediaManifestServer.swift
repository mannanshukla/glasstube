import Foundation
import Network

/// Aether's DASH reader accepts HTTP manifests. Only this tiny manifest is served
/// locally; media is read directly from YouTube. The listener binds loopback only.
@MainActor final class MediaManifestServer {
    static let shared = MediaManifestServer()
    private var listener: NWListener?
    private var ready: Task<UInt16, Error>?
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var manifests: [String: Data] = [:]
    private var connections: [UUID: NWConnection] = [:]

    func publish(_ data: Data) async throws -> URL {
        guard data.count <= 64 * 1024 else { throw GlassTubeError.message("The playback manifest is too large.") }
        if ready == nil {
            ready = Task { @MainActor in
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                let listener = try NWListener(using: parameters)
                self.listener = listener
                listener.newConnectionHandler = { [weak self] connection in Task { @MainActor in self?.accept(connection) } }
                return try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    listener.stateUpdateHandler = { [weak self, weak listener] state in
                        Task { @MainActor in
                            guard let self else { return }
                            switch state {
                            case .ready:
                                if let port = listener?.port?.rawValue { self.continuation?.resume(returning: port); self.continuation = nil }
                            case .failed(let error):
                                self.continuation?.resume(throwing: error); self.continuation = nil; self.ready = nil
                                listener?.cancel()
                            default: break
                            }
                        }
                    }
                    listener.start(queue: .main)
                }
            }
        }
        let port = try await ready!.value
        let path = "/\(UUID().uuidString).mpd"
        // Keep a few predecessors for requests already dispatched during replacement.
        if manifests.count >= 4 { manifests.removeAll(keepingCapacity: true) }
        manifests[path] = data
        return URL(string: "http://127.0.0.1:\(port)\(path)")!
    }
    private func accept(_ connection: NWConnection) {
        guard connections.count < 8 else { connection.cancel(); return }
        let id = UUID(); connections[id] = connection
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            connection?.cancel(); self?.connections.removeValue(forKey: id)
        }
        receive(connection, id: id, previous: Data())
    }
    private func receive(_ connection: NWConnection, id: UUID, previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - previous.count) { [weak self] data, _, ended, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let bytes = previous + (data ?? Data())
                let request = String(decoding: bytes, as: UTF8.self)
                guard request.contains("\r\n\r\n") else {
                    if !ended, error == nil, bytes.count < 8192 { self.receive(connection, id: id, previous: bytes) }
                    else { connection.cancel(); self.connections.removeValue(forKey: id) }
                    return
                }
                let line = request.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
                let body = line.count == 3 && line[0] == "GET" ? self.manifests[String(line[1])] : nil
                let header = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: application/dash+xml\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8) + (body ?? Data()), completion: .contentProcessed { [weak self] _ in
                    connection.cancel(); Task { @MainActor in self?.connections.removeValue(forKey: id) }
                })
            }
        }
    }
}
