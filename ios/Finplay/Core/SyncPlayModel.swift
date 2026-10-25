import Foundation
import Observation

/// Watch together: a Jellyfin SyncPlay group. Everyone in it plays the same title and the
/// server keeps pause, play and seeking in step, so each action is sent to the group and the
/// group's commands are applied here at the time the server names.
@Observable
final class SyncPlayModel {
    weak var model: AppModel?

    private(set) var group: SyncGroup?
    private(set) var state = ""
    private(set) var notice = ""
    var error = ""

    @ObservationIgnored private var offset: TimeInterval = 0
    @ObservationIgnored private var entryId = ""
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var expected = (paused: true, position: 0.0, at: Date(), quietUntil: Date.distantPast)
    @ObservationIgnored private var scheduled: [Task<Void, Never>] = []
    @ObservationIgnored private var watcher: Task<Void, Never>?

    private static let loadReasons: Set<String> = ["NewPlaylist", "SetCurrentItem", "NextItem", "PreviousItem"]
    /// Drift, in seconds, past which a jump counts as the person seeking.
    private static let seekTolerance = 4.0

    func listen(socket: LiveSocket) {
        socket.subscribe { [weak self] type, data in self?.received(type, data) }
    }

    private var client: JellyfinClient? { model?.client }
    private func serverNow() -> String { ISO8601DateFormatter.fractional.string(from: Date().addingTimeInterval(offset)) }

    private func expect(paused: Bool, position: Double, quiet: TimeInterval = 1.5) {
        expected = (paused, position, Date(), Date().addingTimeInterval(quiet))
    }

    private func say(_ text: String) {
        notice = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if notice == text { notice = "" }
        }
    }

    // MARK: Rooms

    func groups() async -> [SyncGroup] { (try? await client?.syncGroups()) ?? [] }

    @MainActor
    func create(name: String) async {
        let title = name.trimmingCharacters(in: .whitespaces)
        await enter("New", ["GroupName": title.isEmpty ? "\(model?.accounts.current?.username ?? "My") room" : title])
    }

    @MainActor
    func join(_ id: String) async { await enter("Join", ["GroupId": id]) }

    @MainActor
    func leave() async {
        cancelScheduled()
        try? await client?.sync("Leave")
        group = nil
        entryId = ""
        watcher?.cancel()
    }

    @MainActor
    private func enter(_ action: String, _ body: [String: Any]) async {
        guard let client else { return }
        error = ""
        await syncClock()
        do { try await client.sync(action, body: body) } catch { self.error = "Couldn't reach the group: \(error.localizedDescription)" }
    }

    /// Starts this title for everyone in the room.
    @MainActor
    func playTogether(_ item: Item, startAt: Double? = nil, fromStart: Bool = false) async {
        guard let client else { return }
        let resume = fromStart || item.progress > 0.97 ? 0 : (startAt ?? item.resumeSeconds)
        do { try await client.sync("SetNewQueue", body: ["PlayingQueue": [item.id], "PlayingItemPosition": 0, "StartPositionTicks": Int64(resume * 10_000_000)]) }
        catch { self.error = "Couldn't start that for the group." }
    }

    // MARK: Time

    @MainActor
    private func syncClock() async {
        guard let client else { return }
        var best: (offset: Double, rtt: Double)?
        for _ in 0..<3 {
            let sent = Date()
            guard let reply = try? await client.utcTime() else { continue }
            let back = Date()
            let rtt = back.timeIntervalSince(sent) - reply.sent.timeIntervalSince(reply.received)
            let candidate = ((reply.received.timeIntervalSince(sent)) + (reply.sent.timeIntervalSince(back))) / 2
            if best == nil || rtt < best!.rtt { best = (candidate, rtt) }
        }
        if let best {
            offset = best.offset
            try? await client.sync("Ping", body: ["Ping": max(0, Int((best.rtt * 1000).rounded()))])
        }
    }

    // MARK: Messages

    private func received(_ type: String, _ data: Any?) {
        guard let object = data as? [String: Any] else { return }
        if type == "SyncPlayCommand" {
            Task { @MainActor in await run(object) }
        } else if type == "SyncPlayGroupUpdate", let kind = object["Type"] as? String {
            Task { @MainActor in await update(kind, object["Data"]) }
        }
    }

    @MainActor
    private func update(_ kind: String, _ data: Any?) async {
        switch kind {
        case "GroupJoined":
            guard let raw = data as? [String: Any], let json = try? JSONSerialization.data(withJSONObject: raw),
                  let joined = try? JSONDecoder.jellyfin.decode(SyncGroup.self, from: json) else { return }
            group = joined
            state = joined.state ?? ""
            error = ""
            startWatching()
        case "UserJoined":
            if let name = data as? String { group?.participants = ((group?.participants ?? []).filter { $0 != name }) + [name]; say("\(name) joined") }
        case "UserLeft":
            if let name = data as? String { group?.participants = (group?.participants ?? []).filter { $0 != name }; say("\(name) left") }
        case "GroupLeft", "NotInGroup":
            group = nil
            entryId = ""
            watcher?.cancel()
        case "StateUpdate":
            state = ((data as? [String: Any])?["State"] as? String) ?? state
        case "PlayQueue":
            if let queue = data as? [String: Any] { await load(queue) }
        case "GroupDoesNotExist":
            error = "That group no longer exists."
            group = nil
        case "CreateGroupDenied", "JoinGroupDenied":
            error = "Your account isn't allowed to use SyncPlay. An admin can allow it in the user's settings."
        case "LibraryAccessDenied":
            error = "Someone in the group can't access this title, so it can't be played together."
        default:
            break
        }
    }

    @MainActor
    private func load(_ queue: [String: Any]) async {
        guard let client, let model else { return }
        let playlist = queue["Playlist"] as? [[String: Any]] ?? []
        let index = (queue["PlayingItemIndex"] as? Int) ?? 0
        guard index < playlist.count, let itemId = playlist[index]["ItemId"] as? String, let entry = playlist[index]["PlaylistItemId"] as? String else { return }
        let reason = queue["Reason"] as? String ?? ""
        if !Self.loadReasons.contains(reason) && entry == entryId { return }
        cancelScheduled()
        entryId = entry
        loading = true
        defer { loading = false }
        let ticks = (queue["StartPositionTicks"] as? NSNumber)?.int64Value ?? 0
        func body() -> [String: Any] { ["When": serverNow(), "PositionTicks": ticks, "IsPlaying": false, "PlaylistItemId": entry] }
        do {
            try await client.sync("Buffering", body: body())
            let item = try await client.item(itemId)
            if let current = model.playback.session { await current.closeStream() }
            model.playback.play(item, startAt: Double(ticks) / 10_000_000, locally: true, paused: true)
            let deadline = Date().addingTimeInterval(45)
            while Date() < deadline {
                if let session = model.playback.session, session.item.id == item.id, session.duration > 0 { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let session = model.playback.session, session.item.id == item.id, session.duration > 0 else { throw APIError(status: 0, message: "The title didn't start in time.") }
            session.player.pause()
            expect(paused: true, position: Double(ticks) / 10_000_000)
            try await client.sync("Ready", body: body())
        } catch {
            self.error = "Couldn't load the group's title: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func run(_ command: [String: Any]) async {
        guard let client, let model, let name = command["Command"] as? String else { return }
        let ticks = (command["PositionTicks"] as? NSNumber)?.int64Value ?? 0
        let position = Double(ticks) / 10_000_000
        if name == "Stop" {
            cancelScheduled()
            expect(paused: true, position: 0)
            if let session = model.playback.session { await session.closeStream() }
            return
        }
        guard let session = model.playback.session, !loading else { return }
        cancelScheduled()
        switch name {
        case "Unpause":
            let when = (command["When"] as? String).flatMap(JellyDate.parse) ?? Date()
            let delay = when.timeIntervalSince(Date().addingTimeInterval(offset))
            if delay > 0 {
                expect(paused: true, position: position, quiet: delay + 1.5)
                session.seek(to: position)
                scheduled.append(Task { @MainActor [weak self, weak session] in
                    try? await Task.sleep(for: .seconds(delay))
                    if Task.isCancelled { return }
                    self?.expect(paused: false, position: position)
                    session?.player.playImmediately(atRate: session?.speed ?? 1)
                })
            } else {
                let caughtUp = position - delay
                expect(paused: false, position: caughtUp)
                session.seek(to: caughtUp)
                session.player.playImmediately(atRate: session.speed)
            }
        case "Pause":
            expect(paused: true, position: position)
            session.player.pause()
            session.seek(to: position)
        case "Seek":
            expect(paused: true, position: position, quiet: 3)
            session.player.pause()
            session.seek(to: position)
            scheduled.append(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled else { return }
                try? await client.sync("Ready", body: ["When": serverNow(), "PositionTicks": ticks, "IsPlaying": false, "PlaylistItemId": (command["PlaylistItemId"] as? String) ?? entryId])
            })
        default:
            break
        }
    }

    private func cancelScheduled() {
        scheduled.forEach { $0.cancel() }
        scheduled = []
    }

    // MARK: Telling the group what this person did

    @MainActor
    private func startWatching() {
        watcher?.cancel()
        watcher = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, group != nil else { return }
                tick += 1
                if tick % 85 == 0 { await syncClock() }
                await check()
            }
        }
    }

    @MainActor
    private func check() async {
        guard let client, let session = model?.playback.session, !loading, Date() >= expected.quietUntil else { return }
        let paused = !session.isPlaying && !session.buffering
        if session.buffering && expected.paused == false { return }
        if paused != expected.paused {
            expect(paused: paused, position: session.position)
            try? await client.sync(paused ? "Pause" : "Unpause")
            return
        }
        let now = Date()
        let projected = expected.paused ? expected.position : expected.position + now.timeIntervalSince(expected.at)
        if abs(session.position - projected) > Self.seekTolerance {
            expect(paused: true, position: session.position, quiet: 3)
            try? await client.sync("Seek", body: ["PositionTicks": Int64(session.position * 10_000_000)])
            return
        }
        expected = (expected.paused, session.position, now, expected.quietUntil)
    }
}

extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
