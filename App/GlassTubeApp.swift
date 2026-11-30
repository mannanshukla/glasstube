import SwiftUI

@main
struct GlassTubeApp: App {
    @State private var library = LibraryStore()
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--audit-pagination") {
                PaginationDiagnosticsView().tint(.blue)
            } else {
                RootView().environment(library).tint(.blue)
            }
            #else
            RootView().environment(library).tint(.blue)
            #endif
        }
    }
}
