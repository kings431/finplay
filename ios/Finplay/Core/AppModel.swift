import Foundation
import Observation
import SwiftUI

/// The app's long-lived state: who is signed in, the client for them, settings and the player.
@Observable
final class AppModel {
    let accounts = AccountStore()
    let settings = AppSettings()
    let playback: PlaybackModel
    let socket = LiveSocket()
    let remote = RemoteModel()
    let sync = SyncPlayModel()

    /// A line shown briefly over the app ("Added to favorites").
    var toast: String?
    /// Whether the signed-in user can open the server dashboard.
    private(set) var isAdmin = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var clients: [String: JellyfinClient] = [:]

    init() {
        playback = PlaybackModel()
        playback.model = self
        remote.model = self
        sync.model = self
        remote.listen(socket: socket)
        sync.listen(socket: socket)
        socket.onOpen = { [weak self] in Task { await self?.client?.reportCapabilities() } }
        URLCache.shared = URLCache(memoryCapacity: 80 * 1024 * 1024, diskCapacity: 600 * 1024 * 1024)
    }

    /// The client for the account in use; nil when nobody is signed in.
    var client: JellyfinClient? {
        guard let account = accounts.current else { return nil }
        if let existing = clients[account.id] { return existing }
        let made = JellyfinClient(account: account, deviceId: accounts.deviceId)
        made.onUnauthorized = { [weak self] in
            Task { @MainActor in self?.accounts.expired(account) }
        }
        clients[account.id] = made
        return made
    }

    @MainActor
    func refreshAdmin() async { isAdmin = await client?.isAdministrator() ?? false }

    /// Keeps the push socket on for the account in use, and off when nobody is signed in.
    func connectSocket() {
        guard let url = client?.socketURL() else {
            socket.stop()
            remote.choose(nil)
            return
        }
        socket.start(url: url)
    }

    @MainActor
    func say(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { toast = nil }
        }
    }

    func signOut(_ account: Account) {
        let client = clients[account.id] ?? JellyfinClient(account: account, deviceId: accounts.deviceId)
        Task { await client.signOut() }
        clients[account.id] = nil
        accounts.signOut(account)
    }
}

/// Settings kept in UserDefaults.
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var maxBitrateMbps: Int { didSet { defaults.set(maxBitrateMbps, forKey: "maxBitrate") } }
    var subtitlesEnabled: Bool { didSet { defaults.set(subtitlesEnabled, forKey: "subtitlesEnabled") } }
    var subtitleLanguage: String { didSet { defaults.set(subtitleLanguage, forKey: "subtitleLanguage") } }
    var audioLanguage: String { didSet { defaults.set(audioLanguage, forKey: "audioLanguage") } }
    var autoplayNext: Bool { didSet { defaults.set(autoplayNext, forKey: "autoplayNext") } }
    var favoriteTeam: String { didSet { defaults.set(favoriteTeam, forKey: "favoriteTeam") } }

    init() {
        maxBitrateMbps = defaults.object(forKey: "maxBitrate") as? Int ?? 20
        subtitlesEnabled = defaults.object(forKey: "subtitlesEnabled") as? Bool ?? false
        subtitleLanguage = defaults.string(forKey: "subtitleLanguage") ?? ""
        audioLanguage = defaults.string(forKey: "audioLanguage") ?? ""
        autoplayNext = defaults.object(forKey: "autoplayNext") as? Bool ?? true
        favoriteTeam = defaults.string(forKey: "favoriteTeam") ?? ""
    }

    var maxBitrate: Int { maxBitrateMbps * 1_000_000 }
}
