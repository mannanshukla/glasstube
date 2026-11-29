import SwiftUI

@main
struct GlassTubeApp: App {
    @State private var library = LibraryStore()
    var body: some Scene {
        WindowGroup { RootView().environment(library).tint(.blue) }
    }
}
