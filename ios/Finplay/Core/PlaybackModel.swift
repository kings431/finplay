import Foundation
import Observation

/// Starts playback and holds the one player that is on screen.
@Observable
final class PlaybackModel {
    weak var model: AppModel?
    /// Non-nil while the player is up.
    var session: PlayerSession?
    private(set) var busy = false

    /// Plays a title. A series plays its next episode, a season its first unwatched, a playlist or
    /// collection its first entry.
    /// `locally` skips the redirects to a watch-together room or another device (those start it here);
    /// `paused` loads it without playing, for a room that will say when to start.
    func play(_ item: Item, fromStart: Bool = false, mediaSourceId: String? = nil, startAt: Double? = nil, locally: Bool = false, paused: Bool = false) {
        Task { @MainActor in await start(item, fromStart: fromStart, mediaSourceId: mediaSourceId, startAt: startAt, locally: locally, paused: paused) }
    }

    @MainActor
    private func start(_ item: Item, fromStart: Bool, mediaSourceId: String?, startAt: Double?, locally: Bool, paused: Bool) async {
        guard let model, let client = model.client, !busy, session == nil else { return }
        busy = true
        defer { busy = false }
        do {
            let target = try await resolve(item, client: client)
            if !locally {
                if model.sync.group != nil {
                    await model.sync.playTogether(target, startAt: startAt, fromStart: fromStart)
                    return
                }
                if let device = model.remote.target {
                    let seconds = startAt ?? (fromStart || target.isChannel ? 0 : (target.canResume ? target.resumeSeconds : 0))
                    do {
                        try await model.remote.play(target, startTicks: Int64(seconds * 10_000_000))
                        model.say("Playing on \(device.deviceName ?? "that device")")
                    } catch { model.say("Couldn't start that on \(device.deviceName ?? "that device").") }
                    return
                }
            }
            let begin = startAt ?? (fromStart || target.isChannel ? 0 : (target.canResume ? target.resumeSeconds : 0))
            let made = PlayerSession(client: client, settings: model.settings, item: target)
            made.onEnd = { [weak self] in Task { @MainActor in self?.session = nil } }
            made.onNext = { [weak made] next in Task { await made?.retarget(to: next) } }
            session = made
            await made.start(at: begin, mediaSourceId: mediaSourceId, autoplay: !paused)
            // No server to reach: a downloaded copy still plays.
            if made.error != nil, let local = DownloadManager.shared.playableURL(for: target.id) {
                let resume = DownloadManager.shared.record(for: target.id)?.positionSeconds ?? 0
                await made.startLocal(url: local, at: fromStart ? 0 : resume)
                model.say("Playing your downloaded copy")
            }
        } catch {
            if let local = DownloadManager.shared.playableURL(for: item.id), let record = DownloadManager.shared.record(for: item.id) {
                playDownload(record, url: local)
                return
            }
            model.say(error.localizedDescription)
        }
    }

    /// Plays an offline copy, without asking the server for anything.
    func playDownload(_ record: DownloadRecord, url: URL? = nil) {
        Task { @MainActor in
            guard let model, let client = model.client, session == nil, let file = url ?? DownloadManager.shared.playableURL(for: record.id) else { return }
            let made = PlayerSession(client: client, settings: model.settings, item: record.item)
            made.onEnd = { [weak self] in Task { @MainActor in self?.session = nil } }
            session = made
            await made.startLocal(url: file, at: record.positionSeconds > 30 ? record.positionSeconds : 0)
        }
    }

    private func resolve(_ item: Item, client: JellyfinClient) async throws -> Item {
        switch item.type {
        case "Series":
            if let next = try await client.nextUp(seriesId: item.id).first { return next }
            let seasons = try await client.seasons(item.id)
            guard let season = seasons.first(where: { $0.indexNumber != 0 }) ?? seasons.first,
                  let episode = try await client.episodes(seriesId: item.id, seasonId: season.id).first else { throw APIError(status: 0, message: "Nothing to play in \(item.name).") }
            return episode
        case "Season":
            let episodes = try await client.episodes(seriesId: item.seriesId ?? item.id, seasonId: item.id)
            guard let episode = episodes.first(where: { !$0.isPlayed }) ?? episodes.first else { throw APIError(status: 0, message: "No episodes in this season.") }
            return episode
        case "BoxSet", "Folder", "CollectionFolder":
            var query = JellyfinClient.ItemQuery(parentId: item.id, types: "Movie,Episode,Video", sortBy: "SortName", limit: 1, slim: false)
            query.recursive = true
            guard let first = try await client.items(query).items.first else { throw APIError(status: 0, message: "Nothing to play here.") }
            return first
        case "Playlist":
            guard let first = try await client.playlistItems(item.id).first else { throw APIError(status: 0, message: "This playlist is empty.") }
            return first
        default:
            return item
        }
    }
}
