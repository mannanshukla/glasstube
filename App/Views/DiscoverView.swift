import SwiftUI

struct DiscoverView: View {
    @Environment(LibraryStore.self) private var library
    let play: (Video) -> Void
    @State private var topicID = ""
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                HStack {
                    Picker("Topic", selection: $topicID) {
                        Text("For You").tag("")
                        ForEach(DiscoveryCatalog.topics) { Text($0.name).tag($0.id) }
                    }.pickerStyle(.menu).labelsHidden()
                    Spacer()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 26) {
                    ForEach(library.visible(library.discoveryVideos)) { video in
                        VideoCard(video: video, play: { play(video) }).onAppear { library.impression(video) }
                    }
                }
                if library.discoveryLoading { ProgressView().frame(maxWidth: .infinity).padding(24) }
                else if let error = library.discoveryError {
                    VStack(spacing: 12) {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("Load More") { Task { await library.loadMoreDiscovery() } }.buttonStyle(.glass)
                    }.frame(maxWidth: .infinity)
                } else if library.discovery?.hasMore == true {
                    ProgressView().frame(maxWidth: .infinity).padding(20)
                        .task(id: library.discovery?.videos.count) { await library.loadMoreDiscovery() }
                } else if library.discoveryVideos.isEmpty {
                    ContentUnavailableView("No Videos", systemImage: "safari")
                }
            }.padding(20)
        }
        .task(id: topicID) { await library.prepareDiscovery(topicID: topicID.isEmpty ? nil : topicID) }
        .refreshable { await library.prepareDiscovery(topicID: topicID.isEmpty ? nil : topicID, force: true) }
    }
}
