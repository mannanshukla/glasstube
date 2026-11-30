#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Isolated UI fixture: no library edits or network requests. Exercise both lazy
/// container types with real scrolling, cover/dismiss and Home transitions.
struct PaginationDiagnosticsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var list = false
    @State private var covered = false
    @State private var rows = 20
    @State private var cursor = 0
    @State private var requests = 0
    @State private var completed = 0
    @State private var cancelled = 0
    @State private var events: [[String: String]] = []

    var body: some View {
        NavigationStack {
            VStack {
                Picker("Container", selection: $list) {
                    Text("Lazy grid").tag(false)
                    Text("List").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal)
                Text("Requests \(requests) · Completed \(completed) · Cancelled \(cancelled)").font(.caption)
                Group {
                    if list {
                        List {
                            ForEach(0..<rows, id: \.self) { row($0) }
                            footer
                        }
                    } else {
                        ScrollView {
                            LazyVStack {
                                LazyVGrid(columns: [GridItem(.flexible())]) {
                                    ForEach(0..<rows, id: \.self) { row($0) }
                                }
                                footer
                            }.padding(.horizontal)
                        }
                    }
                }.environment(\.paginationEnabled, !covered)
            }
            .navigationTitle("Pagination audit").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cover") { covered = true } } }
            .fullScreenCover(isPresented: $covered) {
                NavigationStack {
                    VStack(spacing: 24) {
                        Text("Requests \(requests) · Completed \(completed) · Cancelled \(cancelled)")
                        Button("Change hidden cursor") { cursor += 1; record("hidden cursor changed") }
                        Button("Return to list") { covered = false }
                    }
                }
            }
            .onChange(of: scenePhase) { _, _ in record("scene changed") }
            .onChange(of: covered) { _, _ in record("cover changed") }
            .onChange(of: list) { _, _ in record("container changed") }
            .onAppear { record("started") }
        }
    }

    private func row(_ index: Int) -> some View {
        Text("Row \(index + 1)").frame(maxWidth: .infinity, alignment: .leading).frame(height: 72)
    }

    private var footer: some View {
        PaginationFooter(cursor: cursor) {
            requests += 1; record("request started")
            do {
                try await Task.sleep(for: .seconds(5))
                try Task.checkCancellation()
                rows += 12; cursor += 1; completed += 1
                record("request completed")
            } catch {
                cancelled += 1; record("request cancelled")
            }
        }
    }

    private func record(_ event: String) {
        events.append(["event": event, "date": Date().ISO8601Format(), "container": list ? "list" : "grid",
                       "phase": String(describing: scenePhase), "covered": String(covered),
                       "requests": String(requests), "completed": String(completed), "cancelled": String(cancelled)])
        if let bytes = try? JSONSerialization.data(withJSONObject: events, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: URL.documentsDirectory.appendingPathComponent("PaginationDiagnostics.json"), options: .atomic)
        }
    }
}
#endif
