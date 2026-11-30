import Foundation

enum RequestPriority: Sendable { case interactive, background }

/// Bound transfers as well as their start rate. Interactive work jumps ahead of
/// queued refreshes; background work cannot occupy the last transfer slot.
actor RequestScheduler {
    private struct Waiter {
        let id: UUID
        let priority: RequestPriority
        let continuation: CheckedContinuation<Void, Error>
    }
    private let limit: Int
    private let backgroundLimit: Int
    private let interval: TimeInterval
    private var active: [UUID: RequestPriority] = [:]
    private var waiting: [Waiter] = []
    private var nextStart = Date.distantPast
    private var wake: Task<Void, Never>?
    private var holds = Set<UUID>()

    init(limit: Int = 3, backgroundLimit: Int = 2, interval: TimeInterval = 1) {
        self.limit = max(1, limit)
        self.backgroundLimit = max(1, min(backgroundLimit, limit))
        self.interval = max(0, interval)
    }

    func run<Value: Sendable>(priority: RequestPriority, operation: @Sendable () async throws -> Value) async throws -> Value {
        let id = UUID()
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Waiter(id: id, priority: priority, continuation: continuation))
                drain()
            }
        } onCancel: { Task { await self.cancel(id) } }
        defer { active.removeValue(forKey: id); drain() }
        try Task.checkCancellation()
        return try await operation()
    }

    func holdBackground(_ id: UUID) { holds.insert(id) }
    func resumeBackground(_ id: UUID) { holds.remove(id); drain() }

    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        drain()
    }

    private func drain() {
        guard active.count < limit else { return }
        let backgroundCount = active.values.filter { $0 == .background }.count
        guard let index = waiting.firstIndex(where: { $0.priority == .interactive })
            ?? (holds.isEmpty && backgroundCount < backgroundLimit ? waiting.indices.first : nil) else { return }
        let delay = nextStart.timeIntervalSinceNow
        if delay > 0 {
            if wake == nil {
                wake = Task {
                    try? await Task.sleep(for: .seconds(delay))
                    wake = nil; drain()
                }
            }
            return
        }
        let waiter = waiting.remove(at: index)
        active[waiter.id] = waiter.priority
        nextStart = Date().addingTimeInterval(interval)
        waiter.continuation.resume()
        drain()
    }
}
