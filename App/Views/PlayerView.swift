import SwiftUI

struct PlayerView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackController.self) private var playback
    let session: PlaybackSession
    @State private var controlsVisible = true
    @State private var seeking = false
    @State private var seekPosition = 0.0
    @State private var details = false
    @State private var comments = false
    @State private var sharing = false
    @State private var addingToPlaylist = false
    @State private var showingQueue = false
    @State private var activeMenus = Set<String>()
    @State private var hideTask: Task<Void, Never>?
    @State private var scrub: PlayerScrubbing?
    @State private var gestureNotice: String?
    @State private var noticeTask: Task<Void, Never>?
    private var showControls: Bool { controlsVisible || !activeMenus.isEmpty || session.message != nil || session.engine.error != nil }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                Color.black.ignoresSafeArea().onTapGesture(perform: toggleControls)
                if landscape {
                    video.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                        .ignoresSafeArea()
                        VStack {
                            header(landscape: true).padding(.horizontal, 20).padding(.top, 8)
                            Spacer()
                            VStack(spacing: 8) { sponsorNotice; transport(compact: true) }
                                .padding(.horizontal, 24).padding(.bottom, 8)
                        }
                        .opacity(showControls ? 1 : 0)
                        .allowsHitTesting(showControls)
                        .accessibilityHidden(!showControls)
                } else {
                    // Position against the entire screen, independently of the
                    // unequal header/details heights and safe-area insets.
                    let centerY = (geometry.size.height + geometry.safeAreaInsets.bottom - geometry.safeAreaInsets.top) / 2
                    let videoHeight = geometry.size.width * 9 / 16
                    let detailsHeight = max(0, geometry.size.height - centerY - videoHeight / 2 - 20)
                    video.frame(width: geometry.size.width, height: videoHeight)
                        .position(x: geometry.size.width / 2, y: centerY)
                    VStack(spacing: 0) {
                        header(landscape: false).padding(.horizontal, 20).padding(.top, 8)
                        Spacer(minLength: 0)
                        ScrollView {
                            portraitControls.frame(minHeight: detailsHeight, alignment: .bottom)
                        }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
                            .frame(height: detailsHeight)
                    }
                    .opacity(showControls ? 1 : 0)
                    .allowsHitTesting(showControls)
                    .accessibilityHidden(!showControls)
                }
                if let error = session.message ?? session.engine.error, !session.opening {
                    VStack(spacing: 16) {
                        Image(systemName: "play.slash").font(.largeTitle)
                        Text("Couldn’t Play").font(.title3.bold())
                        Text(error).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Try Again", systemImage: "arrow.clockwise") { playback.retry(library: library) }.buttonStyle(.glassProminent).foregroundStyle(.black)
                    }.padding(28).frame(maxWidth: 360).background(.regularMaterial, in: .rect(cornerRadius: 24)).padding(24)
                }
            }
        }
        .preferredColorScheme(.dark).foregroundStyle(.white).tint(.white)
        .statusBarHidden()
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear { playback.presentationChanged(); scheduleHide() }
        .onDisappear { hideTask?.cancel(); noticeTask?.cancel() }
        .onChange(of: session.paused) { _, paused in if paused { controlsVisible = true }; scheduleHide() }
        .onChange(of: seeking) { _, _ in scheduleHide() }
        .onChange(of: activeMenus) { _, menus in if !menus.isEmpty { controlsVisible = true }; scheduleHide() }
        .onChange(of: session.opening) { _, _ in scheduleHide() }
        .onChange(of: comments) { _, _ in scheduleHide() }
        .onChange(of: details) { _, _ in scheduleHide() }
        .onChange(of: sharing) { _, _ in scheduleHide() }
        .onChange(of: showingQueue) { _, _ in scheduleHide() }
        .onChange(of: addingToPlaylist) { _, _ in scheduleHide() }
        .onChange(of: session.video.id) { _, _ in
            seeking = false; scrub = nil; gestureNotice = nil; noticeTask?.cancel()
            comments = false; details = false; sharing = false
        }
        .alert("Picture in Picture", isPresented: Binding(get: { session.pip.error != nil }, set: { if !$0 { session.pip.error = nil } })) { Button("OK") { session.pip.error = nil } } message: { Text(session.pip.error ?? "") }
        .sheet(isPresented: $comments) { NavigationStack { CommentsView(video: session.video).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { comments = false } } } } }
        .sheet(isPresented: $details) { VideoDetailsView(video: session.video) }
        .sheet(isPresented: $sharing) { VideoShareSheet(url: session.video.url) }
        .sheet(isPresented: $addingToPlaylist) { AddToPlaylistSheet(video: session.video) }
        .sheet(isPresented: $showingQueue) { PlaybackQueueView() }
        .alert("Play Queue", isPresented: Binding(get: { playback.queueError != nil && !showingQueue }, set: { if !$0 { playback.queueError = nil } })) { Button("OK") { playback.queueError = nil } } message: { Text(playback.queueError ?? "") }
    }
    private var portraitControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { details = true } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(session.video.title).font(.title3.weight(.semibold)).lineLimit(3).multilineTextAlignment(.leading)
                        Text(session.video.channelName).font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).padding(.top, 7)
                }
            }.buttonStyle(.plain).accessibilityLabel("Video details, \(session.video.title)")
            sponsorNotice
            transport(compact: false)
            HStack {
                speedMenu
                Spacer()
                if session.video.isYouTube {
                    Button { comments = true } label: { Image(systemName: "text.bubble").frame(width: 44, height: 40) }.buttonStyle(.glass).accessibilityLabel("Comments")
                }
                Spacer()
                if playback.queue != nil {
                    Button { showingQueue = true } label: { Image(systemName: "list.bullet").frame(width: 44, height: 40) }.buttonStyle(.glass).accessibilityLabel("Play Queue")
                }
                Button { library.toggleSaved(session.video) } label: { Image(systemName: library.data.saved.contains(where: { $0.id == session.video.id }) ? "bookmark.fill" : "bookmark").frame(width: 44, height: 40) }.buttonStyle(.glass).accessibilityLabel("Watch Later")
            }
        }.padding(.horizontal, 24).padding(.bottom, 20)
    }
    private var video: some View {
        ZStack {
            MediaSurface(engine: session.engine).frame(maxWidth: .infinity, maxHeight: .infinity)
            PlayerGestures(enabled: activeMenus.isEmpty && !comments && !details && !sharing && !showingQueue && !addingToPlaylist,
                tap: toggleControls, doubleTap: skipGesture,
                pan: scrubGesture, pinch: { session.engine.setFill($0) })
            if showControls && scrub == nil && !session.opening && session.message == nil && session.engine.error == nil {
                transportButtons
            }
            if let scrub {
                Text(scrub.position.playbackTime).font(.title2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 24).padding(.vertical, 16).background(.regularMaterial, in: .capsule).allowsHitTesting(false)
            } else if let gestureNotice {
                Text(gestureNotice).font(.title3.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 20).padding(.vertical, 12).background(.regularMaterial, in: .capsule).allowsHitTesting(false)
            }
        }.overlay {
            if session.opening || session.pip.preparing || (session.buffering && session.message == nil && session.engine.error == nil) {
                ProgressView().tint(.white).controlSize(.large).padding(16).background(.ultraThinMaterial, in: .circle).allowsHitTesting(false).accessibilityLabel(session.reconnecting ? "Reconnecting" : session.opening ? "Opening video" : "Buffering")
            }
        }
    }
    private func header(landscape: Bool) -> some View {
        HStack(spacing: 12) {
            Button { playback.minimize() } label: { Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44) }.buttonStyle(.glass).accessibilityLabel("Minimize player")
            if landscape {
                Button { details = true } label: {
                    Text(session.video.title).font(.headline).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                }.buttonStyle(.plain).glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Video details, \(session.video.title)")
            } else {
                Spacer()
                if !session.displayQuality.isEmpty { Text(session.displayQuality).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
            if PictureInPicture.supported {
                Button { playback.startPictureInPicture() } label: { Image(systemName: "pip.enter").frame(width: 44, height: 44) }.buttonStyle(.glass).disabled(!session.loaded || session.opening || session.pip.usesPlayer).accessibilityLabel("Picture in Picture")
            }
            PlayerMenuButton(symbol: "ellipsis", accessibilityLabel: "Playback options", menu: { optionsMenu }, presentationChanged: { menuChanged("options", presented: $0) }).frame(width: 44, height: 44)
        }
    }
    private func menuChanged(_ menu: String, presented: Bool) {
        if presented { activeMenus.insert(menu) } else { activeMenus.remove(menu) }
    }
    private func action(_ title: String, symbol: String? = nil, selected: Bool = false, attributes: UIMenuElement.Attributes = [], perform: @escaping () -> Void) -> UIAction {
        UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes, state: selected ? .on : .off) { _ in perform() }
    }
    private var optionsMenu: UIMenu {
        var items: [UIMenuElement] = [UIMenu(title: "Speed · \(session.speed.formatted())×", image: UIImage(systemName: "speedometer"), children: speedActions)]
        if playback.queue != nil {
            items.append(action("Play Queue", symbol: "list.bullet") { showingQueue = true })
            items.append(action("Previous Video", symbol: "backward.end.fill", attributes: playback.canGoPrevious && !playback.advancing ? [] : .disabled) { playback.previous() })
            items.append(action("Next Video", symbol: "forward.end.fill", attributes: playback.canGoNext && !playback.advancing ? [] : .disabled) { playback.next() })
        }
        items.append(action("Add to Playlist", symbol: "text.badge.plus") { addingToPlaylist = true })
        if session.video.isYouTube {
            items.append(UIMenu(title: session.displayQuality.isEmpty ? "Quality" : "Quality · \(session.displayQuality)", children: [360, 720, 1080, 1440, 2160].map { resolution in
                action("\(resolution)p", selected: library.data.preferredResolution == resolution) {
                    library.setResolution(resolution); playback.retry(library: library)
                }
            }))
            items.append(action("Comments", symbol: "text.bubble") { comments = true })
            items.append(action("Skip Sponsor Segments", selected: library.data.sponsorBlockEnabled) {
                let enabled = !library.data.sponsorBlockEnabled
                library.setSponsorBlock(enabled); session.configureSponsorBlock(enabled)
            })
            if !session.sponsorStatus.isEmpty { items.append(action(session.sponsorStatus, attributes: .disabled) {}) }
        } else if !session.displayQuality.isEmpty {
            items.append(action("Quality · \(session.displayQuality)", attributes: .disabled) {})
        }
        items.append(action("Video Details", symbol: "info.circle") { details = true })
        items.append(action(library.data.saved.contains(where: { $0.id == session.video.id }) ? "Remove from Watch Later" : "Watch Later", symbol: "bookmark") { library.toggleSaved(session.video) })
        if session.video.isYouTube {
            items.append(action("More Like This", symbol: "hand.thumbsup") { library.feedback(.moreLikeThis, for: session.video) })
            items.append(action("Not Interested", symbol: "hand.thumbsdown") { library.feedback(.notInterested, for: session.video) })
            items.append(action("Hide as AI-generated", symbol: "eye.slash") { library.classify(session.video, as: .hide) })
            if session.video.channelID != nil { items.append(action("Block Channel", symbol: "person.crop.circle.badge.xmark") { library.block(session.video) }) }
            if library.data.feedback[session.video.id] != nil { items.append(action("Clear Feedback", symbol: "arrow.uturn.backward") { library.feedback(nil, for: session.video) }) }
            if let reason = library.recommendations.first(where: { $0.id == session.video.id })?.reason { items.append(action(reason, attributes: .disabled) {}) }
        }
        items.append(action("Share…", symbol: "square.and.arrow.up") { sharing = true })
        items.append(action("Stop Playback", symbol: "stop", attributes: .destructive) { playback.stop() })
        return UIMenu(children: items)
    }
    @ViewBuilder private var sponsorNotice: some View {
        if let skipped = session.skipped {
            HStack {
                Label("Skipped sponsor · \((skipped.end - skipped.start).playbackTime)", systemImage: "forward.end.fill").font(.caption)
                Spacer()
                Button("Undo") { session.undoSkip() }.font(.caption.bold())
            }.padding(12).glassEffect(.regular, in: .capsule)
        }
    }
    private var speedMenu: some View {
        PlayerMenuButton(title: "\(session.speed.formatted())×", accessibilityLabel: "Playback speed", menu: {
            UIMenu(children: speedActions)
        }, presentationChanged: { menuChanged("speed", presented: $0) }).frame(width: 58, height: 40)
    }
    private var speedActions: [UIMenuElement] {
        [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2].map { speed in
            action("\(speed.formatted())×", selected: session.speed == speed) { session.setSpeed(speed) }
        }
    }
    private var timelineSlider: some View {
        Slider(value: Binding(get: { seeking ? seekPosition : min(session.position, max(1, session.duration)) }, set: { seekPosition = $0; if !seeking { session.seek($0) } }), in: 0...max(1, session.duration)) { editing in
            if editing { seekPosition = session.position }
            seeking = editing
            if !editing { session.seek(seekPosition) }
        }.disabled(!session.loaded || session.duration <= 0).accessibilityLabel("Playback position")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: session.seek(session.position + 15)
                case .decrement: session.seek(session.position - 15)
                @unknown default: break
                }
            }
    }
    @ViewBuilder private func transport(compact: Bool) -> some View {
        if compact {
            HStack(spacing: 12) {
                Text((seeking ? seekPosition : session.position).playbackTime).foregroundStyle(.secondary)
                timelineSlider
                Text(session.duration.playbackTime).foregroundStyle(.secondary)
            }.font(.caption.monospacedDigit()).frame(minHeight: 44)
                .padding(.horizontal, 16)
                .background(.ultraThinMaterial, in: .capsule)
        } else {
            VStack(spacing: 4) {
                timelineSlider
                HStack { Text((seeking ? seekPosition : session.position).playbackTime); Spacer(); Text(session.duration.playbackTime) }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
    private var transportButtons: some View {
        HStack(spacing: 28) {
            Button { session.seek(session.position - 10); scheduleHide() } label: { Image(systemName: "gobackward.10").font(.title2).frame(width: 48, height: 52) }.accessibilityLabel("Back 10 seconds")
            Button { session.togglePause(); scheduleHide() } label: { Image(systemName: session.engine.ended ? "arrow.counterclockwise" : session.paused ? "play.fill" : "pause.fill").font(.system(size: 30, weight: .semibold)).frame(width: 52, height: 52) }.accessibilityLabel(session.engine.ended ? "Replay" : session.paused ? "Play" : "Pause")
            Button { session.seek(session.position + 10); scheduleHide() } label: { Image(systemName: "goforward.10").font(.title2).frame(width: 48, height: 52) }.accessibilityLabel("Forward 10 seconds")
        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 4).glassEffect(.regular, in: .capsule).disabled(!session.loaded && !session.engine.ended)
    }
    private func skipGesture(_ fraction: Double) {
        guard session.loaded, !session.opening else { return }
        if fraction > 0.4 && fraction < 0.6 { session.togglePause(); scheduleHide(); return }
        let delta = fraction <= 0.4 ? -10.0 : 10.0
        session.seek(session.position + delta)
        gestureNotice = delta < 0 ? "−10 s" : "+10 s"
        noticeTask?.cancel()
        noticeTask = Task { do { try await Task.sleep(for: .milliseconds(650)) } catch { return }; gestureNotice = nil }
    }
    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() }
        scheduleHide()
    }
    private func scrubGesture(_ translation: CGPoint, _ width: CGFloat, _ ended: Bool, _ cancelled: Bool) {
        if scrub == nil && !ended && abs(translation.x) > max(12, abs(translation.y) * 1.2), session.loaded, session.duration > 0 {
            scrub = PlayerScrubbing(position: session.position, duration: session.duration, width: width)
            seeking = true; hideTask?.cancel()
        }
        if var value = scrub {
            value.update(x: translation.x, y: translation.y); scrub = value; seekPosition = value.position
            if ended {
                if !cancelled { session.seek(value.position) }
                scrub = nil; seeking = false; scheduleHide()
            }
        } else if ended && !cancelled && translation.y > 70 && translation.y > abs(translation.x) * 1.2 {
            playback.minimize()
        }
    }
    private func scheduleHide() {
        hideTask?.cancel()
        guard controlsVisible, activeMenus.isEmpty, !comments, !details, !sharing, !showingQueue, !addingToPlaylist, !session.paused, !session.opening, !seeking, !UIAccessibility.isVoiceOverRunning else { return }
        hideTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
        }
    }
}

struct VideoDetailsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let video: Video
    @State private var following = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(video.title).font(.headline).textSelection(.enabled)
                    Text(video.channelName).foregroundStyle(.secondary)
                    if let date = video.publishedAt { Text(date, format: .dateTime.month(.wide).day().year()).font(.subheadline).foregroundStyle(.secondary) }
                    if let id = video.channelID, !library.data.channels.contains(where: { $0.id == id }) {
                        Button(following ? "Following…" : "Follow Channel", systemImage: "plus") {
                            following = true
                            Task { do { try await library.follow(id) } catch { self.error = error.localizedDescription }; following = false }
                        }.disabled(following)
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                }
                if video.isYouTube { Section { NavigationLink("Comments") { CommentsView(video: video) } } }
                if let summary = video.summary, !summary.isEmpty { Section("Description") { Text(summary).font(.subheadline).textSelection(.enabled) } }
                Section { ShareLink(item: video.url) }
            }
            .navigationTitle("Video").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
