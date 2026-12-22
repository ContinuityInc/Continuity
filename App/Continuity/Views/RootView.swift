import SwiftUI
import UIKit
import Combine
import Ingest
import Playback
import Domain
import ContinuityCore
import SwiftData

/// Top-level shell: the app always opens onto the minimal Now Playing page, resuming the
/// previous session's song (or staging COMË N GO on first launch). Library and Up Next are
/// sticky vertical neighbors (scroll up / down from home).
struct RootView: View {
    @Environment(Player.self) private var player
    @Environment(PreparationQueue.self) private var prepQueue
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    /// Link awaiting user confirmation (from the URL scheme, a shared https URL, or the clipboard).
    @State private var pendingImport: PendingLinkImport?
    @State private var importError: String?
    /// Shown once per launch when the library store couldn't be opened (see `LibraryStore`).
    @State private var showLibraryUnavailable = LibraryStore.isDegraded
    /// Debounce: a clipboard URL is offered at most once, even across launches.
    @AppStorage("lastOfferedClipboardURL") private var lastOfferedClipboardURL = ""
    /// Last pasteboard generation we inspected — gates the banner-triggering reads below.
    /// In-memory on purpose: UIPasteboard.changeCount restarts from a small number after a
    /// device reboot, so a value persisted across launches can collide with a fresh generation
    /// and silently skip a genuinely new link. Re-checking once per launch is the correct cost.
    @State private var lastCheckedPasteboardChange = -1

    /// One publisher for the view's identity — inline `Timer.publish` in `body` is rebuilt (and
    /// its countdown reset) on every re-evaluation (scene transitions, alert state).
    @State private var syncTick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        MainPagerView()
            // On launch: drop cached files orphaned by deletions, resume unfinished ingestion,
            // then bring back the previous playback session (or stage the first-run track).
            .task {
                // Sync-driven deletions must clear the live queue before models are destroyed.
                prepQueue.onTracksDeleted = { [weak player] ids in
                    player?.handleDeleted(trackIDs: ids)
                }
                // A changed sync re-mirrors the live queue when the current track belongs to the
                // synced playlist: what follows it matches the fresh remote order, earlier tracks
                // loop after (wrap-around next() semantics). Remote truth wins for playlist-backed
                // queues — manual Up Next edits / Flow ordering are overwritten.
                prepQueue.onPlaylistSynced = { [weak player] _, orderedTracks in
                    Task { @MainActor in
                        // replaceUpcoming would cancel a live blend mid-fade — and `changed`
                        // fires once per remote edit, so a silent skip here would lose the new
                        // order until the NEXT edit. Wait the blend out instead: blends last
                        // seconds, syncs are a tick apart, so waiters never stack. Bounded in
                        // case a blend chain keeps isTransitioning hot.
                        var waited: TimeInterval = 0
                        while player?.isTransitioning == true, waited < 30 {
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            waited += 0.5
                        }
                        guard let player, !player.isTransitioning,
                              let current = player.currentTrack else { return }
                        // Tracks can die during the wait (manual delete mid-blend) — a dead
                        // @Model in the queue crashes on next access.
                        let live = orderedTracks.filter { $0.modelContext != nil }
                        // Current track not in the synced playlist (or removed by the sync,
                        // already handled via onTracksDeleted) → not our queue, leave it alone.
                        guard let index = live.firstIndex(where: { $0.id == current.id })
                        else { return }
                        let rotated = Array(live[(index + 1)...]) + Array(live[..<index])
                        // No-op guard: don't churn persistState/notifyUpcoming on an equal order.
                        guard rotated.map(\.id) != player.upcomingTracks.map(\.id) else { return }
                        player.replaceUpcoming(with: rotated)
                    }
                }
                // Stems are prepared just-in-time for the play-queue neighborhood, not eagerly
                // for the whole library (CPU-hours + gigabytes). `notifyUpcoming` stays inert
                // until the first real play so restore/queue edits cannot open ORT at launch.
                player.onUpcomingTracks = { [weak prepQueue] tracks in
                    prepQueue?.ensureStems(for: tracks, in: modelContext)
                }
                // Transition voting: the engine asks for a pair's thumb history when scheduling
                // its next blend (cached per pair, so this fetch is rare, not per-tick).
                player.transitionVoteHistory = { fromID, toID in
                    let descriptor = FetchDescriptor<TransitionVote>(
                        predicate: #Predicate { $0.fromTrackID == fromID && $0.toTrackID == toID },
                        sortBy: [SortDescriptor(\.createdAt)]
                    )
                    return ((try? modelContext.fetch(descriptor)) ?? []).map(\.isUpvote)
                }
                // Natural queue exhaustion loops playback into the listening history — resolve
                // the persisted IDs to live tracks in order; deleted tracks simply drop out.
                player.onQueueExhausted = { ids in
                    // Only the id → Track mapping is needed; a bare fetch hydrates every row's
                    // `beatTimes` array (hundreds of doubles each) to build a dictionary of
                    // UUIDs. The rest of each surviving track faults in when it's played.
                    var descriptor = FetchDescriptor<Track>()
                    descriptor.propertiesToFetch = [\.id]
                    let tracks = (try? modelContext.fetch(descriptor)) ?? []
                    // `uniquingKeysWith`, not `uniqueKeysWithValues`: the latter traps on a
                    // duplicate key, and trapping is not the right answer to a store that
                    // handed back the same row twice.
                    let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    return ids.compactMap { byID[$0] }
                }
                // Never sweep against the in-memory stand-in: it references nothing, so every
                // cached song would look orphaned.
                if OrphanFilePolicy.shouldSweep(libraryIsDegraded: LibraryStore.isDegraded) {
                    LibraryCleanup.sweepOrphanedFiles(in: modelContext)
                }
                // Restore the last song before walking the library for resume/sync — otherwise
                // a large unfinished import occupies the main actor until the first frame.
                restorePlaybackSession()
                await Task.yield()
                await prepQueue.resumePreparation(in: modelContext)
                // Launch-time polling pass over source-backed playlists (per-playlist opt-out).
                prepQueue.autoSyncIfNeeded(in: modelContext)
            }
            // Near-live playlist mirroring: a foreground minute tick re-runs the auto-sync pass;
            // per-playlist lastSyncedAt staleness (+ failure backoff) is the real rate limiter.
            // Main-runloop timers pause while suspended, but guard on scenePhase anyway for the
            // coalesced fire a resume delivers before the app is active again.
            // Memory warning precedes a jetsam kill: abort any in-flight stem separation and
            // free the ONNX session. Losing stems for one track beats losing the process.
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                prepQueue.handleMemoryPressure()
            }
            .onReceive(syncTick) { _ in
                guard scenePhase == .active else { return }
                prepQueue.autoSyncIfNeeded(in: modelContext)
            }
            .onOpenURL(perform: handleIncomingLink)
            // `initial: true` covers cold launch; later .active transitions cover foregrounding.
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    // Explicit share beats a stale clipboard hit for the confirmation slot.
                    consumePendingSharedURL()
                    checkClipboardForImportableLink()
                }
            }
            .alert(
                Text(pendingImport.map { "Import from \($0.link.sourceName)?" } ?? "Import?"),
                isPresented: Binding(
                    get: { pendingImport != nil },
                    set: { if !$0 { pendingImport = nil } }
                ),
                presenting: pendingImport
            ) { pending in
                Button("Import") { startImport(pending) }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(pending.host)
            }
            .alert("Library Unavailable", isPresented: $showLibraryUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your library couldn't be opened, so a temporary one is in use. Nothing you add this session will be saved. Your songs and playlists are still on this device — updating the app may restore them.")
            }
            .alert(
                "Import Failed",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
    }

    // MARK: - Link handling

    /// `continuity://import?url=<encoded target>` carries the real link; a directly-shared
    /// http(s) URL *is* the link. Anything unclassifiable is silently ignored.
    private func handleIncomingLink(_ url: URL) {
        let raw: String
        if url.scheme?.lowercased() == "continuity" {
            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let target = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                  !target.isEmpty else { return }
            raw = target
        } else {
            raw = url.absoluteString
        }
        guard let link = LinkImporter.classify(raw) else { return }
        offer(link, rawURL: raw)
    }

    /// Picks up a URL stashed by the share extension (written to group defaults because the
    /// extension can't talk to the app directly). Read-and-clear so each share is offered once.
    private func consumePendingSharedURL() {
        guard pendingImport == nil else { return }
        // Nil suite (missing app-group entitlement) degrades to a no-op rather than crashing.
        guard let defaults = UserDefaults(suiteName: "group.com.sanylax.continuity") else { return }
        guard let payload = defaults.dictionary(forKey: "pendingSharedURL.v1"),
              let raw = payload["url"] as? String else { return }
        defaults.removeObject(forKey: "pendingSharedURL.v1")
        guard let link = LinkImporter.classify(raw) else { return }
        offer(link, rawURL: raw)
    }

    /// Offers to import a YouTube/Spotify link sitting on the clipboard. Pattern detection is
    /// banner-free; the one `.string` read (only after detection says it's a URL) shows the
    /// iOS paste notice, which is acceptable for a confirmed hit.
    private func checkClipboardForImportableLink() {
        guard pendingImport == nil else { return }   // don't stomp a link-open confirmation
        let pasteboard = UIPasteboard.general
        // changeCount is banner-free: inspect each clipboard generation once, else the
        // `.string` read below would flash the paste banner on every foreground.
        guard pasteboard.changeCount != lastCheckedPasteboardChange else { return }
        lastCheckedPasteboardChange = pasteboard.changeCount
        guard pasteboard.hasStrings || pasteboard.hasURLs else { return }
        Task {
            guard let patterns = try? await pasteboard.detectedPatterns(for: [\.probableWebURL]),
                  patterns.contains(\.probableWebURL),
                  let raw = (pasteboard.string ?? pasteboard.url?.absoluteString)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  raw != lastOfferedClipboardURL,
                  let link = LinkImporter.classify(raw) else { return }
            // Debounce only once the offer actually presents — if another confirmation is up,
            // offer() drops the link and it must stay eligible for the next foreground pass.
            if offer(link, rawURL: raw) {
                lastOfferedClipboardURL = raw
            }
        }
    }

    /// Returns whether the confirmation was actually presented (false when another one is up).
    @discardableResult
    private func offer(_ link: LinkImporter.Link, rawURL: String) -> Bool {
        // First confirmation wins — replacing the item under a presented alert would leave it
        // showing (and importing) stale captured data. Covers the async clipboard task racing
        // a link-open, and a second link-open while the alert is up.
        guard pendingImport == nil else { return false }
        let host = URLComponents(string: rawURL.contains("://") ? rawURL : "https://" + rawURL)?
            .host ?? link.sourceName
        pendingImport = PendingLinkImport(link: link, rawURL: rawURL, host: host)
        return true
    }

    /// Same import path the import hub uses; failures surface in the "Import Failed" alert.
    private func startImport(_ pending: PendingLinkImport) {
        Task {
            do {
                try await LinkImporter.run(
                    pending.link, sourceURL: pending.rawURL, queue: prepQueue, in: modelContext
                )
            } catch {
                importError = LinkImporter.errorMessage(error, noun: pending.link.noun)
            }
        }
    }

    // MARK: - Session restore

    /// Restores the persisted session — same song, position, skip budget, and history — or, on a
    /// fresh install, stages COMË N GO paused at the start of its playlist.
    private func restorePlaybackSession() {
        guard player.currentTrack == nil else { return }   // already playing (e.g. state restore re-entry)

        if let state = PlaybackStateStore.load() {
            // The common launch path only resolves ids to rows. Fetching whole tracks here
            // hydrated every one of them — `beatTimes` arrays included — on the launch path,
            // to build a dictionary of UUIDs.
            var descriptor = FetchDescriptor<Track>()
            descriptor.propertiesToFetch = [\.id]
            let stored = (try? modelContext.fetch(descriptor)) ?? []
            // Never trap on a duplicate id here — this is the cold-launch path.
            let byID = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            player.restore(state, resolving: byID)
            if player.currentTrack != nil { return }
            // Every persisted track was deleted — fall through to the first-run seed.
        }

        // First launch (or an emptied library): COMË N GO is always the first song. Prefer the
        // real ingested track over the demo of the same name; queue its whole playlist from there.
        let tracks = (try? modelContext.fetch(FetchDescriptor<Track>())) ?? []
        let candidates = tracks.filter { $0.title.localizedCaseInsensitiveContains("COMË N GO") }
        guard let seed = candidates.first(where: { !$0.isDemo }) ?? candidates.first,
              let playlist = seed.playlist else { return }
        let queue = playlist.orderedTracks
        guard let index = queue.firstIndex(where: { $0.id == seed.id }) else { return }
        player.prepare(tracks: queue, startAt: index)
    }
}

/// A classified link waiting for the user's "Import" confirmation.
private struct PendingLinkImport: Identifiable {
    let id = UUID()
    let link: LinkImporter.Link
    let rawURL: String
    let host: String
}
