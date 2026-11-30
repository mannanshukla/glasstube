import Foundation

/// Cancel a download when its last consumer leaves, including during fast scrolling.
actor SharedWork<Value: Sendable> {
    private struct Flight {
        let generation: UUID
        let task: Task<Void, Never>
        var consumers: [UUID: CheckedContinuation<Value, Error>]
    }
    private var flights: [String: Flight] = [:]

    func value(for key: String, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let consumer = UUID()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if flights[key] != nil {
                    flights[key]?.consumers[consumer] = continuation
                } else {
                    let generation = UUID()
                    let task = Task {
                        let result: Result<Value, Error>
                        do { result = .success(try await operation()) }
                        catch { result = .failure(error) }
                        finish(key, generation: generation, result: result)
                    }
                    flights[key] = Flight(generation: generation, task: task, consumers: [consumer: continuation])
                }
            }
        } onCancel: { Task { await self.cancel(key, consumer: consumer) } }
    }

    private func finish(_ key: String, generation: UUID, result: Result<Value, Error>) {
        guard flights[key]?.generation == generation, let flight = flights.removeValue(forKey: key) else { return }
        for continuation in flight.consumers.values { continuation.resume(with: result) }
    }
    private func cancel(_ key: String, consumer: UUID) {
        guard let continuation = flights[key]?.consumers.removeValue(forKey: consumer) else { return }
        continuation.resume(throwing: CancellationError())
        if flights[key]?.consumers.isEmpty == true { flights.removeValue(forKey: key)?.task.cancel() }
    }
}
