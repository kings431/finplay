import Foundation
import UIKit

struct APIError: LocalizedError {
    var status: Int
    var message: String
    var errorDescription: String? { message }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension JSONDecoder {
    /// Lower-cases the first letter of every key: "RunTimeTicks" → "runTimeTicks".
    static let jellyfin: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys.last!.stringValue
            guard let first = key.first else { return keys.last! }
            return AnyKey(stringValue: first.lowercased() + key.dropFirst())!
        }
        return decoder
    }()
}

/// Everything the app asks a Jellyfin server. Paths and parameters are the ones the desktop app
/// already uses against real servers.
final class JellyfinClient: @unchecked Sendable {
    let account: Account
    let deviceId: String
    var onUnauthorized: () -> Void = {}

    static let version = "0.1.0"
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    init(account: Account, deviceId: String) {
        self.account = account
        self.deviceId = deviceId
    }

    var server: String { account.server }
    var userId: String { account.userId }

    // MARK: Headers and transport

    static func authorization(deviceId: String, token: String? = nil) -> String {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        var value = "MediaBrowser Client=\"Finplay\", Device=\"\(device)\", DeviceId=\"\(deviceId)\", Version=\"\(version)\""
        if let token { value += ", Token=\"\(token)\"" }
        return value
    }

    static func normalize(_ input: String) throws -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "http://" + text }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty else {
            throw APIError(status: 0, message: "That server address doesn't look right.")
        }
        return text
    }

    private func request(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval? = nil) throws -> URLRequest {
        guard var components = URLComponents(string: server + path) else { throw APIError(status: 0, message: "Bad address.") }
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components.url else { throw APIError(status: 0, message: "Bad address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.authorization(deviceId: deviceId, token: account.token), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let timeout { request.timeoutInterval = timeout }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    @discardableResult
    private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval? = nil, signOutOn401: Bool = true) async throws -> Data {
        let request = try request(method, path, query: query, body: body, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw APIError(status: 0, message: "The Jellyfin server took too long to answer.")
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            throw APIError(status: 0, message: "Could not reach the Jellyfin server.")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, message: "No answer from the server.") }
        if http.statusCode == 401 {
            if signOutOn401 {
                onUnauthorized()
                throw APIError(status: 401, message: "The server session expired. Sign in again.")
            }
            throw APIError(status: 401, message: "The server didn't allow that.")
        }
        guard (200..<300).contains(http.statusCode) else { throw APIError(status: http.statusCode, message: "The server returned \(http.statusCode).") }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> T {
        let data = try await send("GET", path, query: query, timeout: timeout)
        do { return try JSONDecoder.jellyfin.decode(T.self, from: data) } catch { throw APIError(status: 0, message: "The server sent something unexpected (\(path)).") }
    }

    private func post<T: Decodable>(_ path: String, query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval? = nil) async throws -> T {
        let data = try await send("POST", path, query: query, body: body, timeout: timeout)
        do { return try JSONDecoder.jellyfin.decode(T.self, from: data) } catch { throw APIError(status: 0, message: "The server sent something unexpected (\(path)).") }
    }

    // MARK: Signing in (no token yet)

    private static func anonymous(_ server: String, deviceId: String, _ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil) async throws -> (Data, Int) {
        guard var components = URLComponents(string: server + path) else { throw APIError(status: 0, message: "Bad address.") }
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components.url else { throw APIError(status: 0, message: "Bad address.") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue(authorization(deviceId: deviceId), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw APIError(status: 0, message: "Could not reach that server. Check the address.")
        }
    }

    struct PublicUser: Decodable, Identifiable { var id: String; var name: String; var primaryImageTag: String? }

    static func publicUsers(server: String, deviceId: String) async -> [PublicUser] {
        guard let (data, status) = try? await anonymous(server, deviceId: deviceId, "GET", "/Users/Public"), status == 200 else { return [] }
        return (try? JSONDecoder.jellyfin.decode([PublicUser].self, from: data)) ?? []
    }

    static func serverName(server: String, deviceId: String) async -> String? {
        guard let (data, status) = try? await anonymous(server, deviceId: deviceId, "GET", "/System/Info/Public"), status == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["ServerName"] as? String
    }

    private static func account(from data: Data, server: String) throws -> Account {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["AccessToken"] as? String, let user = object["User"] as? [String: Any],
              let userId = user["Id"] as? String, let name = user["Name"] as? String else { throw APIError(status: 0, message: "The server's answer wasn't what we expected.") }
        let policy = user["Policy"] as? [String: Any]
        return Account(server: server, userId: userId, username: name, token: token, imageTag: user["PrimaryImageTag"] as? String, isAdmin: policy?["IsAdministrator"] as? Bool ?? false)
    }

    static func login(server: String, username: String, password: String, deviceId: String) async throws -> Account {
        let (data, status) = try await anonymous(server, deviceId: deviceId, "POST", "/Users/AuthenticateByName", body: ["Username": username, "Pw": password])
        if status == 401 { throw APIError(status: 401, message: "That username or password was not accepted.") }
        guard status == 200 else { throw APIError(status: status, message: "Could not reach the server (\(status)).") }
        return try account(from: data, server: server)
    }

    static func quickConnectStart(server: String, deviceId: String) async throws -> (secret: String, code: String) {
        let (enabled, status) = try await anonymous(server, deviceId: deviceId, "GET", "/QuickConnect/Enabled")
        guard status == 200, String(data: enabled, encoding: .utf8)?.contains("true") == true else {
            throw APIError(status: 0, message: "Quick Connect is turned off on this server. An admin can enable it in Dashboard → General.")
        }
        let (data, code) = try await anonymous(server, deviceId: deviceId, "POST", "/QuickConnect/Initiate")
        guard code == 200, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let secret = object["Secret"] as? String, let shown = object["Code"] as? String else {
            throw APIError(status: code, message: "Quick Connect could not start (\(code)).")
        }
        return (secret, shown)
    }

    static func quickConnectReady(server: String, deviceId: String, secret: String) async throws -> Bool {
        let (data, status) = try await anonymous(server, deviceId: deviceId, "GET", "/QuickConnect/Connect", query: ["Secret": secret])
        if status == 404 { throw APIError(status: 404, message: "That code expired. Start again for a new one.") }
        guard status == 200, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["Authenticated"] as? Bool ?? false
    }

    static func quickConnectLogin(server: String, deviceId: String, secret: String) async throws -> Account {
        let (data, status) = try await anonymous(server, deviceId: deviceId, "POST", "/Users/AuthenticateWithQuickConnect", body: ["Secret": secret])
        guard status == 200 else { throw APIError(status: status, message: "Quick Connect sign-in failed (\(status)).") }
        return try account(from: data, server: server)
    }

    func signOut() async { _ = try? await send("POST", "/Sessions/Logout", signOutOn401: false) }

    func authorizeQuickConnect(code: String) async throws {
        try await send("POST", "/QuickConnect/Authorize", query: ["code": code.trimmingCharacters(in: .whitespaces), "userId": userId])
    }

    func serverName() async -> String {
        struct Info: Decodable { var serverName: String? }
        let info: Info? = try? await get("/System/Info/Public")
        return info?.serverName?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    // MARK: Browsing

    static let listFields = "Overview,Genres,CommunityRating,OfficialRating,RunTimeTicks,ChildCount,PrimaryImageAspectRatio"
    static let cardFields = "ChildCount,PrimaryImageAspectRatio,Genres"

    func views() async throws -> [Item] {
        let list: ItemList = try await get("/Users/\(userId)/Views")
        return list.items
    }

    func resume() async throws -> [Item] {
        let list: ItemList = try await get("/Users/\(userId)/Items/Resume", query: [
            "Limit": "24", "MediaTypes": "Video", "Fields": Self.listFields, "EnableImageTypes": "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1",
        ])
        return list.items
    }

    func nextUp(seriesId: String? = nil) async throws -> [Item] {
        var query = ["UserId": userId, "Limit": "24", "Fields": Self.listFields, "EnableImageTypes": "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1"]
        if let seriesId { query["SeriesId"] = seriesId }
        let list: ItemList = try await get("/Shows/NextUp", query: query)
        return list.items
    }

    func latest(parentId: String? = nil, types: String? = nil) async throws -> [Item] {
        var query = ["Limit": "18", "Fields": Self.listFields, "EnableImageTypes": "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1"]
        if let parentId { query["ParentId"] = parentId }
        if let types { query["IncludeItemTypes"] = types }
        return try await get("/Users/\(userId)/Items/Latest", query: query)
    }

    struct ItemQuery {
        var parentId: String?
        var types: String?
        var sortBy: String?
        var sortOrder: String?
        var start = 0
        var limit = 60
        var filters: String?
        var search: String?
        var genres: String?
        var years: String?
        var recursive = true
        var slim = true
        var extra: [String: String] = [:]
    }

    func items(_ q: ItemQuery) async throws -> ItemList {
        var query: [String: String] = [
            "UserId": userId, "Recursive": String(q.recursive), "Fields": q.slim ? Self.cardFields : Self.listFields, "Limit": String(q.limit),
            "StartIndex": String(q.start), "EnableImageTypes": q.slim ? "Primary,Backdrop,Thumb" : "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1",
        ]
        if let v = q.parentId { query["ParentId"] = v }
        if let v = q.types { query["IncludeItemTypes"] = v }
        if let v = q.sortBy { query["SortBy"] = v }
        if let v = q.sortOrder { query["SortOrder"] = v }
        if let v = q.filters { query["Filters"] = v }
        if let v = q.search { query["SearchTerm"] = v }
        if let v = q.genres { query["Genres"] = v }
        if let v = q.years { query["Years"] = v }
        for (key, value) in q.extra { query[key] = value }
        return try await get("/Users/\(userId)/Items", query: query)
    }

    func genres(parentId: String?, types: String) async throws -> [Item] {
        var query = ["UserId": userId, "IncludeItemTypes": types, "SortBy": "SortName", "Recursive": "true"]
        if let parentId { query["ParentId"] = parentId }
        let list: ItemList = try await get("/Genres", query: query)
        return list.items
    }

    func similar(_ id: String, limit: Int = 20) async throws -> [Item] {
        let list: ItemList = try await get("/Items/\(id)/Similar", query: ["UserId": userId, "Limit": String(limit), "Fields": Self.cardFields, "EnableImageTypes": "Primary,Backdrop,Thumb", "ImageTypeLimit": "1"])
        return list.items
    }

    func item(_ id: String) async throws -> Item {
        try await get("/Users/\(userId)/Items/\(id)", query: [
            "UserId": userId,
            "Fields": "Overview,Genres,People,Studios,MediaSources,MediaStreams,OfficialRating,CommunityRating,CriticRating,RunTimeTicks,ChildCount,Taglines,PremiereDate,EndDate,Status,Trickplay",
        ])
    }

    func seasons(_ seriesId: String) async throws -> [Item] {
        let list: ItemList = try await get("/Shows/\(seriesId)/Seasons", query: ["UserId": userId, "Fields": "Overview,ChildCount,PrimaryImageAspectRatio", "EnableImageTypes": "Primary,Thumb,Backdrop", "EnableUserData": "true"])
        return list.items
    }

    func episodes(seriesId: String, seasonId: String) async throws -> [Item] {
        let list: ItemList = try await get("/Shows/\(seriesId)/Episodes", query: [
            "UserId": userId, "SeasonId": seasonId, "Fields": "Overview,RunTimeTicks,PrimaryImageAspectRatio,PremiereDate", "EnableImageTypes": "Primary,Thumb,Backdrop", "EnableUserData": "true",
        ])
        return list.items
    }

    func nextEpisode(after episode: Item) async -> Item? {
        guard episode.isEpisode, let seriesId = episode.seriesId, episode.extraType == nil else { return nil }
        let list: ItemList? = try? await get("/Shows/\(seriesId)/Episodes", query: [
            "UserId": userId, "StartItemId": episode.id, "Limit": "2", "Fields": "Overview,RunTimeTicks,PrimaryImageAspectRatio", "EnableImageTypes": "Primary,Thumb,Backdrop", "EnableUserData": "true",
        ])
        guard let items = list?.items, items.first?.id == episode.id else { return nil }
        return items.count > 1 ? items[1] : nil
    }

    func segments(_ itemId: String) async -> [MediaSegment] {
        let list: SegmentList? = try? await get("/MediaSegments/\(itemId)")
        return list?.items ?? []
    }

    func setFavorite(_ id: String, _ value: Bool) async throws {
        try await send(value ? "POST" : "DELETE", "/UserFavoriteItems/\(id)", query: ["userId": userId])
    }

    func setPlayed(_ id: String, _ value: Bool) async throws {
        try await send(value ? "POST" : "DELETE", "/UserPlayedItems/\(id)", query: ["userId": userId])
    }

    // MARK: Playlists

    func playlists() async throws -> [Item] {
        let list: ItemList = try await get("/Users/\(userId)/Items", query: [
            "IncludeItemTypes": "Playlist", "Recursive": "true", "SortBy": "SortName", "Fields": "ChildCount,DateCreated,CumulativeRunTimeTicks", "EnableImageTypes": "Primary,Thumb,Backdrop", "ImageTypeLimit": "1",
        ])
        return list.items
    }

    func playlistItems(_ id: String) async throws -> [Item] {
        let list: ItemList = try await get("/Playlists/\(id)/Items", query: [
            "UserId": userId, "Fields": "RunTimeTicks,PrimaryImageAspectRatio,ProductionYear", "EnableImageTypes": "Primary,Thumb,Backdrop", "ImageTypeLimit": "1", "EnableUserData": "true",
        ])
        return list.items
    }

    func createPlaylist(name: String, ids: [String]) async throws {
        try await send("POST", "/Playlists", body: ["Name": name, "Ids": ids, "UserId": userId, "IsPublic": false])
    }

    func addToPlaylist(_ playlistId: String, ids: [String]) async throws {
        try await send("POST", "/Playlists/\(playlistId)/Items", query: ["Ids": ids.joined(separator: ","), "UserId": userId])
    }

    func removeFromPlaylist(_ playlistId: String, entryIds: [String]) async throws {
        try await send("DELETE", "/Playlists/\(playlistId)/Items", query: ["EntryIds": entryIds.joined(separator: ",")])
    }

    func deletePlaylist(_ id: String) async throws { try await send("DELETE", "/Items/\(id)") }

    // MARK: Live TV

    func liveChannels() async throws -> [Item] {
        let list: ItemList = try await get("/LiveTv/Channels", query: [
            "UserId": userId, "AddCurrentProgram": "true", "EnableImageTypes": "Primary,Thumb,Backdrop", "EnableUserData": "true", "Fields": "PrimaryImageAspectRatio,Overview", "Limit": "500",
        ])
        return list.items
    }

    private struct ProgramList: Decodable { var items: [Program] }

    func livePrograms(channelIds: [String], from: Date, to: Date) async throws -> [Program] {
        let format = ISO8601DateFormatter()
        let list: ProgramList = try await post("/LiveTv/Programs", body: [
            "UserId": userId, "ChannelIds": channelIds, "MinEndDate": format.string(from: from), "MaxStartDate": format.string(from: to), "SortBy": ["StartDate"],
            "EnableImages": true, "EnableImageTypes": ["Primary", "Thumb"], "Fields": ["Overview"], "EnableTotalRecordCount": false, "Limit": 5000,
        ], timeout: 120)
        return list.items
    }

    // MARK: Playback

    /// What this device's AVPlayer decodes. The server remuxes or transcodes the rest to HLS.
    static func deviceProfile(maxBitrate: Int) -> [String: Any] {
        [
            "MaxStreamingBitrate": maxBitrate, "MaxStaticBitrate": maxBitrate, "MusicStreamingTranscodingBitrate": 384_000,
            "DirectPlayProfiles": [
                ["Container": "mp4,m4v,mov", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3,mp3,alac"],
                ["Container": "mp3,aac,m4a,flac,wav", "Type": "Audio"],
            ],
            "TranscodingProfiles": [
                ["Container": "mp4", "Type": "Video", "VideoCodec": "hevc,h264", "AudioCodec": "aac,ac3,eac3,mp3", "Protocol": "hls", "Context": "Streaming", "MaxAudioChannels": "6", "MinSegments": 1, "BreakOnNonKeyFrames": true],
                ["Container": "ts", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac,mp3", "Protocol": "hls", "Context": "Streaming", "MaxAudioChannels": "6", "MinSegments": 1, "BreakOnNonKeyFrames": true],
                ["Container": "mp3", "Type": "Audio", "AudioCodec": "mp3", "Protocol": "http", "Context": "Streaming"],
            ],
            "ContainerProfiles": [], "CodecProfiles": [],
            "SubtitleProfiles": [["Format": "vtt", "Method": "Hls"], ["Format": "vtt", "Method": "External"]],
            "ResponseProfiles": [],
        ]
    }

    /// What libmpv plays as stored: nearly everything. Mirrors the desktop app's profile so the server
    /// direct plays whatever mpv can open and only transcodes when the bitrate limit says so.
    static func mpvProfile(maxBitrate: Int) -> [String: Any] {
        let containers = "mkv,matroska,mp4,m4v,mov,avi,mpeg,mpg,ts,m2ts,mts,m2t,mpegts,wmv,asf,flv,webm,ogv,ogm,3gp,vob,divx,xvid,rmvb,wtv,iso"
        let subtitles = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "pgs", "pgssub", "dvdsub", "dvbsub", "sub", "idx", "mov_text", "text", "microdvd", "ttml", "smi"]
        return [
            "MaxStreamingBitrate": maxBitrate, "MaxStaticBitrate": maxBitrate, "MusicStreamingTranscodingBitrate": 384_000,
            "DirectPlayProfiles": [["Container": containers, "Type": "Video"], ["Container": "mp3,aac,flac,alac,m4a,ogg,oga,opus,wav,wma,aiff", "Type": "Audio"]],
            "TranscodingProfiles": [
                ["Container": "ts", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac", "Protocol": "hls", "Context": "Streaming", "MaxAudioChannels": "8", "MinSegments": 1, "BreakOnNonKeyFrames": true],
                ["Container": "mp3", "Type": "Audio", "AudioCodec": "mp3", "Protocol": "http", "Context": "Streaming"],
            ],
            "ContainerProfiles": [], "CodecProfiles": [],
            "SubtitleProfiles": subtitles.flatMap { [["Format": $0, "Method": "Embed"], ["Format": $0, "Method": "External"]] },
            "ResponseProfiles": [],
        ]
    }

    func playbackInfo(_ itemId: String, startTicks: Int64, mediaSourceId: String? = nil, audioIndex: Int? = nil, subtitleIndex: Int? = nil, maxBitrate: Int, direct: Bool = true, permissive: Bool = false) async throws -> PlaybackInfo {
        var body: [String: Any] = [
            "UserId": userId, "MaxStreamingBitrate": maxBitrate, "StartTimeTicks": startTicks, "AutoOpenLiveStream": true, "EnableDirectPlay": direct,
            "EnableDirectStream": direct, "EnableTranscoding": true, "DeviceProfile": permissive ? Self.mpvProfile(maxBitrate: maxBitrate) : Self.deviceProfile(maxBitrate: maxBitrate),
        ]
        if let mediaSourceId { body["MediaSourceId"] = mediaSourceId }
        if let audioIndex, audioIndex >= 0 { body["AudioStreamIndex"] = audioIndex }
        if let subtitleIndex { body["SubtitleStreamIndex"] = subtitleIndex }
        var query: [String: String] = [:]
        if let audioIndex, audioIndex >= 0 { query["AudioStreamIndex"] = String(audioIndex) }
        if let subtitleIndex { query["SubtitleStreamIndex"] = String(subtitleIndex) }
        return try await post("/Items/\(itemId)/PlaybackInfo", query: query, body: body, timeout: 120)
    }

    /// The address AVPlayer plays for a source.
    func streamURL(itemId: String, source: MediaSource, playSessionId: String?) -> URL? {
        if source.supportsDirectPlay == true {
            var query = ["static": "true", "mediaSourceId": source.id, "ApiKey": account.token, "DeviceId": deviceId]
            if let playSessionId { query["PlaySessionId"] = playSessionId }
            if let live = source.liveStreamId { query["LiveStreamId"] = live }
            let container = (source.container ?? "mp4").split(separator: ",").first.map(String.init) ?? "mp4"
            var components = URLComponents(string: "\(server)/Videos/\(itemId)/stream.\(container)")
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            return components?.url
        }
        guard let path = source.supportsDirectStream == true ? (source.directStreamUrl ?? source.transcodingUrl) : source.transcodingUrl else { return nil }
        let absolute = path.hasPrefix("http") ? path : server + (path.hasPrefix("/") ? "" : "/") + path
        guard var components = URLComponents(string: absolute) else { return nil }
        var items = (components.queryItems ?? []).filter { $0.name.lowercased() != "api_key" }
        items.append(URLQueryItem(name: "ApiKey", value: account.token))
        components.queryItems = items
        return components.url
    }

    func report(_ event: String, _ body: [String: Any]) async {
        let path = event == "start" ? "/Sessions/Playing" : event == "progress" ? "/Sessions/Playing/Progress" : "/Sessions/Playing/Stopped"
        _ = try? await send("POST", path, body: body, signOutOn401: false)
    }

    func stopEncoding(playSessionId: String) async {
        _ = try? await send("DELETE", "/Videos/ActiveEncodings", query: ["DeviceId": deviceId, "PlaySessionId": playSessionId], signOutOn401: false)
    }

    func closeLiveStream(_ id: String) async {
        _ = try? await send("POST", "/LiveStreams/Close", query: ["liveStreamId": id], signOutOn401: false)
    }

    // MARK: Remote control (Play on) and being a target

    /// Other apps signed in as this user. The server's own `ControllableByUserId` limit doesn't
    /// apply to administrators, who get everyone's devices, so the list is cut to this user's here.
    /// Untyped JSON for the admin dashboard, whose responses are too varied to model.
    func adminJSON(_ method: String = "GET", _ path: String, query: [String: String] = [:]) async throws -> Any {
        let data = try await send(method, path, query: query, signOutOn401: false)
        return data.isEmpty ? [:] : ((try? JSONSerialization.jsonObject(with: data)) ?? [:])
    }

    /// Admin only: a read-only query against the Playback Reporting plugin's table.
    func playbackQuery(_ sql: String) async throws -> [[String]] {
        let data = try await send("POST", "/user_usage_stats/submit_custom_query", body: ["CustomQueryString": sql, "ReplaceUserId": true], timeout: 60, signOutOn401: false)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let message = object?["message"] as? String, !message.isEmpty { throw APIError(status: 0, message: message) }
        return ((object?["results"] as? [[Any]]) ?? [])?.map { $0.map { "\($0)" } } ?? []
    }

    func isAdministrator() async -> Bool {
        guard let me = try? await adminJSON("GET", "/Users/Me") as? [String: Any], let policy = me["Policy"] as? [String: Any] else { return false }
        return policy["IsAdministrator"] as? Bool ?? false
    }

    func mySessions() async throws -> [RemoteSession] {
        let sessions: [RemoteSession] = try await get("/Sessions", query: ["ActiveWithinSeconds": "1800"])
        func plain(_ id: String?) -> String { (id ?? "").replacingOccurrences(of: "-", with: "").lowercased() }
        let me = plain(userId)
        return sessions.filter { session in
            session.deviceId != deviceId && !me.isEmpty && (plain(session.userId) == me || (session.additionalUsers ?? []).contains { plain($0.userId) == me })
        }
    }

    func remotePlay(sessionId: String, itemId: String, startTicks: Int64) async throws {
        try await send("POST", "/Sessions/\(sessionId)/Playing", query: ["playCommand": "PlayNow", "itemIds": itemId, "startPositionTicks": String(startTicks)])
    }

    func remotePlaystate(sessionId: String, command: String, seekTicks: Int64? = nil) async throws {
        var query: [String: String] = [:]
        if let seekTicks { query["seekPositionTicks"] = String(seekTicks) }
        try await send("POST", "/Sessions/\(sessionId)/Playing/\(command)", query: query)
    }

    func remoteCommand(sessionId: String, name: String, arguments: [String: String] = [:]) async throws {
        try await send("POST", "/Sessions/\(sessionId)/Command", body: ["Name": name, "Arguments": arguments])
    }

    func reportCapabilities() async {
        _ = try? await send("POST", "/Sessions/Capabilities/Full", body: [
            "PlayableMediaTypes": ["Video", "Audio"],
            "SupportedCommands": ["VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute", "SetVolume", "DisplayMessage"],
            "SupportsMediaControl": true, "SupportsPersistentIdentifier": true,
        ], signOutOn401: false)
    }

    func socketURL() -> URL? {
        var components = URLComponents(string: server.replacingOccurrences(of: "http", with: "ws", options: .anchored) + "/socket")
        components?.queryItems = [URLQueryItem(name: "ApiKey", value: account.token), URLQueryItem(name: "deviceId", value: deviceId)]
        return components?.url
    }

    // MARK: Watch together

    func syncGroups() async throws -> [SyncGroup] { try await get("/SyncPlay/List") }

    func sync(_ action: String, body: [String: Any]? = nil) async throws {
        try await send("POST", "/SyncPlay/\(action)", body: body ?? [:])
    }

    func utcTime() async throws -> (received: Date, sent: Date) {
        let data = try await send("GET", "/GetUtcTime")
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let a = (object["RequestReceptionTime"] as? String).flatMap(JellyDate.parse), let b = (object["ResponseTransmissionTime"] as? String).flatMap(JellyDate.parse) else { return (Date(), Date()) }
        return (a, b)
    }

    // MARK: Images

    enum ImageKind: String { case primary = "Primary", backdrop = "Backdrop", thumb = "Thumb", logo = "Logo" }

    func imageURL(_ itemId: String, _ kind: ImageKind, tag: String?, maxWidth: Int? = nil, backdropIndex: Int = 0) -> URL? {
        guard let tag else { return nil }
        let path = kind == .backdrop ? "Backdrop/\(backdropIndex)" : kind.rawValue
        var query = ["ApiKey": account.token, "tag": tag, "quality": "85"]
        if let maxWidth { query["maxWidth"] = String(maxWidth) }
        var components = URLComponents(string: "\(server)/Items/\(itemId)/Images/\(path)")
        components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components?.url
    }

    func primaryURL(_ item: Item, maxWidth: Int = 400) -> URL? { imageURL(item.id, .primary, tag: item.imageTag("Primary"), maxWidth: maxWidth) }

    /// A tall poster: an episode borrows its series' poster.
    func posterURL(_ item: Item, maxWidth: Int = 400) -> URL? {
        if item.isEpisode, let seriesId = item.seriesId, let tag = item.seriesPrimaryImageTag { return imageURL(seriesId, .primary, tag: tag, maxWidth: maxWidth) }
        return primaryURL(item, maxWidth: maxWidth)
    }

    func thumbURL(_ item: Item, maxWidth: Int = 700) -> URL? {
        if item.isEpisode, let tag = item.imageTag("Primary") { return imageURL(item.id, .primary, tag: tag, maxWidth: maxWidth) }
        if let tag = item.imageTag("Thumb") { return imageURL(item.id, .thumb, tag: tag, maxWidth: maxWidth) }
        if let parent = item.parentThumbItemId, let tag = item.parentThumbImageTag { return imageURL(parent, .thumb, tag: tag, maxWidth: maxWidth) }
        if let tag = item.backdropImageTags?.first { return imageURL(item.id, .backdrop, tag: tag, maxWidth: maxWidth) }
        return primaryURL(item, maxWidth: maxWidth)
    }

    func backdropURL(_ item: Item, maxWidth: Int = 1400) -> URL? {
        if let tag = item.backdropImageTags?.first { return imageURL(item.id, .backdrop, tag: tag, maxWidth: maxWidth) }
        if let parent = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first { return imageURL(parent, .backdrop, tag: tag, maxWidth: maxWidth) }
        return thumbURL(item, maxWidth: maxWidth)
    }

    func logoURL(_ item: Item) -> URL? { imageURL(item.id, .logo, tag: item.imageTag("Logo"), maxWidth: 600) }

    func personURL(_ person: Person) -> URL? {
        guard let id = person.id else { return nil }
        return imageURL(id, .primary, tag: person.primaryImageTag, maxWidth: 240)
    }

    func userImageURL(tag: String?) -> URL? {
        guard let tag else { return nil }
        var components = URLComponents(string: "\(server)/Users/\(userId)/Images/Primary")
        components?.queryItems = [URLQueryItem(name: "ApiKey", value: account.token), URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxHeight", value: "120")]
        return components?.url
    }
}
