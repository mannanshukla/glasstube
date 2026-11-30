# GlassTube

A native iPhone video player built with SwiftUI, Liquid Glass and AetherEngine.
Your subscriptions in chronological order. No account or Mac companion needed
for playback. The app requires iOS 26.1 or later.

Website: https://mannan.dev/glasstube/
Source: https://github.com/mannanshukla/glasstube

## Features

- Follow channels by handle, channel URL, ID or RSS URL. Videos pages bootstrap
  compact channel JSON requests, with RSS as a fallback. Subscriptions and
  history stay local. Channel pictures load as rows appear, use small cached
  images, and keep initials as a fallback.
- The main feed is chronological. Recommendations and Discover are off by
  default, including when upgrading from older versions. Optional discovery
  can be enabled in Settings, with topic filters and a written interests profile.
- Shorts are excluded using definite watch-page metadata. Unverified items are
  kept out. Search, channel archives and the feed paginate as you scroll.
  Automatic next pages wait until the loading row is visible and its tab is
  active; opening the player or backgrounding pauses this work. A page already
  owned by the library can finish saving without starting another hidden page.
- Search supports normal phrases and ytsearch: / ytsearch10: input, with ten
  verified results per page. Read public comments without signing in.
- AetherEngine plays separate YouTube video/audio tracks through an on-device
  DASH manifest. Maximum quality is selectable from 360p through 2160p, subject
  to source availability. The default maximum is 1080p. Adaptive quality starts
  at up to 720p on cellular and 480p in Low Data Mode; it respects a lower maximum
  or an explicit opt-out from adaptation.
- Native glass controls, portrait/landscape video, speed, seeking, resume,
  a mini-player, background audio and system Now Playing controls.
- Tap to hide or reveal all player text and controls, including while paused.
  Portrait video stays centered independently of the controls. Landscape uses
  one slim timeline, with speed and current quality in the playback menu.
  The compact landscape title opens full video details when tapped.
- Swipe horizontally anywhere on the video to seek. Move your finger vertically
  while scrubbing for finer control. Double-tap either side for ten seconds,
  double-tap the center to play/pause, swipe down to minimize, pinch to fit/fill.
- Picture in Picture uses AetherEngine's existing native video output, without
  a second player or a lower-quality handoff stream.
- Bounded buffering, signed-URL refresh and limited recovery attempts. Optional
  automatic quality reduction preserves position and stops retry loops.
- Watch Later, Continue Watching, history and local video/audio imports. Imported
  files continue to resolve when iOS changes the app's container during updates.
- Library → Playlists: create, rename, reorder and edit local playlists. Choose
  Add to Playlist from a video's menu. Import public or unlisted YouTube playlist
  links; imported lists retain YouTube order and refresh from their source.
- Ordered playlist playback with automatic advance, Previous/Next, a Play Queue
  sheet and system next/previous commands. Older playlist videos load on demand.
- Library → HackerTube: the [original HackerTube catalog](https://hackertube.org)
  of videos recommended on Hacker News, sorted by recommendation count, recent
  recommendations or upload date. It loads small pages and verifies videos with
  the same Shorts and content filters. Opening the catalog does not enable Discover.
- Bounded parallel feed refresh, cached verified uploads, and smaller lazy pages
  on cellular. Playback startup and a depleted cellular buffer pause queued
  background requests. Thumbnails are cached, downsampled off the UI thread,
  and cancelled when their last visible consumer leaves. Library saves are
  coalesced and written atomically off the UI thread.
- Feed refresh and thumbnail requests wait while the app is backgrounded;
  optional ranking and discovery defer until it returns. Decoded image caches
  are released on backgrounding and memory pressure. Playing audio and queue
  advancement remain active.
- Player polling stops when paused and slows when the picture is hidden, with
  precise polling retained for SponsorBlock and buffering. Lock-screen progress
  uses the system clock with immediate updates for playback changes and seeks.
  Metadata-cache writes maintain an index instead of scanning on every write.
- Optional SponsorBlock sponsor skipping with Undo. Off by default.
- Block channels, hide videos, and reverse those decisions in Settings. A
  conservative metadata filter can hide explicitly disclosed AI-generated video
  or narration. It is not a trained audiovisual classifier and cannot identify
  undisclosed synthetic content reliably.

## Build and test

Use a Mac with Xcode 27.2 or later and its iOS platform support. Python 3 is
needed only to regenerate the project; it is not embedded in the app.

```sh
git clone https://github.com/mannanshukla/glasstube.git
cd glasstube
python3 scripts/generate-project.py
swift test
```

Open GlassTube.xcodeproj. In Signing & Capabilities, choose your own team and
an available bundle identifier. Select the connected iPhone and Run. Developer
Mode and developer-app trust must be enabled on the phone. Personal Team
provisioning is temporary and needs renewal through Xcode.

Simulator build (choose an installed simulator in Xcode):

```sh
xcodebuild -project GlassTube.xcodeproj -scheme GlassTube \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

The project intentionally has no signing team configured. Regenerating it
resets project edits; pass DEVELOPMENT_TEAM and PRODUCT_BUNDLE_IDENTIFIER to
xcodebuild, or select them again in Xcode. Package.resolved pins dependencies.
The repository contains no personal subscription list, device data or binaries.

## Architecture

App/Core: models, YouTube page parsing, caches, feed/discovery policy, local
recommendation ranking, watch accounting, content filtering and SponsorBlock.
App/Views: native SwiftUI screens and UIKit gesture/menu bridges.
MediaEngine: AetherEngine 7.77.0 and one process-lifetime engine, with short-lived
session wrappers. Video hosts attach only when visible with nonzero bounds.
PlaybackController/PlaybackSession: playback, history, audio-session lifecycle,
remote commands, sponsor skips and recovery.
MediaManifestServer: bounded loopback-only HTTP server on the iPhone, serving
small DASH manifests. Media streams come directly from their origin. Nothing
runs on a companion computer.
StreamResolver: on-device YouTubeKit extraction and expiring signed-URL cache.
Vendor/YouTubeKit: MIT source with documented local fixes and yt-dlp EJS 0.8.0.
YouTube initializers explicitly use local extraction; Python yt-dlp and remote
extractor services are not used.

## Privacy and storage

Subscriptions, playlists, saved items, history, settings, interests and imported files live
in Application Support/GlassTube. No GlassTube account, analytics SDK or remote
inference service. Content requests go to YouTube and media/thumbnail origins;
SponsorBlock requests go to its service only when enabled. The app contacts
HackerTube's public API only when its collection is opened or paged during playback.
HackerTube receives a sort choice and page offset, not the local library.
Discovery uses prewritten public topic queries; raw interests/history are not
sent as prompts.
Optional ranking uses Apple's on-device NaturalLanguage embeddings with a
lexical fallback. It is not a generative model.

Disposable caches are bounded: metadata 1,200 entries (7 days), channel listings
200 entries (15 minutes, with browse context reusable for 7 days), first search
pages 20 queries (1 hour), playlist listings 30 entries (15 minutes), HackerTube
20 pages of 24 source entries (6 hours; saved pages can be used offline for 7 days), first comment
pages 30 videos (10 minutes), discovery 10 snapshots of at most 300 videos
(6 hours), player JavaScript 3 exact versions (30 days), resolved URLs 12 in
memory (15 minutes maximum, with an expiry safety margin). Feed persistence is
limited to 100 uploads per channel and history to 150 entries. Thumbnail caching
uses up to 24 MiB of decoded images, 8 MiB of HTTP memory cache and 100 MiB on disk.

Metadata requests start at most once per second, with at most three in flight
and at most two background transfers. Interactive requests go ahead of queued
refreshes. Refresh uses two channel workers on cellular and three on Wi-Fi,
initially verifies two/four uploads per channel, and defers older candidates to
six/twelve-item pages. Already verified feed entries need no new watch request.
Channel JSON requests select only the fields the parser consumes. HTTP 429
pauses further YouTube requests, honors Retry-After
or uses a 15-minute cooldown, and persists across restarts. Already verified
metadata can still be reused. Clearing caches does not erase a server cooldown.
Offline failures stop refresh instead of retrying every subscription and source.

For everyday sideloading, build with `-configuration Release` to enable compiler
optimizations and omit debug diagnostics. See VERIFICATION.txt for measured
slow-response tests and the scope of device checks.

## Limits

This is an early, unofficial client for public, signed-out content. YouTube can
change its interfaces or limit requests. No sign-in, account-dependent videos,
YouTube downloading, comment posting or nested replies. Cached listings are
not downloaded media. Feed refresh may pause while YouTube rate-limits access.

Background audio and PiP depend on the media, iOS and network. See VERIFICATION.txt
for the distinction between implemented features and checks actually completed.
The six-cycle memory audit is recorded in MEMORY_AUDIT.txt, not a guarantee of
leak-free operation under every workload.

## Debug checks

Debug builds support --open-video HTTPS_URL, --check-channel HANDLE and
--skip-refresh. Diagnostics in Documents contain positions, codecs, counts and
errors, not media URLs. Simulator --audit-playback VIDEO_ID runs six open/stop
cycles and checks weak ownership. --import-subscriptions reads an explicitly
provided Documents/SubscriptionImport.json; batches are validated and idempotent.
Simulator --audit-playlists checks a public playlist, local playlist edits,
HackerTube, real engine auto-advance and Previous/Next; --show-hackertube opens
the catalog for visual checks.
Simulator --audit-background uses a separate demonstration library containing
the local nasa-earth-demo film. It checks pause/minimize and queue behavior,
then waits for Home and foreground transitions through Device Hub.
Simulator --audit-pagination opens a local grid/list fixture without touching
the library or network. Scroll to its footer, cover it, change the hidden cursor,
and use Home/foreground transitions. Documents/PaginationDiagnostics.json records
requests, completion and cancellation; scene-change events provide the current
phase (a suspended load closure can retain its original environment snapshot).
Release builds omit these entry points. No personal import file is bundled.

## Dependencies

AetherEngine 7.77.0: https://github.com/superuser404notfound/AetherEngine
FFmpegBuild: https://github.com/superuser404notfound/FFmpegBuild
YouTubeKit: https://github.com/alexeichhorn/YouTubeKit
yt-dlp EJS: https://github.com/yt-dlp/ejs
SponsorBlock: https://sponsor.ajay.app
HackerTube: https://hackertube.org (catalog data under ODC-By 1.0)
Apple NaturalLanguage: https://developer.apple.com/documentation/naturallanguage

GlassTube source is MIT licensed. Third-party code keeps its own licenses;
see THIRD_PARTY_NOTICES.txt and Vendor/YouTubeKit/LOCAL_CHANGES.txt.
