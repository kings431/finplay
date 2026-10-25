import AVFoundation
import AVKit
import Combine
import MediaPlayer
import Observation
import UIKit

/// One playing title: the AVPlayer, what it is playing, and everything the controls need.
/// Created by `PlaybackModel`, shown full screen by `PlayerScreen`.
@Observable
final class PlayerSession: Identifiable {
    let id = UUID()
    let client: JellyfinClient
    let settings: AppSettings

    var item: Item
    private(set) var info: PlaybackInfo?
    private(set) var source: MediaSource?
    @ObservationIgnored let player = AVPlayer()

    var position: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var buffering = true
    var error: String?
    var speed: Float = 1
    var audioIndex: Int?
    var subtitleIndex: Int?
    var maxBitrate: Int
    var note = ""
    var segments: [MediaSegment] = []
    var next: Item?
    var finished = false
    var nowAiring: Program? { item.currentProgram }
    var isLive: Bool { item.isChannel }
    var pictureInPictureActive = false
    private(set) var canPictureInPicture = false
    private(set) var isLocal = false

    /// Called when the session is over (closed, or nothing more to play).
    @ObservationIgnored var onEnd: () -> Void = {}
    @ObservationIgnored var onNext: (Item) -> Void = { _ in }
    @ObservationIgnored fileprivate var pip: AVPictureInPictureController?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var scrubbing = false
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var startPaused = false

    init(client: JellyfinClient, settings: AppSettings, item: Item) {
        self.client = client
        self.settings = settings
        self.item = item
        self.maxBitrate = settings.maxBitrate
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        configureObservation()
        configureRemoteCommands()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    // MARK: Starting

    func start(at seconds: Double, mediaSourceId: String? = nil, autoplay: Bool = true) async {
        startPaused = !autoplay
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {}
        buffering = true
        self.error = nil
        // Streams the user would pick, so a title starts with the right audio and subtitles.
        let full = isLive ? item : ((try? await client.item(item.id)) ?? item)
        let seed = full.mediaSources?.first(where: { $0.id == mediaSourceId }) ?? full.mediaSources?.first
        if let seed, audioIndex == nil, subtitleIndex == nil {
            let choice = Self.initialStreams(seed, settings)
            audioIndex = choice.audio
            subtitleIndex = choice.subtitle
        }
        await load(from: seconds, mediaSourceId: mediaSourceId ?? seed?.id)
        guard error == nil else { return }
        async let loaded = client.segments(item.id)
        async let upcoming = isLive ? nil : client.nextEpisode(after: item)
        segments = isLive ? [] : await loaded
        next = await upcoming
    }

    /// Plays a downloaded file. Nothing is asked of, or reported to, the server.
    func startLocal(url: URL, at seconds: Double) async {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {}
        isLocal = true
        error = nil
        buffering = true
        duration = item.seconds
        let playerItem = AVPlayerItem(url: url)
        observeEnd(of: playerItem)
        pendingSeek = seconds > 0 ? seconds : nil
        player.replaceCurrentItem(with: playerItem)
        player.playImmediately(atRate: speed)
        updateNowPlaying()
    }

    /// Asks the server for a stream at `seconds` and starts it.
    private func load(from seconds: Double, mediaSourceId: String?) async {
        do {
            let ticks = Int64(seconds * 10_000_000)
            var served = try await client.playbackInfo(item.id, startTicks: ticks, mediaSourceId: mediaSourceId, audioIndex: audioIndex, subtitleIndex: subtitleIndex, maxBitrate: maxBitrate)
            guard var chosen = served.mediaSources.first(where: { $0.id == mediaSourceId }) ?? served.mediaSources.first else {
                throw APIError(status: 0, message: "Jellyfin did not return a media source.")
            }
            // A transcode begins at the asked time; direct play starts the file at its beginning.
            if chosen.supportsDirectPlay != true && seconds > 0 {
                served = try await client.playbackInfo(item.id, startTicks: ticks, mediaSourceId: chosen.id, audioIndex: audioIndex, subtitleIndex: subtitleIndex, maxBitrate: maxBitrate, direct: chosen.supportsDirectPlay == true)
                chosen = served.mediaSources.first(where: { $0.id == chosen.id }) ?? chosen
            }
            guard let url = client.streamURL(itemId: item.id, source: chosen, playSessionId: served.playSessionId) else {
                throw APIError(status: 0, message: "Jellyfin did not return a playable stream.")
            }
            info = served
            source = chosen
            if let total = chosen.runTimeTicks, !isLive { duration = Double(total) / 10_000_000 } else if !isLive { duration = item.seconds }
            // Every request for this stream (playlists and segments too) carries the token, not just the first.
            let headers = ["Authorization": JellyfinClient.authorization(deviceId: client.deviceId, token: client.account.token)]
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            let playerItem = AVPlayerItem(asset: asset)
            observeEnd(of: playerItem)
            pendingSeek = seconds > 0 ? seconds : nil
            player.replaceCurrentItem(with: playerItem)
            if startPaused { player.pause() } else { player.playImmediately(atRate: speed) }
            updateNowPlaying()
        } catch {
            self.error = error.localizedDescription
            buffering = false
        }
    }

    /// Audio in the preferred language, else the server's pick; subtitles only when switched on,
    /// except forced ones in the language being heard.
    static func initialStreams(_ source: MediaSource, _ settings: AppSettings) -> (audio: Int?, subtitle: Int?) {
        let audio = source.audioStreams
        let server = audio.first { $0.index == source.defaultAudioStreamIndex } ?? audio.first { $0.isDefault == true } ?? audio.first
        let wanted = settings.audioLanguage
        let inLanguage = wanted.isEmpty ? [] : audio.filter { $0.language == wanted }
        let chosen = (!inLanguage.isEmpty && !(server.map { s in inLanguage.contains { $0.index == s.index } } ?? false)) ? inLanguage[0] : server
        let subs = source.subtitleStreams
        var subtitle: Int? = -1
        if let forced = subs.first(where: { $0.isForced == true && $0.language == chosen?.language }) { subtitle = forced.index }
        if settings.subtitlesEnabled {
            let language = settings.subtitleLanguage
            if let match = subs.first(where: { !language.isEmpty ? $0.language == language : $0.isDefault == true }) ?? subs.first(where: { $0.isDefault == true }) { subtitle = match.index }
        }
        return (chosen?.index, subtitle)
    }

    // MARK: Observation

    private func configureObservation() {
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            guard let self else { return }
            isPlaying = status == .playing
            buffering = status == .waitingToPlayAtSpecifiedRate
            if status == .playing, !started {
                started = true
                reportStart()
            }
            updateNowPlaying()
            if started { Task { await self.reportProgress(event: "progress") } }
        }.store(in: &cancellables)

        player.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main).sink { [weak self] status in
            guard let self, let status else { return }
            if status == .failed {
                error = player.currentItem?.error?.localizedDescription ?? "This couldn't be played."
                buffering = false
            } else if status == .readyToPlay {
                if let seek = pendingSeek, !isLive {
                    pendingSeek = nil
                    if info?.mediaSources.first?.supportsDirectPlay == true || abs(player.currentTime().seconds - seek) > 2 { player.seek(to: CMTime(seconds: seek, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
                }
                if let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0, !isLive { duration = seconds }
                selectSubtitleIfNeeded()
            }
        }.store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self, !scrubbing, time.seconds.isFinite else { return }
            position = time.seconds
            if let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0, !isLive, abs(seconds - duration) > 1 { duration = seconds }
        }

        Timer.publish(every: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self, started, isPlaying else { return }
            Task { await self.reportProgress(event: "progress") }
            updateNowPlaying()
        }.store(in: &cancellables)
    }

    private func observeEnd(of playerItem: AVPlayerItem) {
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: playerItem).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, !ended else { return }
            finished = true
            Task { await self.finish(playNext: true) }
        }.store(in: &cancellables)
    }

    /// Turns on the subtitle track the server added to an HLS stream, when one was asked for.
    private func selectSubtitleIfNeeded() {
        guard let playerItem = player.currentItem, let group = playerItem.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        if (subtitleIndex ?? -1) >= 0, let option = group.options.first(where: { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) ?? group.options.first {
            playerItem.select(option, in: group)
        } else if (subtitleIndex ?? -1) < 0 {
            playerItem.select(nil, in: group)
        }
    }

    // MARK: Controls

    func togglePlay() {
        if isPlaying { player.pause() } else { player.playImmediately(atRate: speed) }
    }

    func seek(to seconds: Double) {
        let target = min(max(0, seconds), duration > 0 ? duration : seconds)
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self else { return }
            Task { await self.reportProgress(event: "progress") }
            self.updateNowPlaying()
        }
    }

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    func beginScrub() { scrubbing = true }
    func endScrub(at seconds: Double) { scrubbing = false; seek(to: seconds) }

    func setSpeed(_ value: Float) {
        speed = value
        if isPlaying { player.rate = value }
    }

    /// Restarts the stream with other audio, subtitles or quality, keeping the place.
    func switchStreams(audio: Int? = nil, subtitle: Int? = nil, maxBitrate: Int? = nil, mediaSourceId: String? = nil) async {
        let place = position
        if let audio { audioIndex = audio }
        if let subtitle { subtitleIndex = subtitle }
        if let maxBitrate { self.maxBitrate = maxBitrate }
        note = "Switching…"
        if let playSession = info?.playSessionId { await client.stopEncoding(playSessionId: playSession) }
        await load(from: place, mediaSourceId: mediaSourceId ?? source?.id)
        note = ""
    }

    /// Carries on with another title (the next episode) in the same player.
    func retarget(to newItem: Item) async {
        item = newItem
        position = 0
        duration = newItem.seconds
        started = false
        ended = false
        finished = false
        audioIndex = nil
        subtitleIndex = nil
        segments = []
        next = nil
        await start(at: 0)
    }

    func closeStream() async {
        await finish(playNext: false)
    }

    func playNext() {
        guard let next else { return }
        Task {
            await report(event: "stop")
            onNext(next)
        }
    }

    // MARK: Segments

    var activeSegment: MediaSegment? {
        segments.first { segment in
            guard let type = segment.type, ["Intro", "Recap", "Preview", "Outro"].contains(type), let start = segment.startTicks, let end = segment.endTicks else { return false }
            let from = Double(start) / 10_000_000, to = Double(end) / 10_000_000
            return position >= from && position < to - 1
        }
    }

    func skipSegment() {
        guard let end = activeSegment?.endTicks else { return }
        seek(to: Double(end) / 10_000_000)
    }

    var showsNext: Bool {
        guard next != nil, !isLive else { return false }
        if activeSegment?.type == "Outro" { return true }
        return duration > 0 && duration - position < 30
    }

    // MARK: Reporting

    private func body(event: String) -> [String: Any] {
        var body: [String: Any] = [
            "ItemId": item.id, "PositionTicks": Int64(position * 10_000_000), "CanSeek": !isLive, "IsPaused": !isPlaying, "IsMuted": false,
            "PlayMethod": source?.supportsDirectPlay == true ? "DirectPlay" : (source?.supportsDirectStream == true ? "DirectStream" : "Transcode"),
            "RepeatMode": "RepeatNone", "PlaybackRate": speed,
        ]
        if let session = info?.playSessionId { body["PlaySessionId"] = session }
        if let source { body["MediaSourceId"] = source.id; if let live = source.liveStreamId { body["LiveStreamId"] = live } }
        if let audioIndex { body["AudioStreamIndex"] = audioIndex }
        if let subtitleIndex { body["SubtitleStreamIndex"] = subtitleIndex }
        return body
    }

    private func reportStart() { Task { await report(event: "start") } }
    private func reportProgress(event: String) async { if started { await report(event: event) } }
    private func report(event: String) async {
        if isLocal {
            await DownloadManager.shared.savePosition(item.id, seconds: finished ? 0 : position)
            return
        }
        await client.report(event, body(event: event))
    }

    private func finish(playNext: Bool) async {
        guard !ended else { return }
        ended = true
        player.pause()
        await report(event: "stop")
        if let playSession = info?.playSessionId { await client.stopEncoding(playSessionId: playSession) }
        if let live = source?.liveStreamId { await client.closeLiveStream(live) }
        pip?.stopPictureInPicture()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.endReceivingRemoteControlEvents()
        if playNext, settings.autoplayNext, let next {
            ended = false
            onNext(next)
        } else {
            onEnd()
        }
    }

    // MARK: Now Playing and the lock screen

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.player.playImmediately(atRate: self?.speed ?? 1); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.player.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in self?.skip(30); return .success }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] _ in self?.skip(-10); return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func updateNowPlaying() {
        var data: [String: Any] = [
            MPMediaItemPropertyTitle: item.isEpisode ? item.name : (item.isChannel ? (item.currentProgram?.name ?? item.name) : item.name),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0,
            MPNowPlayingInfoPropertyIsLiveStream: isLive,
        ]
        if let series = item.seriesName { data[MPMediaItemPropertyArtist] = series } else if item.isChannel { data[MPMediaItemPropertyArtist] = item.name }
        if duration > 0 { data[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = data
    }

    // MARK: Picture in picture

    func attach(layer: AVPlayerLayer) {
        guard pip == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        pip = controller
        canPictureInPicture = controller != nil
        controller?.publisher(for: \.isPictureInPictureActive).receive(on: DispatchQueue.main).sink { [weak self] active in self?.pictureInPictureActive = active }.store(in: &cancellables)
    }

    func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }
}
