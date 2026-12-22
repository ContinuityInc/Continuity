import AVFoundation
import Domain
import Foundation
import SwiftData
import ContinuityCore
import os

extension Logger {
    /// Resolve → download → analyse failures (the path that lands tracks in `.failed`).
    static let ingest = Logger(subsystem: "com.continuity.app", category: "ingest")
    /// Stem-separation pipeline logging (subsystem matches the bundle id for easy filtering).
    static let stems = Logger(subsystem: "com.continuity.app", category: "stems")
    /// Playlist source-sync logging.
    static let sync = Logger(subsystem: "com.continuity.app", category: "sync")
}

/// Drives tracks through the M1 ingest pipeline (resolve → download → analyse → ready) and,
/// once playable, the optional M4 stem separation — writing the resulting `prepState` /
/// `localRelativePath` / analysis / stem paths back onto the SwiftData model.
///
/// One `Task` is spawned per `enqueue(_:in:)`, but the heavy network/CPU work is gated by
/// concurrency limiters so importing a whole playlist (`importPlaylist(...)`) doesn't fan out
/// into dozens of simultaneous downloads or stem separations.
///
/// Lives on the main actor because it mutates `@Model` objects bound to the UI's
/// `ModelContext`; the actual networking/DSP happens off-actor inside the awaited calls.
@MainActor
@Observable
public final class PreparationQueue {
    /// Resolves a YouTube video ID to a downloadable audio stream.
    let resolver: AudioStreamResolving
    /// Resolves a YouTube playlist ID to its constituent videos.
    let playlistResolver: PlaylistResolving
    /// Resolves a Spotify playlist/album to its tracklist (metadata only).
    let spotifyResolver: SpotifyPlaylistResolving
    /// Resolves a SoundCloud set/track anonymously (metadata only).
    let soundcloudResolver: SoundCloudResolving
    /// Reads playlists out of the user's on-device Apple Music library (metadata only).
    let appleMusicLibrary: AppleMusicLibraryReading
    /// Connected Spotify / YouTube / SoundCloud accounts — sign-in state and bearer tokens.
    public let serviceAuth: ServiceAuthManager
    /// Official-API readers for each connected service, keyed by service.
    let connectedLibraries: [MusicService: ConnectedLibraryReading]
    /// Finds a YouTube video for a Spotify-sourced track (title + artist → video ID).
    let searcher: YouTubeSearching
    /// Resolves a video's real title/channel (replaces bare-ID placeholders).
    let metadataResolver: VideoMetadataResolving
    /// Downloads a resolved stream into the on-disk audio cache.
    let downloader: AudioFileDownloading

    /// Caps simultaneous resolve+download+analyse work (network-bound).
    let ingestLimiter = ConcurrencyLimiter(limit: 3)
    /// Caps simultaneous stem separations to one — each is CPU/RAM-heavy, so they queue.
    let stemLimiter = ConcurrencyLimiter(limit: 1)

    /// In-flight ingest work for the Downloads screen. Not persisted; rebuilt by `enqueue`.
    /// `internal(set)` so `PreparationQueue+Jobs` can mutate it from another file in Ingest.
    public internal(set) var ingestJobs: [IngestJob] = []
    /// User-raised ingest priority per track. 100 = one song, 50 = whole playlist/album.
    var ingestPriority: [UUID: Int] = [:]

    /// Production wiring — the app constructs the queue with no arguments. The parameterized
    /// initializer stays internal for dependency-injected tests within the module.
    public convenience init() { self.init(resolver: YouTubeStreamResolver()) }

    init(
        resolver: AudioStreamResolving = YouTubeStreamResolver(),
        playlistResolver: PlaylistResolving = YouTubePlaylistResolver(),
        spotifyResolver: SpotifyPlaylistResolving = SpotifyPlaylistResolver(),
        soundcloudResolver: SoundCloudResolving = SoundCloudPlaylistResolver(),
        appleMusicLibrary: AppleMusicLibraryReading = AppleMusicLibraryReader(),
        serviceAuth: ServiceAuthManager? = nil,
        connectedLibraries: [ConnectedLibraryReading] = [SpotifyAPIClient(), YouTubeDataAPIClient(), SoundCloudAPIClient()],
        searcher: YouTubeSearching = YouTubeSearchResolver(),
        metadataResolver: VideoMetadataResolving = YouTubeOEmbedResolver(),
        downloader: AudioFileDownloading = AudioDownloader()
    ) {
        self.resolver = resolver
        self.playlistResolver = playlistResolver
        self.spotifyResolver = spotifyResolver
        self.soundcloudResolver = soundcloudResolver
        self.appleMusicLibrary = appleMusicLibrary
        // Default argument can't construct a main-actor type; resolve it here instead.
        self.serviceAuth = serviceAuth ?? ServiceAuthManager()
        self.connectedLibraries = Dictionary(uniqueKeysWithValues: connectedLibraries.map { ($0.service, $0) })
        self.searcher = searcher
        self.metadataResolver = metadataResolver
        self.downloader = downloader
    }

    /// Marks `track` as `.pending` and kicks off its preparation in the background.
    ///
    /// Safe to call from the UI: it persists the pending state immediately so the row's
    /// badge updates, then detaches the resolve/download work into its own `Task`.
    ///
    /// User-initiated calls (tapping a failed row) reset the track's backoff — an explicit retry
    /// means "try now", not "resume the curve where it left off".
    ///
    /// Bulk callers — playlist import, sync, the launch resume pass — pass `saving: false` and
    /// save once when they're finished: a `save()` per track froze the main actor for the whole
    /// length of a 500-track import, and each save costs more as the object graph grows.
    public func enqueue(_ track: Track, in context: ModelContext, saving: Bool = true) {
        ingestAttempts[track.id] = nil
        retryScheduledTrackIDs.remove(track.id)
        enqueueInternal(track, in: context, saving: saving)
    }

    /// Enqueue without clearing the retry budget — used by the automatic backoff so a track that
    /// keeps failing keeps climbing its curve instead of looping at `base` forever.
    func enqueueInternal(_ track: Track, in context: ModelContext, saving: Bool = true) {
        track.prepState = .pending
        upsertJob(track, phase: .queued)
        if saving { try? context.save() }
        Task { await process(track, in: context) }
    }

    /// Re-enqueues every `.failed` track (optionally only within one playlist) with a fresh
    /// backoff budget. Surfaces as the "Retry all" affordance after an import that hit a
    /// sustained throttle.
    public func retryFailedTracks(in context: ModelContext, playlist: Playlist? = nil) {
        let candidates: [Track]
        if let playlist {
            candidates = playlist.tracks
        } else {
            candidates = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        }
        var enqueued = false
        for track in candidates where track.prepState == .failed && !track.isDemo {
            enqueue(track, in: context, saving: false)
            enqueued = true
        }
        if enqueued { try? context.save() }
    }

    /// Resumes preparation for a persisted library at launch: re-enqueues tracks that were
    /// interrupted mid-ingest (e.g. the app was killed partway through a large import) or whose
    /// downloaded audio went missing, and finishes stem separation for tracks that have audio but
    /// no stems yet. `.failed` tracks are left as-is for an explicit retry.
    ///
    /// Yields every 40 rows so a thousand-track library doesn't occupy the main actor for the
    /// whole pass before the first frame can land.
    public func resumePreparation(in context: ModelContext) async {
        guard let tracks = try? context.fetch(FetchDescriptor<Track>()) else { return }
        // One directory listing per cache instead of up to five `fileExists` probes per track:
        // a thousand-track library meant thousands of stat calls on the main thread, at launch,
        // before the first frame.
        let cacheIndex = CacheIndex.snapshot()
        // Demo healing used to `save()` once per track; batched into a single save at the end.
        var needsSave = false
        for (i, track) in tracks.enumerated() {
            // Demo tracks have no source and play synthesized audio — there is nothing to ingest
            // or resume. Without this guard they'd be re-enqueued (they have no audio file), fail
            // for lack of a source, and show up as retry-able failures. Heal any that already did.
            if track.isDemo {
                if track.prepState != .ready {
                    track.prepState = .ready
                    needsSave = true
                }
                continue
            }
            switch track.prepState {
            case .ready:
                let hasAudio = track.localRelativePath.map { cacheIndex.hasAudio($0) } ?? false
                if !hasAudio {
                    enqueue(track, in: context, saving: false)   // file lost/evicted → re-fetch end to end
                    needsSave = true
                } else {
                    // Stems are demand-driven from the play queue (`ensureStems`) — never
                    // separated library-wide at launch. Just true-up links vs the disk.
                    reconcileStemLinks(track, in: context, using: cacheIndex)
                    backfillTrackDetails(track, in: context)
                }
            case .pending, .preparing:
                enqueue(track, in: context, saving: false)   // interrupted before finishing → pick back up
                needsSave = true
            case .failed:
                break
            }
            if i.isMultiple(of: 40) { await Task.yield() }
        }
        if needsSave { try? context.save() }
    }

    // MARK: - Source sync

    /// Playlists currently syncing (drives spinners and disables sync buttons).
    public internal(set) var syncingPlaylistIDs: Set<UUID> = []

    /// In-memory failure backoff per playlist: `lastSyncedAt` only advances on success, so
    /// without this a persistently-failing source (deleted remotely, sustained rate limit)
    /// would re-fetch on every minute tick forever. Exponential, capped; cleared by the next
    /// success. Manual sync deliberately bypasses it.
    var syncBackoff: [UUID: (notBefore: Date, failures: Int)] = [:]

    /// Coordination hook: sync deletes tracks removed remotely, and the live `Player` must drop
    /// them from its queue BEFORE the models die. Wired to `Player.handleDeleted` at startup.
    public var onTracksDeleted: ((Set<UUID>) -> Void)?

    /// Coordination hook: fires after a sync actually changed a playlist's membership/order,
    /// with the playlist's id and its fresh play order — the app mirrors it into the live
    /// queue. Never fires for no-op syncs. Wired in RootView at startup.
    public var onPlaylistSynced: ((UUID, [Track]) -> Void)?

    /// How stale a playlist may get before an auto-sync pass refreshes it. Sync is **polling**
    /// (a foreground minute tick + manual): push would need server infrastructure neither
    /// YouTube nor Spotify offers a client-only app. Near-live mirroring, so one tick period —
    /// minus fetch latency: `lastSyncedAt` stamps at fetch *completion*, and a full 60s
    /// threshold would make every other tick read "fresh" (120s effective cadence).
    static let autoSyncStaleness: TimeInterval = 55

    /// Runs the resolve → download → analyse → ready pipeline for one track, updating `prepState`
    /// at each stage. Any failure (missing video ID, resolve, or download error) lands the
    /// track in `.failed`; the UI surfaces that as a retry-able badge rather than a crash.
    private func process(_ track: Track, in context: ModelContext) async {
        let trackID = track.id
        retryScheduledTrackIDs.remove(trackID)
        upsertJob(track, phase: .queued)

        // A track needs either a direct video ID (YouTube) or a search query (Spotify-sourced).
        guard track.youtubeVideoID != nil || track.searchQuery != nil else {
            track.prepState = .failed
            removeJob(trackID)
            try? context.save()
            return
        }

        // Stay `.pending` until a limiter slot is actually ours — otherwise a 200-track import
        // looks like 200 simultaneous downloads. `bump` can reorder this waiter meanwhile.
        await ingestLimiter.acquire(id: trackID, priority: ingestPriority[trackID] ?? 0)
        // Deleted while queued.
        guard track.modelContext != nil else {
            ingestAttempts[trackID] = nil
            removeJob(trackID)
            await ingestLimiter.release()
            return
        }

        track.prepState = .preparing
        try? context.save()
        upsertJob(track, phase: .downloading)

        var prepared = false
        var failure: Error?
        do {
            // Resolve the video ID: use the known one, or find it on YouTube from the search query.
            let id: String
            if let known = track.youtubeVideoID {
                id = known
            } else if let query = track.searchQuery, let found = try await searcher.firstVideoID(query: query) {
                id = found
                if track.modelContext != nil { track.youtubeVideoID = found }
            } else {
                throw IngestError.noPlayableStream
            }

            let resolved = try await resolver.resolveAudio(videoID: id)
            let fileURL: URL
            do {
                fileURL = try await downloader.downloadAudio(resolved, progress: { [weak self] done, total in
                    Task { @MainActor in
                        self?.updateJobProgress(trackID, bytes: done, total: total)
                    }
                })
            } catch let error as IngestError where error.needsFreshStreamURL {
                // Signed `googlevideo` URLs are short-lived, and a throttled client gets them
                // invalidated early — so a queued track's URL can be dead by the time its turn
                // comes. Retrying the dead URL can never work; re-resolve for a fresh one.
                Logger.ingest.notice("stream URL expired for \(id, privacy: .public) — re-resolving")
                let refreshed = try await resolver.resolveAudio(videoID: id)
                fileURL = try await downloader.downloadAudio(refreshed, progress: { [weak self] done, total in
                    Task { @MainActor in
                        self?.updateJobProgress(trackID, bytes: done, total: total)
                    }
                })
            }
            // The track could have been deleted while we were off the main actor; don't write to
            // (or resurrect) a dead model.
            if track.modelContext != nil {
                track.localRelativePath = AudioCache.relativePath(for: fileURL)

                // Real duration for the row (bare-ID adds start at 0, which renders as "0:00").
                if !Self.hasUsableDuration(track), let file = try? AVAudioFile(forReading: fileURL),
                   let seconds = Self.fileDurationSeconds(file) {
                    track.durationSeconds = seconds
                }

                // NOTE: the real title/channel (oEmbed) is deliberately NOT fetched here — it
                // would block readiness and hold an ingest slot on a slow endpoint even though
                // the audio is already playable. It runs post-ready via backfillTrackDetails.

                // Analyse tempo + key off the main actor (full-track FFTs). Non-fatal: if analysis
                // fails the track still plays, just without BPM/key metadata.
                upsertJob(track, phase: .analyzing)
                if let analysis = try? await Task.detached(priority: .utility, operation: {
                    try TrackAnalyzer.analyze(fileURL: fileURL)
                }).value, track.modelContext != nil {
                    track.bpm = analysis.bpm > 0 ? analysis.bpm : nil
                    track.beatTimes = analysis.beatTimes
                    track.keyName = analysis.key?.displayName
                    track.camelotCode = analysis.camelot?.code
                    track.loudnessLUFS = analysis.lufs
                    track.analysisVersion = TrackAnalyzer.analysisVersion
                }
                prepared = true
            }
        } catch {
            // Keep the Error — stems/sync already log failures; ingest was silent and left
            // `.failed` badges with nothing to diagnose in Console.
            let label = track.youtubeVideoID ?? track.searchQuery ?? track.title
            Logger.ingest.error(
                "prep failed for \(label, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            prepared = false
            failure = error
        }
        await ingestLimiter.release()

        // Don't touch a track that was deleted while we worked.
        guard track.modelContext != nil else {
            ingestAttempts[trackID] = nil
            removeJob(trackID)
            try? context.save()
            return
        }

        if prepared {
            ingestAttempts[trackID] = nil
            ingestPriority[trackID] = nil
            track.prepState = .ready
            removeJob(trackID)
        } else if let failure, scheduleRetry(track, after: failure, in: context) {
            // Stays `.pending`, not `.failed`: the row keeps its in-progress badge, and if the
            // app is killed before the retry fires, `resumePreparation` picks it up at launch.
            track.prepState = .pending
            upsertJob(track, phase: .queued)
        } else {
            ingestAttempts[trackID] = nil
            ingestPriority[trackID] = nil
            track.prepState = .failed
            removeJob(trackID)
        }
        try? context.save()

        // Display metadata is an optional enhancement — start it in the background AFTER the
        // track is playable. Stems are NOT separated here: separation is demand-driven from the
        // play queue (`ensureStems`) — eagerly separating whole imports burned CPU-hours and
        // filled disks. Already-cached stems (re-adds) are linked instantly, though.
        if track.modelContext != nil, track.prepState == .ready {
            reconcileStemLinks(track, in: context)
            backfillTrackDetails(track, in: context)
        }
    }

    // MARK: - Track-level retry

    /// Consecutive failed ingest attempts per track, in memory (like `syncBackoff` for playlists).
    /// Deliberately not persisted: a relaunch is itself a fresh start, and a `.pending` track is
    /// re-enqueued by `resumePreparation` anyway.
    var ingestAttempts: [UUID: Int] = [:]

    /// Tracks with a backoff retry already queued, so overlapping failures can't stack timers.
    var retryScheduledTrackIDs: Set<UUID> = []

    /// Whole-track attempts before a track is finally marked `.failed`. With the `.track` curve
    /// this spans roughly five minutes — long enough to outlast the bot-detection window that a
    /// fresh playlist import trips.
    static let maxIngestAttempts = 5

    /// Schedules a backed-off re-attempt for a track whose ingest just failed, and reports whether
    /// one was queued (`false` → the caller should mark the track `.failed`).
    ///
    /// This is the fix for the reported bug: a freshly imported playlist fires N resolves at once,
    /// YouTube throttles, and every track used to burn its few seconds of retries inside the same
    /// throttle window and land in `.failed` permanently — the whole playlist dead, recoverable
    /// only by tapping each row. Now a transient failure keeps the track alive on an exponential
    /// curve, and the shared `IngestThrottle` cool-down is added on top so the retry lands *after*
    /// the source has stopped throttling rather than during.
    private func scheduleRetry(_ track: Track, after error: Error, in context: ModelContext) -> Bool {
        // Only transient failures earn a retry. A private/deleted video or a query that matches
        // nothing will fail identically forever — surfacing that immediately is the honest answer.
        guard let ingestError = error as? IngestError,
              ingestError.isRetryable || ingestError.needsFreshStreamURL else { return false }
        guard !retryScheduledTrackIDs.contains(track.id) else { return true }

        let attempt = (ingestAttempts[track.id] ?? 0) + 1
        ingestAttempts[track.id] = attempt
        guard !IngestBackoff.isFinalAttempt(attempt, maxAttempts: Self.maxIngestAttempts) else {
            return false
        }

        let trackID = track.id
        retryScheduledTrackIDs.insert(trackID)
        let label = track.youtubeVideoID ?? track.searchQuery ?? track.title

        let maxAttempts = Self.maxIngestAttempts
        Task { [weak self] in
            // Wait out the curve, then whatever remains of the app-wide cool-down — a per-track
            // delay alone would still let 50 tracks resume simultaneously into a live throttle.
            let backoff = IngestBackoff.delay(afterAttempt: attempt, policy: .track)
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
            let cooldown = await IngestThrottle.shared.remainingCooldown()
            if cooldown > 0 {
                try? await Task.sleep(nanoseconds: UInt64(cooldown * 1_000_000_000))
            }
            guard let self else { return }
            guard self.retryScheduledTrackIDs.remove(trackID) != nil else { return }  // superseded
            // Re-fetch rather than capture the `@Model` across a minutes-long sleep — holding one
            // (and its context) alive that long is a known memory-pressure pattern here. This also
            // naturally drops tracks deleted while we waited.
            var descriptor = FetchDescriptor<Track>(predicate: #Predicate { $0.id == trackID })
            descriptor.fetchLimit = 1
            guard let fresh = try? context.fetch(descriptor).first,
                  fresh.prepState != .ready else { return }   // healed by a manual retry meanwhile
            Logger.ingest.notice(
                "retrying \(label, privacy: .public) (attempt \(attempt + 1)/\(maxAttempts))"
            )
            self.enqueueInternal(fresh, in: context)
        }
        return true
    }

    /// Whether the stored duration is a real length. Non-finite values count as missing so a row
    /// poisoned by an older build (`length / 0` stored `.infinity`) heals on the next backfill.
    static func hasUsableDuration(_ track: Track) -> Bool {
        PlaybackClock.isUsableDuration(track.durationSeconds)
    }

    /// A file's length in seconds, or nil when its format can't say. Goes through
    /// `PlaybackClock` like `Deck.resolveDuration`: a header with an unset sample rate makes
    /// `length / sampleRate` infinite, and an infinite `durationSeconds` traps SwiftUI layout
    /// (`Theme.time`, the scrubber) the moment the row renders.
    static func fileDurationSeconds(_ file: AVAudioFile) -> Double? {
        let seconds = PlaybackClock.durationSeconds(
            frameLength: file.length, sampleRate: file.processingFormat.sampleRate
        )
        return PlaybackClock.isUsableDuration(seconds) ? seconds : nil
    }

    /// Whether the track still shows the "YouTube Video (abc123)" placeholder from a bare-ID add.
    private static func hasPlaceholderMetadata(_ track: Track) -> Bool {
        track.youtubeVideoID != nil && track.title.hasPrefix("YouTube Video (")
    }

    /// Best-effort, fire-and-forget healing of a ready track's display details:
    /// - `durationSeconds` from the local audio file when the model still says 0 ("0:00" rows),
    /// - audible bounds for gapless transitions,
    /// - real title/channel via oEmbed when the bare-ID placeholder is still showing,
    /// - re-analysis when `TrackAnalyzer.analysisVersion` has moved.
    ///
    /// Runs post-`.ready` (never blocks playability) from both the ingest pipeline and
    /// `resumePreparation`. Every heavy step is gated by `ingestLimiter` so a large library's
    /// launch backfill can't fan out into dozens of simultaneous file opens / PCM decodes /
    /// oEmbed requests (which hitch launch and thrash memory).
    func backfillTrackDetails(_ track: Track, in context: ModelContext) {
        let needsTitle = Self.hasPlaceholderMetadata(track)
        let needsDuration = !Self.hasUsableDuration(track) && track.localRelativePath != nil
        let needsSilenceScan = track.audibleEndSeconds == nil && track.localRelativePath != nil
        let needsReanalysis = track.localRelativePath != nil
            && (track.analysisVersion ?? 0) < TrackAnalyzer.analysisVersion
        guard needsTitle || needsDuration || needsSilenceScan || needsReanalysis else { return }

        Task {
            guard track.modelContext != nil else { return }
            // Duration header + silence scan used to run ungated — one Task per ready track at
            // every launch. SilenceScan alone decodes ~20 MB of PCM per track.
            if needsDuration || needsSilenceScan, let relativePath = track.localRelativePath {
                let url = AudioCache.url(forRelativePath: relativePath)
                await ingestLimiter.acquire()
                if needsDuration, track.modelContext != nil,
                   let file = try? AVAudioFile(forReading: url),
                   let seconds = Self.fileDurationSeconds(file) {
                    track.durationSeconds = seconds
                }
                if needsSilenceScan, track.modelContext != nil {
                    MemoryFootprint.breadcrumb("silence scan begin")
                    let bounds = await Task.detached(priority: .utility) {
                        SilenceScan.audibleBounds(fileURL: url)
                    }.value
                    MemoryFootprint.breadcrumb("silence scan end")
                    if let bounds, track.modelContext != nil {
                        track.audibleStartSeconds = bounds.audibleStart
                        track.audibleEndSeconds = bounds.audibleEnd
                    }
                }
                await ingestLimiter.release()
            }
            // Stale analysis: results computed by an older analyzer (e.g. pre-fix key detection)
            // are refreshed so fixes reach the existing library. CPU-heavy → limiter-gated,
            // off the main actor.
            if needsReanalysis, track.modelContext != nil, let relativePath = track.localRelativePath {
                let url = AudioCache.url(forRelativePath: relativePath)
                await ingestLimiter.acquire()
                MemoryFootprint.breadcrumb("analysis begin")
                let analysis = try? await Task.detached(priority: .utility) {
                    try TrackAnalyzer.analyze(fileURL: url)
                }.value
                MemoryFootprint.breadcrumb("analysis end")
                await ingestLimiter.release()
                if let analysis, track.modelContext != nil {
                    track.bpm = analysis.bpm > 0 ? analysis.bpm : nil
                    track.beatTimes = analysis.beatTimes
                    track.keyName = analysis.key?.displayName
                    track.camelotCode = analysis.camelot?.code
                    track.loudnessLUFS = analysis.lufs
                    track.analysisVersion = TrackAnalyzer.analysisVersion
                }
            }
            if needsTitle, let id = track.youtubeVideoID {
                await ingestLimiter.acquire()
                let meta = try? await metadataResolver.metadata(videoID: id)
                await ingestLimiter.release()
                if let meta, track.modelContext != nil {
                    track.title = meta.title
                    if let author = meta.author, !author.isEmpty { track.artist = author }
                }
            }
            guard track.modelContext != nil else { return }
            try? context.save()
        }
    }

    // MARK: Stems (demand-driven)

    /// Stem keys for the current play-queue neighborhood — protected from cache eviction.
    var protectedStemKeys: Set<String> = []
    /// Stem keys (YouTube video IDs) whose separation is currently running. Keyed like the
    /// cache — by video, not Track row — so the same video in two playlists can't run two
    /// concurrent separations that rewrite the same output files.
    var stemsInFlight: Set<String> = []
    /// Separation is held until this moment — armed on the session's FIRST stem demand
    /// (i.e. when playback starts). Pressing play spins up the audio engine, UI, artwork, and
    /// (first run) the model download all at once; the ORT session-load + first-window peak is
    /// the app's largest allocation and must not stack on that ramp.
    var separationAllowedAt: Date?
    /// At most one pending post-hold retry (ensureStems also re-fires on every track change).
    var stemsRetryScheduled = false
    /// True while a stem-cache budget pass is running. `ensureStems` fires on every queue move
    /// and each pass enumerates the whole stem directory with per-file sizes and dates, so
    /// rapid skips used to stack one full scan per skip.
    var budgetPassInFlight = false
    /// A pass was asked for while one was running — run exactly one more when it finishes.
    var budgetPassRequested = false
    /// Keys a queued pass must protect on top of the play-queue neighborhood (a stem written
    /// after the queue moved on), drained into the next pass.
    var budgetExtraProtectedKeys: Set<String> = []


}
