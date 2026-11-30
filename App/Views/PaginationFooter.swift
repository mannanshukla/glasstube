import SwiftUI

private struct PaginationEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var paginationEnabled: Bool {
        get { self[PaginationEnabledKey.self] }
        set { self[PaginationEnabledKey.self] = newValue }
    }
}

/// Lazy containers can create a footer before it reaches the viewport.
/// Only start its next page while the user can actually see this screen.
struct PaginationFooter<Cursor: Hashable>: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.paginationEnabled) private var enabled
    @State private var visible = false
    @State private var mounted = false
    let cursor: Cursor
    let load: @MainActor () async -> Void

    private struct Request: Equatable {
        let cursor: Cursor
        let active: Bool
    }

    var body: some View {
        let request = Request(cursor: cursor, active: visible && mounted && enabled && scenePhase == .active)
        ProgressView().frame(maxWidth: .infinity).padding(12)
            .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
            .onAppear { mounted = true }
            .onDisappear { mounted = false }
            .task(id: request) {
                guard request.active else { return }
                do {
                    // Passing the footer briefly during a fast fling needn't fetch a page.
                    try await Task.sleep(for: .milliseconds(150))
                    try Task.checkCancellation()
                    await load()
                } catch { /* Visibility changes cancel the delay. */ }
            }
    }
}
