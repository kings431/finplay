import Foundation

// Jellyfin sends PascalCase keys. The decoder lower-cases the first letter, so these
// properties are plain camelCase; dictionary keys get the same treatment ("Primary" arrives
// as "primary").

struct ItemList: Codable {
    var items: [Item] = []
    var totalRecordCount: Int?

    init(items: [Item] = [], totalRecordCount: Int? = nil) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }
}

struct UserData: Codable, Hashable {
    var played: Bool?
    var isFavorite: Bool?
    var playbackPositionTicks: Int64?
    var playedPercentage: Double?
    var unplayedItemCount: Int?
}

struct NamedRef: Codable, Hashable {
    var name: String?
    var id: String?
}

struct Person: Codable, Hashable, Identifiable {
    var name: String?
    var id: String?
    var role: String?
    var type: String?
    var primaryImageTag: String?
    var identity: String { "\(id ?? name ?? "?")-\(type ?? "")-\(role ?? "")" }
}

struct MediaStream: Codable, Hashable {
    var type: String?
    var index: Int
    var codec: String?
    var language: String?
    var title: String?
    var displayTitle: String?
    var isDefault: Bool?
    var isForced: Bool?
    var isExternal: Bool?
    var isTextSubtitleStream: Bool?
    var channels: Int?
    var width: Int?
    var height: Int?
    var bitRate: Int?
    var videoRangeType: String?
    var deliveryUrl: String?
}

struct MediaSource: Codable, Hashable, Identifiable {
    var id: String
    var name: String?
    var container: String?
    var supportsDirectPlay: Bool?
    var supportsDirectStream: Bool?
    var supportsTranscoding: Bool?
    var transcodingUrl: String?
    var transcodingSubProtocol: String?
    var directStreamUrl: String?
    var liveStreamId: String?
    var runTimeTicks: Int64?
    var bitrate: Int?
    /// The file's size in bytes, when Jellyfin knows it.
    var size: Int64?
    var mediaStreams: [MediaStream]?
    var defaultAudioStreamIndex: Int?
    var defaultSubtitleStreamIndex: Int?
    var isInfiniteStream: Bool?

    var video: MediaStream? { mediaStreams?.first { $0.type == "Video" } }
    var audioStreams: [MediaStream] { (mediaStreams ?? []).filter { $0.type == "Audio" } }
    var subtitleStreams: [MediaStream] { (mediaStreams ?? []).filter { $0.type == "Subtitle" } }
}

struct PlaybackInfo: Codable {
    var mediaSources: [MediaSource] = []
    var playSessionId: String?
}

/// A guide programme. Dates arrive as ISO strings with up to seven fractional digits.
struct Program: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var episodeTitle: String?
    var overview: String?
    var channelId: String?
    var startDate: Date
    var endDate: Date
    var isSports: Bool?
    var isNews: Bool?
    var isKids: Bool?
    var isMovie: Bool?
    var isSeries: Bool?
    var imageTags: [String: String]?

    enum CodingKeys: String, CodingKey {
        case id, name, episodeTitle, overview, channelId, startDate, endDate, isSports, isNews, isKids, isMovie, isSeries, imageTags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        channelId = try c.decodeIfPresent(String.self, forKey: .channelId)
        startDate = JellyDate.parse(try c.decode(String.self, forKey: .startDate)) ?? .distantPast
        endDate = JellyDate.parse(try c.decode(String.self, forKey: .endDate)) ?? .distantPast
        isSports = try c.decodeIfPresent(Bool.self, forKey: .isSports)
        isNews = try c.decodeIfPresent(Bool.self, forKey: .isNews)
        isKids = try c.decodeIfPresent(Bool.self, forKey: .isKids)
        isMovie = try c.decodeIfPresent(Bool.self, forKey: .isMovie)
        isSeries = try c.decodeIfPresent(Bool.self, forKey: .isSeries)
        imageTags = try c.decodeIfPresent([String: String].self, forKey: .imageTags)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
    }

    func isAiring(at date: Date) -> Bool { startDate <= date && endDate > date }

    func progress(at date: Date) -> Double {
        let total = endDate.timeIntervalSince(startDate)
        guard total > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(startDate) / total))
    }

    /// "1h 05m left" / "12m left", empty once it has finished.
    func timeLeft(at date: Date) -> String {
        guard endDate > date else { return "" }
        let minutes = max(1, Int((endDate.timeIntervalSince(date) / 60).rounded()))
        return minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m left" : "\(minutes)m left"
    }
}

struct TrickplayInfo: Codable, Hashable {
    var width: Int
    var height: Int
    var tileWidth: Int
    var tileHeight: Int
    var thumbnailCount: Int
    var interval: Int
}

struct Item: Codable, Hashable, Identifiable {
    var id: String
    /// Preview-frame sheets, by media source and then by thumbnail width.
    var trickplay: [String: [String: TrickplayInfo]]?
    var name: String
    var type: String
    var mediaType: String?
    var overview: String?
    var taglines: [String]?
    var productionYear: Int?
    var premiereDate: String?
    var communityRating: Double?
    var criticRating: Double?
    var officialRating: String?
    var runTimeTicks: Int64?
    var genres: [String]?
    var studios: [NamedRef]?
    var people: [Person]?
    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var parentBackdropItemId: String?
    var parentBackdropImageTags: [String]?
    var parentThumbItemId: String?
    var parentThumbImageTag: String?
    var seriesId: String?
    var seriesPrimaryImageTag: String?
    var seriesName: String?
    var seasonId: String?
    var seasonName: String?
    var indexNumber: Int?
    var parentIndexNumber: Int?
    var childCount: Int?
    var status: String?
    var collectionType: String?
    var channelNumber: String?
    var channelId: String?
    var userData: UserData?
    var mediaSources: [MediaSource]?
    var primaryImageAspectRatio: Double?
    var extraType: String?
    var currentProgram: Program?
    var playlistItemId: String?

    /// An image tag by kind ("Primary", "Thumb", "Logo"); the server's casing is kept as sent.
    func imageTag(_ kind: String) -> String? { imageTags?[kind] ?? imageTags?[kind.lowercased()] }

    var isEpisode: Bool { type == "Episode" }
    var isChannel: Bool { type == "TvChannel" }
    var isPlayable: Bool { ["Movie", "Episode", "TvChannel", "Video", "MusicVideo", "Trailer"].contains(type) }
    var isPlayed: Bool { userData?.played ?? false }
    var isFavorite: Bool { userData?.isFavorite ?? false }
    var seconds: Double { Double(runTimeTicks ?? 0) / 10_000_000 }
    var resumeSeconds: Double { Double(userData?.playbackPositionTicks ?? 0) / 10_000_000 }
    var canResume: Bool { resumeSeconds > 30 && !isPlayed }
    var progress: Double { min(100, userData?.playedPercentage ?? 0) / 100 }

    /// "S1:E3", or empty for anything but an episode.
    var episodeCode: String {
        guard isEpisode else { return "" }
        if let season = parentIndexNumber, let episode = indexNumber { return "S\(season):E\(episode)" }
        if let episode = indexNumber { return "Episode \(episode)" }
        return ""
    }
}

struct RemoteSession: Codable, Hashable, Identifiable {
    var id: String
    var deviceId: String?
    var deviceName: String?
    var client: String?
    var userId: String?
    var userName: String?
    var additionalUsers: [SessionUser]?
    var supportsRemoteControl: Bool?
    var nowPlayingItem: Item?
    var playState: PlayState?

    struct SessionUser: Codable, Hashable { var userId: String?; var userName: String? }
    struct PlayState: Codable, Hashable { var positionTicks: Int64?; var isPaused: Bool?; var volumeLevel: Int?; var isMuted: Bool? }
}

struct SyncGroup: Codable, Hashable, Identifiable {
    var groupId: String
    var groupName: String
    var state: String?
    var participants: [String]?
    var id: String { groupId }
}

struct MediaSegment: Codable, Hashable {
    var type: String?
    var startTicks: Int64?
    var endTicks: Int64?
}

struct SegmentList: Codable { var items: [MediaSegment] = [] }

enum JellyDate {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ text: String) -> Date? {
        // Jellyfin writes seven fractional digits; the formatter takes three.
        var value = text
        if let dot = value.firstIndex(of: "."), let end = value[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = value[value.index(after: dot)..<end]
            if digits.count > 3 { value.replaceSubrange(value.index(after: dot)..<end, with: digits.prefix(3)) }
        }
        return withFraction.date(from: value) ?? plain.date(from: value)
    }
}
