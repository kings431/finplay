import Foundation
import Observation

/// "Play on": sending titles to other Jellyfin apps and controlling them, and being a target
/// other apps can send to.
@Observable
final class RemoteModel {
    weak var model: AppModel?

    /// The device titles are sent to; nil plays here.
    private(set) var target: RemoteSession?
    private(set) var seenAt = Date()
    var notice: String?

    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var missing = 0

    // MARK: Controlling another device

    func choose(_ session: RemoteSession?) {
        target = session
        missing = 0
        seenAt = Date()
        poll?.cancel()
        guard session != nil else { return }
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.refresh()
            }
        }
    }

    @MainActor
    func refresh() async {
        guard let client = model?.client, let current = target else { return }
        guard let sessions = try? await client.mySessions() else { return }
        guard let fresh = sessions.first(where: { $0.deviceId == current.deviceId && $0.client == current.client }) else {
            missing += 1
            if missing >= 3 {
                choose(nil)
                notice = "\(current.deviceName ?? "The device") went offline."
            }
            return
        }
        missing = 0
        target = fresh
        seenAt = Date()
    }

    var paused: Bool { target?.playState?.isPaused ?? false }
    var nowPlaying: Item? { target?.nowPlayingItem }

    /// Where the other device is, taking the time since it last said into account.
    var position: Double {
        let reported = Double(target?.playState?.positionTicks ?? 0) / 10_000_000
        let duration = nowPlaying?.seconds ?? .infinity
        return min(duration, reported + (paused ? 0 : Date().timeIntervalSince(seenAt)))
    }

    func play(_ item: Item, startTicks: Int64) async throws {
        guard let client = model?.client, let target else { return }
        try await client.remotePlay(sessionId: target.id, itemId: item.id, startTicks: startTicks)
        try? await Task.sleep(for: .seconds(1.5))
        await refresh()
    }

    func command(_ name: String, seek: Int64? = nil) {
        guard let client = model?.client, let target else { return }
        Task { @MainActor in
            try? await client.remotePlaystate(sessionId: target.id, command: name, seekTicks: seek)
            try? await Task.sleep(for: .seconds(0.6))
            await refresh()
        }
    }

    func playPause() { command("PlayPause") }
    func stop() { command("Stop") }
    func seek(to seconds: Double) { command("Seek", seek: Int64(seconds * 10_000_000)) }

    // MARK: Being a target

    /// Start listening for other apps' Play and Playstate commands.
    func listen(socket: LiveSocket) {
        socket.subscribe { [weak self] type, data in self?.received(type, data) }
    }

    private func received(_ type: String, _ data: Any?) {
        guard let model, let object = data as? [String: Any] else { return }
        switch type {
        case "Play":
            guard let id = (object["ItemIds"] as? [String])?.first else { return }
            let ticks = (object["StartPositionTicks"] as? NSNumber)?.int64Value ?? 0
            Task { @MainActor in
                guard let client = model.client, let item = try? await client.item(id) else { return }
                if let current = model.playback.session { await current.closeStream() }
                model.playback.play(item, startAt: Double(ticks) / 10_000_000, locally: true)
            }
        case "Playstate":
            guard let command = object["Command"] as? String else { return }
            Task { @MainActor in
                guard let session = model.playback.session else { return }
                switch command {
                case "Pause": session.player.pause()
                case "Unpause": session.player.playImmediately(atRate: session.speed)
                case "PlayPause": session.togglePlay()
                case "Stop": await session.closeStream()
                case "Seek": session.seek(to: Double((object["SeekPositionTicks"] as? NSNumber)?.int64Value ?? 0) / 10_000_000)
                case "NextTrack": session.playNext()
                case "FastForward": session.skip(30)
                case "Rewind": session.skip(-10)
                default: break
                }
            }
        default:
            break
        }
    }
}
